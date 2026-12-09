//
//  PDOverlayController.m — 逆向还原：悬浮层控制器
//
//  还原依据：PetDFY.dylib arm64e，76 个方法共 5148 条指令
//  本文件：窗口创建 / 生命周期 / 布局 / 可见性（核心 10 个方法）
//
//  ivar 布局（size=280）：
//    +8   isa
//    +9   BOOL pendingEntrance        +10 BOOL lastAvoidingKeyboard
//    +16  PDWindow * window           +24 PDRootController * root
//    +32  PDPetView * pet             +40 PDPreferences * preferences
//    +48  PDAssetManager * assets     +56 NSTimer * monitor
//    +64  id backlightController
//    +72  PDActiveInterfaceOrientationMonitor * orientationMonitor
//    +80  PDKeyboardMonitor * keyboardMonitor
//    +88  double lastPetSize          +96 double lastBottom
//    +104 double lastSafeTop          +112 NSString * loadedAppearance
//    +120 NSString * lastError        +128 NSArray * hoverButtons
//    +136 NSArray * hoverActions      +144 PDAIPetRuntime * ai
//    +152 PDChatController * chatController
//    +160 UIWindow * previousKeyWindow
//    +168 double hoverButtonDiameter  +176 block hoverDismissBlock
//    +184 CGSize lastSize             +200 keyboardAnimation{active,started,...}
//

#import "PDOverlayController.h"
#import "PDBoot.h"
#import <stdarg.h>

/// build.97：applyAppearance -> ai setMotion -> interrupt -> present
/// -> presentationHandler -> applyAppearance 的重入闸（主线程使用）。
static BOOL sPDSetMotionInFlight = NO;

/// build.102：桌宠拖拽后的屏幕坐标（窗口坐标，中心点）。
/// 原来拖拽只改 motion 内部舞台坐标，宠物视图只有 58pt 见方，手指一离开视图
/// 触摸就被取消 —— 所以只能「在一个小方块里拖」。
static BOOL  sPDPetCustomPos = NO;
static CGPoint sPDPetCenter = {0, 0};

// [build.053] 启动/建窗/可见性诊断：写到 Filza 可读的 Media 目录。
// [build.38] 实机 diag 只能保住 ~12 秒：updateVisibility 每秒打 6 行，
// 64KB 上限被瞬间填满后整文件被清空，真正的失败点反而丢了。
// 这里做「连续重复行合并」：同一条文本 5 秒内只落盘一次（状态变化仍会立刻记），
// 并把上限抬到 256KB。判读方式见 docs/13。
static void PDDiag(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    static NSString *sPDLastLine = nil;
    static NSTimeInterval sPDLastAt = 0;
    if (sPDLastLine && [line isEqualToString:sPDLastLine] && now - sPDLastAt < 5.0) {
        return;
    }
    sPDLastLine = [line copy];
    sPDLastAt = now;

    NSString *path = @"/var/mobile/Media/petdfy-diag.txt";
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) [fm createFileAtPath:path contents:nil attributes:nil];
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
    if ([attrs fileSize] > 262144) [[NSData data] writeToFile:path atomically:YES];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    [handle seekToEndOfFile];
    [handle writeData:[[NSString stringWithFormat:@"[%@] %@\n", [NSDate date], line]
                       dataUsingEncoding:NSUTF8StringEncoding]];
    [handle synchronizeFile];
    [handle closeFile];
}

#import "PDWindow.h"
#import "PDRootController.h"

// ---- 可编辑化扩展层（本仓库 src/Ext，非二进制还原） ---- //
#import "PDHairTint.h"
#import "PDHairTintPanel.h"
#import "PDOutfitCatalog.h"
#import "PDLayoutConfig.h"
#import "PDTextureResolver.h"

// 0x703c0 GLOBAL FUNC：隐藏 layer 后执行 block，再还原（返回 block 的返回值）
extern id _PDPerformScreenCaptureWithExcludedLayer(CALayer *layer, id (^block)(void));


// ---- 桩头补齐：以下 API 在 /tmp/shim 中未声明，按 UIKit 真实签名补 ---- //
@interface NSTimer (PDOverlayTolerance)
@property (nonatomic) NSTimeInterval tolerance;
@end
@interface UIView (PDOverlayAnim)
+ (void)animateWithDuration:(NSTimeInterval)duration animations:(void (^)(void))animations;
+ (void)animateWithDuration:(NSTimeInterval)duration animations:(void (^)(void))animations completion:(void (^)(BOOL))completion;
@end
@interface UIViewController (PDOverlayContainment)
- (void)removeFromParentViewController;
@end
@interface CALayer (PDOverlayStroke)
@property (nonatomic) CGColorRef borderColor;
@end
@interface UIImage (PDOverlaySymbols)
+ (UIImage *)systemImageNamed:(NSString *)name;
@end
extern void dispatch_block_cancel(dispatch_block_t block);

// ---- 桩头补齐（第二批 · 随 0x93cc / 0x9d30 还原补入）---- //
// 下面 4 项在 /tmp/shim 里没有声明，但 0x93cc / 0x9d30 的指令确实调用它们；
// 按 iOS 13 SDK 真实签名在 .m 内本地补，未改 /tmp/shim。
//   0x9634 +[UIImageSymbolConfiguration configurationWithPointSize:weight:]（weight=4 = UIImageSymbolWeightRegular）
//   0x96bc -[UIButton setPreferredSymbolConfiguration:forImageInState:]
//   0x969c setBorderWidth:（CALayer，桩头只有 cornerRadius/lineWidth）
//   0xa2bc dispatch_block_create / 0xa25c dispatch_block_cancel（libdispatch 块 API）
extern dispatch_block_t dispatch_block_create(unsigned long flags, dispatch_block_t block);
extern void dispatch_block_cancel(dispatch_block_t block);

@interface UIImage (PDOverlaySymbol)
+ (UIImage *)systemImageNamed:(NSString *)name;
@end

@interface UIButton (PDOverlaySymbolConfig)
- (void)setPreferredSymbolConfiguration:(UIImageSymbolConfiguration *)configuration
                       forImageInState:(unsigned long)state;
@end

@interface CALayer (PDOverlayBorderWidth)
@property (nonatomic) CGFloat borderWidth;
@end

#import "PDPetView.h"
#import "PDPreferences.h"
#import "PDAssetManager.h"
#import "PDJailbreak.h"
#import "PDAssetInstaller.h"
#import "PDKeyboardMonitor.h"
#import "PDActiveInterfaceOrientationMonitor.h"
#import "PDSpeechBubbleView.h"     /* 黑方块归因探针：读 outline / backgroundColor */
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>

// 前置声明（定义在文件后段）
static PDOverlayController *PDOverlayShared(void) { return [PDOverlayController sharedController]; }
static NSString *PDResourceBundlePath(void);
static BOOL PDIsDeviceLocked(void);

// 0x75e4 / 0x6eec：对 Class 对象做 performSelector:NSSelectorFromString(name)。
static id PDClassPerformSelector(Class cls, NSString *name) {
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![cls respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)((id)cls, sel);
}

// ---- 可编辑化扩展：设置 App 改值后即时生效 ----
// 偏好包对每个 cell 都带 PostNotification "com.susudear.petdfyprefs/saved"，
// 但原实现没有任何监听点，改完必须注销/重启 SpringBoard 才看得见。
// 这里挂到 Darwin 通知中心，改一次值就热重载偏好与实时装配。
static void PDOverlayPrefsChanged(CFNotificationCenterRef center,
                                  void *observer,
                                  CFNotificationName name,
                                  const void *object,
                                  CFDictionaryRef userInfo) {
    PDOverlayController *self = (__bridge PDOverlayController *)observer;
    if (!self) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [PDOverlayShared() reloadEditableAppearance];
    });
}

/// 命令通道回调（"com.susudear.petdfy/command"）。
/// 载荷不在 userInfo 里，而是投递方先写进偏好域 com.susudear.petdfyprefs 的
/// "Command" 键（prefs-src/PDRootListController.m -sendCommand:）。
static void PDOverlayCommandPosted(CFNotificationCenterRef center,
                                   void *observer,
                                   CFNotificationName name,
                                   const void *object,
                                   CFDictionaryRef userInfo) {
    NSString *command = (__bridge_transfer NSString *)CFPreferencesCopyAppValue(
        CFSTR("Command"), CFSTR("com.susudear.petdfyprefs"));
    if (![command isKindOfClass:[NSString class]] || command.length == 0) return;
    NSString *payload = [command copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        PDOverlayController *strong = PDOverlayShared();
        if (!strong) return;
        [strong performCommand:payload];
    });
}

@implementation PDOverlayController

/// Observed 0x5f28（class method，dispatch_once 单例）：
/// __DATA_CONST 0xfb70 存 once 谓词，块内 [[self alloc] init] 后写回。
+ (instancetype)sharedController {
    static PDOverlayController *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[self alloc] init];
    });
    return shared;
}

#pragma mark - 窗口

/// 391 条指令。创建覆盖窗口（幂等）。
/// 反汇编：ready → mainScene → window → windowScene → pet
/// 逐条还原（imp 0x7100 段）。
///   0x7120/0x712c  assets.ready 未就绪 → 失败（不建窗）
///   0x7140  mainScene → window → windowScene 逐级判断
///   0x7198  pet 存在性
///   0x71cc  fileURLWithPath:isDirectory: 取资源目录
///   0x71f4/0x721c  URLByAppendingPathComponent:@"live/model.json" → fileExistsAtPath:
///   0x723c  [PDWindow alloc] … 建窗并挂 rootViewController / 桌宠
- (BOOL)ensureWindow {
    if (_window) return YES;

    /*
     * 【build.95】素材根初始化。
     * postinst 在 Sileo 的临时 root 里跑，mkdir 建完就丢；真实路径得由
     * 运行时（SpringBoard / mobile）建。失败直接返回 NO，不静默换路径。
     */
    NSError *rootErr = nil;
    if (![PDAssetInstaller ensureAssetRootLayout:&rootErr]) {
        _lastError = [NSString stringWithFormat:@"asset root: %@",
                      rootErr.localizedDescription ?: @"unknown"];
        PDDiag(@"ensureWindow FAIL: %@", _lastError);
        return NO;
    }

    UIWindowScene *scene = [self mainScene];
    UIWindow *sceneWindow = scene.windows.firstObject;
    if (!scene) {   // 0x7154/0x7174
        _lastError = @"no active scene";
        PDDiag(@"ensureWindow FAIL: no scene (connectedScenes=%lu)",
               (unsigned long)UIApplication.sharedApplication.connectedScenes.count);
        return NO;
    }

    // [build.053] SpringBoard 的 scene.windows 可能是空数组，不再把它当硬门槛。
    if (!sceneWindow) {
        PDDiag(@"ensureWindow: scene=%@ windows=0, fallback to screen bounds",
               NSStringFromClass([scene class]));
    } else {
        PDDiag(@"ensureWindow: scene=%@ windows=%lu first=%@",
               NSStringFromClass([scene class]),
               (unsigned long)scene.windows.count,
               NSStringFromClass([sceneWindow class]));
    }

    // 素材目录必须真实存在（live/model.json 是判据）
    NSString *bundlePath = PDResourceBundlePath();
    NSURL *resURL = [NSURL fileURLWithPath:bundlePath isDirectory:YES];
    NSString *modelPath = [[resURL URLByAppendingPathComponent:@"live/model.json"] path];
    BOOL modelExists = [[NSFileManager defaultManager] fileExistsAtPath:modelPath];
    PDDiag(@"ensureWindow: bundle=%@ exists=%@ model=%@", bundlePath,
           @([[NSFileManager defaultManager] fileExistsAtPath:bundlePath]),
           @(modelExists));
    if (!modelExists) {
        _lastError = [NSString stringWithFormat:@"missing live/model.json at %@（导入素材包缺 live/model.json 时，删除 /var/mobile/Xfy 可回退内置素材）", bundlePath];
        PDDiag(@"ensureWindow FAIL: %@", _lastError);
        return NO;
    }

    /*
     * 素材结构完整性：只有 live/model.json 不够——贴图目录缺失时
     * WNRenderer 会拿到空网格并提交 drawIndexedPrimitives，iOS 17 上直接 SIGSEGV。
     * 这里用 PDAssetInstaller 的同一判据（model.json + originals 目录）挡一道。
     */
    if (![PDAssetInstaller assetRootIsComplete:bundlePath]) {
        _lastError = @"asset root incomplete (need originals/)";
        PDDiag(@"ensureWindow FAIL: asset root incomplete at %@", bundlePath);
        return NO;
    }

    if (!_root) _root = [PDRootController new];
    if (_root && [_root respondsToSelector:@selector(setOwner:)]) {
        [_root setOwner:self];   // [build.053] 之前从未赋值，viewDidLayoutSubviews 空转
    }
    PDWindow *w = [[PDWindow alloc] initWithWindowScene:scene];
    CGRect sceneBounds = scene.coordinateSpace.bounds;
    if (CGRectIsEmpty(sceneBounds) || sceneBounds.size.width <= 0 || sceneBounds.size.height <= 0) {
        sceneBounds = [UIScreen mainScreen].bounds;
        PDDiag(@"ensureWindow: scene bounds empty, using screen %@", NSStringFromCGRect(sceneBounds));
    }
    w.frame = sceneBounds;
    w.windowLevel = UIWindowLevelStatusBar + 1;   // 盖在状态栏之上
    w.backgroundColor = [UIColor clearColor];
    if (_root) w.rootViewController = _root;
    w.hidden = NO;
    _window = w;

    // 首次创建时建桌宠
    if (!_pet) {
        PDPetView *pet = nil;
        PDInitLog(@"pet init: begin (bundle=%@)", bundlePath);
        @try {
            pet = [[PDPetView alloc] initWithResourceURL:resURL];
        } @catch (NSException *e) {
            _lastError = [NSString stringWithFormat:@"pet init exception: %@", e.reason];
            PDDiag(@"ensureWindow FAIL: pet init exception %@ - %@", e.name, e.reason);
            _window = nil;
            return NO;
        }
        if (!pet) {
            _lastError = @"pet init failed";
            _window = nil;
            return NO;
        }
        _pet = pet;
        // build.102：拖拽移动整个宠物（触摸不会因为离开 58pt 视图而中断）
        UIPanGestureRecognizer *movePan =
            [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pd_movePetPan:)];
        movePan.cancelsTouchesInView = NO;    // 保留 pet 自身的 pointerDown/Move 动画
        movePan.maximumNumberOfTouches = 1;
        [pet addGestureRecognizer:movePan];
        PDInitLog(@"pet init: OK (move pan attached)");
        [_pet removeFromSuperview];

        pet.paused = YES;
        pet.opaque = NO;
        pet.userInteractionEnabled = YES;
        if ([pet respondsToSelector:@selector(setRoot:)]) [pet performSelector:@selector(setRoot:) withObject:self];
        if ([pet respondsToSelector:@selector(setOwner:)]) [pet performSelector:@selector(setOwner:) withObject:self];
        if (_root) [_root.view addSubview:pet];
        pet.frameHandler = ^{
            PDOverlayController *strong = PDOverlayShared();
            if (strong) [strong advanceKeyboardAnimation:@(NO)];
        };
        pet.beforeFrameHandler = ^{
            PDOverlayController *strong = PDOverlayShared();
            if (strong) [strong layoutPet];
        };
        pet.hoverHandler = ^(BOOL hover, CGPoint point, double reach) {
            PDOverlayController *strong = PDOverlayShared();
            if (strong) [strong petHoverChanged:hover point:point];
        };
        pet.gestureActionHandler = ^(NSString *action, CGPoint point) {
            PDOverlayController *strong = PDOverlayShared();
            if (strong) [strong performCommand:action];
        };
        PDInitLog(@"pet callbacks: OK");
    }

    PDInitLog(@"ensureWindow: finish begin");
    // 首次挂载后的收尾（0x7? 段：方向/键盘/布局/外观）
    [[self orientationMonitor] pd_refresh];
    PDInitLog(@"ensureWindow: orientation OK");
    [self rotateHostWindowWithDuration:0.0];
    PDInitLog(@"ensureWindow: rotate OK");
    [self setLastSize:CGSizeZero];
    [self applyAppearance];
    PDInitLog(@"ensureWindow: appearance OK");
    [self layoutPet];
    [self hideHoverButtons];
    (void)[self description];

    PDDiag(@"ensureWindow OK: window=%@ frame=%@ hidden=%@ pet=%@ petFrame=%@ paused=%@",
           NSStringFromClass([_window class]), NSStringFromCGRect(_window.frame),
           @(_window.isHidden), NSStringFromClass([_pet class]),
           NSStringFromCGRect(_pet.frame), @(_pet.isPaused));
    return YES;
}

