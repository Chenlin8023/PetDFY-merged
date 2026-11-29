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

/// 日志：syslog（NSLog，前缀 [PDFYPhoto]）+ 落盘 Media/PDFYPhoto.log。
/// 路径经 NSHomeDirectory() 运行时拼接（SpringBoard home=/var/mobile），
/// 不写硬编码路径字面量。超过 256KB 自动清空（与还原线 PDDiagLog 同策略）。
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

#pragma mark - 选择器回调

@interface PDFYPickerDelegate : NSObject <PHPickerViewControllerDelegate>
@property (nonatomic, weak) PDChatController *chat;
@end

/* [Chenlin8023] 记忆工作区根：运行时沿 sharedController→ai→service→memory→root 取，
   任一环节缺失返回 nil（原版类元数据与还原头一致，选择器全部存在）。 */
static NSString *PDFYPhotoWorkspaceRoot(void) {
    @try {
        Class overlayCls = NSClassFromString(@"PDOverlayController");
        SEL shared = NSSelectorFromString(@"sharedController");
        if (!overlayCls || ![overlayCls respondsToSelector:shared]) return nil;
        id overlay = ((id (*)(id, SEL))objc_msgSend)(overlayCls, shared);
        if (!overlay) return nil;
        id ai = [overlay valueForKey:@"ai"];
        id svc = [ai respondsToSelector:NSSelectorFromString(@"service")]
                 ? ((id (*)(id, SEL))objc_msgSend)(ai, NSSelectorFromString(@"service")) : nil;
        if (!svc) return nil;
        id memory = [svc respondsToSelector:NSSelectorFromString(@"memory")]
                    ? ((id (*)(id, SEL))objc_msgSend)(svc, NSSelectorFromString(@"memory")) : nil;
        if (!memory) return nil;
        id root = [memory respondsToSelector:NSSelectorFromString(@"root")]
                  ? ((id (*)(id, SEL))objc_msgSend)(memory, NSSelectorFromString(@"root")) : nil;
        if ([root isKindOfClass:[NSString class]] && [(NSString *)root length] > 0) return root;
    } @catch (NSException *e) {
        PDPhotoLog(@"workspace root exception: %@", e.reason);
    }
    return nil;
}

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

/// 归一化为原版 service 期望的条目结构：
///   {"data": JPEG NSData, "mime": @"image/jpeg", "width": px, "height": px}
/// 原版校验（PDChatService）：data ≤ 6 MB 且 mime ∈ {png,jpeg,gif,webp}，≤4 张/条。
/// 相册图多为 12MP 级：先按最长边 2048 重绘（顺带 EXIF 方向正立化），JPEG 0.85。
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

/// 交给原版链路：条目按原版结构归一化后 setImages: + pasteImages:。
- (void)deliverImages:(NSArray<UIImage *> *)images toChat:(PDChatController *)chat {
    if (images.count == 0) return;
    PDPhotoLog(@"deliver %lu images", (unsigned long)images.count);

    SEL setImages = NSSelectorFromString(@"setImages:");
    SEL pasteImages = NSSelectorFromString(@"pasteImages:");
    SEL refresh = NSSelectorFromString(@"refreshImages");

    if ([chat respondsToSelector:setImages] && [chat respondsToSelector:pasteImages]) {
        NSMutableArray *entries = [NSMutableArray array];
        // 已有待发图片则累加（原版行为），上限 4 张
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
            [self alertOnChat:chat title:@"已达上限" message:@"每条消息最多 4 张图片，先发送已选的图片再继续添加。"];
        }
        ((void (*)(id, SEL, id))objc_msgSend)(chat, setImages, entries);
        ((void (*)(id, SEL, id))objc_msgSend)(chat, pasteImages, nil);
        if ([chat respondsToSelector:refresh]) {
            ((void (*)(id, SEL))objc_msgSend)(chat, refresh);
        }
        PDPhotoLog(@"delivered %lu normalized entries", (unsigned long)entries.count);
        return;
    }

    // 回退：剪贴板 + 原版 composer paste:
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

