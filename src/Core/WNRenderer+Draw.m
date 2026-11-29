//
//  WNRenderer+Draw.m — 逆向还原：Metal 绘制主循环
//
//  还原依据：PetDFY.dylib arm64e
//    drawInMTKView:                                  510 insns
//    encodeClip:frame:descriptor:command:offset:     591 insns
//    preparedLiveClipForCommand:slot:                658 insns
//    paintSurface:slot:rect:blit:                    520 insns
//    updateInteractionPath                           444 insns
//    meshesForParts:                                 361 insns
//    captureClip:frame:URL:                          328 insns
//    liveFigureLook                                  228 insns
//    liveFigureBounds                                 74 insns
//    drawMesh:positions:textureObject:look:encoder:   97 insns
//
//  绘制流程：
//    1. drawInMTKView   → 计算帧间隔，推进 rig，取 drawable
//    2. preparedLiveClip → 准备 live 网格（阴影 + 前景）
//    3. encodeClip      → 编码顶点缓冲 + 提交命令
//    4. drawMesh        → 逐网格设置管线与缓冲
//    5. 剪影 + 高斯模糊 → 辉光
//

#import "WNRenderer.h"
#import "PDBoot.h"
#import <string.h>   // memset（Appearance 结构体清零）
#import "WNLiveRig.h"
#import "WNPainter.h"
#import "WNClip.h"
#import "WNMesh.h"
#import <MetalKit/MetalKit.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <MobileCoreServices/MobileCoreServices.h>

// ARC 下 libobjc 的 C 接口未导出声明，这里补上（与二进制一致：成对 push/pop）
extern void *objc_autoreleasePoolPush(void);
extern void  objc_autoreleasePoolPop(void *pool);
#import <math.h>


// [build.059] 渲染路径诊断（写 Media，便于 Filza 读取）
static void PDDrawDiag(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *path = @"/var/mobile/Media/petdfy-draw.txt";
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) [fm createFileAtPath:path contents:nil attributes:nil];
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
    if ([attrs fileSize] > 65536) [[NSData data] writeToFile:path atomically:YES];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    [handle seekToEndOfFile];
    [handle writeData:[[NSString stringWithFormat:@"[%@] %@\n", [NSDate date], line]
                       dataUsingEncoding:NSUTF8StringEncoding]];
    [handle synchronizeFile];
    [handle closeFile];
}

@implementation WNRenderer (Draw)

#pragma mark - MTKView 回调