/// 114 条指令。找当前活跃的窗口场景。
- (UIWindowScene *)mainScene {
    UIWindowScene *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        NSString *name = NSStringFromClass([scene class]);
        if ([name containsString:@"SystemAperture"] || [name containsString:@"Curtain"] ||
            [name containsString:@"CoverSheet"] || [name containsString:@"LockScreen"]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if ([name isEqualToString:@"SBWindowScene"] &&
            ws.activationState == UISceneActivationStateForegroundActive) return ws;
        if (!fallback && ws.activationState != UISceneActivationStateUnattached) fallback = ws;
        if (ws.activationState == UISceneActivationStateForegroundActive) return ws;
    }
    PDDiag(@"mainScene: no desktop scene, fallback=%@", fallback ? NSStringFromClass([fallback class]) : @"nil");
    return fallback;
}


/// 资源根目录（Observed，fcn 0x42c98）。
///
/// 合并说明（第一套 v1.2.1 修复）：
///   1) 所有硬编码越狱路径统一经 PDJailbreak 展开，RootHide 的 jbroot 也能命中；
///   2) 候选根按「结构完整度 + 修改时间」打分，避免不完整的旧目录压过新导入的完整包；
///   3) 加入素材 bundle 根（参考包 1.2.1 的真实安装位置）。
static NSString *PDResourceBundlePath(void) {
    /*
     * build.93：素材根唯一化。
     * 之前这里遍历 Imported/ + bundle 多个候选并打分，会出现「渲染用一个根、
     * 音效用另一个根」的混用。现在只有一个根，打分逻辑不再需要。
     */
    NSString *root = [PDAssetBundleRoots() firstObject] ?: @"/var/mobile/Xfy";
    return root;
}

#pragma mark - 素材包导入（合并自第一套：RootHide 下也能解压）

/// 扫描投递目录并安装最新素材 ZIP。返回 YES 表示本次确实安装了新素材。
/// 旧实现 posix_spawn /usr/bin/unzip，在 RootHide 上该路径不存在，
/// 表现为「面板抖一下、无任何效果」；这里改走进程内 zlib 解压。
static BOOL PDInstallCombinedArchive(void) {
    NSString *installedRoot = nil;
    NSString *note = nil;
    BOOL installed = [PDAssetInstaller installNewestArchiveIfNeeded:&installedRoot message:&note];
    if (installed) {
        NSLog(@"[PetDFY.Import] in-process install ok: %@", note);
        return YES;
    }
    if ([note isEqualToString:@"already imported"]) return NO;
    static NSTimeInterval lastWarn = 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (note.length && now - lastWarn > 60) {
        lastWarn = now;
        NSLog(@"[PetDFY.Import] skipped: %@ (dirs=%@)", note, PDImportSpoolDirectories());
    }
    return NO;
}

#pragma mark - 启动

/// 372 条指令。启动悬浮层。
- (void)start {
    if (_started) return;
    PDInitLog(@"start: begin");

    // 1) 建偏好
    if (!_preferences) _preferences = [PDPreferences new];

    // 2) 建资源管理器
    if (!_assets) {
        _assets = [PDAssetManager new];
        PDDiag(@"start build.077 stage: assets readyHandler");
        // build.070：readyHandler 不捕获任何对象。069 在这里复制 PDOverlayShared() block 时，
        // libsystem_blocks 的 _call_custom_copy_helper 直接 SIGBUS，SpringBoard 进安全模式。
        _assets.readyHandler = ^(BOOL active, NSDictionary *state) {
            (void)state;
            if (!active) [[PDOverlayController sharedController] updateVisibility];
        };
        PDDiag(@"start build.077 stage: assets readyHandler OK");
    }

    // 2.5) 素材导入（第一套 v1.2.1 修复）：投递目录里有新 ZIP 就先解压安装，
    //      再建窗口 —— 这样 ensureWindow 拿到的 PDResourceBundlePath() 已是新素材根。
    if (PDInstallCombinedArchive()) {
        PDDiag(@"start: asset installed from spool before window");
    }
    [self pd_startAssetImportPolling];

    // 3) 建窗口
    if (![self ensureWindow]) {
        // [Chenlin8023] 失败退避：1s 起步 ×2 封顶 15s；成功后归零。
        // 修复：素材根缺失（model=0）时原实现每秒无限重试刷爆日志。
        _startRetryCount = MIN(_startRetryCount + 1, 4);
        NSTimeInterval delay = MIN((NSTimeInterval)(1 << (_startRetryCount - 1)), 15.0);
        PDInitLog(@"start: ensureWindow failed (%@), retry #%d in %.0fs",
                  _lastError ?: @"?", (int)_startRetryCount, delay);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [PDOverlayShared() start];
        });
        return;
    }
    _startRetryCount = 0;

    // 4) 监听器
    if (!_orientationMonitor) {
        _orientationMonitor = [PDActiveInterfaceOrientationMonitor new];
        void (^oriHandler)(UIInterfaceOrientation, double) = ^(UIInterfaceOrientation o, double d) {
            [PDOverlayShared() rotateHostWindowWithDuration:d];
        };
        id boxedOri = (id)oriHandler;
        [_orientationMonitor setChangeHandler:oriHandler];
        (void)boxedOri;
    }
    if (!_keyboardMonitor) {
        _keyboardMonitor = [PDKeyboardMonitor new];
        /* 键盘状态变化（弹出/收起）时立即重排桌宠；否则只能等 1 秒轮询，
         * 甚至因为从未 start 而永远读到 visible=NO。 */
        _keyboardMonitor.changeHandler = ^{
            PDOverlayController *s = PDOverlayShared();
            if (s) [s layoutPet];
        };
    }
    [_keyboardMonitor start];
    /* PDKeyboardMonitor 的私有 arbiter hook 在本还原版里是空的，状态永远不会变。
     * 直接用 UIKit 键盘通知更新它，桌宠才能实时避让键盘。 */
    NSNotificationCenter *kbdCenter = [NSNotificationCenter defaultCenter];
    [kbdCenter addObserver:self selector:@selector(pdKeyboardWillChange:)
                       name:UIKeyboardWillShowNotification object:nil];
    [kbdCenter addObserver:self selector:@selector(pdKeyboardWillChange:)
                       name:UIKeyboardWillChangeFrameNotification object:nil];
    [kbdCenter addObserver:self selector:@selector(pdKeyboardWillHide:)
                       name:UIKeyboardWillHideNotification object:nil];

    // 5) 定时器：每秒检查可见性与布局
    if (!_monitor) {
        _monitor = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
            PDOverlayController *s = PDOverlayShared();
            if (!s) { [t invalidate]; return; }
            static NSTimeInterval lastBeat = 0;
            NSTimeInterval beatNow = [[NSDate date] timeIntervalSince1970];
            if (beatNow - lastBeat >= 5.0) {
                lastBeat = beatNow;
                PDDiag(@"tick pid=%d window=%@ hidden=%d pet=%@ paused=%d",
                       getpid(), s.window ? @"yes" : @"nil",
                       s.window ? s.window.isHidden : -1,
                       s.pet ? @"yes" : @"nil", s.pet ? s.pet.isPaused : -1);
            }
            [s updateVisibility];
            [s layoutPet];
        }];
    }

    // 6) 可编辑化扩展层：订阅「发色变更」与「布局文件变更」
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onEditableConfigChanged:)
                                                 name:PDHairTintDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onEditableConfigChanged:)
                                                 name:PDLayoutConfigDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onEditableConfigChanged:)
                                                 name:PDOutfitCatalogDidChangeNotification
                                               object:nil];

    // 设置 App 里的任何 cell 改动 → Darwin 通知 → 热重载
    // （start 本身由 _started 保证只跑一次，dealloc 里成对移除）
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    (__bridge const void *)(self),
                                    PDOverlayPrefsChanged,
                                    CFSTR("com.susudear.petdfyprefs/saved"),
                                    NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);

    /* 命令通道（设置面板「打开大鲸鱼对话」/ 快捷指令 / 脚本都走这里）
     *
     * 对端实现（prefs-src/PDRootListController.m:446 sendCommand:）：
     *   CFPreferencesSetAppValue(CFSTR("Command"), value, "com.susudear.petdfyprefs")
     *   → CFNotificationCenterPostNotification("com.susudear.petdfy/command")
     * 收端在此：读回 Command 串 → performCommand:。
     * 恢复版此前**完全没订阅**这个通知，所以设置面板那颗按钮点了没反应
     * （日志里连 performCommand: 都没有）。 */
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    (__bridge const void *)(self),
                                    PDOverlayCommandPosted,
                                    CFSTR("com.susudear.petdfy/command"),
                                    NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);

    _started = YES;
    _pendingEntrance = YES;
    PDInitLog(@"start: window OK, entering extension layer");

    [self applyAppearance];
    [self layoutPet];
    [self updateVisibility];

    NSString *dataDir = @"/var/mobile/Library/PetDFY";
    PDAIPetRuntime *ai = [[PDAIPetRuntime alloc] initWithDataDirectory:dataDir];
    [ai reloadPreferences];
    [self setAi:ai];
    [ai setDevicePreparationHandler:^(id result) {
        PDOverlayController *strong = PDOverlayShared();
        if (strong) [strong systemAppearanceDidChange];
    }];
    /* 展示泵：运行时把要显示的东西打包成 op 字典交给这里。
     *
     * 证据（二进制 PDOverlayController start 0x6258-0x6294）：
     *   块体 0x6980 装进 setPresentationHandler:；块内先取 payload[@"kind"]
     *   与 @"clearHistory"(CFString @0xfaf30) 比较：
     *     · 相等 → [self.chatController close]
     *     · 否则 → [self ensureChat] + [self.chatController enqueuePresentation:payload]
     *   而运行时侧 -present: 的五个调用点传的都是 op 字典：
     *     {kind:"say", beats:[…]}（AI 回复）、{kind:"ask"}、{kind:"confirm"}、
     *     {kind:"interrupted"}、{kind:"closeAsk"}、{kind:"clearHistory"}
     * 恢复版此前把这里写成「只 applyAppearance」，于是 present: 再也没人接，
     * 回复永远上不了屏幕。
     */
    [ai setPresentationHandler:^(id payload) {
        PDOverlayController *strong = PDOverlayShared();
        if (strong == nil) return;
        if ([payload isKindOfClass:[NSDictionary class]]) {
            NSDictionary *op = (NSDictionary *)payload;
            if ([[op objectForKeyedSubscript:@"kind"] isEqual:@"clearHistory"]) {
                [[strong chatController] close];
                return;
            }
            [strong ensureChat];
            /* 外部（运行时/服务）送来的 op 结构千变万化，一旦某处把字典当数组取下标
             * 就会 unrecognized selector → SpringBoard 直接 abort（见 build.42 事故）。
             * 展示层是"表现层"，不该有能力打死进程：这里兜住并落盘。 */
            @try {
                [[strong chatController] enqueuePresentation:op];
            } @catch (NSException *e) {
                PDDiag(@"[present] enqueuePresentation 异常 kind=%@ : %@ - %@",
                       op[@"kind"] ?: @"?", e.name, e.reason);
            }
            return;
        }
        // 非字典载荷：旧行为保留（外观刷新），避免丢事件
        [strong applyAppearance];
    }];

    /* 回合状态：块体 0x6a78 装进 setTurnHandler:，签名 (BOOL, NSError *)，直接转
     * [chat setTurnBusy:error:]（块内 0x6b04 = bl setTurnBusy:error:）。
     * 反查依据：0x6a90 mov x19,x1；0x6ae0 cbz w19 —— 第一参按 32 位布尔用。 */
    [ai setTurnHandler:^(BOOL busy, NSError *error) {
        PDOverlayController *strong = PDOverlayShared();
        if (strong == nil) return;
        [[strong chatController] setTurnBusy:busy error:error];
    }];
    [ai setPreferencesHandler:^{
        PDOverlayController *strong = PDOverlayShared();
        if (strong) [strong applyAppearance];
    }];

    PDKeyboardMonitor *monitor = [self keyboardMonitor];
    if (monitor) {
        [monitor setChangeHandler:^{
            PDOverlayController *strong = PDOverlayShared();
            if (strong) [strong rotateHostWindowWithDuration:0.25];
        }];
    }
    id monitorShared = nil;
    Class backlightCls = NSClassFromString(@"PDBacklightController");
    if (backlightCls && [backlightCls respondsToSelector:@selector(sharedMonitor)]) {
        monitorShared = [backlightCls performSelector:@selector(sharedMonitor)];
        if ([self respondsToSelector:@selector(setBacklightController:)]) {
            [self performSelector:@selector(setBacklightController:) withObject:monitorShared];
        }
    }
    (void)monitorShared;

    [self ensureWindow];
    [self applyAppearance];
    if ([self respondsToSelector:@selector(pd_start)]) {
        [self performSelector:@selector(pd_start)];
    }
    PDInitLog(@"start: complete");
}