#pragma mark 文件导入（对齐 dsh-go：同名自动改名，落工作区 imports/）

- (void)deliverFileURLs:(NSArray<NSURL *> *)urls toChat:(PDChatController *)chat {
    if (!chat || urls.count == 0) {
        if (chat) {
            [self alertOnChat:chat title:@"剪贴板里没有文件"
                     message:@"先在「文件」App 长按文件点「拷贝」，再回到这里选导入。"];
        }
        return;
    }
    NSString *root = PDFYPhotoWorkspaceRoot();
    if (!root) {
        [self alertOnChat:chat title:@"无法导入" message:@"未找到记忆工作区。"];
        return;
    }
    NSString *dir = [root stringByAppendingPathComponent:@"imports"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableString *note = [NSMutableString string];
    NSUInteger copied = 0;
    for (NSURL *url in urls) {
        NSString *base = [url lastPathComponent];
        NSString *target = [dir stringByAppendingPathComponent:base];
        NSString *stem = [base stringByDeletingPathExtension];
        NSString *ext = [base pathExtension];
        int n = 1;
        while ([fm fileExistsAtPath:target]) {   // 同名自动改名（不覆盖）
            target = [dir stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"%@-%d.%@", stem, n++, ext]];
        }
        NSError *e = nil;
        if ([fm copyItemAtPath:[url path] toPath:target error:&e]) {
            NSString *sep = [NSString stringWithFormat:@"%c", 10];   /* LF，避免转义层问题 */
            [note appendFormat:@"%@[已导入文件到工作区: imports/%@，可用 read_file 读取]",
             note.length ? sep : @"", [target lastPathComponent]];
            copied++;
            PDPhotoLog(@"imported: %@", [target lastPathComponent]);
        } else {
            PDPhotoLog(@"copy failed %@: %@", base, e);
        }
    }
    PDPhotoLog(@"imported %lu files into imports/", (unsigned long)copied);
    if (!copied) return;
    // 说明追加进输入框（用户可编辑/删除后发送，AI 用 read_file 读取）
    SEL composerSel = NSSelectorFromString(@"composer");
    if ([chat respondsToSelector:composerSel]) {
        id composer = ((id (*)(id, SEL))objc_msgSend)(chat, composerSel);
        SEL textSel = NSSelectorFromString(@"text");
        SEL setTextSel = NSSelectorFromString(@"setText:");
        if ([composer respondsToSelector:textSel] && [composer respondsToSelector:setTextSel]) {
            NSString *cur = ((NSString *(*)(id, SEL))objc_msgSend)(composer, textSel) ?: @"";
            NSString *joined = cur.length ? [cur stringByAppendingString:note] : [note copy];
            ((void (*)(id, SEL, id))objc_msgSend)(composer, setTextSel, joined);
        }
    }
}

#pragma mark - 提示

- (void)alertOnChat:(PDChatController *)chat title:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [chat presentViewController:alert animated:YES completion:nil];
}

/// 图片开关关闭时的说明（相册功能需在「接受图片」开启下可用）。
- (void)alertAcceptImagesRequired:(PDChatController *)chat {
    [self alertOnChat:chat
                title:@"需要开启「接受图片」"
              message:@"相册选图会把图片随消息发给 AI，需先在 供应商设置 中开启「接受图片」，且模型需支持视觉输入。"];
}

@end

static PDFYPickerDelegate *kPickerDelegate = nil;

#pragma mark - 按钮动作