/// 510 条指令。每帧入口。
/// 逐条还原（imp 0x5c080）。
///   0x5c088  objc_autoreleasePoolPush
///   0x5c098  setDidSubmitFrame:NO
///   0x5c09c  CACurrentMediaTime；0x5c0a8/0x5c0b8 presentationFPS → 帧间隔
///   0x5c0c8/0x5c0d8 lastFrameAt：早于间隔则直接收尾
///   0x5c104  uploadFrame → 0x5c110 frameSlots objectAtIndexedSubscript:（三缓冲槽）
///   0x5c138  dispatch_semaphore_wait(slot)
///   0x5c178  setLastFrameAt:now
///   0x5c180/0x5c18c interactive || playing 才推进
///   0x5c19c  simulationFPS → liveAccumulator 累加（固定步长 1/simFPS）
///   0x5c1f0  [liveRig step:dt buildMesh:YES]
///   0x5c21c  setElapsed:
///   之后取 current clip / drawable / 编码 / present / commit
///   末尾 dispatch_semaphore_signal(slot) + objc_autoreleasePoolPop
- (void)drawInMTKView:(MTKView *)view {
    void *pool = NULL;
    id slot = nil;
    static NSUInteger deviceSkips = 0, slotSkips = 0, drawableSkips = 0, submittedFrames = 0;
    static NSTimeInterval lastStateLog = 0;
    @try {
        {
            static NSTimeInterval lastDrawLog = 0;
            NSTimeInterval dn = [[NSDate date] timeIntervalSince1970];
            if (dn - lastDrawLog >= 5.0) {
                lastDrawLog = dn;
                PDDrawDiag(@"draw enter fps=%lld", (long long)[self presentationFPS]);
            }
        }

    if (!_device) { deviceSkips++; return; }
    // build.96：管线没建起来时绝不进 draw 路径（空管线提交 = AGX 空指针崩溃）
    if (_renderDisabled) {
        static BOOL loggedDisabled = NO;
        if (!loggedDisabled) { loggedDisabled = YES; PDDrawDiag(@"draw skip: renderDisabled=YES"); }
        return;
    }

    pool = objc_autoreleasePoolPush();

    [self setDidSubmitFrame:NO];

    double now = CACurrentMediaTime();
    long long fps = [self presentationFPS] > 0 ? [self presentationFPS] : 60;
    double interval = 1.0 / (double)fps;
    double last = [self lastFrameAt];

    if (last > 0 && (now - last) < interval) {
        objc_autoreleasePoolPop(pool);
        return;
    }

    // ---- 三缓冲槽 + 信号量（防止 GPU 还在读就被覆写）----
    NSArray *slots = [self frameSlots];
    if ([slots isKindOfClass:[NSArray class]] && slots.count > 0) {
        NSUInteger idx = (NSUInteger)([self uploadFrame] % slots.count);
        slot = slots[idx];
    }
    if (slot) {
        // [build.062] 原版是 timeout=0 的非阻塞 wait：槽位不可用就直接跳过本帧。
        // 之前 0.5s 超时会让主线程每帧阻塞 0.5 秒，看门狗直接杀 SpringBoard。
        long waited = dispatch_semaphore_wait((dispatch_semaphore_t)slot, DISPATCH_TIME_NOW);
        if (waited != 0) {
            slotSkips++;
            objc_autoreleasePoolPop(pool);
            return;
        }
    }

    [self setLastFrameAt:now];
    double dt = (last > 0) ? (now - last) : interval;

    // ---- 模拟推进：只在交互/播放时按 simulationFPS 固定步长 ----
    WNMotion *motion = [_liveRig motion];
    BOOL dragging = [[motion mode] isEqual:@"drag"];
    (void)dragging;

    if ([self interactive] || [self playing]) {
        long long simFPS = [self simulationFPS] > 0 ? [self simulationFPS] : 60;
        double step = 1.0 / (double)simFPS;
        double acc = [self liveAccumulator] + dt;
        if (acc >= step) {
            [_liveRig step:step buildMesh:YES];
            [self setLiveAccumulator:acc - step];
        } else {
            [self setLiveAccumulator:acc];
        }
    }

    [self setElapsed:[self elapsed] + dt];

    // 【可编辑化扩展】彩虹发色节流重建
    if ([self respondsToSelector:@selector(pdRefreshHairTintAtTime:)]) {
        [(id)self performSelector:@selector(pdRefreshHairTintAtTime:) withObject:@([self elapsed])];
    }

    static int diagFrames = 0;
    BOOL diagThisFrame = (diagFrames++ < 3);
    if (diagThisFrame) PDDrawDiag(@"A before currentDrawable");
    if (!view.window || view.drawableSize.width < 1.0 || view.drawableSize.height < 1.0) {
        if (diagThisFrame) PDDrawDiag(@"draw skip: no window/drawableSize");
        if (slot) dispatch_semaphore_signal((dispatch_semaphore_t)slot);
        objc_autoreleasePoolPop(pool);
        return;
    }
    id drawable = [view currentDrawable];
    if (diagThisFrame) PDDrawDiag(@"B after currentDrawable: %@", drawable ? @"non-nil" : @"nil");
    if (!drawable) {
        // build.96：原实现这里漏了 signal，槽位永久归零 -> 之后每帧 slotSkip，画面冻结。
        drawableSkips++;
        if (slot) dispatch_semaphore_signal((dispatch_semaphore_t)slot);
        objc_autoreleasePoolPop(pool);
        return;
    }
    {
        NSInteger slotIndex = (NSInteger)(_frameIndex % 3);
        _frameIndex++;

        // 帧序号来自当前 clip 的 info（0x5c230 current → info）
        NSDictionary *info = [[self current] info];
        if ([info isKindOfClass:[NSDictionary class]]) {
            NSInteger frames = [info[@"count"] integerValue];
            double clipDuration = [info[@"dur"] doubleValue];     // 0x5c? doubleValue
            (void)clipDuration;
            if (frames > 0) [self setFrameIndex:(_frameIndex % frames)];
        }

        [_liveRig updateMesh];             // [build.053] 变形结果写回 liveRig.positions
        [self updateInteractionPath];      // 命中路径随姿态更新

        id<MTLCommandBuffer> cmd = [_queue commandBuffer];
        if (cmd) {
            MTLRenderPassDescriptor *rp = [self renderPassForDrawable:drawable
                                                                 slot:(unsigned long long)slotIndex];
            if (diagThisFrame) PDDrawDiag(@"C before preparedLiveClip");
            WNClip *live = [self preparedLiveClipForCommand:cmd slot:(unsigned long long)slotIndex];
            if (diagThisFrame) PDDrawDiag(@"D after preparedLiveClip");
            if (live && rp) {
                if (diagThisFrame) PDDrawDiag(@"E before encodeClip");
                [self encodeClip:live frame:_frameIndex descriptor:rp
                         command:cmd offset:_offset];
                if (diagThisFrame) PDDrawDiag(@"F after encodeClip");
            }
            if (diagThisFrame) PDDrawDiag(@"G before presentDrawable");
            [cmd presentDrawable:drawable];
            if (diagThisFrame) PDDrawDiag(@"H before commit");

            // GPU 完成后才释放该槽
            dispatch_semaphore_t sem = (dispatch_semaphore_t)slot;
            if (sem) {
                [cmd addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
                    dispatch_semaphore_signal(sem);
                }];
            }
            [cmd commit];
            // [build.059] 移除 waitUntilScheduled：GPU 队列异常时会永久阻塞主线程（看门狗卡死）。
            [self setDidSubmitFrame:YES];
            // build.96：首帧真正提交才算启动健康，取代原来的「25 秒定时器」
            static BOOL pdMarkedHealthy = NO;
            if (!pdMarkedHealthy) { pdMarkedHealthy = YES; PDBootGuardMarkHealthy(); }
            submittedFrames++;
            if (diagThisFrame) PDDrawDiag(@"draw submitted");
        }

        [self setUploadFrame:[self uploadFrame] + 1];

        // layer 事务提交（避免撕裂）
        CALayer *layer = [view layer];
        if ([layer isKindOfClass:[CAMetalLayer class]]) {
            ((CAMetalLayer *)layer).presentsWithTransaction = NO;
        }
    }

    NSTimeInterval stateNow = [[NSDate date] timeIntervalSince1970];
    if (stateNow - lastStateLog >= 10.0) {
        lastStateLog = stateNow;
        NSDictionary *snap = [motion snapshot];
        CGRect figure = [self liveFigureBounds];
        PDDrawDiag(@"state playing=%d interactive=%d time=%.3f mode=%@ x=%.2f bounds=%@ pathEmpty=%d submitted=%lu deviceSkip=%lu slotSkip=%lu drawableSkip=%lu",
                   [self playing], [self interactive], [motion time], [motion mode] ?: @"nil",
                   [snap[@"x"] doubleValue], NSStringFromCGRect(figure),
                   (!_interactionPath || CGPathIsEmpty(_interactionPath)),
                   (unsigned long)submittedFrames, (unsigned long)deviceSkips,
                   (unsigned long)slotSkips, (unsigned long)drawableSkips);
    }

    // ---- 诊断节流（0x5c?）：每 5 秒写一次 ----
    if (now - [self lastDiagnosticWrite] > 5.0) {
        [self setLastDiagnosticWrite:now];
        [self writeDiagnostics];
    }
    [_performanceSamples addObject:@(dt)];
    while (_performanceSamples.count > 120) [_performanceSamples removeObjectAtIndex:0];

    // [build.061] 正常路径的 signal 在 addCompletedHandler 里；这里不再重复 signal。
    objc_autoreleasePoolPop(pool);

    if (diagFrames <= 3) PDDrawDiag(@"draw done");
    } @catch (NSException *e) {
        // [build.061] 异常路径也必须归还 drawable 槽，否则下一帧起永久等待。
        if (slot) dispatch_semaphore_signal((dispatch_semaphore_t)slot);
        if (pool) objc_autoreleasePoolPop(pool);
        NSLog(@"[PetDFY] drawInMTKView exception: %@ - %@", e.name, e.reason);
        static int sExcLogged = 0;
        if (sExcLogged < 3) {
            sExcLogged++;
            NSMutableString *bt = [NSMutableString string];
            for (NSString *frame in [e callStackSymbols]) [bt appendFormat:@"\n    %@", frame];
            PDDrawDiag(@"draw exception[%d]: %@ - %@%@", sExcLogged, e.name, e.reason, bt);
        } else {
            PDDrawDiag(@"draw exception: %@ - %@", e.name, e.reason);
        }
    }
}

#pragma mark - 离屏表面绘制（520 条指令，imp 0x59fc0）

