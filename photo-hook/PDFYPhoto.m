//
//  PDFYPhoto.m — 基于 1.2.1-3 原版二进制的相册选图扩展（hook dylib）
//
//  设计原则：原版 PetDFY.dylib 一字节不动；本 dylib 只做三件事
//    1. 在聊天输入气泡顶部左侧加一个 📷 按钮（closeButton 顶右的镜像位）
//    2. 点按钮弹 PHPickerViewController（进程外选择器，不申请相册权限）
//    3. 选完的图交给原版自己的图片链路（setImages: + pasteImages:，
//       均为原版 PDChatController 已有方法，运行时防御式检查后才调用）
//
//  注入过滤：仅 com.apple.springboard（见 photo-hook/PDFYPhoto.plist）。
//  不写死 /var/mobile、/var/jb 等路径字面量（RootHide 转换器会改写二进制路径）。
//  目标类/方法全部存在性检查：原版升级导致选择器缺失时优雅降级。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>
#import <objc/runtime.h>
#import <objc/message.h>

#pragma mark - 前置声明（与原版 methlist 对应的最小接口）

@interface PDChatController : UIViewController
@property (nonatomic, strong) UIView *inputFrame;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UIView *imageTray;
@property (nonatomic, strong) NSMutableArray *images;
@property (nonatomic) double unit;
- (void)layoutBubbles;
- (void)pasteImages:(id)images;
@end

#pragma mark - 状态

static IMP orig_layoutBubbles = NULL;
static Class kChatClass = nil;
static NSString * const kPDPhotoButtonTagKey = @"PDFYPhotoButton";

static const NSInteger kPDPhotoTag = 9527;

static void PDPhotoLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[PDFYPhoto] %@", msg);
}

#pragma mark - 选择器回调

@interface PDFYPickerDelegate : NSObject <PHPickerViewControllerDelegate>
@property (nonatomic, weak) PDChatController *chat;
@end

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

/// 交给原版链路：优先 setImages: + pasteImages:（原版自有容器与归一化），
/// 不可用时回退"写入剪贴板 + 原版 composer paste:"（原版 paste: 走 imagePasteHandler）。
- (void)deliverImages:(NSArray<UIImage *> *)images toChat:(PDChatController *)chat {
    if (images.count == 0) return;
    PDPhotoLog(@"deliver %lu images", (unsigned long)images.count);

    SEL setImages = NSSelectorFromString(@"setImages:");
    SEL pasteImages = NSSelectorFromString(@"pasteImages:");
    SEL refresh = NSSelectorFromString(@"refreshImages");

    if ([chat respondsToSelector:setImages] && [chat respondsToSelector:pasteImages]) {
        NSMutableArray *entries = [NSMutableArray array];
        for (UIImage *image in images) {
            [entries addObject:@{ @"image": image }];
        }
        ((void (*)(id, SEL, id))objc_msgSend)(chat, setImages, entries);
        ((void (*)(id, SEL, id))objc_msgSend)(chat, pasteImages, nil);
        if ([chat respondsToSelector:refresh]) {
            ((void (*)(id, SEL))objc_msgSend)(chat, refresh);
        }
        PDPhotoLog(@"delivered via setImages:+pasteImages:");
        return;
    }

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

@end

static PDFYPickerDelegate *kPickerDelegate = nil;

#pragma mark - 按钮动作

static void PDFYPhotoOpenPicker(PDChatController *chat) {
    if (@available(iOS 14.0, *)) {
        PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
        [config setFilter:[PHPickerFilter imagesFilter]];
        [config setSelectionLimit:4];
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
        if (!kPickerDelegate) kPickerDelegate = [[PDFYPickerDelegate alloc] init];
        kPickerDelegate.chat = chat;
        [picker setDelegate:kPickerDelegate];
        [chat presentViewController:picker animated:YES completion:nil];
        PDPhotoLog(@"picker presented");
    }
}

static void PDFYPhotoButtonTapped(UIButton *button) {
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
}

#pragma mark - hook

static void hooked_layoutBubbles(PDChatController *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_layoutBubbles)(self, _cmd);

    @try {
        UIView *bubble = [[self inputFrame] superview];
        if (!bubble) return;

        UIButton *btn = (UIButton *)[bubble viewWithTag:kPDPhotoTag];
        if (!btn) {
            btn = [UIButton buttonWithType:UIButtonTypeSystem];
            [btn setTitle:@"📷" forState:UIControlStateNormal];
            [btn setTag:kPDPhotoTag];
            [btn setAccessibilityLabel:@"从相册选择图片"];
            // 点击指向动态注册在 UIButton 上的 PDFYPhotoButtonTapped:（见构造函数）
            [btn addTarget:btn
                    action:@selector(PDFYPhotoButtonTapped:)
          forControlEvents:UIControlEventTouchUpInside];
            [bubble addSubview:btn];
            PDPhotoLog(@"photo button created");
        }

        double unit = [self unit] > 0 ? [self unit] : 1.0;
        [btn setFrame:CGRectMake(6.0 * unit, 5.0 * unit, 24.0 * unit, 24.0 * unit)];
    } @catch (NSException *e) {
        PDPhotoLog(@"layout hook exception: %@", e.reason);
    }
}

// 点击桥接：UIButton 不能直接 target 一个 C 函数，用 block 关联对象 + 
// UIControl 事件无法直调 block —— 改用 runtime 动态实现：
// 给按钮实例加一个 method（imp 指向 C 函数），addTarget 指向它。
static void PDFYPhotoButtonImp(UIButton *self, SEL _cmd) {
    PDFYPhotoButtonTapped(self);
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

                // 为按钮实例注册动态方法：PDFYPhotoButtonTapped:
                // （所有 UIButton 实例共用，tag 区分；对其他按钮无副作用，
                //  因为只有我们 addTarget 到这个 SEL）
                class_addMethod([UIButton class],
                                NSSelectorFromString(@"PDFYPhotoButtonTapped:"),
                                (IMP)PDFYPhotoButtonImp, "v@:@");
                PDPhotoLog(@"constructor done (hook installed)");
            } @catch (NSException *e) {
                PDPhotoLog(@"constructor exception: %@", e.reason);
            }
        });
    }
}