static void PDFYPhotoOpenPicker(PDChatController *chat) {
    // [Chenlin8023] 图片开关前置检查：AIAcceptImages 关闭时给说明，不静默
    CFStringRef domain = CFSTR("com.susudear.petdfyprefs");
    Boolean ok = false;
    Boolean v = CFPreferencesGetAppBooleanValue(CFSTR("AIAcceptImages"), domain, &ok);
    BOOL accept = ok ? (v ? YES : NO) : NO;
    if (!accept) {
        if (kPickerDelegate) {
            [kPickerDelegate alertAcceptImagesRequired:chat];
        }
        PDPhotoLog(@"picker blocked: AIAcceptImages off");
        return;
    }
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


/* [Chenlin8023] 📷 点开 = 三项菜单：相册选图 / 导入文件 / 取消（对齐 dsh-go 附件入口模式） */
static void PDFYPhotoImportFilesFromPasteboard(PDChatController *chat);
static void PDFYPhotoOpenImportsDir(PDChatController *chat, NSString *root);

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
    PDChatController *chat = (PDChatController *)responder;
    PDPhotoLog(@"tap: menu");

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"添加内容"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"相册选图" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        PDFYPhotoOpenPicker(chat);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"从剪贴板导入文件" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        PDFYPhotoImportFilesFromPasteboard(chat);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"打开导入目录" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        NSString *root = PDFYPhotoWorkspaceRoot();
        if (!root) {
            if (kPickerDelegate) [kPickerDelegate alertOnChat:chat title:@"无法导入" message:@"未找到记忆工作区。"];
            return;
        }
        PDFYPhotoOpenImportsDir(chat, root);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [chat presentViewController:sheet animated:YES completion:nil];
    } @catch (NSException *e) {
        PDPhotoLog(@"menu exception: %@", e.reason);
    }
}

/* [Chenlin8023] 文件导入：从剪贴板取 public.file-url（「文件」App 里对文件点「拷贝」）。
   不用 UIDocumentPickerViewController —— 它是远程视图控制器，SpringBoard 进程内
   initForOpeningContentTypes 会 forwarding 进不可用方法直接 safe mode（实测 .ips 确证）。 */