/// 逐条还原：
///   0x5a004  surfaceForKey:slot:size:（三槽复用）
///   0x5a020/0x5a034  名字分支：@"__face" / @"__background"
///   0x5a070  painter.faceOperationsForRig:      （面部件组）
///   0x5a124  painter.shadowOperationsForRig:    （阴影组）
///   0x5a35c  painter.paintShadowOperations:context:
///   0x5a388  painter.paintOverlayForRig:background:context:
///   0x5a398  CGContextRestoreGState
///   0x5a42c  texture.replaceRegion:mipmapLevel:withBytes:bytesPerRow:（pixels → GPU）
///   0x5a478  blit.generateMipmapsForTexture:
///   0x5a48c/0x5a4a8  surface.paintKey / paintRig
///   0x5a4f0  liveTextures[name] = texture
///   0x5a500  buildsInteractionPath 且名字为 __face → hitTextures[name] = @{pixels,width,height}
///   之后用 CGRectGetMinX/MinY/MaxX/MaxY 组四角顶点
- (id)paintSurface:(NSString *)name slot:(unsigned long long)slot
              rect:(CGRect)rect blit:(id<MTLBlitCommandEncoder>)blit {
    if (![name isKindOfClass:[NSString class]]) return nil;

    id rawSurface = [self surfaceForKey:name slot:(NSInteger)slot size:rect.size];
    if (![rawSurface isKindOfClass:[WNUploadSurface class]]) return nil;
    WNUploadSurface *surface = (WNUploadSurface *)rawSurface;
    if (![surface respondsToSelector:@selector(context)]) return nil;

    CGContextRef ctx = (CGContextRef)[surface context];
    if (!ctx) return nil;

    BOOL isFace = [name isEqual:@"__face"];
    BOOL isBackground = [name isEqual:@"__background"];

    id ops = nil;
    /* 每帧都跑：面部素材 schema 与代码不匹配时（feat vs models/tables）任何一次
     * 越界取下标都会变成 unrecognized selector → 进程 abort。表现层异常不该有
     * 能力打死 SpringBoard，这里兜住并落盘一次。 */
    @try {
        if (isFace) {
            ops = [[self painter] faceOperationsForRig:_liveRig];
        } else if (isBackground) {
            ops = [[self painter] shadowOperationsForRig:_liveRig];
        }
    } @catch (NSException *e) {
        static BOOL sPDFaceOpsLogged = NO;
        if (!sPDFaceOpsLogged) {
            sPDFaceOpsLogged = YES;
            PDInitLog(@"[face] faceOperationsForRig 异常: %@ - %@", e.name, e.reason);
        }
        ops = nil;
    }

    CGContextSaveGState(ctx);
    CGContextClearRect(ctx, CGRectMake(0, 0, rect.size.width, rect.size.height));   // 先清底
    CGContextTranslateCTM(ctx, -CGRectGetMinX(rect), -CGRectGetMinY(rect));          // 平移到局部原点
    @try {
        if (isBackground) {
            [[self painter] paintShadowOperations:ops context:ctx];
            [[self painter] paintOverlayForRig:_liveRig background:YES context:ctx];
        } else if (isFace) {
            [[self painter] paintFaceOperations:ops rig:_liveRig context:ctx];
        } else {
            [[self painter] paintOverlayForRig:_liveRig background:NO context:ctx];
        }
    } @catch (NSException *e) {
        static BOOL sPDFacePaintLogged = NO;
        if (!sPDFacePaintLogged) {
            sPDFacePaintLogged = YES;
            PDInitLog(@"[face] paint 异常: %@ - %@", e.name, e.reason);
        }
    }
    CGContextRestoreGState(ctx);

    // ---- 上传到 GPU ----
    id<MTLTexture> texture = [surface texture];
    NSData *pixels = [surface pixels];
    if (texture && pixels.length > 0) {
        NSUInteger w = texture.width;
        NSUInteger h = texture.height;
        NSUInteger expected = w * h * 4;
        if (pixels.length >= expected) {
            [texture replaceRegion:MTLRegionMake2D(0, 0, w, h)
                       mipmapLevel:0
                         withBytes:[pixels bytes]
                       bytesPerRow:w * 4];
        }
        if (blit) {
            [blit generateMipmapsForTexture:texture];
        }
    }

    double keyW = [@(rect.size.width) doubleValue];
    double keyH = [@(rect.size.height) doubleValue];
    NSString *paintKey = [NSString stringWithFormat:@"%@|%.0fx%.0f", name, keyW, keyH];
    [surface setPaintKey:paintKey];
    [surface setPaintRig:_liveRig];
    (void)[surface paintKey];
    (void)[surface paintRig];

    if (texture) {
        NSMutableDictionary *live = [self liveTextures];
        if (![live isKindOfClass:[NSMutableDictionary class]]) {
            static BOOL loggedLive = NO;
            if (!loggedLive) { loggedLive = YES; PDDrawDiag(@"guard: liveTextures class=%@ -> rebuilt", NSStringFromClass([live class])); }
            live = [NSMutableDictionary dictionary];
            [self setLiveTextures:live];
        }
        live[name] = texture;
    }

    // ---- 命中蒙版缓存（仅面部层）----
    if ([self buildsInteractionPath] && isFace && texture) {
        NSMutableDictionary *hit = [self hitTextures];
        if (![hit isKindOfClass:[NSMutableDictionary class]]) {
            static BOOL loggedHit = NO;
            if (!loggedHit) { loggedHit = YES; PDDrawDiag(@"guard: hitTextures class=%@ -> rebuilt", NSStringFromClass([hit class])); }
            hit = [NSMutableDictionary dictionary];
            [self setHitTextures:hit];
        }
        hit[name] = @{
            @"pixels": pixels ?: [NSData data],
            @"width":  @(texture.width),
            @"height": @(texture.height),
            @"count":  @0,
        };
    }

    // ---- 四角顶点写进 surface 的 quad 缓冲（positionOffset/contents）----
    id<MTLBuffer> quad = [surface quadPositions];
    if (quad && quad.contents) {
        float *dst = (float *)quad.contents;
        float x0 = (float)CGRectGetMinX(rect), y0 = (float)CGRectGetMinY(rect);
        float x1 = (float)CGRectGetMaxX(rect), y1 = (float)CGRectGetMaxY(rect);
        float verts[8] = {x0, y0, x1, y0, x0, y1, x1, y1};
        NSUInteger bytes = MIN(sizeof(verts), (NSUInteger)quad.length);
        memcpy(dst, verts, bytes);
    }

    // ---- 四角（供顶点装配）----
    CGFloat minX = CGRectGetMinX(rect), minY = CGRectGetMinY(rect);
    CGFloat maxX = CGRectGetMaxX(rect), maxY = CGRectGetMaxY(rect);
    if (maxX < minX) maxX = minX;
    if (maxY < minY) maxY = minY;

    return surface;
}

#pragma mark - live 网格准备

