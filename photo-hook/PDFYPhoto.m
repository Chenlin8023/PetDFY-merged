//
//  PDFYPhoto.m — 基于 1.2.1-3 原版二进制的相册选图扩展（hook dylib）
//
//  [2026-11-29 精简] 仅保留图片导入链路；对话记录面板与文件导入已移除
//  （面板透明/触摸穿透问题与 DocumentPicker 禁区见 HANDOFF.md §4，待后续方案重构）。
//
//  链路：📷 按钮（输入框与气泡之间的空隙带）→ PHPicker（免相册权限）
//        → 归一化（最长边 2048 / JPEG 0.85）→ 原版 setImages:+pasteImages:
//        → 原版 service 校验（data ≤6MB + mime）→ base64 随消息发出
//
//  注入过滤：仅 com.apple.springboard。不写死 /var/mobile、/var/jb 路径字面量。
//  目标类/方法运行时存在性检查：原版升级缺失时优雅降级。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>
#import <objc/runtime.h>
#import <objc/message.h>

#pragma mark - 前置声明（与原版 methlist 对应的最小接口）

@interface PDChatController : UIViewController
@property (nonatomic, strong) UIView *inputFrame;
@property (nonatomic, strong) NSMutableArray *images;
/// 布局单位（原版 -[PDChatController unit]，typeEncoding "d16@0:8"）
@property (nonatomic) double unit;
- (void)layoutBubbles;
- (void)pasteImages:(id)images;
@end

#pragma mark - 状态

static IMP orig_layoutBubbles = NULL;
static Class kChatClass = nil;
static const NSInteger kPDPhotoTag = 9527;

@class PDFYPickerDelegate;

static void PDPhotoLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[PDFYPhoto] %@", msg);

    @try {
        static NSString *path = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            path = [[NSHomeDirectory() stringByAppendingPathComponent:@"Media"]
                    stringByAppendingPathComponent:@"PDFYPhoto.log"];
            NSFileManager *fm = [NSFileManager defaultManager];
            if (![fm fileExistsAtPath:path]) {
                [fm createFileAtPath:path contents:nil attributes:nil];
            }
            NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
            if ([attrs[NSFileSize] unsignedLongLongValue] > 256 * 1024) {
                [[NSData data] writeToFile:path atomically:YES];
            }
        });
        if (!path) return;
        NSString *line = [NSString stringWithFormat:@"%.0f %@\n",
                          [[NSDate date] timeIntervalSince1970], msg];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!h) return;
        [h seekToEndOfFile];
        [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [h synchronizeFile];
        [h closeFile];
    } @catch (NSException *e) {
        // 日志失败不影响功能
    }
}

#pragma mark - 提示

static PDFYPickerDelegate *kPickerDelegate = nil;

@interface PDFYPickerDelegate : NSObject <PHPickerViewControllerDelegate>
@property (nonatomic, weak) PDChatController *chat;
- (void)alertOnChat:(PDChatController *)chat title:(NSString *)title message:(NSString *)message;
- (void)alertAcceptImagesRequired:(PDChatController *)chat;
@end

#pragma mark - 归一化

/// 发送前图片归一化：最长边 2048 上限、JPEG 0.85（原版常量）。
/// 原版 service 校验条目结构 {"data": NSData ≤6MB, "mime": @"image/jpeg", width, height}，
/// 相册图（12MP/HEIC）在此统一转为合规 JPEG。
static NSDictionary *PDPhotoNormalizeEntry(UIImage *image) {
    if (!image) return nil;
    CGSize size = image.size;
    CGFloat scale = image.scale ?: 1.0;
    CGFloat pixelWidth = size.width * scale;
    CGFloat pixelHeight = size.height * scale;
    if (pixelWidth <= 0 || pixelHeight <= 0) return nil;
    UIImage *use = image;
    CGFloat longest = MAX(pixelWidth, pixelHeight);
    if (longest > 2048.0) {
        CGFloat ratio = 2048.0 / longest;
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(pixelWidth * ratio,
                                                          pixelHeight * ratio), NO, 1.0);
        [image drawInRect:CGRectMake(0.0, 0.0, pixelWidth * ratio, pixelHeight * ratio)];
        UIImage *scaled = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        if (scaled) use = scaled;
    }
    NSData *jpeg = UIImageJPEGRepresentation(use, 0.85);
    if (!jpeg || jpeg.length == 0 || jpeg.length > 0x600000) {
        PDPhotoLog(@"normalize failed or oversized: %lu bytes", (unsigned long)jpeg.length);
        return nil;
    }
    return @{@"data": jpeg,
             @"mime": @"image/jpeg",
             @"width": @(pixelWidth),
             @"height": @(pixelHeight)};
}