static void PDFYPhotoImportFilesFromPasteboard(PDChatController *chat) {
    NSString *root = PDFYPhotoWorkspaceRoot();
    if (!root) {
        if (kPickerDelegate) {
            [kPickerDelegate alertOnChat:chat title:@"无法导入" message:@"未找到记忆工作区。"];
        }
        return;
    }
    UIPasteboard *pb = [UIPasteboard generalPasteboard];
    NSMutableArray<NSItemProvider *> *providers = [NSMutableArray array];
    for (NSItemProvider *provider in pb.itemProviders) {
        if ([provider hasItemConformingToTypeIdentifier:@"public.file-url"]) {
            [providers addObject:provider];
        }
    }
    if (providers.count == 0) {
        [kPickerDelegate alertOnChat:chat title:@"剪贴板里没有文件"
                             message:@"先在「文件」App 长按文件点「拷贝」，再回到这里选导入。"];
        PDPhotoLog(@"pasteboard import: no file-url items");
        return;
    }
    dispatch_group_t group = dispatch_group_create();
    NSMutableArray<NSURL *> *fileURLs = [NSMutableArray array];
    for (NSItemProvider *provider in providers) {
        dispatch_group_enter(group);
        [provider loadItemForTypeIdentifier:@"public.file-url" options:nil
                          completionHandler:^(id item, NSError *error) {
            (void)error;
            NSURL *url = nil;
            if ([item isKindOfClass:[NSURL class]]) {
                url = item;
            } else if ([item isKindOfClass:[NSData class]]) {
                url = [NSURL URLWithDataRepresentation:item relativeToURL:nil];
            }
            if (url.isFileURL
                && [[NSFileManager defaultManager] fileExistsAtPath:[url path]]) {
                [fileURLs addObject:url];
            }
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        [kPickerDelegate deliverFileURLs:fileURLs toChat:chat];
    });
}


#pragma mark - [Chenlin8023] 对话记录面板（内建，解决"翻记录不方便/看不出思考中"）

static NSString *PDFYPhotoServiceBusy(void) {
    @try {
        Class overlayCls = NSClassFromString(@"PDOverlayController");
        SEL shared = NSSelectorFromString(@"sharedController");
        if (!overlayCls || ![overlayCls respondsToSelector:shared]) return @"?";
        id overlay = ((id (*)(id, SEL))objc_msgSend)(overlayCls, shared);
        id ai = [overlay valueForKey:@"ai"];
        id svc = [ai respondsToSelector:NSSelectorFromString(@"service")]
                 ? ((id (*)(id, SEL))objc_msgSend)(ai, NSSelectorFromString(@"service")) : nil;
        if (!svc) return @"?";
        id busy = [svc valueForKey:@"busy"];
        if ([busy isKindOfClass:[NSNumber class]] && [busy boolValue]) return @"思考中…";
        return @"空闲";
    } @catch (NSException *e) {
        return @"?";
    }
}

static NSArray *PDFYPhotoServiceHistory(void) {
    @try {
        Class overlayCls = NSClassFromString(@"PDOverlayController");
        SEL shared = NSSelectorFromString(@"sharedController");
        if (!overlayCls || ![overlayCls respondsToSelector:shared]) return nil;
        id overlay = ((id (*)(id, SEL))objc_msgSend)(overlayCls, shared);
        id ai = [overlay valueForKey:@"ai"];
        id svc = [ai respondsToSelector:NSSelectorFromString(@"service")]
                 ? ((id (*)(id, SEL))objc_msgSend)(ai, NSSelectorFromString(@"service")) : nil;
        if (!svc) return nil;
        id history = [svc respondsToSelector:NSSelectorFromString(@"mutableHistory")]
                     ? ((id (*)(id, SEL))objc_msgSend)(svc, NSSelectorFromString(@"mutableHistory")) : nil;
        if ([history isKindOfClass:[NSArray class]]) return history;
    } @catch (NSException *e) {
        PDPhotoLog(@"history fetch exception: %@", e.reason);
    }
    return nil;
}

@interface PDFYHistoryViewController : UITableViewController
@property (nonatomic, strong) NSMutableArray<NSString *> *rowTexts;
@property (nonatomic, strong) NSTimer *refreshTimer;
@end

@implementation PDFYHistoryViewController
- (instancetype)initWithStyle:(UITableViewStyle)style {
    self = [super initWithStyle:style];
    if (self) _rowTexts = [NSMutableArray array];
    return self;
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // 状态行 2 秒自刷（busy 可见）
    __weak typeof(self) w = self;
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(__unused NSTimer *t) {
        [w reloadData];
    }];
}
- (void)viewDidDisappear:(BOOL)animated {
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
    [super viewDidDisappear:animated];
}

- (void)reloadData {
    NSMutableArray *rows = [NSMutableArray array];
    NSArray *history = PDFYPhotoServiceHistory();
    for (id item in history) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSString *role = [item objectForKeyedSubscript:@"role"] ?: @"?";
        id content = [item objectForKeyedSubscript:@"text"]
                     ?: [item objectForKeyedSubscript:@"content"];
        if (![content isKindOfClass:[NSString class]]) content = [content description] ?: @"";
        NSString *text = content;
        if ([text length] > 400) text = [[text substringToIndex:400] stringByAppendingString:@"…"];
        NSString *tag = [role isEqualToString:@"user"] ? @"🧑" : @"🐟";
        [rows addObject:[NSString stringWithFormat:@"%@ %@", tag, text]];
    }
    self.rowTexts = rows;
    [self.tableView reloadData];
    if ([rows count]) {
        NSIndexPath *last = [NSIndexPath indexPathForRow:([rows count] - 1) inSection:0];
        [self.tableView scrollToRowAtIndexPath:last
                              atScrollPosition:UITableViewScrollPositionBottom animated:NO];
    }
}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self.rowTexts count];
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    static NSString *ident = @"PDFYHistCell";
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:ident];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                             reuseIdentifier:ident];
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.font = [UIFont systemFontOfSize:13];
    cell.textLabel.text = [self.rowTexts objectAtIndexedSubscript:(NSUInteger)ip.row];
    return cell;
}
@end