/// 658 条指令。准备当前帧的 live 网格（阴影 + 前景两部分）。
/// 逐条还原（imp 0x5aa60 段，658 条指令）。
///   0x5aa7c  [cmd blitCommandEncoder]
///   0x5aab4  paintSurface:slot:rect:blit:  ← @"__face"
///   0x5aac4  painter → liveRig → shadowBoundsForRig:
///   0x5ab14/0x5ab2c  CGRectIsNull / CGRectIsEmpty 双重守卫
///   0x5ab64  paintSurface:slot:rect:blit:  ← @"__background"
///   0x5ab70  quadPositions → liveClip.setBackgroundPositions:
///   0x5abbc  painter → liveRig → foregroundBoundsForRig: + 同样双重守卫
///   0x5ac50  paintSurface:slot:rect:blit:  ← @"__foreground"
///   0x5ac68  [blit endEncoding]
///   0x5ae1c  liveRig.positions → length → liveClip.setPositionBuffer:
///   0x5ae7c  字典 @{@"face":@"__face", @"order":order, @"alpha":alpha, @"tint":liveTint} → mutableCopy
///   0x5af48  liveRig.toyBall → radius / angle / x / y / sx（玩具球额外参数）
- (WNClip *)preparedLiveClipForCommand:(id<MTLCommandBuffer>)cmd slot:(NSInteger)slot {
    if (!cmd) return nil;

    WNClip *clip = [self liveClip];
    if (!clip) {
        clip = [WNClip new];
        [self setLiveClip:clip];
    }

    id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];

    /* 表面层归因探针（一次性）：
     * 三处 paintSurface: 目前被 `if (0 && …)` 关掉，所以 liveTextures[@"__face"]
     * 永远不存在。这里把「脸部贴图到底有没有」钉进 diag，用来区分
     *   · 黑方块 = 未贴图四边形（贴图为 nil 却仍提交）
     *   · 黑方块 = 气泡视图（贴图与它无关）
     */
    {
        static BOOL sPDSurfaceLogged = NO;
        if (!sPDSurfaceLogged) {
            sPDSurfaceLogged = YES;
            id<MTLTexture> faceTex = [[self liveTextures] objectForKey:@"__face"];
            id<MTLTexture> bgTex   = [[self liveTextures] objectForKey:@"__background"];
            id qpRaw = [self quadPositions];                 // 声明为 id，先判类型再取 count
            NSUInteger qpCount = [qpRaw isKindOfClass:[NSArray class]] ? [(NSArray *)qpRaw count] : 0;
            PDInitLog(@"[surface] liveTextures=%lu face=%@ background=%@ quadPositions=%lu",
                      (unsigned long)[[self liveTextures] count],
                      faceTex ? @"ok" : @"nil",
                      bgTex ? @"ok" : @"nil",
                      (unsigned long)qpCount);
        }
    }

    /* 三层表面按二进制恢复绘制。
     *
     * 依据：-preparedLiveClipForCommand:slot: 的还原注释本身就写明了三次调用
     *   0x5aab4 paintSurface:@"__face"
     *   0x5b164 paintSurface:@"__background"
     *   0x5ac50 paintSurface:@"__foreground"
     * 而源码里这三处都被 `if (0 && …)` 关掉，于是 liveTextures 里永远没有
     * __face —— 表情层不可能出现。这三层走的是 CoreGraphics + 位图上传
     * （paintSurface: → CGBitmapContext → replaceRegion → generateMipmaps），
     * 不经过 Metal 渲染管线，因此没有下面第 9 步那种 sampleCount 校验问题。
     * 调用点已用 @try 兜住，异常只落日志。
     *
     * 注意：第 9 步「剪影 + 辉光」的 `if (0 && …)` 是**故意保留**的，
     * 原因是 silhouette 管线 rasterSampleCount=4 而离屏纹理 sampleCount=1，
     * Metal 校验会抛 NSException → drawable 泄漏 → 主线程卡死。
     * 那一处需要把两边 sampleCount 对齐才能开，不能简单去掉 0 &&。
     */

    /* 三层表面：默认**关闭**（等价于还原版旧行为），可用标记文件打开。
     *
     * 为什么做开关：这三层一开，脸上/落影/前景就会真的被画并上传，
     * 而当前素材缺 feat 数据、落影层的 `shadowBoundsForRig:` 又刚被我
     * 改成真实并集，两者的视觉结果没法在无设备的情况下预判。
     * 与其盲开，不如留一个不需要重编就能验证的开关：
     *
     *     Filza 建 /var/mobile/Media/petdfy-surfaces-on → 重启桌面 → 生效
     *     删掉该文件 → 重启桌面 → 回到旧行为
     */
    static BOOL sPDSurfacesEnabled = NO;
    static dispatch_once_t sPDSurfacesOnce;
    dispatch_once(&sPDSurfacesOnce, ^{
        sPDSurfacesEnabled = [[NSFileManager defaultManager]
                              fileExistsAtPath:@"/var/mobile/Media/petdfy-surfaces-on"];
        PDInitLog(@"[surface] 三层表面绘制=%@（开关文件 /var/mobile/Media/petdfy-surfaces-on）",
                  sPDSurfacesEnabled ? @"ON" : @"OFF(默认)");
    });

    // 1) 面部层（整张 live 区域）
    CGRect faceRect = [self liveFigureBounds];
    if (sPDSurfacesEnabled && !CGRectIsNull(faceRect) && !CGRectIsEmpty(faceRect)) {
        [self paintSurface:@"__face" slot:(unsigned long long)slot rect:faceRect blit:blit];
    }

    // 2) 阴影层
    CGRect shadowRect = [_painter shadowBoundsForRig:_liveRig];
    if (sPDSurfacesEnabled && !CGRectIsNull(shadowRect) && !CGRectIsEmpty(shadowRect)) {
        [self paintSurface:@"__background" slot:(unsigned long long)slot
                       rect:shadowRect blit:blit];
        if ([self quadPositions]) {
            [clip setBackgroundPositions:[self quadPositions]];
        }
    }

    // 3) 前景层
    CGRect fgRect = [_painter foregroundBoundsForRig:_liveRig];
    if (sPDSurfacesEnabled && !CGRectIsNull(fgRect) && !CGRectIsEmpty(fgRect)) {
        [self paintSurface:@"__foreground" slot:(unsigned long long)slot
                       rect:fgRect blit:blit];
    }

    [blit endEncoding];

    // 4) 顶点缓冲
    NSData *positions = [_liveRig positions];
    if ([positions isKindOfClass:[NSData class]]) {
        [clip setPositionBuffer:nil];
        // NSData 不是 id<MTLBuffer>；encodeClip 会从 clip.positions 创建真正的 Metal buffer。
        if ([clip respondsToSelector:@selector(setPositions:)]) {
            [clip setPositions:positions];
        }
    }

    // 5) 元信息（渲染时按 order/alpha/tint 逐层取用）
    NSMutableDictionary *info = [@{
        @"face":  @"__face",
        @"order": [_liveRig order] ?: @[],
        @"alpha": [_liveRig alpha] ?: @[],
        @"tint":  [self liveTint] ?: @[],
    } mutableCopy];

    // 6) 玩具球参数
    NSDictionary *ball = [_liveRig toyBall];
    if ([ball isKindOfClass:[NSDictionary class]]) {
        info[@"ball"] = @{
            @"radius": ball[@"radius"] ?: @0,
            @"angle":  ball[@"angle"]  ?: @0,
            @"x":      ball[@"x"]      ?: @0,
            @"y":      ball[@"y"]      ?: @0,
            @"sx":     ball[@"sx"]     ?: @0,
        };
    }

    [clip setInfo:info];

    // 7) 顶点缓冲池（按数据长度增长，三槽复用）
    NSMutableDictionary *posBuffers = [self livePositionBuffers];
    if (![posBuffers isKindOfClass:[NSMutableDictionary class]]) {
        static BOOL loggedPos = NO;
        if (!loggedPos) { loggedPos = YES; PDDrawDiag(@"guard: livePositionBuffers class=%@ -> rebuilt", NSStringFromClass([posBuffers class])); }
        posBuffers = [NSMutableDictionary dictionary];
        [self setLivePositionBuffers:posBuffers];
    }
    NSNumber *posKey = [NSNumber numberWithUnsignedLong:(unsigned long)slot];
    id<MTLBuffer> posBuffer = posBuffers[posKey];
    if ([positions isKindOfClass:[NSData class]] && positions.length > 0) {
        if (!posBuffer || posBuffer.length < positions.length) {
            posBuffer = [[self device] newBufferWithLength:positions.length
                                                   options:MTLResourceStorageModeShared];
            if (posBuffer) {
                memcpy([posBuffer contents], [positions bytes], (size_t)positions.length);
                posBuffers[posKey] = posBuffer;
            }
        } else {
            memcpy([posBuffer contents], [positions bytes], (size_t)positions.length);
        }
    }

    // 8) 玩具球位置缓冲（按 radius/angle 用 cos/sin 算一圈点）
    NSDictionary *ballInfo = info[@"ball"];
    if ([ballInfo isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *toyBuffers = [self toyPositionBuffers];
        if (![toyBuffers isKindOfClass:[NSMutableDictionary class]]) {
            static BOOL loggedToy = NO;
            if (!loggedToy) { loggedToy = YES; PDDrawDiag(@"guard: toyPositionBuffers class=%@ -> rebuilt", NSStringFromClass([toyBuffers class])); }
            toyBuffers = [NSMutableDictionary dictionary];
            [self setToyPositionBuffers:toyBuffers];
        }
        id<MTLBuffer> toy = toyBuffers[posKey];
        NSUInteger toyBytes = 8 * 16;
        if (!toy || toy.length < toyBytes) {
            toy = [[self device] newBufferWithLength:toyBytes
                                             options:MTLResourceStorageModeShared];
            if (toy) toyBuffers[posKey] = toy;
        }
        if (toy) {
            float *dst = (float *)[toy contents];
            double radius = [ballInfo[@"radius"] doubleValue];
            double angle  = [ballInfo[@"angle"] doubleValue];
            double bx     = [ballInfo[@"x"] doubleValue];
            double by     = [ballInfo[@"y"] doubleValue];
            double sx     = [ballInfo[@"sx"] doubleValue];
            for (NSUInteger i = 0; i < 16; i++) {
                double a = angle + (2.0 * M_PI * (double)i) / 16.0;
                dst[i * 2]     = (float)(bx + radius * cos(a) * sx);
                dst[i * 2 + 1] = (float)(by + radius * sin(a));
            }
        }
    }

    // 9) 剪影 + 辉光表面
    // [build.061] 暂时禁用：silhouette 管线 rasterSampleCount=4，离屏纹理 sampleCount=1，
    // Metal 校验会抛 NSException，异常路径跳过 signal → drawable 泄漏 → 主线程永久阻塞。
    if (0 && !CGRectIsEmpty(fgRect)) {
        id glow = [self glowSurfaceForSlot:(unsigned long long)slot bodyBounds:fgRect];
        if (glow) {
            [self encodeSilhouetteForCommand:cmd slot:(unsigned long long)slot
                                   positions:posBuffer frame:@([self frameIndex]) surface:glow];
            (void)[glow blurred];
        }
    }

    return clip;
}