/// 扩展层配置变化 → 热重载（不重挂窗口，不打断正在进行的交互）
- (void)onEditableConfigChanged:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        [PDOverlayShared() reloadEditableAppearance];
    });
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                       (__bridge const void *)(self),
                                       CFSTR("com.susudear.petdfyprefs/saved"),
                                       NULL);
    CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                       (__bridge const void *)(self),
                                       CFSTR("com.susudear.petdfy/command"),
                                       NULL);
}

/// 355 条指令。应用外观（配色/服装）。
/// 逐条还原（imp 0x9eec）。
///   0x9eec  pet 为空 → 返回
///   0x9f50  sig = [NSString stringWithFormat:@"%@|%@", prefs.scheme, prefs.outfit]
///   0x9f70/0x9f80  loadedAppearance isEqual: sig → 返回
///   0x9f94  [self stopKeyboardAnimation]
///   0x9fa8..0x9fe4  pet.renderer.liveRig.motion（取完释放）
///   0x9ff8  [pet cancelInteraction]
///   0xa024  [renderer resetLiveWithScheme:freeGround:]
///   0xa034..0xa06c  再次取 liveRig.motion
///   0xa070  _arc4random()（用于随机相位/种子）
///   0xa094  setLoadedAppearance:sig      ← 注意是在重置之后才写
///   0xa0a8  setLastSize:CGSizeZero       ← 强制下次重排
///   0xa0c0/0xa0e8  prefs.responsive → renderer.setResponsiveInteraction:
- (void)applyAppearance {
    if (!_pet) return;

    NSString *scheme = _preferences.scheme ?: @"deepseek";
    NSString *outfit = _preferences.outfit ?: @"maid";
    NSString *sig = [NSString stringWithFormat:@"%@|%@", scheme, outfit];
    void (^applyRuntime)(WNMotion *) = ^(WNMotion *motion) {
        self.pet.interactionEnabled = self.preferences.interactive;
        self.pet.stroking = self.preferences.stroking;
        self.pet.doubleTapAction = self.preferences.doubleTapAction;
        self.pet.longPressAction = self.preferences.longPressAction;
        self.pet.activeFPS = self.preferences.framesPerSecond;
        BOOL sound = self.ai ? [self.ai effectiveSound] : self.preferences.soundEnabled;
        [[PDSoundPlayer sharedPlayer] setEnabled:sound];
        [[PDSoundPlayer sharedPlayer] setVisible:YES];
        if (sound) [[PDSoundPlayer sharedPlayer] unlock];

        NSString *roam = self.ai ? [self.ai effectiveRoam] : nil;
        if (![@[@"free", @"calm", @"off"] containsObject:roam]) {
            roam = [self.preferences.roam isEqualToString:@"fixed"] ? @"off" : @"free";
        }
        [motion setRoamMode:roam];
        // build.97：重入闸（标志在文件作用域声明）。
        // setMotion 内部会 interrupt -> present: -> 本控制器的 presentationHandler
        // -> 又回到 applyAppearance，形成闭环。
        if (self.ai && self.ai.motion != motion && !sPDSetMotionInFlight) {
            sPDSetMotionInFlight = YES;
            @try {
                [self.ai setMotion:motion];
            } @finally {
                sPDSetMotionInFlight = NO;
            }
        }
        PDDiag(@"runtime applied: sound=%d roam=%@ interactive=%d ai=%d motion=%@",
               sound, roam, self.preferences.interactive, self.ai != nil, motion ? @"yes" : @"nil");
    };
    /* 签名缓存必须绑定「当前这一台 renderer」。
     *
     * 实机证据（build-36 diag）：`resetLive: begin scheme=… outfit=maid` 出现 9 次，
     * 而偏好里 Outfit=cape。原因是 WNRenderer -init 走的是
     * resetLiveWithScheme:freeGround:（outfit=nil → 兜底 maid），
     * 而这里只比较 @"cape|minimax" 这种签名：签名没变就直接 return，
     * 于是新建的 renderer 永远停在 maid —— 屏幕上就是「装扮不对」。
     * 把 renderer 身份并进判据：换了 renderer 就必须重装一次外观。 */
    static __weak WNRenderer *sPDAppliedRenderer = nil;
    if ([[self loadedAppearance] isEqual:sig] && sPDAppliedRenderer == _pet.renderer) {
        applyRuntime(_pet.renderer.liveRig.motion);
        return;
    }

    [self stopKeyboardAnimation];

    WNRenderer *renderer = _pet.renderer;
    WNMotion *motion = renderer.liveRig.motion;
    (void)motion;

    [_pet cancelInteraction];

    [renderer resetLiveWithScheme:scheme outfit:outfit freeGround:YES];

    // 重置后再取一次 motion，把随机相位装进去（原版 0xa070 调 _arc4random）
    WNMotion *fresh = renderer.liveRig.motion;
    [fresh holdFace:@"neutral" seconds:0.0];
    (void)arc4random();

    [self setLoadedAppearance:sig];
    sPDAppliedRenderer = renderer;
    [self setLastSize:CGSizeZero];

    if ([_preferences responsive]) {
        [renderer setResponsiveInteraction:YES];
    }

    // 外观变化与运行时偏好分开应用，签名缓存不能吞掉声音和漫游。
    applyRuntime(fresh);
    [self systemAppearanceDidChange];

    // ---- 可编辑化扩展：让渲染器知道主题/服装与资源根，发色引擎据此工作 ----
    if (renderer) {
        renderer.liveRig.scheme = scheme;
        // build.96：outfit 已在 resetLiveWithScheme:outfit: 里参与装配，这里只是同步 ivar
        renderer.liveRig.outfit = outfit;
        // 兜底也走越狱根展开：RootHide 下 /Library 是系统只读，真身在 jbroot
        renderer.resourceURL = renderer.resourceURL ?: [NSURL fileURLWithPath:PDResourceBundlePath()];
    }

    // 外观落地后：通知聊天层、按窗口/暂停状态决定声音可见性、同步漫游模式
    if ([[self chatController] respondsToSelector:@selector(didDisplayAppearance:)]) {
        [[self chatController] performSelector:@selector(didDisplayAppearance:) withObject:sig];
    }
    BOOL hidden = [[self window] isHidden];
    if (hidden || [[self pet] isPaused]) {
        [[PDSoundPlayer sharedPlayer] setVisible:NO];
    } else {
        [[PDSoundPlayer sharedPlayer] setVisible:YES];
    }
    WNMotion *roamMotion = [[[self pet] renderer] liveRig].motion;
    NSString *effectiveRoam = [[self ai] effectiveRoam];
    if ([@[@"free", @"calm", @"off"] containsObject:effectiveRoam]) {
        [roamMotion setRoamMode:effectiveRoam];
    }
}


/// 发色 / 布局 / 服装目录变化后的热刷新。不重挂窗口，只重建实时装配。
- (void)reloadEditableAppearance {
    [_preferences reload];          // 设置 App 改过的值（含新的服装/主题）同步进来
    [[PDHairTint shared] reload];
    /* 气泡比例 / 字号 / 气泡速度也在同一个偏好域：设置页改动后
     * 必须同步给 chat 与 ai，否则要重启桌面才生效。 */
    if (self.chatController) [self.chatController reloadPreferences];
    [self.ai reloadPreferences];
    _loadedAppearance = nil;          // 让 applyAppearance 的签名判等失效
    [self applyAppearance];
    [self layoutPet];
}

#pragma mark - 拖拽移动（build.102）

/// 拖拽宠物本体：pan 在手势开始时记录中心，移动时整体平移，
/// 由 layoutPet 通过 sPDPetCenter 保持，不会被每帧重排覆盖。
- (void)pd_movePetPan:(UIPanGestureRecognizer *)g {
    if (!_pet || !_window) return;
    CGPoint t = [g translationInView:_pet.superview];

    if (g.state == UIGestureRecognizerStateBegan) {
        sPDPetCustomPos = YES;
        sPDPetCenter = _pet.center;
        PDDiag(@"pet drag: begin center=%@", NSStringFromCGPoint(sPDPetCenter));
    } else if (g.state == UIGestureRecognizerStateChanged) {
        if (!sPDPetCustomPos) {
            sPDPetCustomPos = YES;
            sPDPetCenter = _pet.center;
        }
        sPDPetCenter = CGPointMake(sPDPetCenter.x + t.x, sPDPetCenter.y + t.y);
        [g setTranslation:CGPointZero inView:_pet.superview];
        [self layoutPet];
    } else if (g.state == UIGestureRecognizerStateEnded ||
               g.state == UIGestureRecognizerStateCancelled) {
        PDDiag(@"pet drag: end center=%@", NSStringFromCGPoint(sPDPetCenter));
        [self layoutPet];
    }
}

#pragma mark - 布局

/// 786 条指令。布局桌宠（最大的方法）。
/// 反汇编：isPaused → isHidden → root → root → root → safeAreaInsets
#pragma mark - 键盘状态（UIKit 通知）

- (void)pdKeyboardWillChange:(NSNotification *)note {
    if (!_keyboardMonitor) return;
    CGRect frame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect inWindow = _window ? [_window convertRect:frame fromWindow:nil] : frame;
    CGFloat winH = _window ? CGRectGetHeight(_window.bounds) : 0.0;
    CGFloat winW = _window ? CGRectGetWidth(_window.bounds) : 0.0;
    CGFloat h = CGRectGetHeight(inWindow);
    if (h <= 1.0) h = CGRectGetHeight(frame);
    /* 悬浮键盘宽度不到半屏，不把桌宠顶上去；只处理贴底的全宽键盘。 */
    if (winW > 1.0 && CGRectGetWidth(inWindow) < winW * 0.5) h = 0.0;
    if (winH > 1.0 && h > winH) h = 0.0;
    PDKeyboardState st = { (BOOL)(h > 1.0), (double)h, 0 };
    [_keyboardMonitor acceptState:st];
}

- (void)pdKeyboardWillHide:(NSNotification *)note {
    if (!_keyboardMonitor) return;
    PDKeyboardState st = { NO, 0.0, 0 };
    [_keyboardMonitor acceptState:st];
}