/* 记录面板入口：内嵌在 PDFYPhoto.m 里的轻量列表，顶部常驻"思考中/空闲"状态 */
static void PDFYPhotoOpenHistory(void) {
    @try {
        PDFYHistoryViewController *vc = [[PDFYHistoryViewController alloc] initWithStyle:UITableViewStylePlain];
        [vc setTitle:@"对话记录"];
        UIBarButtonItem *refresh = [[UIBarButtonItem alloc] initWithTitle:@"刷新"
            style:UIBarButtonItemStylePlain target:vc action:NSSelectorFromString(@"reloadData")];
        UIBarButtonItem *busy = [[UIBarButtonItem alloc] initWithTitle:PDFYPhotoServiceBusy()
            style:UIBarButtonItemStylePlain target:nil action:NULL];
        [vc navigationItem].rightBarButtonItem = refresh;
        [vc navigationItem].leftBarButtonItem = busy;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        // 从聊天控制器present（沿响应链找）
        Class overlayCls = NSClassFromString(@"PDOverlayController");
        SEL shared = NSSelectorFromString(@"sharedController");
        id overlay = ([overlayCls respondsToSelector:shared])
                     ? ((id (*)(id, SEL))objc_msgSend)(overlayCls, shared) : nil;
        id chat = [overlay valueForKey:@"chatController"];
        if ([chat isKindOfClass:NSClassFromString(@"PDChatController")]) {
            [chat presentViewController:nav animated:YES completion:^{
                // 状态行 1 秒自刷（busy 变化可见）
                dispatch_async(dispatch_get_main_queue(), ^{
                    // viewDidLoad 后持续刷新由用户点"刷新"驱动 + viewWillAppear
                });
            }];
            PDPhotoLog(@"history panel opened");
        } else {
            PDPhotoLog(@"history: chat controller unavailable");
        }
    } @catch (NSException *e) {
        PDPhotoLog(@"history open exception: %@", e.reason);
    }
}

/* 气泡常驻：scheduleDismiss 延长（原版按剩余字数/speed 自动关聊天面板） */
static IMP orig_scheduleDismiss = NULL;

static void hooked_scheduleDismiss(id self, SEL _cmd) {
    ((void (*)(id, SEL))orig_scheduleDismiss)(self, _cmd);
    @try {
        id timer = [self valueForKey:@"dismissTimer"];
        if ([timer isKindOfClass:[NSTimer class]]) {
            NSTimer *t = (NSTimer *)timer;
            NSTimeInterval left = [t fireDate].timeIntervalSinceNow;
            if (left > 0 && left < 120.0) {
                [t setFireDate:[NSDate dateWithTimeIntervalSinceNow:120.0]];
            }
        }
    } @catch (NSException *e) {
        PDPhotoLog(@"dismiss hook exception: %@", e.reason);
    }
}

/* [Chenlin8023] 对话记录面板入口 */
static void PDFYHistoryButtonImp(UIButton *self, SEL _cmd) {
    PDFYPhotoOpenHistory();
}