#pragma mark - 编码

/// 591 条指令。编码一个 clip 的绘制命令。
- (void)encodeClip:(WNClip *)clip frame:(NSInteger)frame
        descriptor:(MTLRenderPassDescriptor *)rp
           command:(id<MTLCommandBuffer>)cmd offset:(CGPoint)offset {
    if (!clip || !rp || !cmd) return;

    id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rp];
    if (!enc) return;

    // 顶点数据：整条 clip 共享一个 positions buffer，各 mesh 用 positionOffset 定位
    NSData *positions = clip.positions;
    id<MTLBuffer> posBuffer = nil;
    if ([positions isKindOfClass:[NSData class]] && positions.length) {
        posBuffer = [_device newBufferWithBytes:positions.bytes
                                         length:positions.length
                                        options:MTLResourceStorageModeShared];
        if (posBuffer) {
            [enc setVertexBuffer:posBuffer offset:0 atIndex:0];
            // space = (舞台宽, 舞台高, offsetX, offsetY)：顶点着色器用它把舞台坐标归一化
            float space[4] = {
                (float)(_stageSize.width  > 0 ? _stageSize.width  : 1.0),
                (float)(_stageSize.height > 0 ? _stageSize.height : 1.0),
                (float)offset.x,
                (float)offset.y,
            };
            [enc setVertexBytes:space length:sizeof(space) atIndex:2];
        }
    }
    if (_sampler) [enc setFragmentSamplerState:_sampler atIndex:0];

    // 逐网格绘制：tint 来自 _liveTint（每个 part 一个 4 元数组，缺省为恒等）
    NSArray *meshes = clip.meshes;
    NSArray *tints  = _liveTint;
    if ([meshes isKindOfClass:[NSArray class]]) {
        for (NSUInteger i = 0; i < meshes.count; i++) {
            WNMesh *m = meshes[i];
            if (![m isKindOfClass:[WNMesh class]]) continue;

            WNLook look;
            memset(&look, 0, sizeof(look));
            look.tint[0] = 1.0f;                  // 默认不改变颜色
            look.tint[1] = 1.0f;
            look.tint[2] = 1.0f;
            look.tint[3] = 0.0f;                  // tint.a = 0 → mix() 取原色
            look.alpha   = 1.0f;
            // clipX[3] = 0 → 关闭剪裁（着色器里 >0.5 才启用）
            look.clipX[3] = 0.0f;

            if (i < tints.count) {
                id t = tints[i];
                if ([t isKindOfClass:[NSArray class]] && [(NSArray *)t count] >= 3) {
                    NSArray *a = t;
                    look.tint[0] = [a[0] floatValue];
                    look.tint[1] = [a[1] floatValue];
                    look.tint[2] = [a[2] floatValue];
                    look.tint[3] = a.count > 3 ? [a[3] floatValue] : 1.0f;
                }
            }

            id<MTLTexture> tex = [self texture:m.texture];
            [self pd_drawMesh:m positions:posBuffer textureObject:tex lookPtr:&look encoder:enc];
        }
    }

    [enc endEncoding];

    WNClip *liveClip = [clip isKindOfClass:[WNClip class]] ? clip : [self liveClip];
    NSDictionary *clipInfo = [liveClip info];
    NSUInteger frameCount = [clipInfo[@"count"] unsignedIntegerValue];
    if (frameCount > 0) {
        (void)MIN((NSUInteger)frame, frameCount - 1);
    }

    id positionBuffer = [liveClip respondsToSelector:@selector(positionBuffer)]
        ? [liveClip positionBuffer] : nil;
    id quad = [liveClip respondsToSelector:@selector(quad)] ? [liveClip quad] : nil;
    NSArray *backgroundPositions = [liveClip respondsToSelector:@selector(backgroundPositions)]
        ? [liveClip backgroundPositions] : nil;
    NSArray *quadPositions = [self quadPositions];
    id look = [self liveFigureLook];
    WNGlowTint glowTint = [self glowTint];
    double glowAlpha = [self glowAlpha];
    (void)glowTint; (void)glowAlpha;
    id rigModel = [[self liveRig] model];
    (void)quad; (void)backgroundPositions; (void)quadPositions; (void)look; (void)rigModel;

    (void)positionBuffer;
}


#pragma mark - 兜底纹理

/// 1x1 透明 BGRA 纹理。纹理缺失时用它占位，避免「跳过绑定 + 继续 draw」。
- (id<MTLTexture>)pd_transparentTexture {
    static id<MTLTexture> tex;
    if (tex) return tex;
    if (!_device) return nil;
    MTLTextureDescriptor *d =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                           width:1 height:1 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    tex = [_device newTextureWithDescriptor:d];
    uint32_t px = 0;
    [tex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&px bytesPerRow:4];
    return tex;
}

#pragma mark - 单网格绘制（真实 ABI：look 按指针传 80 字节）