- (void)layoutPet {
    if (!_pet || !_window || !_preferences) return;

    // ---- 可编辑化：尺寸/位置/底部间距可由 PDLayout.json 覆盖 ---- //
    PDLayoutConfig *lc = [PDLayoutConfig shared];

    // 1) 计算尺寸
    double scale = _preferences.size;             // 默认 128
    double baseW = 104.0 * scale / 128.0;
    baseW *= MAX(0.2, lc.petScale);               // pet.scale（默认 1.0）
    double baseH = baseW;
    if (fabs(baseW - _lastPetSize) < 0.5) {
        // 尺寸没变，跳过重排（避免每帧抖动）
    } else {
        _lastPetSize = baseW;
    }

    // 2) 位置（归一化 → 实际坐标）
    CGSize win = _window.bounds.size;
    CGPoint norm = CGPointMake(0.7, 0.76);        // 默认位置
    // 实际从 preferences 读
    double px = norm.x, py = norm.y;
    id anchorX = [lc valueForPath:@"pet.anchorX"];   // 可选：0..1 水平锚点
    if ([anchorX isKindOfClass:[NSNumber class]]) px = [anchorX doubleValue];

    double x = (win.width - baseW) * px;
    double bottom = _preferences.bottomInset;     // 默认 12
    if ([lc valueForPath:@"pet.anchorBottom"]) bottom = lc.anchorBottom; // 布局文件显式覆盖
    double y = win.height - baseH - bottom - py * 0;

    // 2b) 可编辑的微调偏移（正数=右下）
    CGPoint off = lc.petOffset;
    x += off.x;
    y += off.y;

    // 3) 安全区修正
    UIEdgeInsets safe = _window.safeAreaInsets;
    if (safe.bottom > _lastSafeTop) _lastSafeTop = safe.bottom;
    y -= safe.bottom;

    // 4) 键盘避让：把桌宠整体抬到键盘上沿，而不是只减一个固定偏移
    BOOL avoiding = _preferences.keyboardAvoidanceEnabled && _keyboardMonitor.state.visible;
    double kbH = avoiding ? _keyboardMonitor.state.height : 0.0;
    double kbTop = (kbH > 1.0 && kbH < win.height) ? (win.height - kbH) : 0.0;
    double kbExtra = _preferences.keyboardAvoidanceExtra;
    _lastAvoidingKeyboard = avoiding;
    if (avoiding) {
        if (kbTop > safe.top + 40.0) {
            y = MIN(y, kbTop - kbExtra - baseH);
        } else {
            y -= kbExtra;
        }
    }

    CGRect f = CGRectMake(x, y, baseW, baseH);
    if (sPDPetCustomPos) {
        // build.102：拖拽过就以拖拽中心为准（仍夹在窗口内）
        double half = baseW * 0.5;
        double cx = MAX(half, MIN(win.width - half, sPDPetCenter.x));
        double cy = MAX(half + safe.top, MIN(win.height - half, sPDPetCenter.y));
        sPDPetCenter = CGPointMake(cx, cy);
        f.origin.x = cx - half;
        f.origin.y = cy - half;
    }
    if (avoiding && kbTop > safe.top + 40.0) {
        f.origin.y = MAX(safe.top + 4.0,
                         MIN(f.origin.y, kbTop - kbExtra - baseH));
    }
    if (!CGRectEqualToRect(_pet.frame, f)) {
        _pet.frame = f;
    }
    _lastBottom = bottom;
    _lastSize = win;

    if ([[self pet] isPaused]) return;
    if ([[self window] isHidden]) return;
}


/// 325 条指令。更新可见性。
/// 反汇编：preferences → enabled → containsObject: → configureActive:URL:retry:request:
/// 逐条还原（imp 0xa63c，约 330 条指令）。结构：置资源下载状态 → 隐藏/显示两条互斥分支。
///
/// 反汇编证据（关键点）：
///   0xa660  bl 0x647c                       → 是否应隐藏（文件静态判定函数）
///   0xa678  preferences.enabled
///   0xa688  PDAIPreference(@"AssetRequest", @{})，非字典则退回 @{}
///   0xa6dc  request[@"operation"] ?: @""
///   0xa708  [常量数组 containsObject:operation] → 是否处于资源操作中
///   0xa750  AssetDownloadURL / 0xa77c AssetRetryToken（各经 PDAIString）
///   0xa7b0  [assets configureActive:URL:retry:request:]
///   隐藏分支 0xa7d8：stopKeyboardAnimation / setLastSize:CGSizeZero
///           enabled 为假时 pendingEntrance=YES、loadedAppearance=nil
///           setVisibilityPolling:NO；pet.paused=YES；window.hidden=YES；ai.setVisible:NO
///           hideHoverButtons；chatController.close；root 有 presented 则 dismiss；
///           pet.cancelInteraction；motion.setRoamHoldUntil:0
///           [[PDSoundPlayer sharedPlayer] setVisible:NO]
///   显示分支 0xa988：setVisibilityPolling:YES；ensureWindow 失败即返回
///           wasHidden = window.isHidden || pet.isPaused（0xa9ac..0xa9d4）
///           pending = self.pendingEntrance（0xa9e0）
///           window.hidden=NO；ai.setVisible:YES；[ai poll]
///           wasHidden 时：applyAppearance → orientationMonitor.pd_refresh →
///                         keyboardMonitor.refresh → rotateHostWindowWithDuration:0 →
///                         renderer.resetFrameClock → pet.paused=NO → layoutPet → (pending 时) pet.draw
///           [[PDSoundPlayer sharedPlayer] setVisible:YES]
- (void)updateVisibility {
    // [build.056] 可见性链涉及多个 SpringBoard 私有 API；任何 unrecognized selector
    // 都不再让 SpringBoard SIGABRT（最坏只是这一轮不显示）。
    @try {

    // [build.068] SpringBoard 内 PDIsDeviceLocked 在解锁桌面也返回 YES（已由 diag 证实 hide=1），
    // 导致窗口 permanent hidden + pet paused，整条动画/交互链停摆。
    // 调试阶段先禁用锁屏隐藏，同时把真实探测值写进 diag。
    BOOL lockProbe = PDIsDeviceLocked();
    BOOL shouldHide = NO;                           // 0x647c：临时不隐藏
    {
        static int lastProbe = -1;
        if ((lockProbe ? 1 : 0) != lastProbe) {
            lastProbe = lockProbe ? 1 : 0;
            PDDiag(@"lock probe = %d (ignored, shouldHide=NO)", lockProbe ? 1 : 0);
        }
    }
    BOOL enabled = [[self preferences] enabled];

    // [build.053] 状态变化写一行诊断，便于定位"窗口在但被隐藏/暂停"
    {
        static int lastHide = -1, lastWin = -1, lastPaused = -1, lastHavePet = -1;
        int hide = shouldHide ? 1 : 0;
        int winHidden = (self.window && self.window.isHidden) ? 1 : 0;
        int paused = (self.pet && self.pet.isPaused) ? 1 : 0;
        int havePet = self.pet ? 1 : 0;
        if (hide != lastHide || winHidden != lastWin || paused != lastPaused || havePet != lastHavePet) {
            lastHide = hide; lastWin = winHidden; lastPaused = paused; lastHavePet = havePet;
            PDDiag(@"visibility: hide=%d enabled=%d win=%@ winHidden=%d pet=%@ paused=%d frame=%@ error=%@",
                   hide, enabled ? 1 : 0, self.window ? @"yes" : @"nil", winHidden,
                   self.pet ? @"yes" : @"nil", paused,
                   self.pet ? NSStringFromCGRect(self.pet.frame) : @"(nil)", self.lastError ?: @"");
        }
    }

    // ---- 资源下载状态同步（无论显示与否都要更新）----
    id rawRequest = PDAIPreference(@"AssetRequest", @{});
    NSDictionary *request = [rawRequest isKindOfClass:[NSDictionary class]] ? rawRequest : @{};

    id opValue = request[@"operation"];
    NSString *operation = [opValue isKindOfClass:[NSString class]] ? opValue : @"";
    // 0x106fa0 的常量数组：会触发下载的 operation 集合
    NSArray *activeOps = @[@"prepare", @"download", @"import", @"remove", @"repair", @"update"];
    BOOL assetActive = [activeOps containsObject:operation];

    id urlValue = PDAIString(PDAIPreference(@"AssetDownloadURL", @""));
    id retryValue = PDAIString(PDAIPreference(@"AssetRetryToken", @""));
    [[self assets] configureActive:assetActive
                               URL:urlValue
                             retry:retryValue
                           request:request];

    if (shouldHide) {
        // ---------------- 隐藏 ----------------
        [self stopKeyboardAnimation];                     // 0xa7d8
        [self setLastSize:CGSizeZero];                    // 0xa7ec

        if (!enabled) {                                   // 0xa80c
            [self setPendingEntrance:YES];                // 0xa81c
            [self setLoadedAppearance:nil];               // 0xa824
        }

        // [build.054] 原实现在这里 setVisibilityPolling:NO，会 invalidate 唯一的 1s 定时器。
        // 锁屏若发生在启动瞬间，解锁后没有任何回调再执行 updateVisibility，窗口永久 hidden。
        // 保留轮询（锁屏状态下每秒一次检查，开销可忽略）。
        [[self pet] setPaused:YES];                       // 0xa848
        [[self window] setHidden:YES];                    // 0xa864
        [[self ai] setVisible:NO];                        // 0xa880
        [self hideHoverButtons];                          // 0xa88c

        if ([self chatController]) {                      // 0xa8a4
            [[self chatController] close];                 // 0xa8b8
        }
        if ([[self root] presentedViewController]) {      // 0xa8e4
            [[self root] dismissViewControllerAnimated:NO completion:nil];   // 0xa900
        }

        [[self pet] cancelInteraction];                    // 0xa918
        [[[[self pet] renderer] liveRig] motion].roamHoldUntil = 0.0;   // 0xa958
        [[PDSoundPlayer sharedPlayer] setVisible:NO];      // 0xa984
        return;
    }

    // ---------------- 显示 ----------------
    [self setVisibilityPolling:YES];                       // 0xa98c
    PDDiag(@"show step1: polling set");
    if (![self ensureWindow]) { PDDiag(@"show step1b: ensureWindow failed"); return; }  // 0xa994
    PDDiag(@"show step2: window ok");

    BOOL wasHidden = [[self window] isHidden] || [[self pet] isPaused];   // 0xa9ac..0xa9d4
    BOOL pending = [self pendingEntrance];                                // 0xa9e0
    PDDiag(@"show step3: wasHidden=%d pending=%d", wasHidden, pending);

    [[self window] setHidden:NO];                          // 0xa9fc
    PDDiag(@"show step4: window visible");

    // [build.057] 先把 AI 运行时旁路，确认可见性链本身能跑完。
    // AI 的 setVisible/poll 会触发 service/配置加载，疑似在主线程阻塞（无崩溃日志、直接看门狗）。
    PDDiag(@"show step5: ai visible");
    [[self ai] setVisible:YES];
    [[self ai] poll];

    if (wasHidden) {                                       // 0xaa38
        PDDiag(@"show step6: applyAppearance");
        [self applyAppearance];                            // 0xaa40
        PDDiag(@"show step7: orientation");
        @try {
            [[self orientationMonitor] pd_refresh];        // 0xaa54
        } @catch (NSException *e) {
            PDDiag(@"orientation exception: %@ - %@", e.name, e.reason);
        }
        PDDiag(@"show step8: keyboard");
        [[self keyboardMonitor] refresh];                  // 0xaa6c
        PDDiag(@"show step9: rotate");
        [self rotateHostWindowWithDuration:0.0];           // 0xaa7c
        [[[self pet] renderer] resetFrameClock];           // 0xaa9c
        PDDiag(@"show step10: unpause");
        [[self pet] setPaused:NO];                         // 0xaabc
        // [build.067] playing=YES 才会在 draw 里推进 motion.step（走路/眨眼/音效事件）。
        [[[self pet] renderer] setPlaying:YES];
        PDDiag(@"show step11: layout");
        [self layoutPet];                                  // 0xaac8
        if (pending) [[self pet] draw];                    // 0xaae0
        PDDiag(@"show step12: done");
    }

    [[self window] setHidden:NO];
    [[self pet] setPaused:NO];
    [[[self pet] renderer] setPlaying:YES];
    [[PDSoundPlayer sharedPlayer] setVisible:YES];         // 0xab00
    if (!self.ai || [self.ai effectiveSound]) [[PDSoundPlayer sharedPlayer] unlock];

    /* 只在「从不可见变可见」时打一行，避免 1Hz 刷盘把 diag 冲掉（实机 diag 只能
       保住 ~12 秒，就是这串 logged-by-second 造成的）。 */
    static BOOL sPDLoggedVisible = NO;
    if (!sPDLoggedVisible || wasHidden || pending) {
        sPDLoggedVisible = YES;
        PDDiag(@"show step13: visible running soundEnabled=%d unlocked=%d wasHidden=%d pending=%d",
               [[PDSoundPlayer sharedPlayer] enabled], [[PDSoundPlayer sharedPlayer] unlocked],
               (int)wasHidden, (int)pending);
    }

    /* 一次性自检：把「渲染/交互/对话框」三条链的关键对象状态钉进 diag，
       实机只需一轮就能定位断点。见 docs/13 判读表。 */
    static BOOL sPDSelfChecked = NO;
    if (!sPDSelfChecked) {
        sPDSelfChecked = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            PDOverlayController *s = PDOverlayShared();
            if (!s) return;
            id pet = [s pet];
            id renderer = [pet renderer];
            id rig = [renderer liveRig];
            id motion = [rig motion];
            NSDictionary *model = [rig sourceModel];
            id tables = [model isKindOfClass:[NSDictionary class]] ? model[@"tables"] : nil;
            id models = [model isKindOfClass:[NSDictionary class]] ? model[@"models"] : nil;
            PDDiag(@"[selfcheck] pet=%@ renderer=%@ rig=%@ motion=%@ playing=%d paused=%d",
                   pet ? @"ok" : @"nil", renderer ? @"ok" : @"nil", rig ? @"ok" : @"nil",
                   motion ? @"ok" : @"nil",
                   (int)[renderer playing], (int)[pet isPaused]);
            PDDiag(@"[selfcheck] model keys=feat:%d tables:%d models:%lu outfit=%@",
                   ([model[@"feat"] isKindOfClass:[NSDictionary class]] ? 1 : 0),
                   ([tables isKindOfClass:[NSDictionary class]] ? 1 : 0),
                   (unsigned long)([models isKindOfClass:[NSDictionary class]] ? [models count] : 0),
                   [s loadedAppearance] ?: @"nil");
            /* 素材包配套性：1.2.1 的绘制路径要 feat{eyes:lidFit/rimFit} 与
               happy_eyeL / up_eyeL / neutral_mouth 这类贴图；只给 models/tables 的
               那一版（Pal-AI-Lab 上游）能画出身体但画不出五官。
               deb 内 asset-spec.json 登记的是 PetDFY-assets-2fe80e3eb2385c84.zip
               （16,044,995 B / sha256 204fdc04…），对不上就直说。 */
            if (![model[@"feat"] isKindOfClass:[NSDictionary class]]) {
                PDDiag(@"[selfcheck] 素材包不配套：缺 feat 段（当前是 models/tables schema）→ 无表情/部分装扮缺失；请换回 asset-spec.json 登记的那份资产包");
            }
            CGPathRef ip = [renderer interactionPath];
            PDDiag(@"[selfcheck] interactionPath=%s maskPath=%s",
                   (ip && !CGPathIsEmpty(ip)) ? "ok" : "empty",
                   ([pet interactionMask].path ? "ok" : "nil"));
            PDChatController *chat = [s chatController];
            PDDiag(@"[selfcheck] chat=%@ view=%@ superview=%@ window=%d inputBubble=%@",
                   chat ? @"ok" : @"nil",
                   chat ? NSStringFromCGRect([[chat view] frame]) : @"-",
                   chat ? NSStringFromClass([[[chat view] superview] class]) : @"-",
                   (int)([[chat view] window] != nil),
                   chat ? NSStringFromCGRect([[chat inputBubble] frame]) : @"-");
        });
    }


    } @catch (NSException *e) {
        PDDiag(@"updateVisibility exception: %@ - %@", e.name, e.reason);
        NSLog(@"[PetDFY] updateVisibility exception: %@ - %@", e.name, e.reason);
    }
}