/* [Chenlin8023] 打开导入目录：用 LSApplicationWorkspace 拉起 Filza（文件放进 imports/） */
static void PDFYPhotoOpenImportsDir(PDChatController *chat, NSString *root) {
    NSString *dir = [root stringByAppendingPathComponent:@"imports"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    BOOL opened = NO;
    @try {
        Class wsCls = NSClassFromString(@"LSApplicationWorkspace");
        if (wsCls) {
            id ws = ((id (*)(id, SEL))objc_msgSend)(wsCls, NSSelectorFromString(@"defaultWorkspace"));
            SEL open = NSSelectorFromString(@"openApplicationWithBundleID:");
            if (ws && [ws respondsToSelector:open]) {
                opened = (BOOL)((BOOL (*)(id, SEL, id))objc_msgSend)(ws, open,
                                                                     @"com.tigisoftware.Filza");
            }
        }
    } @catch (NSException *e) {
        PDPhotoLog(@"open filza exception: %@", e.reason);
    }
    if (kPickerDelegate && chat) {
        NSString *sep2 = [NSString stringWithFormat:@"%c", 10];
        [kPickerDelegate alertOnChat:chat
                               title:opened ? @"已打开 Filza" : @"请手动打开 Filza"
                             message:[NSString stringWithFormat:
                                      @"把文件放入：%@%@（imports/ 目录里的文件 AI 可用 read_file 读取）", dir, sep2]];
    }
    PDPhotoLog(@"open imports dir: %@ opened=%d", dir, opened);
}

#pragma mark - hook

#ifdef PDFY_MOD
/* [fullmod] 合并 say 拍：让"一次说完整个答案"的完整回复落进同一个气泡。
   两级合并：payload 内 beats>1 → 合成一拍；队列尾也是 say 且未在播 → 文本并入。
   逐字显示（revealNext）照旧，视觉上等于"完整答案流式打进一个气泡"。 */
static IMP orig_enqueuePresentation = NULL;

static void hooked_enqueuePresentation(PDChatController *self, SEL _cmd, NSDictionary *payload) {
    @try {
        if ([payload isKindOfClass:[NSDictionary class]]
            && [[payload objectForKeyedSubscript:@"kind"] isEqual:@"say"]) {
            NSMutableDictionary *op = [payload mutableCopy];
            id beats = [op objectForKeyedSubscript:@"beats"];
            if ([beats isKindOfClass:[NSArray class]] && [beats count] > 1) {
                NSMutableString *joined = [NSMutableString string];
                for (id beat in beats) {
                    NSString *t = [beat isKindOfClass:[NSDictionary class]]
                                  ? [beat objectForKeyedSubscript:@"text"] : nil;
                    if (t.length) {
                        if (joined.length) [joined appendString:@"\n"];
                        [joined appendString:t];
                    }
                }
                id first = [beats firstObject];
                if ([first isKindOfClass:[NSDictionary class]]) {
                    NSMutableDictionary *merged = [first mutableCopy];
                    [merged setObject:[NSString stringWithString:joined] forKeyedSubscript:@"text"];
                    [op setObject:[NSArray arrayWithObject:merged] forKeyedSubscript:@"beats"];
                    PDPhotoLog(@"merge beats: %lu -> 1", (unsigned long)[beats count]);
                }
            }
            id queue = [self valueForKey:@"queue"];
            id current = [self valueForKey:@"current"];
            if ([queue isKindOfClass:[NSArray class]] && [queue count] > 0) {
                id last = [queue lastObject];
                if ([last isKindOfClass:[NSDictionary class]]
                    && [[last objectForKeyedSubscript:@"kind"] isEqual:@"say"]
                    && last != current) {
                    id lastBeats = [last objectForKeyedSubscript:@"beats"];
                    id newBeats = [op objectForKeyedSubscript:@"beats"];
                    if ([lastBeats isKindOfClass:[NSArray class]] && [lastBeats count] > 0
                        && [newBeats isKindOfClass:[NSArray class]] && [newBeats count] > 0) {
                        NSMutableArray *lb = [lastBeats mutableCopy];
                        id lastBeat = [lb lastObject];
                        id newBeat = [newBeats firstObject];
                        NSString *lt = [lastBeat isKindOfClass:[NSDictionary class]]
                                       ? [lastBeat objectForKeyedSubscript:@"text"] : nil;
                        NSString *nt = [newBeat isKindOfClass:[NSDictionary class]]
                                       ? [newBeat objectForKeyedSubscript:@"text"] : nil;
                        if ([lt isKindOfClass:[NSString class]] && [nt isKindOfClass:[NSString class]]) {
                            NSMutableDictionary *mb = [lastBeat mutableCopy];
                            [mb setObject:[NSString stringWithFormat:@"%@\n%@", lt, nt]
                                   forKeyedSubscript:@"text"];
                            [lb removeObjectAtIndex:lb.count - 1];
                            [lb addObject:mb];
                            [op setObject:lb forKeyedSubscript:@"beats"];
                            // 文本已并入队列尾项：不再入列新项
                            ((void (*)(id, SEL, id))orig_enqueuePresentation)(self, _cmd, op);
                            PDPhotoLog(@"queue-merged say into previous");
                            return;
                        }
                    }
                }
            }
            ((void (*)(id, SEL, id))orig_enqueuePresentation)(self, _cmd, op);
            return;
        }
    } @catch (NSException *e) {
        PDPhotoLog(@"merge exception: %@", e.reason);
    }
    ((void (*)(id, SEL, id))orig_enqueuePresentation)(self, _cmd, payload);
}
#endif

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
            // 点击指向动态注册在 UIButton 上的 PDFYPhotoButtonTapped:（见构造函数）
            [btn addTarget:btn
                    action:@selector(PDFYPhotoButtonTapped:)
          forControlEvents:UIControlEventTouchUpInside];
            [bubble addSubview:btn];
            PDPhotoLog(@"photo button created");
        }

        /* [Chenlin8023] 对话记录按钮：closeButton 左侧，tag 9528 */
        UIButton *hist = (UIButton *)[bubble viewWithTag:9528];
        if (!hist) {
            hist = [UIButton buttonWithType:UIButtonTypeSystem];
            [hist setTitle:@"≡" forState:UIControlStateNormal];
            [hist setTag:9528];
            [hist setAccessibilityLabel:@"对话记录"];
            [hist addTarget:hist
                     action:@selector(PDFYHistoryTapped:)
           forControlEvents:UIControlEventTouchUpInside];
            [bubble addSubview:hist];
            PDPhotoLog(@"history button created");
        }

        double unit = [self unit] > 0 ? [self unit] : 1.0;
        [btn setFrame:CGRectMake(6.0 * unit, 5.0 * unit, 24.0 * unit, 24.0 * unit)];
        UIButton *hist2 = (UIButton *)[bubble viewWithTag:9528];
        if (hist2) {
            UIButton *cb = (UIButton *)[[self closeButton] isKindOfClass:[UIButton class]]
                           ? (UIButton *)[self closeButton] : nil;
            CGFloat cbX = cb ? CGRectGetMinX([cb frame]) : ([bubble bounds].size.width - 30.0 * unit);
            [hist2 setFrame:CGRectMake(MAX(2.0, cbX - 26.0 * unit), 5.0 * unit, 24.0 * unit, 24.0 * unit)];
        }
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
                /* [Chenlin8023] 气泡常驻：scheduleDismiss 后重置延时到 120s */
                {
                    SEL sd = NSSelectorFromString(@"scheduleDismiss");
                    Method sm = class_getInstanceMethod(kChatClass, sd);
                    if (sm) {
                        orig_scheduleDismiss = method_setImplementation(sm, (IMP)hooked_scheduleDismiss);
                        PDPhotoLog(@"scheduleDismiss hook installed (120s keep)");
                    }
                }
#ifdef PDFY_MOD
                SEL presSel = NSSelectorFromString(@"enqueuePresentation:");
                Method pm = class_getInstanceMethod(kChatClass, presSel);
                if (pm) {
                    orig_enqueuePresentation = method_setImplementation(pm, (IMP)hooked_enqueuePresentation);
                    PDPhotoLog(@"merge hook installed (fullmod)");
                } else {
                    PDPhotoLog(@"enqueuePresentation not found; merge disabled");
                }
#endif

                // 为按钮实例注册动态方法：PDFYPhotoButtonTapped:
                // （所有 UIButton 实例共用，tag 区分；对其他按钮无副作用，
                //  因为只有我们 addTarget 到这个 SEL）
                class_addMethod([UIButton class],
                                NSSelectorFromString(@"PDFYPhotoButtonTapped:"),
                                (IMP)PDFYPhotoButtonImp, "v@:@");
                class_addMethod([UIButton class],
                                NSSelectorFromString(@"PDFYHistoryTapped:"),
                                (IMP)PDFYHistoryButtonImp, "v@:@");
                PDPhotoLog(@"constructor done (hook installed)");
            } @catch (NSException *e) {
                PDPhotoLog(@"constructor exception: %@", e.reason);
            }
        });
    }
}