/// 逐条还原（imp 0x57db0，91 条指令）。调用序列完全按二进制顺序。
- (void)pd_drawMesh:(id)mesh positions:(id)positions textureObject:(id)tex
            lookPtr:(const WNLook *)look encoder:(id)encoder {
    if (!encoder) return;                                  // 0x57de4
    if (!look) return;
    if (look->alpha <= (1.0f / 512.0f)) return;            // 0x57df8：几乎全透明就不提交

    WNMesh *m = [mesh isKindOfClass:[WNMesh class]] ? mesh : nil;
    if (!m) return;

    // [build.061] 顶点缓冲缺失/offset 越界时直接跳过，避免 Metal 校验抛异常后
    // drawable 无法归还（第 4 帧起 [view currentDrawable] 永久阻塞）。
    if (!positions) return;
    if ([positions respondsToSelector:@selector(length)] &&
        (NSUInteger)m.positionOffset >= [(id<MTLBuffer>)positions length]) return;

    // 1) 管线：multiply 决定乘算还是普通（0x57e18/0x57e24/0x57e34）
    //    build.96：pipe 为 nil 时绝不能「跳过设置继续画」，必须整件早退。
    id<MTLRenderPipelineState> pipe = m.multiply
        ? (_multiplyPipeline ?: _normalPipeline)
        : _normalPipeline;
    if (!pipe) {
        static int pipeSkips = 0;
        if (pipeSkips++ < 5) PDDrawDiag(@"skip mesh: pipeline nil (multiply=%d)", m.multiply);
        return;
    }
    [encoder setRenderPipelineState:pipe];                  // 0x57e48

    // 2) 顶点缓冲 0：共享 positions + positionOffset（0x57e54/0x57e68）
    [encoder setVertexBuffer:positions offset:(NSUInteger)m.positionOffset atIndex:0];
    // 3) 顶点缓冲 1：uv（0x57e90）—— 缺失时整件跳过，不能留空槽
    if (!m.uv || m.uv.length < 8) {
        static int uvSkips = 0;
        if (uvSkips++ < 5) PDDrawDiag(@"skip mesh: uv nil/short len=%lu",
                                       (unsigned long)m.uv.length);
        return;
    }
    [encoder setVertexBuffer:m.uv offset:0 atIndex:1];

    // 4) 片元 uniform：Appearance 80 字节（0x57ea8）
    [encoder setFragmentBytes:look length:sizeof(WNLook) atIndex:0];

    // 5) 纹理（0x57eb8）—— 用 1x1 透明纹理占位，保证槽位永远有有效对象
    id<MTLTexture> useTex = tex ?: [self pd_transparentTexture];
    if (useTex) [encoder setFragmentTexture:useTex atIndex:0];

    // 6) 索引绘制：MTLPrimitiveTypeTriangle(3) / UInt16 / offset 0（0x57ef8）
    /*
     * 顶点缓冲边界：positions 按 8 字节/顶点布局，m.positionOffset 是该网格的字节偏移。
     * 素材切换 / 变形器重建期间 positions 可能比网格短，此时 setVertexBuffer:offset:
     * 会把索引指到 buffer 外面，draw 时 GPU 读越界 -> SIGSEGV（崩 SpringBoard）。
     */
    {
        NSUInteger posLen = (NSUInteger)[(id<MTLBuffer>)positions length];
        // build.96：只校验起点不够。索引最大到 maxIndex，顶点按 8 字节/个，
        // 必须保证 positionOffset + (maxIndex+1)*8 <= posLen，否则 GPU 越界读。
        NSUInteger needEnd = (NSUInteger)m.positionOffset
                           + ((NSUInteger)m.maxIndex + 1) * 8;
        if (m.vertexCount == 0 || needEnd > posLen) {
            static int rangeSkips = 0;
            if (rangeSkips++ < 5) {
                PDDrawDiag(@"skip mesh: needEnd=%lu > posLen=%lu (offset=%llu vtx=%llu)",
                           (unsigned long)needEnd, (unsigned long)posLen,
                           m.positionOffset, m.vertexCount);
            }
            return;
        }
    }

    /*
     * 索引绘制。原版无条件提交；这里加两道防御，避免素材不完整 / 网格半初始化时
     * drawIndexedPrimitives 触发 SIGSEGV（iOS 17 AGX 驱动直接崩 SpringBoard）：
     *   ① buffer 长度必须够 indexCount * sizeof(uint16)
     *   ② indexCount 必须是 3 的倍数（三角形列表）
     */
    if (m.indexCount > 0 && m.indices) {
        NSUInteger needBytes = (NSUInteger)m.indexCount * sizeof(uint16_t);
        NSUInteger haveBytes = (NSUInteger)[(id<MTLBuffer>)m.indices length];
        if (haveBytes >= needBytes && (m.indexCount % 3) == 0) {
            [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                                indexCount:(NSUInteger)m.indexCount
                                 indexType:MTLIndexTypeUInt16
                               indexBuffer:m.indices
                         indexBufferOffset:0];
        } else {
            NSLog(@"[PetDFY] skip draw: indexCount=%ld need=%lu have=%lu",
                  (long)m.indexCount, (unsigned long)needBytes, (unsigned long)haveBytes);
        }
    }
}

/// 兼容旧签名（16 字节 WNGlowTint 按值）：把它当作 tint 展开成完整 Appearance。
- (void)drawMesh:(WNMesh *)mesh positions:(id)pos textureObject:(id)tex
            look:(WNGlowTint)look encoder:(id<MTLRenderCommandEncoder>)enc {
    WNLook full;
    memset(&full, 0, sizeof(full));
    full.tint[0] = look.r;
    full.tint[1] = look.gba[0];
    full.tint[2] = look.gba[1];
    full.tint[3] = look.gba[2];
    full.alpha   = 1.0f;
    full.clipX[3] = 0.0f;
    [self pd_drawMesh:mesh positions:pos textureObject:tex lookPtr:&full encoder:enc];
}


#pragma mark - 交互路径

/// 444 条指令。构建点击命中路径（CGPath）。
/// 逐条还原（imp 0x5b4bc，444 条指令）。
///   0x5b500  buildsInteractionPath 为假 → 返回
///   0x5b510  liveFigureLook（取 clip 参数）
///   0x5b55c  [WNHitMask alloc] + 0x5b58c initWithBounds:clipX:clipY:clipRect:
///   0x5b5a4  liveRig.positions → bytes
///   0x5b5e0  liveRig.order 逐项：unsignedIntegerValue → liveClip.meshes[i]
///   0x5b6ac  liveRig.alpha[i].floatValue
///   0x5b6e0  mesh.multiply
///   0x5b6f8  hitTextures[mesh.texture] → 缓存命中纹理
///   0x5b748  缓存里的 hitIndices / contents
///   之后 addPositions:UV:indices:count:rgba:width:height:opacity: → newPath
- (void)updateInteractionPath {
    if (![self buildsInteractionPath]) return;

    CGRect bounds = [self liveFigureBounds];
    if (CGRectIsNull(bounds) || CGRectIsEmpty(bounds)) return;

    id look = [self liveFigureLook];      // 0x5b510（clip 参数来源）
    (void)look;

    WNHitMask *mask = [[WNHitMask alloc] initWithBounds:bounds
                                                  clipX:NULL
                                                  clipY:NULL
                                                clipRect:CGRectZero];

    NSData *positions = [[self liveRig] positions];
    NSArray *order     = [[self liveRig] order];
    NSArray *alphas    = [[self liveRig] alpha];
    WNClip *liveClip   = [self liveClip];
    NSArray *meshes    = [liveClip meshes];
    NSMutableDictionary *hitCache = [self hitTextures];

    for (id raw in order) {
        if (![raw isKindOfClass:[NSNumber class]]) continue;
        NSUInteger index = [raw unsignedIntegerValue];

        if (index >= [meshes count]) continue;
        WNMesh *mesh = [meshes objectAtIndex:index];
        if (![mesh isKindOfClass:[WNMesh class]]) continue;

        float alpha = 1.0f;
        if (index < [alphas count]) {
            alpha = [[alphas objectAtIndex:index] floatValue];
        }
        BOOL multiply = [mesh multiply];
        (void)multiply;

        NSString *texName = [mesh texture];
        if (![texName isKindOfClass:[NSString class]]) continue;

        NSDictionary *hit = [hitCache objectForKey:texName];
        if (![hit isKindOfClass:[NSDictionary class]]) continue;

        NSData *hitIndices = [hit objectForKey:@"indices"];
        id rgbaValue = [hit objectForKey:@"rgba"];
        NSData *rgba = [rgbaValue isKindOfClass:[NSData class]] ? rgbaValue : nil;
        NSUInteger count = [[hit objectForKey:@"count"] unsignedIntegerValue];
        NSUInteger width = [[hit objectForKey:@"width"] unsignedIntegerValue];
        NSUInteger height = [[hit objectForKey:@"height"] unsignedIntegerValue];
        if (![hitIndices isKindOfClass:[NSData class]] || count == 0) continue;

        id uvValue = [hit objectForKey:@"uv"];
        NSData *uvData = [uvValue isKindOfClass:[NSData class]] ? uvValue : nil;
        [mask addPositions:(float *)[positions bytes]
                        UV:(float *)[uvData bytes]
                   indices:(unsigned short *)[hitIndices bytes]
                     count:count
                      rgba:(char *)[rgba bytes]
                     width:width
                    height:height
                   opacity:(float)alpha];
    }

    // 把当前 live 网格的 uv / 索引也交给蒙版（0x5b?：indexCount/positionOffset/appendBytes）
    NSMutableData *uvCopy = [NSMutableData data];
    NSMutableData *idxCopy = [NSMutableData data];
    for (WNMesh *m in meshes) {
        if (![m isKindOfClass:[WNMesh class]]) continue;
        if (m.uv && m.uv.contents) {
            [uvCopy appendBytes:[m uv].contents length:(NSUInteger)[m uv].length];
        }
        if (m.indices && m.indices.contents && m.indexCount > 0) {
            NSUInteger bytesPerIndex = 2;
            NSUInteger offset = (NSUInteger)m.positionOffset * 0;   // 索引缓冲自带偏移
            NSUInteger len = (NSUInteger)m.indexCount * bytesPerIndex;
            if (offset + len <= [m indices].length) {
                [idxCopy appendBytes:(uint8_t *)[m indices].contents + offset length:len];
            }
        }
    }
    (void)[uvCopy bytes];
    (void)[idxCopy bytes];

    CGPathRef path = [mask newPath];
    if (!path || CGPathIsEmpty(path)) {
        if (path) CGPathRelease(path);
        path = CGPathCreateWithRect(CGRectInset(bounds, -4.0, -4.0), NULL);
    }
    if (_interactionPath) CGPathRelease(_interactionPath);
    _interactionPath = path;
    (void)meshes;
}