/// 锁屏检测。
static BOOL PDIsDeviceLocked(void) {
    // 0x6804 func.00006804：三段探测，任一不可用即保守判为锁定。
    Class managerClass = NSClassFromString(@"SBLockScreenManager");          // cfstr 0xfb610
    id manager = PDClassPerformSelector(managerClass, @"sharedInstance");    // 0x75e4
    Class backlightClass = NSClassFromString(@"SBBacklightController");      // cfstr 0xfb6b0
    id backlight = PDClassPerformSelector(backlightClass, @"sharedInstanceIfExists"); // 0x6eec

    UIApplication *app = [UIApplication sharedApplication];

    SEL isUILockedSel = NSSelectorFromString(@"isUILocked");                 // cfstr 0xfb630
    BOOL hasUILocked = [manager respondsToSelector:isUILockedSel];
    BOOL uiLocked = hasUILocked ? ((BOOL (*)(id, SEL))objc_msgSend)(manager, isUILockedSel) : NO;

    SEL isLockedSel = NSSelectorFromString(@"isLocked");                     // cfstr 0xfb650
    BOOL hasIsLocked = [app respondsToSelector:isLockedSel];
    BOOL appLocked = hasIsLocked ? ((BOOL (*)(id, SEL))objc_msgSend)(app, isLockedSel) : NO;

    SEL screenIsOnSel = NSSelectorFromString(@"screenIsOn");                 // cfstr 0xfb670
    BOOL hasScreenIsOn = [backlight respondsToSelector:screenIsOnSel];
    BOOL screenOff = hasScreenIsOn ? !((BOOL (*)(id, SEL))objc_msgSend)(backlight, screenIsOnSel) : NO;

    // [build.053] 两个锁屏 API 都探测不到时，不再"保守判锁定"。
    // 原逻辑 !(0|0)=1 会让 SpringBoard 永久隐藏窗口（桌面稳定但永远没有角色）。
    if (!hasUILocked && !hasIsLocked) {
        static BOOL warned = NO;
        if (!warned) { warned = YES; PDDiag(@"lock probe unavailable: assume UNLOCKED"); }
        return NO;
    }
    // 0x693c-0x6964：(uiLocked | appLocked | screenOff) | ~(hasUILocked | hasIsLocked)
    return (BOOL)(uiLocked | appLocked | screenOff);
}

#pragma mark - 旋转与键盘

/// 199 条指令。跟随设备旋转。
- (void)rotateHostWindowWithDuration:(double)duration {
    if (!_window) return;
    UIWindowScene *scene = _window.windowScene;
    if (!scene) return;

    CGRect b = scene.coordinateSpace.bounds;
    if (CGRectEqualToRect(_window.bounds, b)) return;

    if (duration <= 0) {
        _window.bounds = b;
        _root.view.bounds = b;
        [self layoutPet];
        return;
    }
    [UIView animateWithDuration:duration animations:^{
        self->_window.bounds = b;
        self->_root.view.bounds = b;
        [self layoutPet];
    }];

    // 方向切换：按当前界面方向重排宿主窗口（中间点对齐 + 立刻布局）
    UIWindow *host = [self window];
    if (!host) return;
    UIScreen *screen = [host screen] ?: [UIScreen mainScreen];
    UIInterfaceOrientation orientation = (UIInterfaceOrientation)[[self orientationMonitor] activeInterfaceOrientation];
    if ([self respondsToSelector:@selector(orientationMonitor)] && [self orientationMonitor]) {
        (void)[self orientationMonitor];
    }
    (void)orientation;

    CGRect hostBounds = [host bounds];
    [host setClipsToBounds:NO];
    [host setCenter:CGPointMake(CGRectGetMidX(hostBounds), CGRectGetMidY(hostBounds))];
    if (screen) {
        CGRect space = [screen fixedCoordinateSpace].bounds;
        (void)space;
    }
    [host setNeedsLayout];
    [host layoutIfNeeded];
    if (duration > 0.0) {
        [UIView animateWithDuration:duration animations:^{
            [PDOverlayShared().root.view layoutIfNeeded];
        }];
    }
}


/// ⚠️ 保真缺口：二进制 184 条指令（0xc0ec–0xc3a0），当前仅为摘要。
/// Observed：形参是对象（objc_retain_x2），不是 BOOL；函数体对 self 的多个 ivar
/// 做弹簧步进并调用 -layoutPet / -setFrame: 等。逐指令还原列入 HANDOFF 保真队列。
/// Assumed：下方分支结构按键盘通知语义推测。
- (void)advanceKeyboardAnimation:(id)shown {
    if (!_preferences.keyboardAvoidanceEnabled) return;
    [UIView animateWithDuration:0.25 animations:^{
        [PDOverlayShared() layoutPet];
    }];

    BOOL visible = [shown respondsToSelector:@selector(boolValue)] ? [shown boolValue] : NO;
    double target = visible ? 1.0 : 0.0;
    double now = CACurrentMediaTime();
    PDKeyboardAnimation anim = self.keyboardAnimation;
    double dt = anim.sampledAt > 0.0 ? MAX(0.0, now - anim.sampledAt) : (1.0 / 60.0);
    anim.sampledAt = now;
    if (anim.duration <= 0.0) anim.duration = 10.0;
    double k = 1.0 - exp(-dt * (10.0 / anim.duration));
    anim.from.scale += (target - anim.from.scale) * k;
    anim.active = fabs(target - anim.from.scale) > 0.001;
    self.keyboardAnimation = anim;
    [[self pet] setNeedsDisplay];
    [[self pet] setLayoutAnimating:anim.active];
}


#pragma mark - 二进制存取器（逐条 8-16 指令，纯 ivar 读写）
- (void)setWindow:(id)v { _window = v; }
- (void)setRoot:(id)v { _root = v; }
- (void)setPet:(id)v { _pet = v; }
- (void)setPreferences:(id)v { _preferences = v; }
- (void)setAssets:(id)v { _assets = v; }
- (void)setMonitor:(id)v { _monitor = v; }
- (void)setBacklightController:(id)v { _backlightController = v; }
- (void)setOrientationMonitor:(id)v { _orientationMonitor = v; }
- (void)setKeyboardMonitor:(id)v { _keyboardMonitor = v; }
- (void)setStarted:(BOOL)v { _started = v; }
- (void)setPendingEntrance:(BOOL)v { _pendingEntrance = v; }
- (void)setLastPetSize:(double)v { _lastPetSize = v; }
- (void)setLastBottom:(double)v { _lastBottom = v; }
- (void)setLastSafeTop:(double)v { _lastSafeTop = v; }
- (void)setLastAvoidingKeyboard:(BOOL)v { _lastAvoidingKeyboard = v; }
- (void)setLoadedAppearance:(id)v { _loadedAppearance = v; }
- (void)setLastError:(id)v { _lastError = v; }
- (void)setHoverButtons:(id)v { _hoverButtons = v; }
- (void)setHoverActions:(id)v { _hoverActions = v; }
- (void)setAi:(id)v { _ai = v; }
- (void)setChatController:(id)v { _chatController = v; }
- (void)setPreviousKeyWindow:(id)v { _previousKeyWindow = v; }
- (void)setHoverButtonDiameter:(double)v { _hoverButtonDiameter = v; }
- (void)setHoverDismissBlock:(id)v { _hoverDismissBlock = v; }

#pragma mark - 二进制存取器（逐条 8-16 指令，纯 ivar 读写）
- (id)window { return _window; }
- (id)root { return _root; }
- (id)pet { return _pet; }
- (id)preferences { return _preferences; }
- (id)assets { return _assets; }
- (id)monitor { return _monitor; }
- (id)backlightController { return _backlightController; }
- (id)orientationMonitor { return _orientationMonitor; }
- (id)keyboardMonitor { return _keyboardMonitor; }
- (BOOL)started { return _started; }
- (BOOL)pendingEntrance { return _pendingEntrance; }
- (double)lastPetSize { return _lastPetSize; }
- (double)lastBottom { return _lastBottom; }
- (double)lastSafeTop { return _lastSafeTop; }
- (BOOL)lastAvoidingKeyboard { return _lastAvoidingKeyboard; }
- (id)loadedAppearance { return _loadedAppearance; }
- (id)lastError { return _lastError; }
- (id)hoverButtons { return _hoverButtons; }
- (id)hoverActions { return _hoverActions; }
- (id)ai { return _ai; }
- (id)chatController { return _chatController; }
- (double)hoverButtonDiameter { return _hoverButtonDiameter; }
// 0xc81c：`ldr x0, [x0, 0xb0] / ret`，纯 ivar 读。原还原漏了这条 getter，
// 而 0x9260（hideHoverButtons）、0x9d30（petHoverChanged:point:）都要先读它判空，补回。
- (void (^)(void))hoverDismissBlock { return _hoverDismissBlock; }

- (void)setVisibilityPolling:(BOOL)polling {
    NSTimer *monitor = self.monitor;
    if (polling) {
        if (monitor) {
            return;
        }
        self.monitor = [NSTimer scheduledTimerWithTimeInterval:2.0
                                                        target:self
                                                      selector:@selector(updateVisibility)
                                                      userInfo:nil
                                                       repeats:YES];
        self.monitor.tolerance = 0.5;
        return;
    }
    [monitor invalidate];
    self.monitor = nil;
}

- (void)stopKeyboardAnimation {
    PDKeyboardAnimation animation = self.keyboardAnimation;
    animation.active = NO;
    [self setKeyboardAnimation:animation];
    self.pet.layoutAnimating = NO;
}

- (void)reloadPreferences {
    [self.pet cancelInteraction];
    [self.preferences reload];
    [self.ai reloadPreferences];
    if (self.preferences.enabled) {
        [self.chatController reloadPreferences];
        [self applyAppearance];
        [self layoutPet];
    }
    [self updateVisibility];
}

- (void)systemAppearanceDidChange {
    if (!self.pet) {
        return;
    }
    id theme = PDAIPreference(@"Theme", @"auto");
    NSInteger style = 0;
    if ([theme isEqualToString:@"dark"]) {
        style = 2;
    } else if ([theme isEqualToString:@"light"]) {
        style = 1;
    }
    self.root.overrideUserInterfaceStyle = style;
    self.pet.renderer.darkAppearance = (self.root.traitCollection.userInterfaceStyle == 2);
}

- (void)setChatKeyboardFocus:(BOOL)focus {
    /* 幂等：状态没变就什么都不做。
     * 原来 textViewDidBeginEditing 里会再调一次，等于在「刚成为第一响应者」时
     * 切一次 key window —— 输入法会把这次切换当成组合结束，补一个空格，
     * 实机表现就是「打第一个字母自动出空格，从第二个字母才连贯」。 */
    if (focus == (BOOL)[self.window isKeyWindow] && focus == self.window.pdAllowsKey) {
        return;
    }
    if (focus) {
        if (![self.window isKeyWindow]) {
            for (UIWindow *candidate in ((UIWindowScene *)self.window.windowScene).windows) {
                if ([candidate isKeyWindow] && candidate != self.window) {
                    self.previousKeyWindow = candidate;
                    break;
                }
            }
        }
        self.window.pdAllowsKey = YES;
        [self.window makeKeyWindow];
    } else {
        self.window.pdAllowsKey = NO;
        [self.window resignKeyWindow];
        [self.previousKeyWindow makeKeyWindow];
        self.previousKeyWindow = nil;
    }
}