#pragma mark - 选择器委托

@implementation PDFYPickerDelegate

- (void)picker:(PHPickerViewController *)picker
didFinishPicking:(NSArray<PHPickerResult *> *)results {
    PDChatController *chat = self.chat;
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (!chat || results.count == 0) return;

    dispatch_group_t group = dispatch_group_create();
    NSMutableArray<UIImage *> *loaded = [NSMutableArray array];
    for (PHPickerResult *result in results) {
        NSItemProvider *provider = [result itemProvider];
        if (![provider canLoadObjectOfClass:[UIImage class]]) continue;
        dispatch_group_enter(group);
        [provider loadObjectOfClass:[UIImage class]
                  completionHandler:^(__kindof id<NSItemProviderReading> object, NSError *error) {
            (void)error;
            if ([object isKindOfClass:[UIImage class]]) {
                [loaded addObject:object];
            }
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        [self deliverImages:loaded toChat:chat];
    });
}

/// 交给原版链路：条目归一化后 setImages: + pasteImages:（原版自有容器与校验）。
- (void)deliverImages:(NSArray<UIImage *> *)images toChat:(PDChatController *)chat {
    if (images.count == 0) return;
    PDPhotoLog(@"deliver %lu images", (unsigned long)images.count);

    SEL setImages = NSSelectorFromString(@"setImages:");
    SEL pasteImages = NSSelectorFromString(@"pasteImages:");
    SEL refresh = NSSelectorFromString(@"refreshImages");

    if ([chat respondsToSelector:setImages] && [chat respondsToSelector:pasteImages]) {
        NSMutableArray *entries = [NSMutableArray array];
        id existing = nil;
        SEL getImages = NSSelectorFromString(@"images");
        if ([chat respondsToSelector:getImages]) {
            existing = ((id (*)(id, SEL))objc_msgSend)(chat, getImages);
        }
        if ([existing isKindOfClass:[NSArray class]]) {
            [entries addObjectsFromArray:(NSArray *)existing];
        }
        for (UIImage *image in images) {
            if (entries.count >= 4) break;
            NSDictionary *entry = PDPhotoNormalizeEntry(image);
            if (entry) {
                PDPhotoLog(@"entry: %lu bytes, %@x%@",
                           (unsigned long)[entry[@"data"] length],
                           entry[@"width"], entry[@"height"]);
                [entries addObject:entry];
            }
        }
        if (entries.count == 0) {
            [self alertOnChat:chat title:@"无法添加图片" message:@"图片解码失败。"];
            return;
        }
        if (entries.count >= 4) {
            [self alertOnChat:chat title:@"已达上限"
                     message:@"每条消息最多 4 张图片，先发送已选的图片再继续添加。"];
        }
        ((void (*)(id, SEL, id))objc_msgSend)(chat, setImages, entries);
        ((void (*)(id, SEL, id))objc_msgSend)(chat, pasteImages, nil);
        if ([chat respondsToSelector:refresh]) {
            ((void (*)(id, SEL))objc_msgSend)(chat, refresh);
        }
        PDPhotoLog(@"delivered %lu normalized entries", (unsigned long)entries.count);
        return;
    }

    // 回退：剪贴板图片 + 原版 composer paste:（原版 paste: 走 imagePasteHandler）
    UIPasteboard *pb = [UIPasteboard generalPasteboard];
    [pb setImages:images];
    PDPhotoLog(@"delivered via pasteboard fallback");
    SEL composerSel = NSSelectorFromString(@"composer");
    if ([chat respondsToSelector:composerSel]) {
        id composer = ((id (*)(id, SEL))objc_msgSend)(chat, composerSel);
        SEL paste = NSSelectorFromString(@"paste:");
        if (composer && [composer respondsToSelector:paste]) {
            ((void (*)(id, SEL, id))objc_msgSend)(composer, paste, nil);
        }
    }
}

#pragma mark 提示

- (void)alertOnChat:(PDChatController *)chat title:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [chat presentViewController:alert animated:YES completion:nil];
}

- (void)alertAcceptImagesRequired:(PDChatController *)chat {
    [self alertOnChat:chat
                title:@"需要开启「接受图片」"
              message:@"相册选图会把图片随消息发给 AI，需先在 供应商设置 中开启「接受图片」，且模型需支持视觉输入。"];
}

@end

#pragma mark - 选图