/// 74 条指令，逐条还原（imp 0x5967c）。
/// 语义：遍历 rig.positions 的 float2 顶点流，求 AABB；顶点不足 2 个 → CGRectNull。
/// 反汇编证据：
///   0x5969c  -[WNLiveRig positions]      0x596b0 length  0x596c4 retainAutorelease/bytes
///   0x596d8  min 初值 +DBL_MAX（0x7fefffffffffffff）    0x596e0 max 初值 -DBL_MAX
///   0x596f4  ldur s2,[x9,#-4] / 0x596b0 ldr s3,[x9]  → 每次步进 8 字节取 x,y
///   0x59758  fsub d10,d1,d9 (宽) / 0x5975c fsub d11,d0,d8 (高)
///   0x59764  取 _CGRectNull
- (CGRect)liveFigureBounds {
    NSData *positions = [[self liveRig] positions];
    if (![positions isKindOfClass:[NSData class]] || positions.length < 8) return CGRectNull;

    const float *v = (const float *)[positions bytes];   // 0x596c4
    NSUInteger count = positions.length / 8;                               // 0x596b0 cmp #7

    double minX = DBL_MAX, minY = DBL_MAX;      // 0x596d8
    double maxX = -DBL_MAX, maxY = -DBL_MAX;    // 0x596e0/0x596e4

    for (NSUInteger i = 0; i < count; i++) {
        float x = v[i * 2];                     // 0x596f4
        float y = v[i * 2 + 1];                 // 0x59710
        if (!isfinite(x) || !isfinite(y)) continue;   // 0x59704/0x59720 对 NaN 跳过
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
    }
    if (minX > maxX || minY > maxY) return CGRectNull;
    return CGRectMake(minX, minY, maxX - minX, maxY - minY);
}

/// 228 条指令，纯计算。当前渲染视角参数。
- (NSDictionary *)liveFigureLook {
    CGRect b = [self liveFigureBounds];
    if (CGRectIsEmpty(b)) return @{};

    double cx = CGRectGetMidX(b), cy = CGRectGetMidY(b);
    double w = b.size.width, h = b.size.height;

    return @{
        @"ax": @(cx), @"ay": @(cy),
        @"kx": @(w / 2), @"ky": @(h / 2),
        @"AX": @(cx + w * 0.5), @"AY": @(cy + h * 0.5),
        @"rot": @(0.0),
        @"view": [NSValue valueWithCGRect:b],
    };

    WNLiveRig *rigNow = [self liveRig];
    WNMotion *motion = [rigNow motion];
    CGAffineTransform transform = CGAffineTransformIdentity;
    NSDictionary *model = [rigNow model];
    if ([model isKindOfClass:[NSDictionary class]]) {
        double angle = [model[@"tilt"] doubleValue];
        transform = CGAffineTransformMakeRotation(angle);
        (void)[model[@"alpha"] floatValue];
    }
    (void)motion; (void)transform;
}


#pragma mark - 网格构建

/// 361 条指令，逐条还原（imp 0x57204）。
/// 每个 part 生成：UV 网格 (cols+1)*(rows+1) 个顶点 + 每格 2 个三角形（uint16 索引）
///
/// 反汇编证据：
///   0x57254  [NSMutableArray array]                    → out
///   0x572d4  p[@"grid"]   0x57340/0x5735c/1 grid[0]/[1] unsignedIntegerValue → cols/rows
///   0x5730c  p[@"uvBox"]  0x573c4/0x573dc/0x573f4/0x5742c/0x57444/0x57460
///            uv = uv0 + (uv2-uv0)*j/cols , uv1 + (uv3-uv1)*i/rows
///   0x574ac  [uvData appendBytes:len 8]                → 每顶点一个 float2
///   0x574d8..0x57528  每格 appendBytes:len 12          → 6 个 uint16 索引（2 三角形）
///   0x57550  [WNMesh new]
///   0x57564  setPositionOffset:(累积顶点字节偏移)
///   0x5756c  [idxData length] >> 1 → setIndexCount:     ← 索引是 uint16
///   0x575bc  newBufferWithBytes(uv) → setUv:
///   0x57614  newBufferWithBytes(idx) → setIndices:
///   0x57640  p[@"texture"] 是 NSString 才 setTexture:，否则置 nil
///   0x576b0  setMultiply:([p[@"blend"] isEqual:@"multiply"])
///   0x576e4  下一部件 positionOffset += (cols+1)*(rows+1)*8
- (NSArray *)meshesForParts:(NSArray *)parts {
    if (![parts isKindOfClass:[NSArray class]]) return @[];

    // [build.064] 必须使用 compileMesh 生成 localVertices 时的同一个 order。
    // 之前两边各排一次 z，稳定排序对相同 z 的顺序不一致 → positionOffset 与顶点错位 → 碎片。
    NSArray *ordered = parts;
    NSArray *rigOrder = [[self liveRig] order];
    if ([rigOrder isKindOfClass:[NSArray class]] && rigOrder.count == parts.count) {
        NSMutableArray *reordered = [NSMutableArray arrayWithCapacity:parts.count];
        for (id idxObj in rigOrder) {
            if (![idxObj isKindOfClass:[NSNumber class]]) continue;
            NSUInteger idx = [idxObj unsignedIntegerValue];
            if (idx < parts.count) [reordered addObject:parts[idx]];
        }
        if (reordered.count == parts.count) ordered = reordered;
    }

    NSMutableArray *out = [NSMutableArray array];
    NSUInteger positionOffset = 0;                 // 0x572a0 [sp+0x48] 初值 0

    for (NSDictionary *p in ordered) {
        if (![p isKindOfClass:[NSDictionary class]]) continue;

        NSArray *grid  = p[@"grid"]  ?: @[];
        NSArray *uvBox = p[@"uvBox"] ?: @[];

        NSUInteger cols = [grid count]  > 0 ? [grid[0]  unsignedIntegerValue] : 0;
        NSUInteger rows = [grid count]  > 1 ? [grid[1]  unsignedIntegerValue] : 0;
        if (cols == 0 || rows == 0) continue;      // 无网格的部件不产出 mesh

        float u0 = [uvBox count] > 0 ? [uvBox[0] floatValue] : 0.0f;
        float v0 = [uvBox count] > 1 ? [uvBox[1] floatValue] : 0.0f;
        float u1 = [uvBox count] > 2 ? [uvBox[2] floatValue] : 1.0f;
        float v1 = [uvBox count] > 3 ? [uvBox[3] floatValue] : 1.0f;

        NSMutableData *uvData  = [NSMutableData data];
        NSMutableData *idxData = [NSMutableData data];

        // [build.066] UV 必须与顶点/索引同序：行优先（外层 i=行，内层 j=列）。
        // 索引 v00 = row*stride + col 就是行优先；之前 UV 用列优先，
        // 导致每个顶点采到别的 texel → 角色看起来像压扁/碎片。
        for (NSUInteger i = 0; i <= rows; i++) {
            float v = v0 + (v1 - v0) * (float)i / (float)rows;
            for (NSUInteger j = 0; j <= cols; j++) {
                float u = u0 + (u1 - u0) * (float)j / (float)cols;
                float uv[2] = {u, v};
                [uvData appendBytes:uv length:sizeof(uv)];
            }
        }

        // 索引：每格 6 个 uint16
        NSUInteger stride = cols + 1;                                // 0x574e0
        for (NSUInteger row = 0; row < rows; row++) {
            for (NSUInteger col = 0; col < cols; col++) {
                uint16_t v00 = (uint16_t)(row * stride + col);
                uint16_t v10 = (uint16_t)(v00 + 1);
                uint16_t v01 = (uint16_t)(v00 + stride);
                uint16_t v11 = (uint16_t)(v01 + 1);
                uint16_t tri[6] = { v00, v10, v01, v10, v11, v01 };
                [idxData appendBytes:tri length:sizeof(tri)];        // 0x57528 len 0xc
            }
        }

        WNMesh *m = [WNMesh new];
        m.positionOffset = positionOffset;                            // 0x57564
        m.indexCount     = idxData.length / 2;                        // 0x57570 lsr #1
        // build.96：绘制前必须知道本网格的顶点区间。uint16 索引最多 65535 个顶点，
        // 超出会静默回绕 -> 索引指向错误顶点（画面碎裂）。这里直接跳过并留日志。
        m.vertexCount    = (unsigned long long)(cols + 1) * (rows + 1);
        if (m.vertexCount == 0 || m.vertexCount > 65535ull) {
            NSLog(@"[PetDFY] skip part: vertexCount=%llu (grid=%lux%lu, uint16)",
                  m.vertexCount, (unsigned long)cols, (unsigned long)rows);
            continue;
        }
        m.maxIndex       = (unsigned int)(m.vertexCount - 1);
        m.uv      = [_device newBufferWithBytes:uvData.bytes
                                         length:uvData.length
                                        options:0];                   // 0x575bc
        m.indices = [_device newBufferWithBytes:idxData.bytes
                                         length:idxData.length
                                        options:0];                   // 0x57614

        NSString *tex = p[@"texture"];
        m.texture = [tex isKindOfClass:[NSString class]] ? tex : nil;  // 0x57648 类型检查
        NSString *blend = p[@"blend"];
        m.multiply = [blend isEqual:@"multiply"];                     // 0x576c8

        [out addObject:m];                                            // 0x576e0
        positionOffset += (NSUInteger)(cols + 1) * (rows + 1) * 8;     // 0x576e4
    }
    return out;
}