/// IMP 0x84a8（约 1740 条，主体 0x84a8–0x8b48，另含 10 个块体 0x8c08–0x9104）。
/// 懒建聊天面板：已存在则返回 → 锁屏则返回 → 无 root 则返回 →
/// 以宠物气泡锚点构造 PDChatController，装 9 个回调，插进 root 并铺满，
/// 最后把气泡位置回调挂到宠物视图上。
///
/// 块地址 → 目标（逐条核对 bl 前的 x2/x3 装载）：
///   0x8c08 → initWithAnchorPoint:completion:（收尾块）
///   0x8cdc → setKeyboardFocusHandler:        void (^)(BOOL)
///   0x8d2c → setConfirmationShownHandler:    void (^)(NSString *)
///   0x8d98 → setTalkHandler:                 void (^)(void)
///   0x8e50 → setSendHandler:                 void (^)(NSString *, NSArray *)
///   0x8ed8 → setAnswerHandler:               void (^)(NSString *, long long, NSString *, BOOL)
///   0x8f78 → setActionsHandler:              void (^)(NSArray *)
///   0x8fe4 → setBodyBusyProvider:            BOOL (^)(void)
///   0x9034 → setSoundEnabledProvider:        BOOL (^)(void)
///   0x9084 → [pet setBubblePositionHandler:] void (^)(CGPoint)
- (void)ensureChat {
    if (self.chatController) {                          // 0x84b0 ldr [x0,#ivar]; cbnz → 0x84d0 返回
        PDDiag(@"ensureChat: reuse existing");
        return;
    }
    PDDiag(@"ensureChat: creating (root=%@)", self.root ? NSStringFromClass([self.root class]) : @"nil");
    PDRootController *root = self.root;                 // 0x8518 ldr x19
    if (root == nil) {                                  // 0x851c cbz x19, 0x8b24（返回）
        return;
    }

    // 0x8554 bl bubbleAnchorInSuperview → 0x8588 initWithAnchorPoint:completion:
    // 块体 0x8c08：摘掉键盘焦点、卸掉气泡回调、把聊天视图从父控制器与父视图上摘干净。
    PDChatController *chat = [[PDChatController alloc] initWithAnchorPoint:[self.pet bubbleAnchorInSuperview]
                                                                completion:^{
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return;
        }
        [s setChatKeyboardFocus:NO];                    // 0x8c6c
        [[s pet] setBubblePositionHandler:nil];         // 0x8c84 setBubblePositionHandler: x2=0
        [[s chatController] willMoveToParentViewController:nil];   // 0x8c94
        [[[s chatController] view] removeFromSuperview];           // 0x8ca4 / 0x8cb0
        [[s chatController] removeFromParentViewController];       // 0x8cc4
        [s setChatController:nil];                                 // 0x8cd0
    }];
    [self setChatController:chat];                      // 0x85b8

    [chat setKeyboardFocusHandler:^(BOOL focused) {     // 0x8604 块 0x8cdc
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return;
        }
        [s setChatKeyboardFocus:focused];               // 0x8d20
    }];

    [chat setConfirmationShownHandler:^(NSString *confirmation) {   // 0x8648 块 0x8d2c
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return;
        }
        [[s ai] confirmationDidShow:confirmation];      // 0x8d7c / 0x8d8c
    }];

    // 原版 talkHandler 为零参块（0x8688 块 0x8d98；revealNext 里 invoke(block) 无 payload）
    [chat setTalkHandler:^(void) {
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return;
        }
        PDPetView *pet = [s pet];                       // 0x8dbc
        if (pet == nil) {
            return;
        }
        // 0x8de0：motion + ivar 表项(WNMotion.p=+8) + 0x1b0 → p.talkK = 1.0
        [[[[pet renderer] liveRig] motion] setTalkPulse:1.0];
    }];

    // [Chenlin8023] 原版块 0x8e50 为 void (^)(NSString *, NSArray *)：
    // 还原版降级为单参且图片恒 @[]，导致图片到不了模型，此处恢复透传。
    [chat setSendHandler:^(NSString *text, NSArray *images) {
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return;
        }
        /* 发送链第二跳探针：确认 ai 是否装配、文本是否真的到这一层。 */
        PDDiag(@"[send] overlay -> ai=%@ text=%lu images=%lu service=%@",
               [s ai] ? @"ok" : @"nil", (unsigned long)text.length,
               (unsigned long)[images count],
               ([s ai] && [[s ai] service]) ? @"ok" : @"nil");
        [[s ai] sendText:text images:images ?: @[]];    // 0x8f1c（x2=text, x3=images）
    }];

    [chat setAnswerHandler:^(NSString *answer) {
        long long index = 0; NSString *text = answer; BOOL dismissed = NO;   // 0x8708 块 0x8ed8
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return;
        }
        [[s ai] answer:answer index:index text:text dismissed:dismissed];   // 0x8fa4
    }];

    [chat setActionsHandler:^(NSArray *actions) {       // 0x8748 块 0x8f78
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return;
        }
        [[s ai] enqueueActions:actions];                // 0x8fc8
    }];

    [chat setBodyBusyProvider:^BOOL{                    // 0x8794 块 0x8fe4（raw 7f000006d503237f，无捕获以外的引用）
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return NO;
        }
        return [[s ai] bodyBusy];                       // 0x9014
    }];

    [chat setSoundEnabledProvider:^BOOL{                // 0x87e4 块 0x9034
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return NO;
        }
        return [[s ai] effectiveSound];                 // 0x9064
    }];

    /* 回合状态由 ai.turnHandler 统一转发（见 start 里的绑定），这里不再重复接。 */

    [self.pet setBubblePositionHandler:^(CGPoint position) {        // 0x8840 块 0x9084
        PDOverlayController *s = PDOverlayShared();
        if (s == nil) {
            return;
        }
        [[s chatController] updateAnchorPoint:position];            // 0x90d4
    }];

    [root addChildViewController:chat];                 // 0x899c
    chat.view.frame = root.view.bounds;                 // 0x89d4–0x89f4（d8..d11 = root.view.bounds）
    chat.view.autoresizingMask = 18;                    // 0x8a00 w2=0x12 = FlexibleWidth|FlexibleHeight
    [root.view addSubview:chat.view];                   // 0x8a14
    [chat didMoveToParentViewController:root];          // 0x8a24
    PDDiag(@"ensureChat: created OK view=%@ frame=%@",
           [[chat view] class] ? NSStringFromClass([[chat view] class]) : @"nil",
           NSStringFromCGRect([[chat view] frame]));

    // 0x8a34–0x8b44：objc_destroyWeak ×10（9 个块 + init 块）
}

- (void)showChat {
    // build.069：由可见交互触发，不再使用会误报的锁屏门。
    if (!self.root || self.root.presentedViewController) {
        PDDiag(@"showChat SKIP: root=%@ presented=%@", self.root ? NSStringFromClass([self.root class]) : @"nil",
               self.root.presentedViewController ?: @"none");
        return;
    }
    PDDiag(@"showChat: opening chatController=%@", self.chatController ? @"reuse" : @"create");
    [self hideHoverButtons];
    [self ensureChat];

    /* 打开前先把锚点刷新一次，并且用「宠物视图的顶边」而不是角色模型里的 low。
     *
     * 原因（实机 build-48 日志）：
     *   showComposer: bubbles input={{7.67, 59}, …}      ← 首开，y 恰好等于安全区 top
     *   showComposer: bubbles input={{98.6, 763.5}, …}   ← 后来落到宠物身上
     * 59 是 iPhone 的安全区上沿，说明锚点算出来在宠物脚底附近，气泡被
     * MAX(safe.top, …) 顶到了屏幕顶；而落到 763 时又正好压住 735~805 的宠物。
     * 这里直接用宠物 frame 的顶边（同一父视图坐标系）作为气泡底边基准。 */
    if (self.pet && [self.chatController respondsToSelector:@selector(updateAnchorPoint:)]) {
        CGRect petFrame = self.pet.frame;
        CGPoint fresh = CGPointMake(CGRectGetMidX(petFrame),
                                    CGRectGetMinY(petFrame) - 6.0);
        if (isfinite(fresh.x) && isfinite(fresh.y) && fresh.y > 0.0) {
            [self.chatController updateAnchorPoint:fresh];
        }
    }

    [self.chatController showComposer];

    /* 对话框必须真的在层级里、有非零 frame、在最上层。
     * 实机症状「双击/按钮都进 showComposer 但屏幕没东西」只有三种可能：
     *   view 不在 window 里 / frame 是零 / 被别的子视图盖住。
     * 这里逐项兜底并把结果钉进 diag，一次就能区分。 */
    UIView *rootView = [[self root] view];
    UIView *chatView = [[self chatController] view];
    if (chatView && rootView) {
        if (!CGRectEqualToRect(chatView.frame, rootView.bounds)) {
            chatView.frame = rootView.bounds;
        }
        [rootView bringSubviewToFront:chatView];
        [chatView setNeedsLayout];
        [chatView layoutIfNeeded];
        PDInitLog(@"showChat: chatView frame=%@ hidden=%d alpha=%.2f window=%d super=%@",
                  NSStringFromCGRect(chatView.frame), (int)chatView.hidden, (double)chatView.alpha,
                  (int)(chatView.window != nil),
                  NSStringFromClass([chatView.superview class]) ?: @"nil");
        PDInitLog(@"showChat: inputBubble=%@ replyBubble=%@ view.bounds=%@",
                  NSStringFromCGRect([[self.chatController inputBubble] frame]),
                  NSStringFromCGRect([[self.chatController replyBubble] frame]),
                  NSStringFromCGRect(chatView.bounds));
        /* 黑方块归因探针：气泡是否被解除隐藏、底色是否不透明、outline 有没有路径。
         * 三者任一异常都会在屏幕上表现为一块纯色矩形（压在宠物上方）。 */
        PDSpeechBubbleView *rb = (PDSpeechBubbleView *)[self.chatController replyBubble];
        CGColorRef bg = rb ? rb.backgroundColor.CGColor : NULL;
        PDInitLog(@"showChat: replyBubble=%@ hidden=%d alpha=%.2f bgAlpha=%.2f outlinePath=%d",
                  rb ? @"ok" : @"nil", (int)rb.hidden, (double)rb.alpha,
                  bg ? (double)CGColorGetAlpha(bg) : -1.0,
                  (int)(rb.outline.path != NULL));
    } else {
        PDInitLog(@"showChat: chatView=%@ rootView=%@", chatView ? @"ok" : @"nil", rootView ? @"ok" : @"nil");
    }
    PDDiag(@"showChat: showComposer returned (chatController=%@)", self.chatController ?: @"NIL");
}

- (void)showVoiceInput {
    // build.069：由可见交互触发，不再使用会误报的锁屏门。
    if (!self.root || self.root.presentedViewController) {
        return;
    }
    [self hideHoverButtons];
    [self ensureChat];
    [self.chatController startVoiceInput];
}

/// 0x7fc8（404 条）：卸载所有视图与外部引用，回到未启动状态。
- (void)discardAssetViews {
    [self stopKeyboardAnimation];                      // 0x7fe0
    self.pet.paused = YES;                             // 0x7fec setPaused:
    self.window.hidden = YES;                          // 0x8004 setHidden:
    [self.ai setVisible:NO];                           // 0x8014
    [self.pet cancelInteraction];                      // 0x8024
    [self hideHoverButtons];                           // 0x802c
    [self.chatController close];                       // 0x803c  // Inferred: 关闭面板
    [self setChatKeyboardFocus:NO];                    // 0x804c
    [self.ai setMotion:nil];                           // 0x805c
    [[PDSoundPlayer sharedPlayer] setVisible:NO];       // 0x8070
    self.window.rootViewController = nil;               // 0x8088
    [self.pet removeFromSuperview];                     // 0x8098
    self.chatController = nil;                          // 0x80a8
    self.pet = nil;                                     // 0x80b8
    self.root = nil;                                    // 0x80c8
    self.window = nil;                                  // 0x80d8
    self.loadedAppearance = nil;                        // 0x8120
    self.lastSize = CGSizeZero;                         // 0x812c-0x8134（CGSizeZero @0xf8a28）
    self.pendingEntrance = YES;                        // 0x8138-0x8158 尾调用 setPendingEntrance:YES
}

#pragma mark - 素材导入轮询（合并自第一套）

/// 每 3 秒扫一次投递目录。设置面板把 ZIP 拷进 AssetImports 后不会重启
/// SpringBoard，这里检测到新包就解压安装并重载悬浮层，免重启生效。
/// 用 static 标志防止 start 被重复调用时叠加多个轮询。
- (void)pd_startAssetImportPolling {
    static BOOL polling = NO;
    if (polling) return;
    polling = YES;

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        PDOverlayController *s = weakSelf;
        if (!s) {
            polling = NO;
            return;
        }
        if (PDInstallCombinedArchive()) {
            // 重置轮询标志：start 会重新调用本方法，否则第二次导入就没人扫了
            polling = NO;
            dispatch_async(dispatch_get_main_queue(), ^{
                PDOverlayController *strong = weakSelf;
                if (!strong) return;
                [strong discardAssetViews];
                [strong setStarted:NO];
                [strong start];
            });
            return;
        }
        [s pd_startAssetImportPolling];
    });
}


/// Observed @0x7364（46 条）：
/// 取 +[NSThread isMainThread]（0xad320 = selref 0x11f020）；
/// 真 → 尾调用 -updateVisibility（0xb6620）；假 → 组块 dispatch_async 到主队列，
/// 块体（0x7418）为 ldr x0,[x0,0x20]; b updateVisibility，即捕获 self 后调 updateVisibility。
/// 参数 didTransitionToBacklightState / source 在两条路径上均未被读取，按 ABI 保留。
- (void)backlightController:(id)controller
 didTransitionToBacklightState:(long long)state
                     source:(long long)source {
    if ([NSThread isMainThread]) {
        [self updateVisibility];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateVisibility];
    });
}