static void PDFYPhotoOpenPicker(PDChatController *chat) {
    // 图片开关前置检查：AIAcceptImages 关闭时给说明，不静默
    Boolean ok = false;
    Boolean v = CFPreferencesGetAppBooleanValue(CFSTR("AIAcceptImages"),
                                                CFSTR("com.susudear.petdfyprefs"), &ok);
    if (ok && !v) {
        if (kPickerDelegate) [kPickerDelegate alertAcceptImagesRequired:chat];
        PDPhotoLog(@"picker blocked: AIAcceptImages off");
        return;
    }
    if (@available(iOS 14.0, *)) {
        NSUInteger remaining = 4 - [[[chat images] copy] count];
        if (remaining == 0) {
            if (kPickerDelegate) {
                [kPickerDelegate alertOnChat:chat title:@"已达上限"
                                     message:@"每条消息最多 4 张图片，先发送已选的图片再继续添加。"];
            }
            return;
        }
        PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
        [config setFilter:[PHPickerFilter imagesFilter]];
        [config setSelectionLimit:(NSInteger)remaining];
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
        if (!kPickerDelegate) kPickerDelegate = [[PDFYPickerDelegate alloc] init];
        kPickerDelegate.chat = chat;
        [picker setDelegate:kPickerDelegate];
        [chat presentViewController:picker animated:YES completion:nil];
        PDPhotoLog(@"picker presented");
    }
}

#pragma mark - 按钮动作

static void PDFYPhotoButtonTapped(UIButton *button) {
    @try {
        id responder = [button nextResponder];
        while (responder && ![responder isKindOfClass:kChatClass]) {
            responder = [responder nextResponder];
        }
        if (!responder) {
            PDPhotoLog(@"tap: chat controller not found");
            return;
        }
        PDPhotoLog(@"tap: opening picker");
        PDFYPhotoOpenPicker((PDChatController *)responder);
    } @catch (NSException *e) {
        PDPhotoLog(@"tap exception: %@", e.reason);
    }
}

static void PDFYPhotoButtonImp(UIButton *self, SEL _cmd) {
    PDFYPhotoButtonTapped(self);
}

#pragma mark - hook

static void hooked_layoutBubbles(PDChatController *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_layoutBubbles)(self, _cmd);

    static BOOL loggedActive = NO;
    if (!loggedActive) {
        loggedActive = YES;
        PDPhotoLog(@"layout hook active (orig=%p)", orig_layoutBubbles);
    }

    @try {
        UIView *bubble = [[self inputFrame] superview];
        if (!bubble) return;

        UIButton *btn = (UIButton *)[bubble viewWithTag:kPDPhotoTag];
        if (!btn) {
            btn = [UIButton buttonWithType:UIButtonTypeSystem];
            [btn setTitle:@"📷" forState:UIControlStateNormal];
            [btn setTag:kPDPhotoTag];
            [btn setAccessibilityLabel:@"从相册选择图片"];
            [btn addTarget:btn
                    action:@selector(PDFYPhotoButtonTapped:)
          forControlEvents:UIControlEventTouchUpInside];
            [bubble addSubview:btn];
            PDPhotoLog(@"photo button created");
        }

        /* 位置：内层输入框 ↔ 外层气泡之间的空隙带（inputFrame 底边以下）。
           该带在原版布局中恒为 22.5u，任何气泡尺寸下不与输入框重叠。 */
        double unit = [self unit] > 0 ? [self unit] : 1.0;
        CGRect frameRect = [[self inputFrame] frame];
        CGFloat bandY = CGRectGetMaxY(frameRect);
        CGFloat bandH = 18.0 * unit;
        [btn setFrame:CGRectMake(18.0 * unit, bandY, bandH, bandH)];
    } @catch (NSException *e) {
        PDPhotoLog(@"layout hook exception: %@", e.reason);
    }
}

#pragma mark - 构造

__attribute__((constructor))
static void PDFYPhotoInit(void) {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            @try {
                kChatClass = objc_getClass("PDChatController");
                if (!kChatClass) {
                    PDPhotoLog(@"PDChatController not found; idle");
                    return;
                }
                SEL layoutSel = NSSelectorFromString(@"layoutBubbles");
                Method m = class_getInstanceMethod(kChatClass, layoutSel);
                if (!m) {
                    PDPhotoLog(@"layoutBubbles not found; photo button disabled");
                    return;
                }
                orig_layoutBubbles = method_setImplementation(m, (IMP)hooked_layoutBubbles);

                class_addMethod([UIButton class],
                                NSSelectorFromString(@"PDFYPhotoButtonTapped:"),
                                (IMP)PDFYPhotoButtonImp, "v@:@");
                PDPhotoLog(@"constructor done (layout hook installed)");
            } @catch (NSException *e) {
                PDPhotoLog(@"constructor exception: %@", e.reason);
            }
        });
    }
}