#pragma mark - 截图

/// 328 条指令。把当前帧渲染到纹理并导出 PNG。
/// 逐条还原（imp 0x5?，328 条指令）。
///   · 4x MSAA 离屏：textureType=2DMultisample / sampleCount=4 / resolveTexture=输出纹理
///   · encodeClip 画进 MSAA 目标 → 读回 → sRGB CGImage → CGImageDestination 写 PNG
///   · 失败走 raise:format:（@"CaptureError"），不是返回错误码
- (BOOL)captureClip:(WNClip *)clip frame:(NSInteger)frame URL:(NSURL *)url {
    if (!clip || !url || !_device) return NO;

    WNClip *target = [clip isKindOfClass:[WNClip class]] ? clip : [self liveClip];
    if (!target) return NO;

    CGRect b = [self liveFigureBounds];
    if (CGRectIsEmpty(b)) {
        [NSException raise:@"CaptureError" format:@"empty figure bounds"];
    }
    NSUInteger w = (NSUInteger)ceil(b.size.width);
    NSUInteger h = (NSUInteger)ceil(b.size.height);
    if (w == 0 || h == 0) return NO;

    // 解析目标（MSAA resolve 后的彩色纹理）
    MTLTextureDescriptor *outDesc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                           width:w height:h mipmapped:NO];
    outDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    outDesc.storageMode = MTLStorageModeShared;
    id<MTLTexture> resolved = [_device newTextureWithDescriptor:outDesc];
    if (!resolved) return NO;

    // 多重采样目标
    MTLTextureDescriptor *msDesc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                           width:w height:h mipmapped:NO];
    [msDesc setTextureType:MTLTextureType2DMultisample];
    [msDesc setSampleCount:4];
    msDesc.usage = MTLTextureUsageRenderTarget;
    msDesc.storageMode = MTLStorageModePrivate;
    id<MTLTexture> msaa = [_device newTextureWithDescriptor:msDesc];

    NSMutableDictionary *glowSurfaces = [self glowSurfaces];
    (void)glowSurfaces;

    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = msaa ?: resolved;
    if (msaa) rp.colorAttachments[0].resolveTexture = resolved;      // 0x? setResolveTexture:
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].storeAction = msaa ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);

    id<MTLCommandBuffer> cmd = [_queue commandBuffer];
    if (!cmd) return NO;

    NSDictionary *clipInfo = [target info];
    NSInteger frameIndex = frame;
    if ([clipInfo isKindOfClass:[NSDictionary class]]) {
        NSInteger frames = [clipInfo[@"count"] integerValue];
        if (frames > 0 && frameIndex >= frames) frameIndex = frames - 1;
    }

    // 顶点缓冲（二进制用 clip.positionBuffer）
    id positionBuffer = nil;
    if ([target respondsToSelector:@selector(positionBuffer)]) {
        positionBuffer = [target positionBuffer];
    }
    if (!positionBuffer && [target respondsToSelector:@selector(positions)]) {
        NSData *pos = [target positions];
        if ([pos isKindOfClass:[NSData class]] && pos.length) {
            positionBuffer = [_device newBufferWithBytes:pos.bytes
                                                  length:pos.length
                                                 options:MTLResourceStorageModeShared];
        }
    }
    (void)positionBuffer;

    [self encodeClip:target frame:frameIndex descriptor:rp command:cmd offset:CGPointZero];

    // 截帧时顺带把剪影也画一遍（供 PNG 的辉光层与命中蒙版复用）
    id glow = [self glowSurfaceForSlot:0 bodyBounds:b];
    if (glow) {
        [self encodeSilhouetteForCommand:cmd slot:0 positions:positionBuffer
                                   frame:@(frameIndex) surface:glow];
    }

    [cmd commit];
    [cmd waitUntilCompleted];

    if (cmd.status != MTLCommandBufferStatusCompleted) {
        NSError *cmdError = cmd.error;
        [NSException raise:@"CaptureError" format:@"%@", cmdError.localizedDescription ?: @"command buffer failed"];
    }

    // 读回并写 PNG
    NSUInteger bytesPerRow = w * 4;
    NSMutableData *pixels = [NSMutableData dataWithLength:bytesPerRow * h];
    [resolved getBytes:pixels.mutableBytes bytesPerRow:bytesPerRow
            fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(pixels.mutableBytes, w, h, 8, bytesPerRow, cs,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    if (!ctx) {
        if (cs) CGColorSpaceRelease(cs);
        return NO;
    }
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (cs) CGColorSpaceRelease(cs);
    if (!image) return NO;

    BOOL ok = NO;
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                CFSTR("public.png"), 1, NULL);
    if (dest) {
        CGImageDestinationAddImage(dest, image, NULL);
        ok = CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CGImageRelease(image);

    if (!ok) {
        [NSException raise:@"CaptureError" format:@"failed to write %@", [url path]];
    }
    return ok;
}

#pragma mark - 编译补齐实现

/// 原版把骨骼变形结果写回顶点；当前 WNLiveRig 侧已完成，这里留空。
- (void)updateMesh {
}

@end