/// Observed 0x7078（0x2ec 字节）：把「隐藏自身层 → 取景 → 还原」整段包成 block，
/// 主线程直接跑，否则 dispatch_sync 到主队列；结果用 __block 变量带出来。
///   0x7098-0x70d0 栈上 byref（isa=0 / forwarding=&self / flags=0xc2000000 /
///                keep=0x71e0 / destroy=0x71f0），payload 槽在 +0x28
///   0x70d4-0x7114 blockA（isa=__NSConcreteStackBlock / flags=0xc2000000 /
///                invoke=0x71f8 / descriptor=0xf8e40），捕获 self(+0x20)、block(+0x28)、byref(+0x30)
///   0x712c objc_retainBlock；0x7144 tbnz isMainThread → 0x716c 直接调 invoke；
///                否则 0x7154 dispatch_sync(main, blockA)
///   0x716c-0x7180 取 byref payload → objc_retain → objc_autoreleaseReturnValue
/// block 体 0x71f8：preferences.enabled 为假 / isDeviceLocked 为真 / window 为空 → 都不取景；
///   否则 _PDPerformScreenCaptureWithExcludedLayer([window layer], 传入 block)
- (id)performDeviceScreenCapture:(id (^)(void))capture {
    __block id result = nil;

    void (^work)(void) = ^{
        if (![[self preferences] enabled]) {
            return;
        }
        if (PDIsDeviceLocked()) {
            return;
        }
        UIWindow *window = [self window];
        if (window == nil) {
            return;
        }
        result = _PDPerformScreenCaptureWithExcludedLayer([window layer], capture);
    };

    if ([NSThread isMainThread]) {
        work();
    } else {
        dispatch_sync(dispatch_get_main_queue(), work);
    }
    return result;
}

/// 0x90f4（364 条）：造一个圆形悬浮按钮（图标 + 无障碍标签 + 触控回调）。
- (UIButton *)hoverIcon:(NSString *)iconName label:(NSString *)label action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];      // 0x9138 w2=1
    button.layer.borderColor = UIColor.whiteColor.CGColor;               // 0x914c-0x9180
    button.backgroundColor = [UIColor colorWithWhite:0.04 alpha:0.86];   // 0x9194/0x919c @0xc5cf0/@0xc5cf8
    button.accessibilityLabel = label;                                   // 0x91c4
    [button setImage:[UIImage systemImageNamed:iconName] forState:UIControlStateNormal]; // 0x91d8/0x91f4
    button.tintColor = UIColor.whiteColor;                               // 0x91fc/0x9210
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];  // 0x9228 w4=0x40
    return button;                                                       // 0x9230

}


/// 0x9260（364 条）：取消自动收起、拆掉所有悬浮按钮并清空状态。
- (void)hideHoverButtons {
    if (self.hoverDismissBlock) {                                        // 0x9290
        dispatch_block_cancel(self.hoverDismissBlock);                   // 0x92b4
        self.hoverDismissBlock = nil;                                    // 0x92c4
    }
    self.pet.hoverPositionHandler = nil;                                 // 0x92cc-0x92dc
    for (UIButton *button in self.hoverButtons) {                        // 0x92f4 枚举
        [button removeFromSuperview];                                    // 0x9344
    }
    self.hoverButtons = nil;                                             // 0x937c
    self.hoverActions = nil;                                             // 0x9388
    self.hoverButtonDiameter = 0;                                        // 0x938c movi d0,#0
}


#pragma mark - 0x93cc layoutHoverButtonsAt:reach:

/// Observed 0x93cc（0x4cc 字节 / 307 条）：把 hoverButtons 排成「3 个一竖列」的网格，贴到 point 附近。
/// 常量锚点：@0xc5d00 = 0.075（直径比例）、fmov #34.0 @0x94a0、fmov #8.0 @0x94b4、fmov #10.0 @0x9538、
///          fmov #16.0 @0x9640、fmov #0.5 @0x9684、fmov #-0.5 @0x9780。
/// 注意：直径取的是 bounds 的「宽」×0.075（0x9440 d8 = d10 * 0.075，d10 = bounds.size.width）；
///      reach 只参与水平偏移 offset = unit*10 + reach（0x9534-0x9548），不参与直径与半径。
- (void)layoutHoverButtonsAt:(CGPoint)point reach:(double)reach {
    if (self.hoverButtons.count == 0) return;                           // 0x9408-0x9438 count == 0 → 0x9854 直接返回
    CGRect bounds = self.root.view.bounds;                              // 0x9418-0x9434 d13=x d14=y d10=w d15=h
    double diameter = bounds.size.width * 0.075;                        // 0x9440-0x9448 d8 = d10 * [0xc5d00]
    if (!(diameter > 0)) return;                                        // 0x944c-0x9484 fcmp d8,#0.0 + b.ls（含 NaN）
    if (!isfinite(point.x) || !isfinite(point.y)) return;               // 0x9488-0x949c fabs 后与 +inf 比：b.eq（等）+ b.vs（无序/NaN）
    double unit = diameter / 34.0;                                      // 0x9490-0x94a0 d9 = d8 / 34.0
    double radius = unit * 8.0;                                         // 0x94a4-0x94b4 d13 = d9 * 8.0
    NSUInteger rows = MIN(self.hoverButtons.count, 3);                  // 0x94bc-0x94d0 csel ... lo → MIN(count,3)
    NSUInteger cols = (self.hoverButtons.count + 2) / 3;                // 0x94d4-0x9500 umulh 0xaaabaaaaaaaaaaaa + lsr（/3 优化）
    double totalW = cols * diameter + radius * (cols - 1);              // 0x9504-0x9530
    double offset = unit * 10.0 + reach;                                // 0x9534-0x9548 fmov #10.0 + fadd
    double originX;
    if (point.x + offset + totalW > CGRectGetMaxX(bounds) - radius) {   // 0x9560-0x9590 fcmp/fcsel gt
        originX = point.x - offset - totalW;                            // 右边放不下 → 整组翻到左边
    } else {
        originX = point.x + offset;
    }
    CGFloat minX = CGRectGetMinX(bounds), maxX = CGRectGetMaxX(bounds); // 0x9594-0x95a8
    CGFloat minY = CGRectGetMinY(bounds), maxY = CGRectGetMaxY(bounds); // 0x95ac-0x95c4

    [CATransaction begin];                                              // 0x95c8-0x95d8
    [CATransaction setDisableActions:YES];                              // 0x95e0-0x9610

    if (self.hoverButtonDiameter != diameter) {                         // 0x9614-0x961c fcmp d0,d8 + b.eq 跳过
        [self setHoverButtonDiameter:diameter];                         // 0x9628-0x9630
        UIImageSymbolConfiguration *config =                            // 0x9634-0x964c pointSize = unit*16.0，w2 = 4（UIImageSymbolWeightRegular）
            [UIImageSymbolConfiguration configurationWithPointSize:unit * 16.0 weight:4];
        for (UIButton *button in self.hoverButtons) {                   // 0x9664-0x9730 快速枚举
            button.layer.cornerRadius = diameter * 0.5;                 // 0x9684-0x968c fmov #0.5 + fmul
            button.layer.borderWidth = unit * 2.0;                      // 0x9690-0x969c fadd d14,d14,d14
            [button setPreferredSymbolConfiguration:config forImageInState:0]; // 0x96a0-0x96c4（w4 = 0 = UIControlStateNormal）
        }
    }

    double totalH = rows * diameter + radius * (rows - 1);              // 0x9760-0x977c（rows 在 0x9768 重取）
    CGFloat x0 = MIN(maxX - totalW - radius, originX);                  // 0x9788-0x97a8 fminnm
    CGFloat y0 = MIN(maxY - totalH - radius, point.y - totalH * 0.5);   // 0x9780-0x97b0 fmov #-0.5 + fminnm
    x0 = MAX(minX + radius, x0);                                        // 0x97a4-0x97b4 fmaxnm
    y0 = MAX(minY + radius, y0);                                        // 0x97ac-0x97b8 fmaxnm
    double step = diameter + radius;                                    // 0x97bc d13 = d8 + d5

    for (NSUInteger i = 0; i < self.hoverButtons.count; i++) {          // 0x97c0-0x9834 每轮重取 count
        double x = (i / 3) * step + x0;                                 // 0x97c4-0x97d8 umulh 0xaaab… → i/3
        double y = (i % 3) * step + y0;                                 // 0x97dc-0x97e4 sub x8,x8,x8,lsl 2 → i%3
        UIButton *button = self.hoverButtons[i];                        // 0x97fc objectAtIndexedSubscript:
        button.frame = CGRectMake(x, y, diameter, diameter);            // 0x9808-0x9810 setFrame:（d0=x d1=y d2=d3=diameter）
    }

    [CATransaction commit];                                             // 0x9818-0x9844
}
// 一句话：直径 = bounds 宽 × 7.5%，unit = 直径/34，radius = unit×8，按「每列 3 个、列数 ceil(n/3)」排布，
//        整组先在 bounds 内做两次 fminnm/fmaxnm 夹取，再逐颗 setFrame，全程关掉隐式动画。
#pragma mark - 0x9964 hoverPressed:

/// Observed 0x9964（0x3cc 字节 / 243 条）：hover 按钮点击分发。
///   入参 x19 = sender（0x998c objc_retain_x2 后落位）；x20 = self
///   0x99a0 / 0x99ac / 0x99e8 三次取 sender.tag（源写法即三处 `sender.tag` 引用，此处收成一个局部量，语义等价）
- (void)hoverPressed:(id)sender {
    UIButton *btn = [sender isKindOfClass:[UIButton class]] ? (UIButton *)sender : nil;
    NSString *pressedAction = nil;
    if (btn && btn.tag >= 0 && btn.tag < (NSInteger)[self hoverActions].count) {
        pressedAction = [self hoverActions][(NSUInteger)btn.tag];
    }
    PDDiag(@"hover pressed: tag=%ld action=%@", (long)(btn ? btn.tag : -1), pressedAction ?: @"?");
    if ([sender tag] < 0) return;                                        // 0x99a0-0x99b4 bl -tag → tbnz x0,#0x3f
    NSInteger tag = [sender tag];                                        // 0x99ac-0x99b8
    if ((NSUInteger)tag >= self.hoverActions.count) return;              // 0x99bc-0x99e8 b.hs（越界直接退）
    id action = self.hoverActions[tag];                                  // 0x99ec-0x9a10 objectAtIndexedSubscript:

    if ([action isEqual:@"chat"]) {                                      // 0x9a14 -isEqual: → 0x9a18 cbz w0,#0 → 0x9a28（@fb030 'chat'）
        [self showChat];                                                 // 0x9a20 -showChat
        return;                                                          // 0x9a24 b 0x9b94（chat/voice 不走 hideHoverButtons）
    }
    if ([action isEqual:@"voice"]) {                                     // 0x9a34 -isEqual: → 0x9a38 cbz w0,#0 → 0x9a48（@fb010 'voice'）
        [self showVoiceInput];                                           // 0x9a40 -showVoiceInput
        return;                                                          // 0x9a44 b 0x9b94
    }
    if ([action isEqual:@"roam"]) {                                      // 0x9a4c @fb090 'roam'
        // 0x9a58 @10ef48 NSConstantArray = @[@"free", @"calm", @"off"]（3 元，非 4 元）
        NSArray *roams = @[@"free", @"calm", @"off"];                    // 0x9a58-0x9a64
        NSUInteger next = ([roams indexOfObject:self.preferences.roam] + 1) % 3;  // 0x9a68-0x9ac0：+1 后 umulh 0xaaab…/lsr → %3
        PDAIWritePreferences(@{@"Roam": roams[next]});                  // 0x9ac4 @fb110 'Roam' → 0x9ae0 objectAtIndexedSubscript: → 0x9b7c
        [self hideHoverButtons];                                         // 0x9b8c-0x9b90
        return;
    }
    if ([action isEqual:@"sound"]) {                                     // 0x9b00 @fb130 'sound'
        PDAIWritePreferences(@{@"Sound": @(!self.preferences.soundEnabled)});   // 0x9b0c-0x9b38：w2 = soundEnabled ^ 1（numberWithInt:）；@fb150 'Sound'
        [self hideHoverButtons];                                         // 0x9b8c-0x9b90
        return;
    }
    if ([action isEqual:@"theme"]) {                                     // 0x9b40 @fb170 'theme'
        // 0x9b60-0x9bc8：x8 = @fb1d0 'dark'、x9 = @fb1b0 'light'，csel x8,x9,x8,ne → isDarkAppearance 为真取 'light'（写入即反转）
        PDAIWritePreferences(@{@"Theme": self.pet.renderer.isDarkAppearance ? @"light" : @"dark"});   // 0x9b78 @fb190 'Theme' → 0x9bd8
        [self hideHoverButtons];                                         // 0x9b8c-0x9b90
        return;
    }
    if ([action isEqual:@"dress"]) {                                     // 0x9bdc @fb1f0 'dress'
        // 0x9be8 @10ef60 NSConstantArray = @[@"maid", @"cape", @"crew", @"sailor"]（4 元）
        // 【可编辑化改造】原实现把 4 套服装写死在常量数组里，新增服装必须先改二进制。
        // 现在改为向 PDOutfitCatalog 取当前生效目录（model.json 的 models 键 + 磁盘 outfits/），
        // 所以「加一套新衣服」= 加 JSON + 加 PNG，不必再动这里。
        NSArray<NSDictionary *> *catalog = [PDOutfitCatalog catalogForRoot:self.pet.renderer.resourceURL.path
                                                                   scheme:self.preferences.scheme];
        NSString *next = [PDOutfitCatalog outfitAfter:self.preferences.outfit inCatalog:catalog];
        if (!next.length) {
            // 目录读不到时回退到原始 4 套（保持与二进制一致的行为）
            NSArray *fallback = @[@"maid", @"cape", @"crew", @"sailor"];
            NSUInteger idx = [fallback indexOfObject:self.preferences.outfit];
            next = fallback[(idx == NSNotFound ? 0 : (idx + 1) % fallback.count)];
        }
        PDAIWritePreferences(@{@"Outfit": next});                       // 0x9c2c @fb290 'Outfit'
        PDAIWritePreferences(@{@"HairTint": @([[PDHairTint shared] enabled])}); // 换装后发色继续生效
        [self hideHoverButtons];                                         // 0x9b8c-0x9b90
        return;
    }
    if ([action isEqual:@"hair"]) {                                      // 【新增】长发色面板
        [self hideHoverButtons];
        [PDHairTintPanel presentInWindow:self.window];
        return;
    }
    if ([action isEqual:@"hide"]) {                                      // 0x9c4c @fb2b0 'hide'
        // 0x9c58 @110208 静态单键字典 {@"Enabled": @NO}
        //   值槽 @0x10cba8 为 8 字节立即数 0x4008000000000170；同批静态字典里 get-task-allow=…171（真）、
        //   UseLegacyElementType=…170（假）→ …170 即 @NO。Inferred。
        PDAIWritePreferences(@{@"Enabled": @NO});                       // 0x9c58-0x9c60 @fb2d0 'Enabled'
        [self hideHoverButtons];                                         // 0x9b8c-0x9b90
        return;
    }
    [self hideHoverButtons];                                             // 0x9cd4 cbz w0 → 0x9b8c：五个 isEqual: 全不中也要收
}
// 一句话：按 sender.tag 索引 hoverActions 取动作名，五路 isEqual: 分发（chat/voice 转调、roam/sound/theme/dress/hide 写偏好），除前两路外一律 hideHoverButtons 收尾。
#pragma mark - 0x9d30 petHoverChanged:point:

/// Observed 0x9d30（0x660 字节 / 408 条）：宠物 hover 状态切换的总入口。
///   hover=NO → 起 1.5s 延时的「收起块」（0xa224 起）；hover=YES → 现搭按钮组（0x9d6c 起）。
- (void)petHoverChanged:(BOOL)hover point:(CGPoint)point {
    if (!hover) {                                                        // 0x9d68 tbz w2,#0 → 0xa224
        if (self.hoverDismissBlock) {                                    // 0xa22c-0xa23c 先探空
            dispatch_block_cancel(self.hoverDismissBlock);                // 0xa244-0xa254
        }
        dispatch_block_t block = dispatch_block_create(0, ^{             // 0xa2b8-0xa2c0 flags=0；块体 @0xa3cc
            [PDOverlayShared() setHoverDismissBlock:nil];                         // 0xa3ec-0xa3fc
            [PDOverlayShared() hideHoverButtons];                                 // 0xa400-0xa408
        });
        self.hoverDismissBlock = block;                                  // 0xa2d0 setHoverDismissBlock:
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500000000LL),    // 0xa2d8-0xa2e0 w0=0、w1=0x59682f00=1.5e9ns
                       dispatch_get_main_queue(), block);                // 0xa2e4-0xa2f0 __dispatch_main_q
        return;                                                          // 0xa308
    }
    // build.069：可见 hover 命令不依赖私有锁屏探针。
    if (!self.preferences.enabled) return;                               // 0x9d78-0x9d8c -[enabled] → tbz w0,#0 → 0xa340
    if (!self.root) return;                                              // 0x9d90-0x9db0 cbz x20 → 0xa308
    if (self.hoverDismissBlock) {                                        // 0x9db4-0x9dc8
        dispatch_block_cancel(self.hoverDismissBlock);                    // 0x9dd0-0x9de0
        [self setHoverDismissBlock:nil];                                 // 0x9de4-0x9df0（x2 = 0）
    }
    if (self.hoverButtons.count != 0) return;                            // 0x9df4 起：已挂着就不再重建
    // 标签表：7 键（UTF-16 中文，@0xfb3d0 区；flags=0x7d0 → 按 UTF-16LE 解，不是 ASCII）
    NSDictionary *labels = @{                                            // 0x9e14-0x9f40 w4 = 7
        @"chat":  PDLocalizedString(@"打开聊天输入框"),                    // key @0xfb030 → 值 @0xfb3d0
        @"voice": PDLocalizedString(@"语音输入"),                          // key @0xfb010 → 值 @0xfb3f0
        @"roam":  PDLocalizedString(@"切换自主活动"),                      // key @0xfb090 → 值 @0xfb410
        @"theme": PDLocalizedString(@"切换深浅色"),                        // key @0xfb170 → 值 @0xfb430
        @"sound": PDLocalizedString(@"切换声音"),                          // key @0xfb130 → 值 @0xfb450
        @"dress": PDLocalizedString(@"切换服装"),                          // key @0xfb1f0 → 值 @0xfb470
        @"hide":  PDLocalizedString(@"隐藏角色"),                          // key @0xfb2b0 → 值 @0xfb490
        @"hair":  PDLocalizedString(@"发色"),                              // 【新增】长发色面板
    };
    id order = PDAIPreference(@"HoverButtons", @[@"chat", @"voice"]);    // 0x9f68-0x9f78 key @0xfb4b0，默认 @0x10ef78
    if (![order isKindOfClass:[NSArray class]]) {                        // 0x9f84-0x9fac tst w0,#1
        order = @[@"chat", @"voice"];                                    // 兜底 @0x10ef90
    }
    NSMutableArray *buttons = [NSMutableArray array];                    // 0x9fb0-0x9fc8
    NSMutableArray *actions = [NSMutableArray array];                    // 0x9fcc-0x9fd4
    for (NSString *key in order) {                                       // 0x9fd8-0xa158 快速枚举
        if (![key isKindOfClass:[NSString class]]) continue;             // 0xa038-0xa050
        NSString *icon = [@{@"chat": @"bubble.left", @"dress": @"tshirt", // 0xa054-0xa068 图标字典 @0x110230
                            @"hide": @"eye.slash", @"roam": @"figure.walk",  //   （原始指针字 @0x10cba0）
                            @"sound": @"speaker.wave.2",                     //   chat→bubble.left、dress→tshirt、
                            @"theme": @"circle.lefthalf.filled",             //   hide→eye.slash、roam→figure.walk、
                            @"hair": @"paintpalette",                        //   【新增】发色面板图标
                            @"voice": @"mic"} objectForKeyedSubscript:key];  //   sound→speaker.wave.2、
        if (!icon) continue;                                             // 0xa06c-0xa070 cbz x0
        if ([buttons count] > 5) continue;                               // 0xa070-0xa084 cmp x0,#5 + cset hi → 上限 6 颗
        // 注：0xa088-0xa0a0 又把图标重取了一次才喂给 hoverIcon:（源为内联写法），此处复用上面的 icon，行为等价。
        UIButton *button = [self hoverIcon:icon                             // 0xa0c0 直接调用（LTO 内联成 bl）
                                    label:[labels objectForKeyedSubscript:key]   // 0xa0a0-0xa0b0
                                   action:@selector(hoverPressed:)];             // x4/x0 = SELREF
        [button setTag:[buttons count]];                                 // 0xa0d4-0xa0e4 tag 即插入序号
        [buttons addObject:button];                                      // 0xa0e8-0xa0f0
        [actions addObject:key];                                         // 0xa0f4-0xa0fc
        [self.root.view addSubview:button];                              // 0xa100-0xa120
    }
    [self setHoverButtons:buttons];                                      // 0xa15c-0xa164
    [self setHoverActions:actions];                                      // 0xa168-0xa170
    self.pet.hoverPositionHandler = ^(CGPoint point, CGSize reach) {      // 0xa1e8 setHoverPositionHandler:
        [PDOverlayShared() layoutHoverButtonsAt:point reach:reach.width];          // 块体 @0xa41c-0xa458（d2 = size.width）
    };

    // build.102：建完立刻按宠物位置排一次。
    // 原来只等 pet 的 hover 回调，而长按时回调的 point 是 (0,0)，
    // 按钮会堆在屏幕左上角/尺寸 0，看起来就是「什么都没有」或整屏怪相。
    if (self.pet && self.root) {
        CGRect pf = [self.pet convertRect:self.pet.bounds toView:self.root.view];
        CGPoint center = CGPointMake(CGRectGetMidX(pf), CGRectGetMidY(pf));
        if (isfinite(center.x) && isfinite(center.y)) {
            [self layoutHoverButtonsAt:center reach:0];
        }
        PDDiag(@"hover: buttons=%lu actions=%@ center=%@",
               (unsigned long)buttons.count,
               [actions componentsJoinedByString:@","],
               NSStringFromCGPoint(center));
    }
}
// 一句话：锁屏/偏好/root 三道闸放行后，按 HoverButtons 顺序（默认 chat、voice）建最多 6 颗钮、tag 编号、挂到 root.view，并把「跟随位置重排」的弱引用回调装到 pet 上；hover=NO 时改为取消旧块、起 1.5s 延时收起块。
#pragma mark - 0xc3c8 performCommand:

/// Observed 0xc3c8（0x228 字节 / 138 条）：外部命令串的总分发。
- (void)performCommand:(id)command {
    PDDiag(@"performCommand: %@", command);   /* [Chenlin8023] 手势→命令探针 */
    if ([command isEqual:@"dataMaintenance"]) {                          // 0xc3ec-0xc3fc @fb5b0
        // 0xc400-0xc418：CFPreferencesCopyAppValue(CFSTR("DataMaintenanceRequest") @0xfb5d0,
        //                                           CFSTR("com.susudear.petdfyprefs") @0xf9bb8)
        id request = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("DataMaintenanceRequest"),
                                                                    CFSTR("com.susudear.petdfyprefs"));
        [self.ai.service handleDataMaintenanceRequest:request];           // 0xc41c-0xc43c
        return;                                                          // 0xc448
    }
    if (!self.preferences.enabled) return;                               // 0xc44c-0xc460 -[enabled] → cbz w0
    // build.069：命令来自可见宠物；不再让误判的锁屏探针吞掉点击。
    [self updateVisibility];                                             // 0xc474-0xc478
    if (!self.pet) return;                                               // 0xc47c-0xc490 cbz x20
    if ([command isEqual:@"chat"]) {
        [self showChat];
        return;
    }
    if ([command isEqual:@"voice"]) {
        [self showVoiceInput];
        return;
    }
    if ([command isEqual:@"voiceEnd"]) {
        /* 长按松手：结束本轮录音并转写回填输入框。 */
        if ([self.chatController respondsToSelector:@selector(endVoiceInput)]) {
            [self.chatController endVoiceInput];
        }
        return;
    }
    if ([command isEqual:@"menu"]) {
        [self petHoverChanged:YES point:CGPointZero];
        return;
    }
    [self.pet cancelInteraction];                                        // 0xc4b4-0xc4c8 任何非 chat 命令先掐掉当前交互
    WNMotion *motion = self.pet.renderer.liveRig.motion;                 // 0xc4cc-0xc508（renderer→liveRig→motion）
    if ([command isEqual:@"reset"]) {                                    // 0xc50c-0xc51c @fb5f0
        [self.pet.renderer resetLiveWithScheme:self.loadedAppearance     // 0xc520-0xc558（scheme = loadedAppearance）
                                    freeGround:NO];                      //   w3 = 0
        [self setLastSize:CGSizeZero];                                   // 0xc568-0xc578 ldp d0,d1,[_CGSizeZero]
        [self applyAppearance];                                          // 0xc57c-0xc580
        [self layoutPet];                                                // 0xc584-0xc588
        return;                                                          // 0xc58c
    }
    // 逐帧动作：双击 / 脚本命令 "clip" → 按当前运动模式挑一组 WebP 序列播放
    if ([command isKindOfClass:[NSString class]] && [command isEqual:@"clip"]) {
        [self.pet playClipForMode:motion.mode ?: @"idle"];
        return;
    }

    if ([motion doWord:command]) {                                       // 0xc590-0xc59c 其余命令都当「动作词」
        [motion setRoamHoldUntil:motion.roamHoldUntil + 8.0];            // 0xc5a0-0xc5bc fmov d1,#8.0 → fadd → setter
        return;
    }

    // ---- 可编辑化扩展命令（供脚本 / 快捷指令 / 调试面板调用） ---- //
    if ([command isKindOfClass:[NSString class]]) {
        if ([command isEqual:@"hair"]) {                     // 打开长发色面板
            [PDHairTintPanel presentInWindow:self.window];
            return;
        }
        if ([command isEqual:@"layout"]) {                   // 重载 PDLayout.json
            [[PDLayoutConfig shared] reload];
            [self reloadEditableAppearance];
            return;
        }
        if ([command isEqual:@"assets"]) {                   // 清空贴图缓存并重建（改完 PNG 立即看效果）
            [[PDHairTint shared] invalidateCache];
            [self reloadEditableAppearance];
            return;
        }
        if ([command isEqual:@"outfits"]) {                  // 打印一遍可用服装（写进系统日志）
            NSArray *cat = [PDOutfitCatalog catalogForRoot:self.pet.renderer.resourceURL.path
                                                   scheme:self.preferences.scheme];
            NSLog(@"[PetDFY] outfits: %@", cat);
            return;
        }
        if ([command hasPrefix:@"outfit:"]) {                // outfit:crew 直接指定服装
            NSString *target = [command substringFromIndex:@"outfit:".length];
            NSArray *cat = [PDOutfitCatalog catalogForRoot:self.pet.renderer.resourceURL.path
                                                   scheme:self.preferences.scheme];
            BOOL known = NO;
            for (NSDictionary *e in cat) {
                if ([e[@"id"] isEqualToString:target]) { known = YES; break; }
            }
            if (known) {
                PDAIWritePreferences(@{@"Outfit": target});
                _loadedAppearance = nil;
                [self applyAppearance];
            } else {
                NSLog(@"[PetDFY] unknown outfit %@", target);
            }
            return;
        }
    }
}
// 一句话：dataMaintenance 走 CFPreferences 读请求转发给 ai.service；其余命令过偏好/锁屏闸后先 updateVisibility，chat 直转 showChat，reset 重置渲染与尺寸，剩下全部交给 motion doWord: 并把 roam 冻结期推到 now+8s。

@end
