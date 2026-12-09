//
//  PDChatController.m — 逆向还原：聊天界面
//
//  还原依据：PetDFY.dylib arm64e，189 个方法共 9364 条指令（全包最大）
//  本文件：UI 构建 / 气泡布局 / 发送 / 逐字显示 / 语音（核心 15 个方法）
//
//  ivar（size=472，62 个字段）：
//    _optionsVisible / _preparingImages / _returnSends / _busy / _closed
//    _talkSound / _usingDoubao / _pendingDictation / _dictationManualSend
//    _dictationScrollPending  BOOL
//    _keyboardFocusHandler / _talkHandler / _sendHandler / _answerHandler
//    _confirmationShownHandler / _actionsHandler / _bodyBusyProvider
//    _soundEnabledProvider  block
//    _queue  NSMutableArray *      待播队列
//    _current / _beat  NSDictionary *  当前/正在播放的条目
//    _optionButtons  NSMutableArray *
//    _beatIndex  long long         _anchorIndex  NSUInteger
//    _bubbleSize double
//
//  关键方法：
//    layoutBubbles     1130  气泡布局（最大）
//    updateColors       571  深色模式配色
//    buildUI            415  建界面
//    revealNext         396  逐字显示
//    layoutComposer:unit: 379  输入框布局
//    reloadPreferences  301  重载配置
//    beginBeat          293  开始播放一条
//    send               263  发送
//    startSpeech        261  朗读
//    applyDictationText: 235  听写回填
//    refreshImages      234  图片按钮刷新
//    startVoiceInput    232  语音输入
//

#import "PDChatController.h"
#import "PDChatService.h"
#import "PDDiag.h"   /* [Chenlin8023] 聊天打开链探针 */
#import "PDPreferences.h"
#import "PDSpeechBubbleView.h"
#import "PDComposerTextView.h"
#import "PDSoundPlayer.h"
#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>

/* 前置声明：思考点既可能是 UIView 也可能是 CAShapeLayer，取统一取层器。
   （定义见「布局」小节；这里先声明，供 -updateColors 使用。） */
static CALayer *PDDotLayer(id dot);
#import <QuartzCore/QuartzCore.h>





@interface PDChatController ()
// [非二进制] 以下三个为编造模型：二进制无 card / table / messages。
//   真实结构：_queue(NSMutableArray 待播队列) + _current + _beat(逐字播放条目)
//            + _userBubbles / _replyBubble / _replyScroll 手动布局，无 UITableView。
//   待重写：layoutBubbles(1130) / beginBeat(293) / revealNext(396)
//          / enqueuePresentation: / rushQueuedLines(1333)
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) PDComposerTextView *composer;
@property (nonatomic, strong) UILabel *placeholder;
@property (nonatomic, copy) NSString *lastError;
/* 语音输入期间抑制 showComposer 的自动聚焦：showComposer 内部把
 * becomeFirstResponder 异步排到主队列，而长按语音期间我们又要 resign，
 * 两者竞态就是实机「长按先弹键盘、再收起」的来源。启动录音时置位，
 * showComposer 同步读取后即可复位。 */
@property (nonatomic, assign) BOOL voiceFocusSuppressed;
- (NSString *)lastText;
- (void)enqueueUserText:(NSString *)text images:(NSArray *)images;
/// 语音录制状态条（可见的「正在聆听/正在转写」提示，长按时不再像普通打字）。
- (void)showVoiceHUD:(NSString *)text;
- (void)hideVoiceHUD;
@end

/* [Chenlin8023] 相册选图：PHPicker 无需相册权限（进程外选择器）。 */
@interface PDChatController () <PHPickerViewControllerDelegate>
@end

@implementation PDChatController
#pragma mark - 输入框布局（379 条指令，imp 0x1a950）

/// 逐条还原：
///   0x1a970  composer.setUnit:（行高等比例缩放）
///   0x1a990  view.bounds
///   0x1a9b8/0x1a9c4  fontSize 上限 → systemFontOfSize: → composer.setFont:
///   0x1aa00/0x1aa2c  sendButton.titleLabel.setFont:
///   0x1aa48/0x1aa74  closeButton.titleLabel.setFont:
///   0x1aab0  composer.font.lineHeight
///   0x1aad0..0x1ab48  text 的 boundingRectWithSize:options:attributes:context:
///   0x1aba0  composer.setMultiline:（超过 1.4 行高即多行）
///   0x1abe0  inputFrame.setBounds:
///   0x1ac10  inputFrame.layer.setCornerRadius:
///   0x1ac54  composer.setFrame:
///   之后：setScrollEnabled: / inputOutline 的 bezierPathWithRoundedRect:cornerRadius: →
///         CGPath → setPath: / setLineWidth: / isFirstResponder → setLineDashPattern: / setNeedsLayout



#pragma mark - 生命周期

/// 0x181c0  232 B。只做三件事 + 两个键盘通知；不建视图、不读偏好。
- (void)viewDidLoad {
    [super viewDidLoad];
    [[self view] setAccessibilityIdentifier:@"pet-chat-bubbles"];
    [self buildUI];
    [self updateColors];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self
           selector:@selector(keyboardChanged:)
               name:UIKeyboardWillChangeFrameNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(keyboardHidden:)
               name:UIKeyboardWillHideNotification
             object:nil];
}

#pragma mark - 建界面

/// 415 条指令。建卡片 + 表格 + 输入框。
/// 0x18330  1660 B。真实视图层级：根 → 回复气泡(内含 scroll+label+3 点) / 输入气泡(内含 frame+outline+composer+send+close+tray)。
- (void)buildUI {
    self.replyBubble = [PDSpeechBubbleView new];
    [self.replyBubble setTail:YES];
    [self.replyBubble setHidden:YES];
    [[self view] addSubview:self.replyBubble];

    self.replyScroll = [UIScrollView new];
    [self.replyScroll setShowsVerticalScrollIndicator:NO];
    self.replyScroll.backgroundColor = [UIColor clearColor];
    self.replyScroll.opaque = NO;
    [self.replyScroll setDelegate:self];
    [self.replyScroll setContentInsetAdjustmentBehavior:2];
    [self.replyBubble addSubview:self.replyScroll];

    self.replyLabel = [UILabel new];
    [self.replyLabel setNumberOfLines:0];
    [self.replyLabel setLineBreakMode:1];
    [self.replyScroll addSubview:self.replyLabel];

    // 三个思考点，倒序建、正序动画
    NSMutableArray *dots = [NSMutableArray new];
    for (NSInteger i = 3; i > 0; i--) {
        CAShapeLayer *dot = [CAShapeLayer layer];
        [[self.replyBubble layer] addSublayer:dot];
        [dots addObject:dot];
    }
    [self setDots:dots];

    self.inputBubble = [PDSpeechBubbleView new];
    [self.inputBubble setTail:YES];
    [self.inputBubble setHidden:YES];
    [[self view] addSubview:self.inputBubble];

    self.inputFrame = [UIView new];
    [self.inputBubble addSubview:self.inputFrame];

    self.inputOutline = [CAShapeLayer layer];
    [[self.inputFrame layer] addSublayer:self.inputOutline];

    self.composer = [PDComposerTextView new];
    [self.composer setDelegate:self];
    [self.composer setImagePasteHandler:^(NSArray *images) {
        [self pasteImages:images];
    }];

    /* 关闭系统「智能」输入修正。
     * 实机反馈：拼音打第一个字母时会自动被插一个空格，从第二个字母起才连贯。
     * 这是 UITextView 的 smartInsertDelete / autocorrection 在覆盖窗口里
     * （输入法组合态与 key window 切换交叠）误判的典型表现；
     * 中文输入场景本来也不需要这些修正。 */
    self.composer.autocorrectionType     = UITextAutocorrectionTypeNo;
    self.composer.spellCheckingType      = UITextSpellCheckingTypeNo;
    self.composer.autocapitalizationType = UITextAutocapitalizationTypeNone;
    if (@available(iOS 11.0, *)) {
        self.composer.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
        self.composer.smartQuotesType       = UITextSmartQuotesTypeNo;
        self.composer.smartDashesType       = UITextSmartDashesTypeNo;
    }

    self.imageTray = [UIView new];
    [self.inputBubble addSubview:self.imageTray];

    [self.composer setAccessibilityLabel:PDLocalizedString(@"输入想说的话")];
    [self.composer setReturnKeyType:[self returnSends] ? 7 : 0];
    [self.inputFrame addSubview:self.composer];

    self.sendButton = [self button:PDLocalizedString(@"发送") action:@selector(send)];
    [self.inputFrame addSubview:self.sendButton];

    // [Chenlin8023] 相册选图按钮：走 PHPicker，不触发设备操控的屏幕截图；
    // 随消息发出，与粘贴共用图片通道（2048 上限 / JPEG 0.85 / 单条 4 张）。
    self.photoButton = [self button:@"📷" action:@selector(pickPhoto:)];
    [self.photoButton setAccessibilityLabel:PDLocalizedString(@"从相册选择图片")];
    [self.inputFrame addSubview:self.photoButton];

    /* [Chenlin8023] 录音按钮：和相机并排放在输入框底部，点一下开始/结束语音输入，
     * 不再要求长按桌宠。 */
    self.micButton = [self button:@"🎙" action:@selector(micPressed:)];
    [self.micButton setAccessibilityLabel:PDLocalizedString(@"开始语音输入")];
    [self.inputFrame addSubview:self.micButton];

    self.closeButton = [self button:@"×" action:@selector(hideComposer)];
    [self.closeButton setAccessibilityLabel:PDLocalizedString(@"关闭输入框")];
    [self.inputBubble addSubview:self.closeButton];
}

/// 571 条指令。深浅色配色。
/// 逐条还原（imp 0x17858 段）。
///   0x17858/0x17864  traitCollection.userInterfaceStyle（深色/浅色分支）
///   0x178ec/0x17924/0x17960/0x1799c  四次 colorWithRed:green:blue:alpha:（alpha 恒 1.0）
///   常量：0xbf000+0xf18 = 255.0（通道归一化）、+0xf20 = 0.47、+0xf28 = 1.6（明暗混合系数）
///   0x179b8/0x179cc  赋给 inputBubble / replyBubble
///   0x179ec  arrayWithObjects:count: 组数组 → 0x17a10 逐项枚举
///   0x17a50/0x17a6c  layer 的 fillColor（CGColor）
///   0x17a7c/0x17a98  outline 的 strokeColor
///   0x17b2c  inputFrame.backgroundColor
///   0x17b4c  clearColor（输入区底色清空）
///   0x17b68  inputOutline.fillColor
/// 2026-11-30：常量全部按反编译重写（见方法内色板注释），旧"按常见值取"作废。
static UIColor *PDColorHex(unsigned int v) {
    return [UIColor colorWithRed:((v >> 16) & 0xff) / 255.0
                           green:((v >> 8) & 0xff) / 255.0
                            blue:(v & 0xff) / 255.0
                           alpha:1.0];
}

- (void)updateColors {
    // build.99：视图未加载时（init -> reloadPreferences -> updateColors）
    // inputBubble/replyBubble 还是 nil，下面的 @[...] 会抛
    // "attempt to insert nil object" 并被 SpringBoard 当未捕获异常 abort。
    // 这里直接跳过，viewDidLoad 里会再调一次。
    if (!_inputBubble || !_replyBubble) return;
    BOOL dark = NO;
    if (@available(iOS 12.0, *)) {
        dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    }

    /* 原版色板（updateColors 0x18a74 反编译逐条核对：打包 RGB 整数 movz/movk 对
     * + csel 深浅分支，常量直接取自二进制，见 DFYPET/updateColors.c/.asm）。
     * 旧还原版的"按常见值取"配色与原版偏差明显（尤其用户气泡从未上色，
     * CAShapeLayer 默认黑 fill → 黑块盖字）。 */
    // 色板（dark ? 深色 : 浅色）：
    //   气泡 fill      0x151A22 / 0xFFFFFF
    //   气泡 stroke    0x8C95A3 / 0x6A6577
    //   正文 + 反色按钮底  0xE9EDF2 / 0x1B1626
    //   inputFrame 底  0x0D1117 / 0xF3F2F6
    //   输入框 stroke  0x252C37 / 0xE2DFE8（聚焦时沿用气泡 stroke 色）
    //   用户气泡 fill  0x2C3230 / 0xE6E9E7；用户气泡字 0xE6EAE8 / 0x1F2221
    UIColor *bubbleFill   = dark ? PDColorHex(0x151A22) : PDColorHex(0xFFFFFF);
    UIColor *bubbleStroke = dark ? PDColorHex(0x8C95A3) : PDColorHex(0x6A6577);
    UIColor *ink          = dark ? PDColorHex(0xE9EDF2) : PDColorHex(0x1B1626);
    UIColor *frameBG      = dark ? PDColorHex(0x0D1117) : PDColorHex(0xF3F2F6);
    UIColor *frameStroke  = dark ? PDColorHex(0x252C37) : PDColorHex(0xE2DFE8);
    UIColor *userFill     = dark ? PDColorHex(0x2C3230) : PDColorHex(0xE6E9E7);
    UIColor *userText     = dark ? PDColorHex(0xE6EAE8) : PDColorHex(0x1F2221);

    /* 气泡本体保持透明，颜色只由 outline 的 fill 提供（原版 setBackgroundColor:
     * 只给 inputFrame 底板，两个气泡都是 clearColor）。 */
    self.inputBubble.backgroundColor = [UIColor clearColor];
    self.replyBubble.backgroundColor = [UIColor clearColor];

    // 气泡层：填充 + 描边（原版数组 = @[inputBubble, replyBubble]，fill 同色）
    NSMutableArray<PDSpeechBubbleView *> *bubbles = [NSMutableArray arrayWithCapacity:2];
    if (self.inputBubble) [bubbles addObject:self.inputBubble];
    if (self.replyBubble) [bubbles addObject:self.replyBubble];
    for (PDSpeechBubbleView *bubble in bubbles) {
        if (![bubble isKindOfClass:[PDSpeechBubbleView class]]) continue;
        bubble.outline.fillColor   = bubbleFill.CGColor;
        bubble.outline.strokeColor = bubbleStroke.CGColor;
    }

    self.inputFrame.backgroundColor = frameBG;
    self.inputOutline.fillColor     = [UIColor clearColor].CGColor;
    /* 输入框 stroke：非聚焦 = frameStroke；聚焦 = 沿用气泡 stroke 色（原版
     * if (!isFirstResponder) 才重算 uVar3，聚焦分支直接沿用上一个色值）。 */
    self.inputOutline.strokeColor = ([_composer isFirstResponder]
                                     ? bubbleStroke : frameStroke).CGColor;

    self.composer.textColor = ink;
    self.composer.tintColor = bubbleStroke;
    self.placeholder.textColor = [UIColor colorWithWhite:0.47 alpha:1.0];   // 0x3FDE147AE147AE14
    self.replyLabel.textColor  = ink;
    self.sendButton.backgroundColor = ink;                                   // 原版反色按钮
    [self.sendButton setTitleColor:bubbleFill forState:UIControlStateNormal];
    [self.closeButton setTitleColor:bubbleStroke forState:UIControlStateNormal];

    for (id dot in self.dots) {
        [(CAShapeLayer *)PDDotLayer(dot) setFillColor:bubbleStroke.CGColor]; // 原版思考点 = stroke 色
    }
    for (UIButton *option in self.optionButtons) {
        [option setBackgroundColor:frameBG];
        [option setTitleColor:ink forState:UIControlStateNormal];
        [option layer].borderColor = bubbleStroke.CGColor;
    }
    for (PDSpeechBubbleView *bubble in self.userBubbles) {
        if (![bubble isKindOfClass:[PDSpeechBubbleView class]]) continue;
        bubble.outline.fillColor = userFill.CGColor;
        for (UIView *contentView in bubble.subviews) {
            if ([contentView isKindOfClass:[UILabel class]]) {
                [(UILabel *)contentView setTextColor:userText];
            }
        }
    }
    [self.view setNeedsLayout];
}

#pragma mark - 布局

/* 思考点（self.dots）在 buildUI 里是 **CAShapeLayer**（见 -viewDidLoad 里
 * `CAShapeLayer *dot = [CAShapeLayer layer]` → `[replyBubble.layer addSublayer:]`），
 * 但 updateColors / layoutBubbles / setThinking 三处都把它当 UIView 用
 * `dot.layer.xxx`；对 CALayer 发 `-layer` 就是 unrecognized selector。
 *
 * 实机证据：build.42 装上后点「打开大鲸鱼对话」→ SAFE MODE，
 * SpringBoard-2026-11-29-180552.ips：
 *   exceptionReason = -[CAShapeLayer layer]: unrecognized selector sent to instance 0x28115a900
 *   栈：-[UIViewController view] → loadViewIfRequired → viewDidLoad → … → forwarding
 * 统一用这个取层函数，UIView / CALayer 都能吃。 */
static CALayer *PDDotLayer(id dot) {
    if ([dot isKindOfClass:[CALayer class]]) return (CALayer *)dot;
    if ([dot isKindOfClass:[UIView class]])   return [(UIView *)dot layer];
    return nil;
}

/// 0x1d53c。属性串：行距 = 字号 × 0.25，按词换行。
static NSAttributedString *PDAttributedLine(NSString *text, UIFont *font, UIColor *color) {
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    [ps setLineSpacing:[font pointSize] * 0.25];
    [ps setLineBreakMode:NSLineBreakByWordWrapping];
    return [[NSAttributedString alloc] initWithString:(text ?: @"")
                                          attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
        NSParagraphStyleAttributeName: ps,
    }];
}

/// 0x1c3b0  4492 B。全部气泡的手工排版，全程关掉隐式动画。
/// 顺序：回复气泡（思考点 / 文字 + 选项 + 自带输入框）→ 用户气泡自底向上堆。
- (void)layoutBubbles {
    CGFloat viewW = [[self view] bounds].size.width;
    if (viewW <= 0) return;
    if ([self closed]) return;

    // 缩放基准：视宽 0.46 摊到 248 上（fmov 立即数 0x406F=248.0，池里的 255.0 属配色通道），再乘气泡尺寸倍率
    CGFloat s = viewW * 0.46 / 248.0;
    double unit = s * [self bubbleSize];
    [self setUnit:unit];
    /* 气泡的 unit 由 placeBubble 里的 setUnit: 下发（原版把 anchorPoint 发给控制器、
     * setUnit:/setTailX:/updateOutline 发给气泡本体）；这里不再额外补发。 */

    // 锚点：拖过确认条就用拖过的位置，否则默认屏幕下方 72%
    CGPoint anchor = [self confirmationPinned] ? [self confirmationAnchor] : [self anchorPoint];
    CGFloat ax = anchor.x;
    CGFloat ay = anchor.y;
    if (ax == 0 && ay == 0) {
        ax = viewW * 0.5;
        ay = [[self view] bounds].size.height * 0.72;
    }

    CGFloat maxBubbleW = MIN(viewW - 20 * unit, viewW * 0.46 * [self bubbleSize]);
    ay = MIN(ay, [[self view] bounds].size.height);

    // 可用底边：锚点往上让 8；键盘弹出且与视图相交时再压到键盘顶
    CGFloat viewH = [[self view] bounds].size.height;
    CGFloat safeTop = [[self view] safeAreaInsets].top;
    CGFloat avail = ay - 8 * unit;
    if ([[self composer] isFirstResponder]) {
        CGFloat kbH = CGRectGetHeight([self keyboardFrame]);
        CGFloat kbTop = (kbH > 1.0 && kbH < viewH) ? (viewH - kbH) : 0.0;
        if (kbTop > safeTop + 40.0) {
            avail = MIN(avail, kbTop - 8 * unit);
        }
    }

    CGFloat anchorX = ax;
    CGFloat replyCenter = ax + 26 * unit;
    CGFloat lastBottom = avail;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    if ([[self inputBubble] isHidden]) {
        /* ---- 回复气泡 ---- */
        if (![[self replyBubble] isHidden]) {
            if ([self busy]) {
                lastBottom = [self placeBubble:[self replyBubble]
                                          size:CGSizeMake(50 * unit, 40 * unit)
                                        bottom:avail
                                        center:replyCenter];
                NSArray *dots = [self dots];
                NSUInteger dotCount = [dots count];
                if (dotCount) {
                    CGFloat dotY = 14 * unit;
                    CGFloat dotSide = 3 * unit;
                    NSUInteger dotX = 18;
                    for (NSUInteger i = 0; i < dotCount; i++) {
                        id dot = dots[i];
                        [(CALayer *)dot setFrame:CGRectMake(unit * dotX, dotY, dotSide, dotSide)];
                        /* 原版（0x1cdcc 段）：oval path 塞给 CAShapeLayer；
                         * cornerRadius 对无 path 的 CAShapeLayer 不渲染。 */
                        [(CAShapeLayer *)dot setPath:[[UIBezierPath
                            bezierPathWithOvalInRect:[(CALayer *)dot bounds]] CGPath]];
                        dotX += 5;
                    }
                }
            } else {
                BOOL isAsk = [[[self current] objectForKeyedSubscript:@"kind"] isEqual:@"ask"];

                UIFont *font = [UIFont systemFontOfSize:(s * 14.5) * [self fontSize]];
                [[self replyLabel] setFont:font];

                NSString *text = [[self replyLabel] text];
                if ([text length] == 0) text = @" ";
                [[self replyLabel] setAttributedText:PDAttributedLine(text,
                                                                     [[self replyLabel] font],
                                                                     [[self replyLabel] textColor])];

                CGSize measured = [[[self replyLabel] attributedText]
                    boundingRectWithSize:CGSizeMake(maxBubbleW - 33 * unit, CGFLOAT_MAX)
                                 options:3
                                 context:NULL].size;

                // ask 一律占满最大宽，say 按实测宽度收
                CGFloat bubbleW = maxBubbleW;
                if (!isAsk) {
                    bubbleW = MAX(50 * unit, ceil(measured.width) + 33 * unit);
                    bubbleW = MIN(maxBubbleW, bubbleW);
                }

                CGFloat labelW = bubbleW - 32 * unit;
                CGFloat contentH = MAX([[[self replyLabel] font] lineHeight], ceil(measured.height));
                [[self replyLabel] setFrame:CGRectMake(0, 0, labelW, contentH)];

                // 选项按钮：量宽用 bubbleW-48，实际框用 bubbleW-32
                if (isAsk && [self optionsVisible]) {
                    CGFloat optFontBase = s * 13;
                    CGFloat optInsetV = 6 * unit;
                    CGFloat optInsetH = 8 * unit;
                    CGFloat optMeasureW = bubbleW - 48 * unit;
                    for (UIButton *btn in [self optionButtons]) {
                        [[btn titleLabel] setFont:[UIFont systemFontOfSize:optFontBase * [self fontSize]]];
                        [btn setContentEdgeInsets:UIEdgeInsetsMake(optInsetV, optInsetH,
                                                                   optInsetV, optInsetH)];
                        CGSize sz = [[btn titleLabel] sizeThatFits:CGSizeMake(optMeasureW, CGFLOAT_MAX)];
                        CGFloat btnH = MAX(28 * unit, sz.height + 12 * unit);
                        [btn setFrame:CGRectMake(0, contentH + 6 * unit, labelW, btnH)];
                        [btn layer].cornerRadius = optInsetH;
                        [btn layer].borderWidth = unit;
                        contentH += btnH + 6 * unit;
                    }

                    // 原版仅在 ask 选项已上屏后布局自有输入框。
                    if ([[[self current] objectForKeyedSubscript:@"own"] boolValue]) {
                        double composerH = [self layoutComposer:labelW unit:unit];
                        [[self inputFrame] setFrame:CGRectMake(0, contentH + 8 * unit,
                                                               labelW, composerH)];
                        contentH += composerH + 8 * unit;
                    }
                }

                CGFloat bubbleH = 35 * unit + [[[self replyLabel] font] lineHeight];
                bubbleH = MAX(bubbleH, MIN([[self view] bounds].size.height * 0.35,
                                           avail - [[self view] safeAreaInsets].top - 65 * unit));
                bubbleH = MIN(bubbleH, contentH + 35 * unit);

                lastBottom = [self placeBubble:[self replyBubble]
                                          size:CGSizeMake(bubbleW, bubbleH)
                                        bottom:avail
                                        center:replyCenter];

                [[self replyScroll] setFrame:CGRectMake(16 * unit, 12.5 * unit,
                                                        labelW, bubbleH - 35 * unit)];
                [[self replyScroll] setContentSize:CGSizeMake(labelW, contentH)];

                if (isAsk) {
                    [[self closeButton] setFrame:CGRectMake(bubbleW - 25 * unit, 2 * unit,
                                                            22 * unit, 22 * unit)];
                    [[[self closeButton] titleLabel] setFont:[UIFont systemFontOfSize:18 * unit]];
                }
            }
        }
    } else {
        /* ---- 输入气泡 ----
         * 输入宽度与「回复气泡缩放」解耦：BubbleSize 调小时回复气泡可以变窄，
         * 但输入框必须保持可读宽度（否则一行只放得下四五个字，相机/发送也挤字）。
         * 取 max(缩放宽度, 屏宽 78%)，上限仍是屏宽 − 20u。 */
        CGFloat inputW = MIN(viewW - 20 * unit, MAX(maxBubbleW, viewW * 0.78));
        CGFloat composerW = inputW - 46 * unit;
        double composerH = [self layoutComposer:composerW unit:unit];

        // 图片按钮一行排开，单边最大 42u，按剩余宽均分
        NSArray *images = [self imageButtons];
        NSUInteger imageCount = [images count];
        CGFloat itemSide = 0;
        if (imageCount) {
            CGFloat fit = (-4 * unit) * (imageCount - 1) + composerW;
            itemSide = MIN(42 * unit, fit / imageCount);
        }
        CGFloat trayH = (itemSide > 0) ? (8 * unit + itemSide) : 0;

        [[self imageTray] setHidden:(imageCount == 0)];
        [[self imageTray] setFrame:CGRectMake(16 * unit, 12.5 * unit, composerW, trayH)];

        if (imageCount) {
            CGFloat step = itemSide + 4 * unit;
            for (NSUInteger i = 0; i < imageCount; i++) {
                UIView *btn = images[i];
                [btn setFrame:CGRectMake(step * i, 0, itemSide, itemSide)];
            }
        }

        lastBottom = [self placeBubble:[self inputBubble]
                                  size:CGSizeMake(inputW, 35 * unit + composerH + trayH)
                                bottom:avail
                                center:replyCenter];

        [[self inputFrame] setFrame:CGRectMake(16 * unit, 12.5 * unit + trayH,
                                               composerW, composerH)];
        [[self closeButton] setFrame:CGRectMake(inputW - 30 * unit, 5 * unit,
                                                24 * unit, 24 * unit)];
    }

    // 中心线跟着当前气泡走；两个都藏起来时退回锚点
    CGFloat centerX = anchorX;
    if ([[self inputBubble] isHidden]) {
        if (![[self replyBubble] isHidden]) centerX = CGRectGetMidX([[self replyBubble] frame]);
    } else {
        centerX = CGRectGetMidX([[self inputBubble] frame]);
    }

    // 用户气泡自底向上堆，每页 7 行，超了挪进 toRemove 换页
    NSMutableArray *toRemove = [NSMutableArray array];
    CGFloat bottom = lastBottom - 8 * unit;
    CGFloat labelMaxW = maxBubbleW - 33 * unit;
    CGFloat userFontBase = s * 14.5;
    NSUInteger linesSoFar = 0;

    for (UIView *bubble in [[self userBubbles] reverseObjectEnumerator]) {
        UILabel *label = nil;
        for (UIView *contentView in bubble.subviews) {
            if ([contentView isKindOfClass:[UILabel class]]) {
                label = (UILabel *)contentView;
                break;
            }
        }
        if (!label) continue;
        [label setFont:[UIFont systemFontOfSize:userFontBase * [self fontSize]]];
        [label setAttributedText:PDAttributedLine([label text], [label font], [label textColor])];

        CGSize sz = [label sizeThatFits:CGSizeMake(labelMaxW, CGFLOAT_MAX)];
        UIFont *labelFont = [label font];
        CGFloat lineH = [labelFont lineHeight] + [labelFont pointSize] * 0.25;
        CGFloat bubbleH = MIN(sz.height, 6 * lineH);
        CGFloat bubbleW = MIN(maxBubbleW, MAX(46 * unit, ceil(sz.width) + 33 * unit));

        // 这条占几行（1~6），用来算换页
        NSUInteger pages = (NSUInteger)ceil(sz.height / lineH - 0.01);
        if (pages < 1) pages = 1;
        if (pages > 6) pages = 6;

        NSUInteger lines = linesSoFar + pages;
        if (linesSoFar != 0 && lines >= 7) {
            [toRemove addObject:bubble];
            continue;
        }

        CGFloat top = bottom - (bubbleH + 25 * unit);
        [bubble setHidden:(top < [[self view] safeAreaInsets].top + 8 * unit)];
        bottom = [self placeBubble:bubble
                              size:CGSizeMake(bubbleW, bubbleH + 25 * unit)
                            bottom:bottom
                            center:centerX];
        bottom = bottom - 8 * unit;
        [label setFrame:CGRectMake(16 * unit, 12.5 * unit, bubbleW - 32 * unit, bubbleH)];
        linesSoFar = lines;
    }

    for (UIView *bubble in [toRemove copy]) {
        [bubble removeFromSuperview];
        [[self userBubbles] removeObject:bubble];
    }

    [CATransaction commit];
    [self notifyConfirmationShown];

    PDSpeechBubbleView *replyBubble = self.replyBubble;
    UIView *outlineHost = replyBubble.subviews.firstObject;
    UIScrollView *replyScroll = self.replyScroll;
    UILabel *replyLabel = self.replyLabel;
    UIColor *replyFill = replyBubble.outline.fillColor
        ? [UIColor colorWithCGColor:replyBubble.outline.fillColor] : nil;
    NSUInteger visibleDots = 0;
    for (id dot in self.dots) if (![dot isHidden]) visibleDots++;
    PDDiagLog(@"[layout] replyBubble=%@ hidden=%d alpha=%.2f bgAlpha=%.2f scroll=%@ hidden=%d alpha=%.2f opaque=%d label=%@ hidden=%d alpha=%.2f text=%lu color=%@ dotsVisible=%lu host=%@ hostOpaque=%d outlineAttached=%d outlineZ=%.1f fill=%@",
              NSStringFromCGRect(replyBubble.frame), replyBubble.hidden, replyBubble.alpha,
              CGColorGetAlpha(replyBubble.backgroundColor.CGColor),
              NSStringFromCGRect(replyScroll.frame), replyScroll.hidden, replyScroll.alpha,
              replyScroll.opaque, NSStringFromCGRect(replyLabel.frame), replyLabel.hidden,
              replyLabel.alpha, (unsigned long)replyLabel.attributedText.length,
              replyLabel.textColor ?: @"nil", (unsigned long)visibleDots,
              outlineHost ? NSStringFromClass(outlineHost.class) : @"none",
              outlineHost ? outlineHost.opaque : -1,
              replyBubble.outline.superlayer == outlineHost.layer,
              replyBubble.outline.zPosition, replyFill ?: @"nil");
}


/// 379 条指令。输入框布局与字号。
- (double)layoutComposer:(CGFloat)width unit:(double)unit {
    /* 0x1bdc8  379 条指令（DFYPET/layoutComposer.c + .asm 逐段核对）。
     * 原版此方法包办：字体、inputFrame bounds/圆角、composer frame、
     * outline 路径与虚线、send/close 字号；返回 inputFrame 高度。
     * width 直接吃调用方给的总宽（composerW 或 labelW），
     * 文本区 = width − 60u，不存在调用方先扣 chrome 的说法。 */
    [_composer setUnit:unit];   /* composer getter 声明为 id（.h:243），取 frame 走 ivar 防二义 */
    CGFloat viewW = [[self view] bounds].size.width;
    _composer.font = [UIFont systemFontOfSize:[self fontSize] * (viewW * 0.46 / 248.0) * 14.0];
    [[[self sendButton] titleLabel] setFont:[UIFont systemFontOfSize:unit * 12.5]];
    [[[self closeButton] titleLabel] setFont:[UIFont systemFontOfSize:unit * 18.0]];

    /* 文本区宽度必须按「实际可用宽度」测量，而不是 width−60u：
     * 相机按钮 26u + 文本内边距（左右各 8u）都要扣掉，否则测量宽度偏大 →
     * 实际换行更早 → 算出的高度偏小 → 第一行被裁、要到第三行才撑开气泡。 */
    BOOL accept = [PDAIPreference(@"AIAcceptImages", @YES) boolValue];
    CGFloat photoW = accept ? unit * 26.0 : 0;
    CGFloat micW = unit * 26.0;
    CGFloat textW = width - unit * 60.0;                  // 发送按钮占位（与原版一致）
    CGFloat usableW = MAX(unit * 24.0, textW - photoW - micW - unit * 16.0);

    CGFloat lineH = _composer.font.lineHeight;
    CGFloat scaledLineH = lineH * unit;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.minimumLineHeight = scaledLineH;
    ps.maximumLineHeight = scaledLineH;
    CGRect measured = [_composer.text
        boundingRectWithSize:CGSizeMake(usableW, CGFLOAT_MAX)
                     options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                  attributes:@{ NSFontAttributeName: _composer.font,
                                NSParagraphStyleAttributeName: ps }
                      context:NULL];
    CGFloat maxH = MIN(scaledLineH * 6.0, MAX(scaledLineH, ceil(measured.size.height)));
    [_composer setMultiline:(maxH > scaledLineH * 1.2)];
    /* 3u 上下留边 + 文本内边距 6u×2 = 18u；再加 2u 余量，
     * 保证任何一行都不会被 inputFrame 裁掉。 */
    double composerH = MAX(unit * 34.0, maxH + unit * 20.0);

    [[self inputFrame] setBounds:CGRectMake(0, 0, width, composerH)];
    [[self inputFrame] layer].cornerRadius = unit * 11.0;
    _composer.textContainerInset = UIEdgeInsetsMake(unit * 6.0, unit * 8.0,
                                                    unit * 6.0, unit * 8.0);
    _composer.textContainer.lineFragmentPadding = 0;
    _composer.frame = CGRectMake(unit * 10.0 + photoW + micW, unit * 3.0,
                                 MAX(0.0, textW - photoW - micW), composerH - unit * 6.0);
    [_composer setScrollEnabled:(measured.size.height > scaledLineH * 6.0)];

    [[self sendButton] setFrame:CGRectMake(width - unit * 47.0,
                                           composerH - unit * 31.0,
                                           unit * 44.0, unit * 28.0)];
    [[self sendButton] layer].cornerRadius = unit * 8.0;

    [[self inputOutline] setFrame:[[self inputFrame] bounds]];
    CGFloat outlineInset = unit * 0.75;
    [[self inputOutline] setPath:[[UIBezierPath
        bezierPathWithRoundedRect:CGRectInset([[self inputFrame] bounds], outlineInset, outlineInset)
                     cornerRadius:unit * 10.25] CGPath]];
    [[self inputOutline] setLineWidth:unit * 1.5];
    [[self inputOutline] setLineDashPattern:([_composer isFirstResponder]
                                             ? nil
                                             : @[@(unit * 2.0), @(unit * 2.0)])];
    [_composer setNeedsLayout];

    /* [Chenlin8023] 相册按钮占位（原版无此钮）：贴 inputFrame 左缘，
     * 与发送按钮同底对齐；关闭"接受图片"时隐藏。 */
    [_photoButton setHidden:(photoW <= 0)];
    [_photoButton setFrame:CGRectMake(unit * 4.0, composerH - unit * 30.0,
                                      photoW, unit * 26.0)];
    [_micButton setHidden:NO];
    [_micButton setFrame:CGRectMake(unit * 4.0 + photoW + unit * 2.0,
                                    composerH - unit * 30.0,
                                    micW, unit * 26.0)];

    return composerH;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _card.frame = self.view.bounds;
    [self layoutBubbles];

    if ([self dictationScrollPending]) {
        [self setDictationScrollPending:NO];
        UITextView *composer = [self composer];
        [composer layoutIfNeeded];
        NSRange sel = [composer selectedRange];
        [composer setSelectedRange:NSMakeRange(sel.location, sel.length)];
        NSString *current = [composer text];
        if ([current length] > 0) {
            [composer scrollRangeToVisible:NSMakeRange([current length] - 1, 1)];
        }
    }
}


#pragma mark - 偏好

/// 1204 字节。重载配置。
/// 反汇编 0x1b490：回车键 → 气泡/字号/速度 → 声音 → speechSettings → 失效处理
static inline double PDClampD(double v, double lo, double hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

- (void)reloadPreferences {
    // 0x1a094：回车键行为 → 输入框 → 主题色
    NSString *action = [[PDPreferences shared] stringForKey:@"ChatReturnKeyAction" fallback:@"newline"];
    BOOL sends = [action isEqualToString:@"send"];
    [self setReturnSends:sends];

    UITextView *composer = [self composer];
    composer.returnKeyType = [self returnSends] ? UIReturnKeySend : UIReturnKeyDefault;
    if ([composer isFirstResponder]) {
        [composer reloadInputViews];
    }

    PDPreferences *prefs = [PDPreferences shared];
    /* 设置面板写入的是偏好域，overlay 自己 new 了一个 PDPreferences 实例；
     * chat 侧读的是 shared 单例——不 reload 就永远是启动时那份旧值，
     * 表现为「气泡比例/字号改了不生效，要重启桌面」。 */
    [prefs reload];
    /* ChatFontSize 是**倍数**（布局里是 (s*14.5) * fontSize），缺省写成 15.0
     * 就等于字号放大 15 倍：气泡被撑成一块大方块（实机就是那个"黑色正方形"），
     * 输入框算出来的高度溢出后又被 MIN/MAX 夹成 0 —— 于是"对话框弹不出来"。
     * 这里做一次兼容归一 + 上下限夹取，任何写坏的偏好都不至于把布局炸掉。 */
    double bubbleSize = [prefs doubleForKey:@"BubbleSize" fallback:1.0];
    if (bubbleSize > 3.0) bubbleSize /= 15.0;                 // 旧值按"磅"存过
    bubbleSize = fmin(fmax(bubbleSize, 0.6), 2.0);

    /* 原版键名 = FontSize（二进制 CFString 0x…，见 DFYPET/objc_methods_with_addr.txt
     * 同源常量池）；ChatFontSize 是旧还原线自造键，读不到原版面板写的值。 */
    double fontSize = [prefs doubleForKey:@"FontSize" fallback:0.0];
    if (fontSize <= 0.0) fontSize = [prefs doubleForKey:@"ChatFontSize" fallback:1.0];
    if (fontSize > 3.0) fontSize /= 15.0;                      // 同上：15 → 1.0
    fontSize = fmin(fmax(fontSize, 0.7), 2.0);

    double bubbleSpeed = [prefs doubleForKey:@"BubbleSpeed" fallback:1.0];
    bubbleSpeed = fmin(fmax(bubbleSpeed, 0.2), 5.0);

    [self setBubbleSize:bubbleSize];
    [self setFontSize:fontSize];
    [self setBubbleSpeed:bubbleSpeed];
    /* 原版键 = AIChatSound（同上常量池）；SpeechEnabled 为旧还原线自造键。 */
    BOOL allowSpeech = [prefs boolForKey:@"AIChatSound"
                                fallback:[prefs boolForKey:@"SpeechEnabled" fallback:YES]];
    [self setTalkSound:allowSpeech];
    [self setSpeechSettings:@{ @"enabled": @(allowSpeech), @"speed": @([self bubbleSpeed]) }];
    (void)[[self speechSettings][@"enabled"] boolValue];

    if (![self speechAllowed]) [self stopSpeech];
    (void)[self shownLength];
    (void)[[self answer] length];
    [self scheduleDismiss];
    if ([self isViewLoaded]) {
        [[self view] setNeedsLayout];
        if (![self closed]) [self layoutBubbles];
    }

    // [Chenlin8023] 相册选图按钮跟随"接受图片"开关
    [[self photoButton] setHidden:![PDAIPreference(@"AIAcceptImages", @YES) boolValue]];

    [self updateColors];
}


#pragma mark - 发送

/// 263 条指令。发送消息。
/// 反汇编：pendingDictation → dictation → isActive → setDictationManualSend:
/// 逐条还原（imp 0x1c8d0 段）。
///   0x1c8ec pendingDictation → 0x1c8f8 cancelVoiceInput
///   0x1c900 dictation.isActive → 0x1c924 setDictationManualSend:YES + 0x1c938 finish
///   0x1c94c composer.text → stringByTrimmingCharactersInSet:（空白与换行）
///   0x1c990 text.length / 0x1c9a0 composer.images.count 两者皆空 → 返回
///   0x1c9c4 composer.markedTextRange（输入法组合中）→ 返回
///   0x1c9d8 closed → 返回
///   0x1ca04..0x1ca2c current[@"kind"] == @"ask" → 0x1ca50 submitAnswer:text:dismissed:
///   否则：stopSpeech → queue.removeAllObjects → sharedPlayer.unlock
///   0x1cae8 文本带图片时格式 @"%@%@［%lu 张图片］"，用换行分隔
///   末尾 enqueueUserText:images: 入队
- (void)send {
    if ([self pendingDictation]) {
        [self cancelVoiceInput];
    }
    if ([[self dictation] isActive]) {
        [self setDictationManualSend:YES];
        [[self dictation] finish];
    }

    NSString *text = [[[self composer] text] stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray *images = [_composer images];

    /* 发送链探针：send 全程静默，无法判断卡在哪一道闸。
     * 这四行落盘后可直接定位：文本为空 / 输入法未提交 / 已关闭 / 没有 sendHandler。 */
    PDDiagLog(@"[send] len=%lu images=%lu marked=%d closed=%d handler=%@ composer=%@",
              (unsigned long)text.length, (unsigned long)[images count],
              (int)([[self composer] markedTextRange] != nil), (int)[self closed],
              [self sendHandler] ? @"yes" : @"nil",
              [self composer] ? NSStringFromClass([[self composer] class]) : @"nil");

    if (text.length == 0 && [images count] == 0) { PDDiagLog(@"[send] bail: empty"); return; }
    if ([[self composer] markedTextRange]) { PDDiagLog(@"[send] bail: marked text"); return; }
    if ([self closed]) { PDDiagLog(@"[send] bail: closed"); return; }

    if ([[[self current] objectForKey:@"kind"] isEqual:@"ask"]) {
        [self submitAnswer:0 text:text dismissed:NO];
        return;
    }

    [self stopSpeech];
    [[self queue] removeAllObjects];
    [[PDSoundPlayer sharedPlayer] unlock];

    NSString *payload = text.length > 2000 ? [text substringToIndex:2000] : text;
    if ([images count] > 0) {
        payload = [NSString stringWithFormat:@"%@%@［%lu 张图片］",
                   payload,
                   payload.length ? @"\n" : @"",
                   (unsigned long)[images count]];
    }

    // 本地上屏 + 清输入区（0x1cb? 段）
    [self addUserLine:payload];
    [[self composer] resignFirstResponder];
    [[self inputBubble] setHidden:YES];
    [[self placeholder] setHidden:YES];

    if ([self preparingImages]) {
        [self refreshImages];
    }

    [self enqueueUserText:payload images:images];

    // [Chenlin8023] 原版二元签名：文本 + 图片（JPEG NSData）一起交给上层，
    // 经 PDAIPetRuntime sendText:images: 落入 PDChatService 请求链。
    if (self.sendHandler) self.sendHandler(payload, images);
    [self advanceQueue];

    // 发送完成：清空待发图片容器与托盘
    [_composer clearImages];
    [self syncImageTray];
}

/// 263→追加：接收 AI 回复。

#pragma mark - 逐字显示

/// 293 条指令。开始播放一条（逐字显示）。
// 0x1ff58  1164 B。为 current 铺一个 beat：ask 走 question 单拍，say 走 beats 数组逐拍。
- (void)beginBeat {
    if (![self current]) return;

    [self stopReveal];
    [[self replyScroll] setContentOffset:CGPointZero];
    [self setAnchorIndex:0];
    [self setShownLength:0];
    [self stopSpeech];

    if ([[[self current] objectForKeyedSubscript:@"kind"] isEqual:@"ask"]) {
        NSDictionary *inner = @{
            @"text":    [[self current] objectForKeyedSubscript:@"question"] ?: @"…",
            @"actions": @[],
            @"anchors": @[]
        };
        [self setBeat:inner];

        // ask 单拍时关闭钮挂在回复气泡上，且立刻可见
        [[self replyBubble] addSubview:[self closeButton]];
        [[self closeButton] setHidden:NO];
    } else {
        id beats = [[self current] objectForKeyedSubscript:@"beats"];
        [self setBeatIndex:[self beatIndex] + 1];
        if ([self beatIndex] >= [beats count]) {
            [self finishCurrent];
            return;
        }
        [self setBeat:[beats objectAtIndexedSubscript:[self beatIndex]]];
    }

    [self setAnswer:[[self beat] objectForKeyedSubscript:@"text"]];
    [[self replyLabel] setText:@"…"];   /* 原版初始占位 = 省略号（CFString 0xffef0），不是空串 */

    BOOL empty = ([self answer].length == 0);
    [[self replyBubble] setHidden:empty];

    NSArray *actions = [[self beat] objectForKeyedSubscript:@"actions"];
    if ([actions count] != 0) {
        void (^handler)(id) = [self actionsHandler];
        if (handler) handler(actions);
    }

    [[self view] setNeedsLayout];

    // 有按钮时留 0.45s 让按钮先落位，再开播
    NSTimeInterval wait = [actions count] ? 0.45 : 0.0;
    typeof(self) weakSelf = self;
    [self delay:wait block:^{
        typeof(self) s = weakSelf;
        if (!s) return;
        if ([[s answer] length] != 0) {
            [s startSpeech];
            [s revealNext];
        } else {
            [s scheduleDismiss];
        }
    }];
}

// 0x20e10  1576 B。按组合字符（不是 UTF-16 码元）推进一格，
// 顺带触发 anchors 回调、选音效、算下一格延迟。
- (void)revealNext {
    if ([self closed]) return;
    NSDictionary *snapshot = [self current];
    if (!snapshot) return;
    if ([self shownLength] >= [[self answer] length]) return;

    NSString *answer = [self answer];
    NSRange range = [answer rangeOfComposedCharacterSequenceAtIndex:[self shownLength]];
    NSString *chunk = [answer substringWithRange:range];   // 本格字符（可能是组合序列）

    [self setShownLength:range.location + range.length];
    [[self replyLabel] setText:[[self answer] substringToIndex:[self shownLength]]];

    // anchors：at <= shownLength 的全部触发，触发完推进 anchorIndex
    NSArray *anchors = [[self beat] objectForKeyedSubscript:@"anchors"];
    while ([self anchorIndex] < [anchors count]) {
        id anchor = [anchors objectAtIndexedSubscript:[self anchorIndex]];
        NSUInteger at = [[anchor objectForKeyedSubscript:@"at"] unsignedIntegerValue];
        if (at > [self shownLength]) break;

        void (^handler)(id) = [self actionsHandler];
        if (handler) {
            handler([anchor objectForKeyedSubscript:@"actions"]);
        }
        [self setAnchorIndex:[self anchorIndex] + 1];
    }

    [self layoutBubbles];

    // anchors 回调里可能已经把 current 换掉，那就别再往下排下一格
    if ([self current] != snapshot) return;

    // 纯标点/空白格不发声，用短延迟；有实字才走语音与音效
    /* 原版集合 = CFString 0xfcf50（revealNext.asm 0x210d8 处 adrp/add 实锤），
     * 比旧还原版多一个 \r。 */
    NSCharacterSet *allPunct = [NSCharacterSet characterSetWithCharactersInString:@" \n\r\t,.!?;:…，。！？；：、「」『』()（）"];
    BOOL punctuationOnly = ([chunk rangeOfCharacterFromSet:[allPunct invertedSet]].location == NSNotFound);

    if (!punctuationOnly) {
        if (![[[self current] objectForKeyedSubscript:@"silent"] boolValue]) {
            /* 原版 talkHandler 是零参块（revealNext.asm 0x21178：invoke(block)，无 payload），
             * 这里只当"逐格播报钩子"用，不带文本。 */
            void (^talk)(void) = [self talkHandler];
            if (talk) talk();

            if ([self speechAllowed] && ![self usingDoubao]) {
                PDSoundPlayer *player = [PDSoundPlayer sharedPlayer];
                NSArray *arguments = [NSArray arrayWithObjects:&chunk count:1];
                CGFloat anchorX = [self anchorPoint].x;
                CGFloat width = MAX([self view].bounds.size.width, 1.0);
                float pan = (float)((anchorX / width) * 2.0 - 1.0);
                [player playSound:@"babble" kind:@"talk" arguments:arguments pan:pan];
            }
        }
    }

    if ([self shownLength] >= [[self answer] length]) {
        // 本拍播完
        if ([[[self current] objectForKeyedSubscript:@"kind"] isEqual:@"ask"]) {
            [self showOptions];
        } else {
            [self scheduleDismiss];
        }
        return;
    }

    NSCharacterSet *sentencePunct = [NSCharacterSet characterSetWithCharactersInString:@",.!?;:…，。！？；：、"];
    BOOL noBreak = ([chunk rangeOfCharacterFromSet:sentencePunct].location == NSNotFound);

    // 无标点：按字符数 × 0.05s 起算；遇标点：固定 0.25s 停顿
    NSTimeInterval base = noBreak ? (double)range.length * 0.05 : 0.25;
    NSTimeInterval speed = [self bubbleSpeed];
    BOOL rush = [[[self current] objectForKeyedSubscript:@"rush"] boolValue];
    NSTimeInterval delay = base / (speed * (rush ? 6.0 : 1.0));

    typeof(self) weakSelf = self;
    [self delay:delay block:^{
        [weakSelf revealNext];
    }];
}

/// 停止揭示。
- (void)stopReveal {
    /* 原版（0x204b0）只作废 revealTimer，不清 _beat——
     * rushQueuedLines 停掉揭示后仍要靠 beat[@"anchors"] 继续走 revealNext。 */
    NSTimer *timer = [self revealTimer];
    if (timer) {
        [timer invalidate];
        [self setRevealTimer:nil];
    }
}


#pragma mark - 语音输入

#define kPDVoiceHUDTag 0x7E57

/* 录音/转写状态条：长按后屏幕上方显示「正在聆听…松手结束」，
 * 结束录音后切到「正在转写…」，避免用户误以为只是普通打字模式。 */
- (void)showVoiceHUD:(NSString *)text {
    if (![self isViewLoaded] || [self closed]) return;
    UIView *host = [self view];
    UILabel *hud = (UILabel *)[host viewWithTag:kPDVoiceHUDTag];
    if (![hud isKindOfClass:[UILabel class]]) {
        hud = [[UILabel alloc] initWithFrame:CGRectZero];
        hud.tag = kPDVoiceHUDTag;
        hud.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        hud.textColor = [UIColor whiteColor];
        hud.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.72];
        hud.textAlignment = NSTextAlignmentCenter;
        hud.layer.cornerRadius = 14.0;
        hud.clipsToBounds = YES;
        hud.userInteractionEnabled = NO;
        [host addSubview:hud];
    }
    hud.text = text ?: @"";
    PDDiagLog(@"[voice-hud] show text=%@", text ?: @"?");
    CGSize fit = [hud sizeThatFits:CGSizeMake([host bounds].size.width - 40.0, 40.0)];
    CGFloat w = MIN([host bounds].size.width - 32.0, ceil(fit.width) + 28.0);
    CGFloat top = [host safeAreaInsets].top + 12.0;
    hud.frame = CGRectMake(([host bounds].size.width - w) / 2.0, top, w, 28.0);
    if (![hud.layer animationForKey:@"pd.voice.pulse"]) {
        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue = @(1.0);
        pulse.toValue = @(0.55);
        pulse.duration = 0.7;
        pulse.autoreverses = YES;
        pulse.repeatCount = HUGE_VALF;
        [hud.layer addAnimation:pulse forKey:@"pd.voice.pulse"];
    }
    [host bringSubviewToFront:hud];
}

- (void)hideVoiceHUD {
    if (![self isViewLoaded]) return;
    PDDiagLog(@"[voice-hud] hide");
    UIView *hud = [[self view] viewWithTag:kPDVoiceHUDTag];
    [hud.layer removeAllAnimations];
    [hud removeFromSuperview];
}

/// 232 条指令。启动语音输入。
/// 反汇编：closed → pendingDictation → dictation → isActive
/// 逐条还原（imp 0x18a30 段，约 400 条指令）。
///   0x18a40  closed → 返回
///   0x18a4c/0x18a64  pendingDictation==NO 且 dictation.isActive → 返回
///   0x18a78  showComposer；0x18a80/0x18a8c inputFrame 非隐藏时 0x18aa0 stopSpeech
///   0x18ab4  composer resignFirstResponder
///   0x18acc  selectedRange → 0x18aec composer.text ?: @""
///   0x18b54/0x18b78  setDictationPrefix:[text substringToIndex:loc]
///                    setDictationSuffix:[text substringFromIndex:NSMaxRange]
///   0x18bc4  setDictationPlaceholder:composer.placeholder.text
///   0x18bd4  PDLocalizedString(@"正在开启语音输入…")（__ustring 里 9 个字符）
///   0x18c08  composer.placeholder.text = 上面那句
///   0x18c20  setPendingDictation:YES；0x18c2c setDictationManualSend:NO
///   0x18c34  全局 lease 计数器 +1 → setDictationAudioLease:
///   0x18c50  dictationRequest + 1 → setDictationRequest:
///   0x18c70  composer.textInputMode.primaryLanguage ?: [NSLocale preferredLanguages].firstObject
///   0x18d3c  [PDSoundPlayer sharedPlayer] setVoiceInputActive:YES completion:^(...)
///   0x18d5c  [[self view] setNeedsLayout]
- (void)startVoiceInput {
    if ([self closed]) return;

    /* 语音输入默认开启（与原版 1.2.1 一致：长按/语音按钮直接在输入框内录音转写）。
     * 保留一个不重编就能关闭的开关（排查/兼容用）：
     *     建 /var/mobile/Media/petdfy-voice-off → 重启桌面
     */
    static BOOL sPDVoiceEnabled = YES;
    static dispatch_once_t sPDVoiceOnce;
    dispatch_once(&sPDVoiceOnce, ^{
        BOOL disabled = [[NSFileManager defaultManager]
                         fileExistsAtPath:@"/var/mobile/Media/petdfy-voice-off"];
        sPDVoiceEnabled = !disabled;
        PDDiagLog(@"[voice] 语音输入=%@（关闭开关 /var/mobile/Media/petdfy-voice-off）",
                  sPDVoiceEnabled ? @"ON" : @"OFF");
    });
    if (!sPDVoiceEnabled) {
        return;
    }

    /*
     * 【长期改造】语音输入改为 toggle：
     *   · 已在录音 → 本次触发当作「结束录音」（手动发送语义）
     *     —— 这样「点宠物」就能结束连续录音，不再靠 VoiceEnhance.dylib 的 hook
     *   · 启动中（pendingDictation）→ 忽略重复点击
     *   · 未录音 → 走下面的启动流程
     */
    if ([[self dictation] isActive]) {
        [self setDictationManualSend:YES];
        [[self dictation] finish];
        return;
    }
    if ([self pendingDictation]) return;

    /* 输入框里的录音按钮点击时，输入框很可能已经打开且已有草稿；
     * 这时不能再走 showComposer（会把已输入文字清空），直接在当前输入框里录音。
     * 长按桌宠从关闭状态启动时才需要 showComposer。 */
    BOOL composerOpen = ![[self inputBubble] isHidden] && ![[self inputFrame] isHidden];
    if (!composerOpen) {
        self.voiceFocusSuppressed = YES;
        [self showComposer];
        self.voiceFocusSuppressed = NO;
    }
    [self stopSpeech];
    [self.composer resignFirstResponder];

    NSRange sel = [self.composer selectedRange];
    NSString *text = [self.composer text] ?: @"";
    if (sel.location > text.length) sel = NSMakeRange(text.length, 0);
    if (NSMaxRange(sel) > text.length) sel = NSMakeRange(sel.location, text.length - sel.location);

    [self setDictationPrefix:[text substringToIndex:sel.location]];
    [self setDictationSuffix:[text substringFromIndex:NSMaxRange(sel)]];
    [self setDictationPlaceholder:[[self.composer placeholder] text] ?: @""];

    [[self.composer placeholder] setText:PDLocalizedString(@"正在开启语音输入…")];
    [self showVoiceHUD:@"🎙 正在聆听… 松手结束"];

    [self setPendingDictation:YES];
    [self setDictationManualSend:NO];

    static unsigned long long gAudioLease = 0;
    gAudioLease += 1;
    [self setDictationAudioLease:(NSInteger)gAudioLease];

    [self setDictationRequest:([self dictationRequest] + 1)];

    NSString *language = [[self.composer textInputMode] primaryLanguage];
    if (language.length == 0) {
        language = [[NSLocale preferredLanguages] firstObject];
    }

    // ---- 0x18c? 起：给云语音输入装三组回调，再按语言启动 ----
    PDCloudVoiceInput *dictation = (PDCloudVoiceInput *)[self dictation];
    if (!dictation) {
        dictation = [PDCloudVoiceInput new];
        [self setDictation:dictation];
    }
    typeof(self) weakSelf = self;
    if ([dictation isKindOfClass:[PDCloudVoiceInput class]]) {
        NSInteger request = [self dictationRequest];
        [dictation setTextHandler:^(NSString *t) {
            PDChatController *strong = weakSelf;
            if (!strong || [strong dictationRequest] != request) return;
            [strong updateDictationText:t];
        }];
        [dictation setStateHandler:^(BOOL active) {
            PDChatController *strong = weakSelf;
            if (!strong || [strong dictationRequest] != request) return;
            if (!active) {
                [strong setPendingDictation:NO];
            } else {
                [strong showVoiceHUD:@"🎙 正在聆听… 松手结束"];
            }
        }];
        [dictation setCompletionHandler:^(NSString *transcript, NSError *error) {
            PDChatController *strong = weakSelf;
            if (!strong || [strong dictationRequest] != request) return;
            PDDiagLog(@"[voice] complete err=%@/%ld transcriptLen=%lu request=%ld",
                      error ? [error domain] : @"nil", error ? (long)[error code] : 0L,
                      (unsigned long)([transcript isKindOfClass:[NSString class]] ? transcript.length : 0),
                      (long)request);
            if (error) {
                [strong dictationFailed:error];
                return;
            }
            /* final 文本可能带标点/修正，补一次最终回填（partial 已实时显示）。 */
            if ([transcript isKindOfClass:[NSString class]] && transcript.length) {
                [strong finishDictationText:transcript];
            }
            [strong hideVoiceHUD];
        }];
        BOOL started = [dictation startWithLanguage:language];
        PDDiagLog(@"[voice] startWithLanguage=%d startError=%@",
                  (int)started, dictation.startError ?: @"nil");
        if (!started && dictation.startError) {
            [self dictationFailed:dictation.startError];
        }
    }

    [[PDSoundPlayer sharedPlayer] setVoiceInputActive:YES
                                          completion:^{
        PDChatController *strong = weakSelf;
        if (!strong) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [strong.view setNeedsLayout];
        });
    }];

    [[self view] setNeedsLayout];
    if (![self closed]) [self layoutBubbles];
}

/// 长按松手：结束本轮录音，等待云端 final 转写回填输入框。
- (void)endVoiceInput {
    PDCloudVoiceInput *dictation = (PDCloudVoiceInput *)[self dictation];
    if (!dictation || ![dictation isActive]) {
        PDDiagLog(@"[voice] end 忽略：未在录音");
        return;
    }
    PDDiagLog(@"[voice] end：结束录音等待转写");
    [self showVoiceHUD:@"✍️ 正在转写…"];
    [self setDictationManualSend:NO];   // 结果只回填输入框，不自动发送
    [dictation finish];
}

/// 235 条指令。听写结果回填。
/// 反汇编：dictationPrefix → dictationSuffix → typingAttributes
- (void)applyDictationText:(NSString *)text {
    if (![text isKindOfClass:[NSString class]]) return;
    _pendingDictation = NO;

    NSString *prefix = _dictationPrefix ?: @"";
    NSString *suffix = _dictationSuffix ?: @"";
    NSString *full = [NSString stringWithFormat:@"%@%@%@", prefix, text, suffix];

    _composer.text = full;

    // 手动发送模式：原版直接发。实机崩溃（SIGBUS @ objc_retain）就在这条链上：
    //   长按语音 → applyDictationText: → [self send] → sendHandler → PDChatService
    // SIGBUS 是访问非法指针，@try/@catch 兜不住，只能从入口切断。
    // 现在语音结果一律回填输入框，由用户自己点发送（那条路径已验证不崩）。
    if (_dictationManualSend) {
        _dictationManualSend = NO;
        PDDiagLog(@"[voice] 结果回填输入框（不再自动发送，规避 PDChatService SIGBUS）len=%lu",
                  (unsigned long)[full length]);
    }
    // 否则回填草稿，等用户确认
    _dictationScrollPending = YES;

    // 把听写结果拼进输入框（NSTextStorage 属性串替换，光标跟到末尾）
    if ([self closed]) return;

    prefix = [self dictationPrefix] ?: @"";
    suffix = [self dictationSuffix] ?: @"";
    NSString *incoming = [text isKindOfClass:[NSString class]] ? text : @"";

    NSMutableAttributedString *composed = [[NSMutableAttributedString alloc] initWithString:
        [NSString stringWithFormat:@"%@%@%@", prefix, incoming, suffix]
        attributes:[[self composer] typingAttributes] ?: @{}];

    UITextView *composer = [self composer];
    UIFont *font = [composer font];
    UIColor *color = [composer textColor];
    if (font && color) {
        [composed addAttributes:@{ NSFontAttributeName: font,
                                   NSForegroundColorAttributeName: color }
                          range:NSMakeRange(0, composed.length)];
    }

    NSTextStorage *storage = [composer textStorage];
    [storage beginEditing];
    NSRange all = NSMakeRange(0, [storage length]);
    [storage replaceCharactersInRange:all withAttributedString:composed];
    [storage endEditing];

    NSString *finalText = [storage string];
    if ([finalText isEqualToString:[composer text]]) {
        [composer setSelectedRange:NSMakeRange(finalText.length, 0)];
    } else {
        [composer setText:finalText];
        [composer setSelectedRange:NSMakeRange(finalText.length, 0)];
    }
    if ([finalText hasPrefix:prefix]) {
        (void)[finalText substringFromIndex:prefix.length];
    }

    if ([self respondsToSelector:@selector(textViewDidChange:)]) {
        [self textViewDidChange:composer];
    }
    [[self view] setNeedsLayout];
}


#pragma mark - 表格数据源


#pragma mark - 关闭


#pragma mark - 初始化（批次 A · 逐指令核对）

// initWithCompletion: 0x17fb4（4 条）：取默认锚点常量后尾调 initWithAnchorPoint:completion:
// Assumed：默认锚点槽 0xf8a10 是导入符号 CGPointZero（bind #321）。
//   验证动作：dyld bind 序号表比对 0x141 → 符号名。
- (id)initWithCompletion:(void (^)(void))completion {
    return [self initWithAnchorPoint:CGPointZero completion:completion];
}

// initWithAnchorPoint:completion: 0x17fc4（80 条）
//   objc_msgSendSuper2(initWithNibName:nil bundle:nil)
//   → 锚点 stp d9,d8 写入 ivar[0x450]（CGPoint）
//   → [completion copy] 写入 ivar[0x454]（dismissHandler）
//   → 五次 objc_opt_new 写入 0x458/0x45c/0x460/0x464/0x468
//   → reloadPreferences
// Assumed：五个数组依次为 queue / optionButtons / images / imageButtons / userBubbles
//   （按 ivar 偏移顺序对应，未逐个验证偏移值）。
- (id)initWithAnchorPoint:(CGPoint)anchorPoint completion:(void (^)(void))completion {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _anchorPoint = anchorPoint;
        _dismissHandler = [completion copy];
        _queue = [NSMutableArray new];
        _optionButtons = [NSMutableArray new];
        _images = [NSMutableArray new];
        _imageButtons = [NSMutableArray new];
        _userBubbles = [NSMutableArray new];
        [self reloadPreferences];
    }
    return self;
}

// loadView 0x18104（47 条）：[[UIView alloc] initWithFrame:[UIScreen mainScreen].bounds]，
//   backgroundColor = clearColor，setView:。
/// 0x18104  188 B。根视图是自绘透传容器，不是 UIView。
- (void)loadView {
    self.view = [[PDChatPassthroughView alloc] initWithFrame:[UIScreen mainScreen].bounds];
    [[self view] setBackgroundColor:[UIColor clearColor]];
}

// viewDidAppear: 0x1945c（19 条）：super + notifyConfirmationShown
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self notifyConfirmationShown];
}

// button:action: 0x182a8（34 条）：UIButton buttonWithType:1(System)，
//   setTitle:forState:0，addTarget:self action: forControlEvents:0x40(TouchUpInside)
- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

#pragma mark - 确认状态（批次 A）

// confirmationPinned 0x194a8（47 条）
- (BOOL)confirmationPinned {
    NSDictionary *cur = self.current;
    if (![cur[@"confirm"] boolValue]) return NO;
    return [cur[@"id"] isEqual:self.shownConfirmationID];
}

// notifyConfirmationShown 0x19564（195 条）：可见性链 + 祖先 alpha 检查 + 提交
//   current[@"confirm"] 为假 / id 为空 / id 已上报 / 已关闭 → 直接返回
//   可见性：view.window 非空、window/view/replyBubble 均未隐藏、replyLabel 有文字、
//           replyBubble.frame 与 view.bounds 相交
//   透明度：replyBubble 及其所有 superview 的 alpha 必须 > 0.01（常量 0xc5cc8）
//   通过后：shownConfirmationID = id；confirmationAnchor = anchorPoint；回调 handler(id)
- (void)notifyConfirmationShown {
    if (self.closed) return;
    NSDictionary *cur = self.current;
    if (![cur[@"confirm"] boolValue]) return;

    NSString *cid = cur[@"id"];
    if (![cid isKindOfClass:[NSString class]] || cid.length == 0) return;
    if ([cid isEqual:self.shownConfirmationID]) return;

    UIWindow *window = self.view.window;
    if (!window) return;
    if (window.isHidden) return;
    if (self.view.isHidden) return;
    if (self.replyBubble.isHidden) return;
    if (self.replyLabel.text.length == 0) return;
    if (!CGRectIntersectsRect(self.replyBubble.frame, self.view.bounds)) return;

    const CGFloat kMinAlpha = 0.01;
    if (self.replyBubble.alpha <= kMinAlpha) return;
    for (UIView *v = self.replyBubble.superview; v != nil; v = v.superview) {
        if (v.isHidden) return;
        if (v.alpha <= kMinAlpha) return;
    }

    self.shownConfirmationID = cid;
    self.confirmationAnchor = self.anchorPoint;
    void (^handler)(NSString *) = self.confirmationShownHandler;
    if (handler) handler(cid);
}

// updateAnchorPoint: 0x19870（47 条）
//   x/y 非有限 → 返回；与当前锚点相等 → 返回；写入；
//   视图未加载 → 返回；未关闭 → 尾调 repositionBubbles
- (void)updateAnchorPoint:(CGPoint)point {
    if (!isfinite(point.x) || !isfinite(point.y)) return;
    if (CGPointEqualToPoint(point, self.anchorPoint)) return;
    _anchorPoint = point;
    if (!self.isViewLoaded) return;
    if (!self.closed) [self repositionBubbles];
}

// keyboardChanged: 0x1992c（76 条）：从通知 userInfo 取
//   UIKeyboardFrameEndUserInfoKey（0x11fc18 槽）→ 转为 view 坐标 → 存 keyboardFrame
//   → setNeedsLayout
- (void)keyboardChanged:(NSNotification *)note {
    NSValue *value = note.userInfo[UIKeyboardFrameEndUserInfoKey];
    CGRect frame = value.CGRectValue;
    CGFloat viewH = 0.0;
    if (self.isViewLoaded) {
        frame = [self.view convertRect:frame fromView:nil];
        viewH = CGRectGetHeight([[self view] bounds]);
    }
    /* 键盘通知的 rect 偶尔以屏幕/窗口为基准，转换后 origin.y 会变成 0 或负数，
     * 直接把气泡顶到屏幕顶部（实机反馈）。这里只信任高度，统一从屏幕底部
     * 反推键盘上沿。 */
    if (viewH > 1.0) {
        CGFloat h = CGRectGetHeight(frame);
        if (h > 1.0 && h < viewH) {
            frame = CGRectMake(0, viewH - h, CGRectGetWidth([[self view] bounds]), h);
        }
    }
    _keyboardFrame = frame;
    [self.view setNeedsLayout];

    UIWindow *hostWindow = [[self view] window];
    UIScreen *screen = [hostWindow screen] ?: [UIScreen mainScreen];
    if (screen) {
        (void)[screen coordinateSpace];
    }
}


// keyboardHidden: 0x19a5c（25 条）：keyboardFrame = CGRectZero → setNeedsLayout
- (void)keyboardHidden:(NSNotification *)note {
    _keyboardFrame = CGRectZero;
    [self.view setNeedsLayout];
}

#pragma mark - 关闭（批次 A）

// close 0x22010（85 条）
//   closed 已置位 → 返回
//   置 closed → cancelVoiceInput / stopSpeech / stopReveal
//   dismissTimer invalidate + 置 nil → setThinking:NO → composer resignFirstResponder
//   有 parent 且有 presenting → dismissViewControllerAnimated:NO completion:dismissHandler
//   否则直接调用 dismissHandler
- (void)close {
    if (self.closed) return;
    self.closed = YES;
    [self cancelVoiceInput];
    [self stopSpeech];
    [self stopReveal];
    [self.dismissTimer invalidate];
    self.dismissTimer = nil;
    [self setThinking:NO];
    [_composer resignFirstResponder];

    if (self.parentViewController && self.presentingViewController) {
        [self dismissViewControllerAnimated:NO completion:self.dismissHandler];
        return;
    }
    void (^handler)(void) = self.dismissHandler;
    if (handler) handler();
}

// dealloc 0x22164（60+ 条）：释放前把进行中的听写取消
//   dictation 非空 → cancelWithCompletion:（带一个捕获 block）
//   dictation 为空但 pendingDictation → 走取消路径
// Inferred：block 体内具体动作未逐条还原，这里只保留必要的清理顺序。
- (void)dealloc {
    if (_dictation) {
        [_dictation cancelWithCompletion:^{}];
    } else if (self.pendingDictation) {
        [self cancelVoiceInput];
    }

    if ([self dictationAudioLease] != 0) {
        [[PDSoundPlayer sharedPlayer] setVoiceInputActive:NO completion:nil];
    }
    id speech = [self speech];
    if ([speech respondsToSelector:@selector(stop)]) {
        [speech performSelector:@selector(stop)];
    }
    // build.99：三个定时器都可能为 nil，字面量组数组会抛（同类崩溃）
    for (NSTimer *timer in @[[self revealTimer] ?: [NSNull null],
                             [self dismissTimer] ?: [NSNull null],
                             [self dictationRevealTimer] ?: [NSNull null]]) {
        if ([timer isKindOfClass:[NSTimer class]]) [timer invalidate];
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}


// MARK: - 输入框与听写（批次 B）

// Observed 0x19ac0
- (void)showComposer {
    PDDiagLog(@"showComposer: entry closed=%d current=%@", (int)[self closed],
           [self current][@"kind"] ?: @"none");
    if ([self closed]) {
        PDDiagLog(@"showComposer SKIP: closed");
        return;
    }
    [self cancelVoiceInput];
    [self loadViewIfNeeded];
    // 0xfaf10 / 0xfc770：kind == ask 时不弹输入框
    if ([self.current[@"kind"] isEqual:@"ask"]) {
        PDDiagLog(@"showComposer SKIP: current is ask");
        return;
    }
    [self stopSpeech];
    [self stopReveal];
    [[self dismissTimer] invalidate];
    [self setDismissTimer:nil];
    [self setCurrent:nil];
    [self resetOptions];
    [[self inputBubble] setHidden:NO];
    [[self inputBubble] addSubview:[self inputFrame]];
    [[self inputBubble] addSubview:[self closeButton]];
    [[self inputFrame] setHidden:NO];
    [[self closeButton] setHidden:NO];
    // 0xfc670
    [[self composer] setText:@""];
    [[(PDComposerTextView *)[self composer] placeholder] setText:PDLocalizedString(@"输入想说的话…")];
    [[(PDComposerTextView *)[self composer] placeholder] setHidden:NO];
    [self setThinking:NO];
    [[self view] setNeedsLayout];
    typeof(self) weakSelf = self;
    /* 先把窗口切成 key，再 defer 聚焦。
     * 顺序反过来（先成为第一响应者、随后 textViewDidBeginEditing 里再切窗口）
     * 会让输入法把「窗口切换」当成组合结束并补一个空格 ——
     * 实机就是「第一个字母自动空格」。setChatKeyboardFocus: 已改为幂等。 */
    void (^focusFirst)(BOOL) = [self keyboardFocusHandler];
    if (!self.voiceFocusSuppressed) {
        if (focusFirst) {
            focusFirst(YES);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf.composer becomeFirstResponder];
        });
    } else {
        PDDiagLog(@"[voice-focus] suppressed (dictation composer shown without keyboard)");
    }

    if (![[self replyBubble] isHidden]) [[self replyBubble] setHidden:YES];
    (void)[[self placeholder] text];
    /* [Chenlin8023] 探针：输入气泡最终几何（还原版布局缺口的主要观测点） */
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) strongSelf = self;
        if (!strongSelf) return;
        PDDiagLog(@"showComposer: bubbles input=%@ reply=%@ view=%@",
               NSStringFromCGRect([strongSelf.inputBubble frame]),
               NSStringFromCGRect([strongSelf.replyBubble frame]),
               NSStringFromCGRect([[strongSelf view] frame]));
    });
}


// Observed 0x1a998
- (void)stopDictationRevealTimer {
    [[self dictationRevealTimer] invalidate];
    [self setDictationRevealTimer:nil];
}

// Observed 0x1a598
- (void)updateDictationText:(id)text {
    if (text == nil) {
        return;
    }
    if ([self closed]) {
        return;
    }
    if ([self dictationReveal] == nil) {
        [self setDictationReveal:[PDVoiceTextReveal new]];
    }
    [[self dictationReveal] updateText:text
                               atTime:[[NSProcessInfo processInfo] systemUptime]];
    [self scheduleDictationReveal];
}

// Observed 0x1a670
- (void)scheduleDictationReveal {
    [self stopDictationRevealTimer];
    if (![[self dictationReveal] isPending]) {
        return;
    }
    if ([self closed]) {
        return;
    }
    double now = [[NSProcessInfo processInfo] systemUptime];
    double delay = [[self dictationReveal] nextAdvanceTime] - now;
    if (delay < 0.0) {
        delay = 0.0;
    }
    typeof(self) weakSelf = self;
    unsigned long long request = [self dictationRequest];
    NSTimer *timer = [NSTimer timerWithTimeInterval:delay
                                            repeats:NO
                                              block:^(NSTimer *t) {
        __strong typeof(weakSelf) self_ = weakSelf;
        if (self_ == nil) {
            return;
        }
        if ([self_ closed]) {
            return;
        }
        if ([self_ dictationRequest] != request) {
            return;
        }
        if ([self_ dictationRevealTimer] != t) {
            [t invalidate];
            return;
        }
        [self_ setDictationRevealTimer:nil];
        [[self_ dictationReveal] advanceAtTime:[[NSProcessInfo processInfo] systemUptime]];
        [self_ applyDictationText:[[self_ dictationReveal] displayedText]];
        [self_ scheduleDictationReveal];
    }];
    [self setDictationRevealTimer:timer];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

// Observed 0x1a9e4
- (void)finishDictationText:(id)text {
    [self stopDictationRevealTimer];
    if ([text length] != 0) {
        [[self dictationReveal] finishWithText:text];
    } else {
        [[self dictationReveal] flush];
    }
    [self applyDictationText:[[self dictationReveal] displayedText]];
    if (text == nil || [self closed]) {
        return;
    }
    NSString *prefix = [self dictationPrefix] ?: @"";
    NSString *suffix = [self dictationSuffix] ?: @"";
    NSString *assembled = [NSString stringWithFormat:@"%@%@%@", prefix, text, suffix];
    if ([[[self composer] text] isEqualToString:assembled]) {
        [self setDictationScrollPending:YES];
        return;
    }
    NSMutableDictionary *attrs = [[[self composer] typingAttributes] mutableCopy];
    if (attrs != nil) {
        if ([[self composer] font] != nil) {
            attrs[NSFontAttributeName] = (__bridge id)[[self composer] font];
        }
        if ([[self composer] textColor] != nil) {
            attrs[NSForegroundColorAttributeName] = [[self composer] textColor];
        }
    }
    NSAttributedString *as =
        [[NSAttributedString alloc] initWithString:assembled attributes:attrs];
    NSTextStorage *storage = [[self composer] textStorage];
    NSRange all = NSMakeRange(0, [storage length]);
    [storage beginEditing];
    [storage replaceCharactersInRange:all withAttributedString:as];
    [storage endEditing];
    [[self composer] setSelectedRange:NSMakeRange([prefix length] + [text length], 0)];
    [self textViewDidChange:[self composer]];
    [[self composer] setNeedsLayout];
    [self setDictationScrollPending:YES];
}

// Observed 0x1ae54（尾段两个 setVoiceInputActive 分支为 Inferred）
- (void)cancelVoiceInput {
    [self hideVoiceHUD];
    // 0x19a6c：停逐字定时器 → flush → 应用已显示文本 → 复位听写状态与请求号
    [self stopDictationRevealTimer];
    PDVoiceTextReveal *reveal = [self dictationReveal];
    [reveal flush];
    NSString *displayed = [[self dictationReveal] displayedText];
    if ([displayed length] > 0) {
        [self applyDictationText:displayed];
    }
    [self setDictationReveal:nil];

    BOOL pending = [self pendingDictation];
    id activeDictation = [self dictation];
    [self setPendingDictation:NO];
    [self setDictationRequest:[self dictationRequest] + 1];
    [self setDictation:nil];
    [self setDictationManualSend:NO];

    NSString *placeholder = [self dictationPlaceholder];
    if ([placeholder length] > 0) {
        [[self composer] setText:placeholder];
        [self setDictationPlaceholder:placeholder];
    }
    (void)pending; (void)activeDictation;

    NSInteger lease = (NSInteger)[self dictationAudioLease];
    if (lease != 0) {
        [[PDSoundPlayer sharedPlayer] setVoiceInputActive:NO completion:nil];
        if ([activeDictation respondsToSelector:@selector(cancelWithCompletion:)]) {
            [activeDictation performSelector:@selector(cancelWithCompletion:) withObject:nil];
        }
    }
    [self setDictationPrefix:@""];
    [self setDictationSuffix:@""];
}


// Observed 0x1b0ec（四个域名分支逐条比对）
- (void)dictationFailed:(NSError *)error {
    // 0x19ce8：先取消听写；CloudVoiceInput 与 VoiceService（helper/协议）都提示
    PDDiagLog(@"[voice] failed domain=%@ code=%ld stage=%@ helper=%@",
              [error domain] ?: @"nil", (long)[error code],
              error.userInfo[@"stage"] ?: @"-",
              error.userInfo[@"helper"] ?: @"-");
    [self cancelVoiceInput];

    /* helper 的 NSLog/stderr 已由 spawn 重定向到 Media；失败时把尾部带进 diag，
     * 下一轮就不必再让用户去 Filza 单独取 .err。 */
    NSString *errPath = @"/var/mobile/Media/petdfy-voice.err";
    NSFileHandle *errHandle = [NSFileHandle fileHandleForReadingAtPath:errPath];
    if (errHandle) {
        @try {
            unsigned long long size = [errHandle seekToEndOfFile];
            unsigned long long tail = size > 512 ? size - 512 : 0;
            [errHandle seekToFileOffset:tail];
            NSData *data = [errHandle readDataToEndOfFile];
            NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (text.length) {
                text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
                PDDiagLog(@"[voice-stderr] %@", text);
            }
            [errHandle closeFile];
        } @catch (NSException *e) {
            (void)e;
        }
    }

    BOOL fromVoice = [[error domain] isEqual:@"PetDFY.CloudVoiceInput"]
                  || [[error domain] isEqual:@"PetDFY.VoiceService"];
    NSInteger code = [error code];
    if (!fromVoice) return;

    NSString *message = code == -1 ? @"麦克风不可用，请检查权限。" : @"语音输入失败，请重试。";
    self.voiceFocusSuppressed = YES;
    [self showComposer];
    self.voiceFocusSuppressed = NO;
    [[self composer] setText:message];
    (void)[[self placeholder] text];
    [self setPendingDictation:NO];

    if ([self respondsToSelector:@selector(enqueuePresentation:)]) {
        [self performSelector:@selector(enqueuePresentation:)
                   withObject:@{ @"kind": @"error", @"text": message }];
    }
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, message);
    (void)NSURLErrorDomain;
}


// Observed 0x1b3cc
- (void)hideComposer {
    [self cancelVoiceInput];
    if ([[[self current] objectForKeyedSubscript:@"kind"] isEqualToString:@"ask"]) {
        [self submitAnswer:-1 text:@"" dismissed:YES];
        return;
    }
    [[self composer] resignFirstResponder];
    [[self inputBubble] setHidden:YES];
    [self advanceQueue];
}

// Observed 0x1ba20
- (void)textViewDidBeginEditing:(UITextView *)textView {
    void (^handler)(BOOL) = [self keyboardFocusHandler];
    if (handler) {
        handler(YES);
    }
    [self setKeyboardFrame:CGRectZero];
    [self updateColors];
    [[self view] setNeedsLayout];
}

// Observed 0x1bac8
- (void)textViewDidChange:(UITextView *)textView {
    BOOL empty = ([textView text].length == 0);
    [[(PDComposerTextView *)[self composer] placeholder] setHidden:empty];
    /* 输入法组合期间不要重排整个面板。
     * 布局会改输入框的 frame，而 UITextView 在组合态被改尺寸时，
     * 系统会在组合边界补一个空格 —— 实机上就是「打第一个字母自动空格，
     * 从第二个字母起才连贯」。组合结束后（markedTextRange 为 nil）再重排。 */
    if ([textView markedTextRange] != nil) {
        return;
    }
    /* 立即重排，不再等下一次 viewDidLayoutSubviews：输入第二行时气泡要同步长高，
     * 否则会先裁掉首行、等到第三行才撑开。 */
    [self layoutBubbles];
    [textView scrollRangeToVisible:[textView selectedRange]];
    [[self view] setNeedsLayout];
}

// Observed 0x1b968
- (void)textViewDidEndEditing:(UITextView *)textView {
    void (^handler)(BOOL) = [self keyboardFocusHandler];
    if (handler) {
        handler(NO);
    }

    [self setKeyboardFrame:CGRectZero];
    [self updateColors];
    [[self view] setNeedsLayout];
}


// Observed 0x1bb74
- (BOOL)textView:(UITextView *)textView
        shouldChangeTextInRange:(NSRange)range
        replacementText:(NSString *)text {
    if (textView != [self composer]) {
        return YES;
    }
    if (![self returnSends]) {
        return YES;
    }
    if ([textView markedTextRange] != nil) {
        return YES;
    }
    if ([[self dictation] isActive]) {
        return YES;
    }
    if ([text isEqualToString:@"\n"]) {
        [self send];
        return NO;
    }
    return YES;
}

- (void)setTurnBusy:(BOOL)arg1 error:(id)arg2 {
    // 0x1f05c  496 指令
    if ([self closed]) {
        return;
    }
    [self loadViewIfNeeded];
    [self setTurnBusy:arg1];
    if (!arg2) {
        if ([self current] == nil) {
            [self advanceQueue];
        }
        return;
    }
    NSString *detail = [(NSError *)arg2 localizedDescription];
    NSString *text = [NSString stringWithFormat:PDLocalizedString(@"没连上：%@"), detail];
    NSDictionary *inner = @{ @"text": text, @"actions": @[], @"anchors": @[] };
    NSDictionary *op = @{ @"kind": @"say", @"silent": @YES, @"beats": @[ inner ] };
    [self enqueuePresentation:op];
}

- (void)enqueuePresentation:(id)arg1 {
    // 0x1f24c  856 指令
    NSDictionary *op = (NSDictionary *)arg1;
    if ([self closed]) {
        return;
    }
    [self loadViewIfNeeded];
    NSString *opKind = [op objectForKeyedSubscript:@"kind"];
    if ([[op objectForKeyedSubscript:@"silent"] boolValue]) {
        if (![[self inputBubble] isHidden]) {
            [self cancelVoiceInput];
            [[self composer] resignFirstResponder];
            [[self inputBubble] setHidden:YES];
        }
    }
    if ([opKind isEqual:@"closeAsk"]) {
        NSArray *queue = [self queue];
        NSIndexSet *hits = [queue indexesOfObjectsPassingTest:^BOOL(id obj, NSUInteger idx, BOOL *stop) {
            return [[obj objectForKeyedSubscript:@"id"] isEqual:[op objectForKeyedSubscript:@"id"]];
        }];
        [[self queue] removeObjectsAtIndexes:hits];
        if ([[[self current] objectForKeyedSubscript:@"id"] isEqual:[op objectForKeyedSubscript:@"id"]]) {
            [self finishCurrent];
        }
        return;
    }
    {
        NSArray *queue = [self queue];
        NSIndexSet *hits = [queue indexesOfObjectsPassingTest:^BOOL(id obj, NSUInteger idx, BOOL *stop) {
            return [[obj objectForKeyedSubscript:@"kind"] isEqual:@"ask"]
                && ![[obj objectForKeyedSubscript:@"confirm"] boolValue];
        }];
        [[self queue] removeObjectsAtIndexes:hits];
    }
    if ([[[self current] objectForKeyedSubscript:@"kind"] isEqual:@"ask"]) {
        if (![[[self current] objectForKeyedSubscript:@"confirm"] boolValue]) {
            [self stopSpeech];
            [self stopReveal];
            [self resetOptions];
            [self setCurrent:nil];
        }
    }
    if ([[op objectForKeyedSubscript:@"confirm"] boolValue]) {
        [self rushQueuedLines];
    }
    [[self queue] addObject:op];
    [self advanceQueue];
}


#pragma mark - 队列 / 生命周期

// 0x1fa4c, 120 指令。队列泵：当前无在播项且输入气泡已收起时取下一项。
- (void)advanceQueue {
    if ([self closed]) return;
    if ([self current]) return;
    if (![[self inputBubble] isHidden]) return;
    [[self dismissTimer] invalidate];
    [self setDismissTimer:nil];

    if ([[self queue] count] == 0) {
        // 队列空了：气泡/思考态跟随 turnBusy 回落
        [self setBusy:[self turnBusy]];
        [[self replyBubble] setHidden:![self busy]];
        [self setThinking:[self busy]];
        [[self view] setNeedsLayout];
        if ([self busy]) return;

        // 静默 1.0s 后仍无活可干且输入气泡收着 → 自动关面板
        typeof(self) weakSelf = self;
        NSTimer *timer = [NSTimer timerWithTimeInterval:1.0
                                                repeats:NO
                                                  block:^(NSTimer *t) {
            typeof(self) s = weakSelf;
            if (!s) return;
            if ([s current]) return;
            if ([[s queue] count] != 0) return;
            if ([s turnBusy]) return;
            if (![[s inputBubble] isHidden]) return;
            [s close];
        }];
        [self setDismissTimer:timer];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
        return;
    }

    BOOL (^busy)(void) = [self bodyBusyProvider];
    if (busy && busy()) {
        // 身体动作未播完，0.1s 后重试
        typeof(self) weakSelf = self;
        [self delay:0.1 block:^{ [weakSelf advanceQueue]; }];
        return;
    }

    [self setCurrent:[[self queue] firstObject]];
    [[self queue] removeObjectAtIndex:0];
    // beatIndex 从 -1 起算，beginBeat 里先 ++ 再取，首个 beat 才是 beats[0]
    [self setBeatIndex:-1];
    [self setBusy:NO];
    [self setThinking:NO];
    [self resetOptions];
    [self beginBeat];
}

// 0x21d20, 172 指令
- (void)finishCurrent {
    BOOL resume = [[[self current] objectForKeyedSubscript:@"resumeComposer"] boolValue];
    [self stopSpeech];
    [self stopReveal];
    [[self dismissTimer] invalidate];
    [self setDismissTimer:nil];
    [self resetOptions];
    [self setCurrent:nil];
    [self setBeat:nil];
    [[self replyBubble] setHidden:YES];
    if (resume) {
        [self showComposer];
    } else {
        [self advanceQueue];
    }
}

// 0x20598, 76 指令
- (void)stopSpeech {
    [[self speech] cancel];
    [self setUsingDoubao:NO];
}

// 0x23263, 156 指令
- (BOOL)speechAllowed {
    if (![self talkSound]) return NO;
    BOOL (^provider)(void) = [self soundEnabledProvider];
    if (provider) return provider();
    return [PDAIPreference(@"Sound", @YES) boolValue];
}

// 0x22310, 364 指令
- (void)resetOptions {
    [self setOptionsVisible:NO];
    [[self composer] resignFirstResponder];
    [[self optionButtons] removeAllObjects];
    [[self inputFrame] setHidden:NO];
    [[self closeButton] setHidden:YES];
    [[self view] setNeedsLayout];

    [self cancelVoiceInput];
    for (UIView *option in [self optionButtons]) [option removeFromSuperview];
}


// 0x21417, 172 指令
- (void)removeUserLine:(UIView *)line {
    [line removeFromSuperview];
    [[self userBubbles] removeObject:line];
    [[self view] setNeedsLayout];
}

// 0x22265, 168 指令
// [Chenlin8023] composer 现在是图片数据源，托盘删除要同步到 composer 容器；
// 原实现只删托盘条目，下次 syncImageTray 会"复活"已删图片。
- (void)removeImage:(UIButton *)button {
    NSUInteger idx = [button tag];
    if (idx < [[self images] count]) {
        [[self images] removeObjectAtIndex:idx];
        [[self composer] removeImageDataAtIndex:idx];
        [self refreshImages];
    }
}

// 0x19279 附近, 100 指令
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self updateColors];
}

// 0x19279, 100 指令
- (BOOL)textViewShouldBeginEditing:(UITextView *)textView {
    [self cancelVoiceInput];
    void (^handler)(BOOL) = [self keyboardFocusHandler];
    if (handler) handler(YES);
    return YES;
}

// 0x24580, 144 指令
- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    if (scrollView != [self replyScroll]) return;
    [[self dismissTimer] invalidate];
    [self setDismissTimer:nil];
}

// 0x24227, 76 指令
- (void)pickOption:(UIButton *)button {
    NSDictionary *cur = [self current];
    if (![[cur objectForKeyedSubscript:@"kind"] isEqual:@"ask"]) return;
    [self stopSpeech];
    if ([[cur objectForKeyedSubscript:@"confirm"] boolValue]) return;
    id option = [[cur objectForKeyedSubscript:@"options"] objectAtIndexedSubscript:(NSUInteger)[button tag]];
    [self submitAnswer:(long long)[button tag] text:option dismissed:NO];
}
// ─────────────────────────────────────────────────────────────
// 第二批：呈现队列的调度、气泡布局、图片托盘、选项、定时收起、语音引擎分派
// 对应反汇编 0x20cc4 / 0x1d6ac / 0x1eaa0 / 0x1e1d8 / 0x1d9f4 / 0x1dc38 /
//            0x1f6a0 / 0x214a4 / 0x217b0 / 0x21978 / 0x21eb0 / 0x21f64 /
//            0x205e4 / 0x21d20
// ─────────────────────────────────────────────────────────────

/// 打字机步进：停掉当前节拍 → 建一个一次性定时器挂到主 RunLoop。
/// Observed：stopReveal / max(interval, 常量) / timerWithTimeInterval:repeats:NO /
///           setRevealTimer: / [[NSRunLoop mainRunLoop] addTimer:forMode:NSDefaultRunLoopMode]
/// Inferred：定时器回调里先摘掉 revealTimer 再执行传入的 block（块体在 0x20df0，
///           对捕获的 self 发消息，具体选择器未逐条还原）
- (void)delay:(double)seconds block:(void (^)(void))block {
    // 0x1f594：先停上一个 reveal，再建一次性定时器挂到 mainRunLoop（common modes）
    [self stopReveal];
    NSTimer *timer = [NSTimer timerWithTimeInterval:seconds repeats:NO block:^(NSTimer *t) {
        if (block) block();
    }];
    [self setRevealTimer:timer];
    [[NSRunLoop mainRunLoop] addTimer:[self revealTimer] forMode:NSRunLoopCommonModes];
}



/// 气泡重排：输入气泡贴底、回复气泡贴输入气泡上方、用户气泡自下而上堆叠。
/// Observed：confirmationPinned/confirmationAnchor/anchorPoint、composer 第一响应者时读
///           keyboardFrame、inputBubble/replyBubble 的 isHidden 决定是否让位、
///           userBubbles 用 reverseObjectEnumerator 逆序遍历并逐个 placeBubble、
///           末尾按 safeAreaInsets 调 setHidden:。
/// Inferred：气泡间距常量与 bottom 递减量（浮点常量未逐位还原）。
- (void)repositionBubbles {
    /* 0x1d6ac  840 B（DFYPET/repositionBubbles.c 逐段核对）。
     * 只做"原位重排"：主气泡（输入或回复，谁可见排谁）贴锚点带，
     * 用户气泡自底向上收拢；不改尺寸、不换页、不删行。 */
    double unit = [self unit];
    if (unit <= 0) return;

    CGPoint anchor = [self confirmationPinned] ? [self confirmationAnchor] : [self anchorPoint];
    unit = [self unit];
    CGFloat bottom = MIN(anchor.y, [[self view] bounds].size.height) - unit * 8.0;

    if ([[self composer] isFirstResponder]) {
        CGFloat viewH = [[self view] bounds].size.height;
        CGFloat safeTop = [[self view] safeAreaInsets].top;
        CGFloat kbH = CGRectGetHeight([self keyboardFrame]);
        CGFloat kbTop = (kbH > 1.0 && kbH < viewH) ? (viewH - kbH) : 0.0;
        if (kbTop > safeTop + 40.0) {
            bottom = MIN(bottom, kbTop - unit * 8.0);
        }
    }

    UIView *main = nil;
    if (![[self inputBubble] isHidden]) {
        main = [self inputBubble];
    } else if (![[self replyBubble] isHidden]) {
        main = [self replyBubble];
    }

    CGFloat center = anchor.x + unit * 26.0;
    CGFloat centerX = center;
    if (main) {
        CGSize sz = [main bounds].size;
        bottom = [self placeBubble:main size:sz bottom:bottom center:center];
        centerX = CGRectGetMidX([main frame]);
    }

    bottom = bottom - unit * 8.0;
    for (UIView *bubble in [[self userBubbles] reverseObjectEnumerator]) {
        CGSize sz = [bubble bounds].size;
        [bubble setHidden:(bottom - sz.height < [[self view] safeAreaInsets].top + unit * 8.0)];
        bottom = [self placeBubble:bubble size:sz bottom:bottom center:centerX] - unit * 8.0;
    }
}


/// 图片托盘重建：清掉旧按钮，按 images 逐张建圆角按钮塞进 imageTray。
/// Observed：imageButtons 全量 removeFromSuperview + removeAllObjects、
///           buttonWithType:、setTag: 递增、images[i] 取 objectForKeyedSubscript: 后
///           imageWithData: → initWithImage:、setContentMode:、insertSubview:atIndex:、
///           setTitle:forState: 显示序号、titleLabel.layer 加阴影、
///           addTarget:action:forControlEvents:、addSubview: 到 imageTray。
/// Inferred：按钮尺寸 44x44、圆角 8、角标字号 12（常量按常见值取，未逐位还原）。
- (void)refreshImages {
    for (UIButton *button in [self imageButtons]) {
        [button removeFromSuperview];
    }
    [[self imageButtons] removeAllObjects];

    NSArray *images = [self images];
    NSUInteger count = [images count];
    for (NSUInteger index = 0; index < count; index++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        [button setTag:(NSInteger)index];
        [button setClipsToBounds:YES];

        id entry = [images objectAtIndexedSubscript:index];
        NSData *data = [entry objectForKeyedSubscript:@"data"];
        UIImage *image = data ? [UIImage imageWithData:data] : nil;
        UIImageView *thumb = [[UIImageView alloc] initWithImage:image];
        [thumb setContentMode:UIViewContentModeScaleAspectFill];
        [thumb setClipsToBounds:YES];
        [thumb setUserInteractionEnabled:NO];
        thumb.frame = CGRectMake(0.0, 0.0, 44.0, 44.0);
        [thumb setAutoresizingMask:UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight];
        [button insertSubview:thumb atIndex:0];

        [button setTitle:[NSString stringWithFormat:@"%lu", (unsigned long)(index + 1)]
                forState:UIControlStateNormal];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        CALayer *titleLayer = button.titleLabel.layer;
        titleLayer.shadowOpacity = 0.6f;
        titleLayer.shadowRadius = 2.0f;
        [button setContentHorizontalAlignment:UIControlContentHorizontalAlignmentRight];
        [button setContentVerticalAlignment:UIControlContentVerticalAlignmentBottom];
        [button setAccessibilityLabel:[NSString stringWithFormat:@"第 %lu 张图片", (unsigned long)(index + 1)]];
        [button addTarget:self
                   action:@selector(removeImage:)
         forControlEvents:UIControlEventTouchUpInside];

        [[self imageTray] addSubview:button];
        [[self imageButtons] addObject:button];
    }

    (void)[[self view] bounds];
    [[self view] setNeedsLayout];
}


/// [Chenlin8023] 发送前图片归一化：最长边 2048 上限、JPEG 0.85（原版常量）。
static NSData *PDNormalizeImageForSend(UIImage *image) {
    if (!image) return nil;
    CGSize size = image.size;
    CGFloat scale = image.scale;
    CGFloat pixelWidth = size.width * scale;
    CGFloat pixelHeight = size.height * scale;
    if (pixelWidth <= 0 || pixelHeight <= 0) return nil;
    CGFloat longest = MAX(pixelWidth, pixelHeight);
    UIImage *use = image;
    if (longest > 2048.0) {
        CGFloat ratio = 2048.0 / longest;
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(pixelWidth * ratio,
                                                          pixelHeight * ratio), NO, 1.0);
        [image drawInRect:CGRectMake(0.0, 0.0, pixelWidth * ratio, pixelHeight * ratio)];
        UIImage *scaled = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        if (scaled) use = scaled;
    }
    return UIImageJPEGRepresentation(use, 0.85);
}

/// [Chenlin8023] 粘贴/选图共用入口：归一化 → composer 容器 → 托盘刷新。
/// 还原缺口说明：原版把挂载图片经 sendHandler(文本, 图片) 随消息发给模型；
/// 还原版 pasteImages 只读空数组、图片从未入列，此处按原语义接通
/// （composer 容器见 PDComposerTextView，模型侧见 PDAIMessagesFromHistory）。
- (void)pasteImages:(id)sender {
    if ([self preparingImages]) {
        return;
    }
    NSArray *images = [sender isKindOfClass:[NSArray class]] ? (NSArray *)sender : @[];
    [self setPreparingImages:YES];
    for (UIImage *image in images) {
        if (![image isKindOfClass:[UIImage class]]) continue;
        NSData *data = PDNormalizeImageForSend(image);
        if (data) [_composer appendImageData:data];
    }
    [self syncImageTray];
    [self setPreparingImages:NO];
}

/// [Chenlin8023] 托盘与 composer 容器对齐：由 composer.images 重建条目并刷新。
- (void)syncImageTray {
    NSMutableArray *entries = [NSMutableArray array];
    for (NSData *data in [_composer images]) {
        UIImage *img = [UIImage imageWithData:data];
        if (!img) continue;
        [entries addObject:@{ @"image": img, @"data": data }];
    }
    [self setImages:entries];
    [self refreshImages];
}

#pragma mark - [Chenlin8023] 相册选图 / 语音按钮

/// 输入框里的录音按钮：点一下开始，录音中点一下结束。
- (void)micPressed:(UIButton *)button {
    (void)button;
    if ([[self dictation] isActive] || [self pendingDictation]) {
        [self endVoiceInput];
        return;
    }
    [self startVoiceInput];
}

/// 从相册选图（PHPicker，进程外选择器，不申请相册权限、不读屏幕）。
/// 与设备操控的截图工具完全无关：只是把图片挂进待发送容器随消息发出。
- (void)pickPhoto:(UIButton *)button {
    (void)button;
    if (![PDAIPreference(@"AIAcceptImages", @YES) boolValue]) return;
    if (@available(iOS 14.0, *)) {
        NSUInteger remaining = 4 - [[_composer images] count];
        if (remaining == 0) return;
        PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
        [config setFilter:[PHPickerFilter imagesFilter]];
        [config setSelectionLimit:(NSInteger)remaining];
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
        [picker setDelegate:self];
        [self presentViewController:picker animated:YES completion:nil];
    }
}

- (void)picker:(PHPickerViewController *)picker
didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (results.count == 0) return;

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
        [self attachPickedImages:loaded];
    });
}

- (void)attachPickedImages:(NSArray<UIImage *> *)images {
    if (images.count == 0) return;
    for (UIImage *image in images) {
        NSData *data = PDNormalizeImageForSend(image);
        if (data) [_composer appendImageData:data];
    }
    [self syncImageTray];
}


/// 用户行入列：建气泡、上屏、进 userBubbles、挂点按手势，超出上限从头丢。
/// Observed：label setNumberOfLines:/setText:、addSubview: 两次（气泡→view）、
///           userBubbles addObject:、initWithTarget:action: + addGestureRecognizer:、
///           userBubbles.count > 上限时 firstObject removeFromSuperview + removeObjectAtIndex:0。
/// Inferred：气泡上限 6（常量未逐位还原）。
- (void)addUserLine:(NSString *)text {
    if (!text) {
        return;
    }

    /* 用户气泡必须是 PDSpeechBubbleView：
     * -placeBubble:size:bottom:center: 会向它发 setUnit: / setTailX: / updateOutline
     * （二进制 placeBubble 的调用集里正是这三个），
     * 还原版这里建的是普通 UIView，于是点发送的第一条消息就
     * "unrecognized selector sent to instance" → SpringBoard 崩进安全模式。 */
    PDSpeechBubbleView *bubble = [[PDSpeechBubbleView alloc] init];
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    [label setNumberOfLines:0];
    [label setText:text];
    [bubble addSubview:label];
    if ([bubble respondsToSelector:@selector(setUnit:)]) {
        [bubble setUnit:[self unit]];
    }
    [[self view] addSubview:bubble];
    [[self userBubbles] addObject:bubble];
    /* 原版新建用户气泡后立即配色（updateColors 本就遍历 userBubbles）；
     * 漏掉这一步时 CAShapeLayer.fillColor 保持默认不透明黑 → 黑块盖住文字。 */
    [self updateColors];

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(userBubbleTapped:)];
    [bubble addGestureRecognizer:tap];

    while ([[self userBubbles] count] > 6) {
        UIView *oldest = [[self userBubbles] firstObject];
        [oldest removeFromSuperview];
        [[self userBubbles] removeObjectAtIndex:0];
    }

    [self updateColors];
    [self repositionBubbles];
}

/// 点击用户气泡把它收掉。
/// 二进制 PDChatController 里没有这个方法（只有 placeBubble/layoutBubbles/
/// repositionBubbles 等），手势是还原版自己加的，但一直没实现 → 点气泡时
/// 会往不存在的选择器发消息（静默失败），气泡也就永远留在屏幕上。
- (void)userBubbleTapped:(UITapGestureRecognizer *)gesture {
    UIView *bubble = [gesture view];
    if (!bubble) {
        return;
    }
    [[self userBubbles] removeObject:bubble];
    [bubble removeFromSuperview];
    [[self view] setNeedsLayout];
}

/// 思考态：显示三点，跑一条透明度关键帧动画。
/// Observed：replyScroll setHidden:、dots 逐个 setHidden:、removeAllAnimations、
///           animationWithKeyPath:、setValues:/setKeyTimes:/setDuration:。
/// Inferred：关键路径 @"opacity"、值 @[@0.25,@1,@0.25]、时长 0.9、无限循环。
- (void)setThinking:(BOOL)thinking {
    // 文字与思考点显隐相反；结束思考时必须解除文字容器的隐藏。
    [[self replyScroll] setHidden:thinking];

    NSArray *dots = [self dots];
    for (NSUInteger index = 0; index < [dots count]; index++) {
        id dot = [dots objectAtIndexedSubscript:index];
        [dot setHidden:!thinking];
        [PDDotLayer(dot) removeAllAnimations];
        if (!thinking) {
            continue;
        }
        CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        [animation setValues:@[ @0.25, @1.0, @0.25 ]];
        [animation setKeyTimes:@[ @0.0, @0.5, @1.0 ]];
        [animation setDuration:0.9];
        animation.beginTime = CACurrentMediaTime() + 0.15 * index;
        animation.repeatCount = HUGE_VALF;
        [PDDotLayer(dot) addAnimation:animation forKey:@"thinking"];
    }
}

/// 加速：把队列里所有 say 行压成一串，当前行补全，然后立刻走下一拍。
/// Observed：queue 逆序/正序遍历取 kind，命中 say 就把后续内容并入，
///           current 的 kind 同样判定 + resumeComposer 读回、mutableCopy 回写、
///           setCurrent:、stopSpeech、stopReveal、shownLength 直接拉到 answer.length。
// 0x1f6a0  848 B。切 rush：队列里的 say 全部打上 rush+silent，
// 当前这条也换掉，然后 1ms 一格把字喷完。
- (void)rushQueuedLines {
    NSUInteger count = [[self queue] count];
    for (NSUInteger index = 0; index < count; index++) {
        id item = [[self queue] objectAtIndexedSubscript:index];
        if (![[item objectForKeyedSubscript:@"kind"] isEqual:@"say"]) {
            continue;
        }
        id mutable = [item mutableCopy];
        [mutable setObject:@YES forKeyedSubscript:@"rush"];
        [mutable setObject:@YES forKeyedSubscript:@"silent"];
        [[self queue] setObject:mutable atIndexedSubscript:index];
    }

    NSDictionary *current = [self current];
    if (![[current objectForKeyedSubscript:@"kind"] isEqual:@"say"]) {
        return;
    }
    if ([[current objectForKeyedSubscript:@"rush"] boolValue]) {
        return;
    }

    id mutable = [current mutableCopy];
    [mutable setObject:@YES forKeyedSubscript:@"rush"];
    [mutable setObject:@YES forKeyedSubscript:@"silent"];
    [self setCurrent:mutable];

    [self stopSpeech];
    [self stopReveal];

    if ([self shownLength] >= [[self answer] length]) {
        [self scheduleDismiss];
        return;
    }

    typeof(self) weakSelf = self;
    [self delay:0.001 block:^{
        [weakSelf revealNext];
    }];
}

/// 选项上屏：清空旧按钮，按 current.options 建按钮，需要输入框时一起摆。
/// Observed：setOptionsVisible:、current.options.count、逐项 stringWithFormat: +
///           button:action: + setTag: + titleLabel setNumberOfLines: +
///           setContentHorizontalAlignment:、replyScroll addSubview:、optionButtons addObject:、
///           current.own → inputFrame 上屏并 setHidden:，composer 显示省略号与本地化占位文字。
/// Inferred：按钮高度 44、行距 8（常量未逐位还原）。
- (void)showOptions {
    [self setOptionsVisible:YES];

    NSArray *options = [[self current] objectForKeyedSubscript:@"options"];
    NSUInteger count = [options count];
    for (NSUInteger index = 0; index < count; index++) {
        id option = [options objectAtIndexedSubscript:index];
        NSString *title = [option isKindOfClass:[NSString class]]
            ? option
            : [NSString stringWithFormat:@"%@", [option objectForKeyedSubscript:@"title"]];
        UIButton *button = [self button:title action:@selector(pickOption:)];
        [button setTag:(NSInteger)index];
        [button titleLabel].numberOfLines = 0;
        [button setContentHorizontalAlignment:UIControlContentHorizontalAlignmentLeft];
        [[self replyScroll] addSubview:button];
        [[self optionButtons] addObject:button];
    }

    BOOL allowOwn = [[[self current] objectForKeyedSubscript:@"own"] boolValue];
    if (allowOwn) {
        [[self replyScroll] addSubview:[self inputFrame]];
        [[self inputFrame] setHidden:NO];
        PDComposerTextView *composer = (PDComposerTextView *)[self composer];
        NSString *text = [[self current] objectForKeyedSubscript:@"inputText"];
        [composer setText:text ?: @"…"];
        NSString *placeholder = [[self current] objectForKeyedSubscript:@"placeholder"];
        UILabel *placeholderView = [composer placeholder];
        [placeholderView setText:placeholder ?: PDLocalizedString(@"输入想说的话…")];
        [placeholderView setHidden:NO];
    }

    [self updateColors];
    [[self view] setNeedsLayout];
}


/// 提交答案：写一行用户气泡，记到 answerHandler，收起选项，推进队列。
/// Observed：current.optionId 比对 → stopSpeech、current 的 dismissed 布尔、
///           addUserLine:、stopReveal、resetOptions、setCurrent:、replyBubble setHidden:、
///           answerHandler 调用（带 optionId / text / dismissed）、advanceQueue。
- (void)submitAnswer:(long long)optionId text:(NSString *)text dismissed:(BOOL)dismissed {
    NSDictionary *current = [self current];
    id expected = [current objectForKeyedSubscript:@"optionId"];
    if (expected && ![expected isEqual:@(optionId)]) {
        return;
    }

    if ([current objectForKeyedSubscript:@"speaking"]) {
        [self stopSpeech];
    }

    BOOL alreadyDismissed = [[current objectForKeyedSubscript:@"dismissed"] boolValue];
    NSString *line = text;
    if (!line || [line length] == 0) {
        NSArray *options = [current objectForKeyedSubscript:@"options"];
        for (id option in options) {
            if ([[option objectForKeyedSubscript:@"id"] longLongValue] == optionId) {
                line = [option objectForKeyedSubscript:@"title"];
                break;
            }
        }
    }
    if ([line length] > 0) {
        [self addUserLine:line];
    }

    [self stopReveal];
    [self resetOptions];
    [self setCurrent:nil];
    [[self replyBubble] setHidden:YES];

    void (^handler)(NSString *) = [self answerHandler];
    if (handler && !alreadyDismissed) {
        handler(line);
    }

    [self advanceQueue];
}

/// 收起计时：没有朗读、没有选项、滚动静止且正文念完后，按速度起一个收起定时器。
/// Observed：dismissTimer invalidate + setDismissTimer:nil、current 的 speech.busy、
///           current.optionId 比对、replyScroll isTracking / isDecelerating、
///           beatIndex 与 answer.length 比较、bubbleSpeed、
///           timerWithTimeInterval:repeats:block: → setDismissTimer: → mainRunLoop addTimer。
/// Inferred：定时器回调走 setClosed:YES + cancelVoiceInput + stopSpeech（见 0x2202c 段）。
- (void)scheduleDismiss {
    [[self dismissTimer] invalidate];
    [self setDismissTimer:nil];

    /* ── 逐条对照二进制（-scheduleDismiss 0x21978，936 B）────────────────────
     * 检查的键：kind / ask / beats / rush（CFString @0xfaf10 / @0xfc770 /
     * @0xfc950 / @0xfce50）。
     * 定时器块在 0x21ce0，全函数只有一条实质动作：
     *     0x21cf0 add x0,x0,#0x20 → objc_loadWeakRetained(&weakSelf)
     *     0x21cfc bl beginBeat
     * 也就是说：**到点 = 播下一拍**，既不是 setClosed:，也不是 close，
     * 更不是 advanceQueue（advanceQueue 在 current 未清时会直接 return）。
     *
     * 还原版原来在这里 setClosed:YES 关掉整个面板，于是
     *   ① 拍链断了（必须手动开关对话框才推进）
     *   ② overlay 永远持有一个 closed==YES 的控制器（dismissHandler 没被调用）
     *   ③ 该控制器的 showComposer / layoutBubbles 永久早退 → 对话框再也打不开
     * 现在按二进制改回 beginBeat。
     */
    NSDictionary *current = [self current];
    if (!current) {
        // 原版会装一个「到点只调 beginBeat」的定时器，而 beginBeat 首行就判 current 为空。
        // 等价于什么都不做，这里直接省掉这次无意义的排程。
        return;
    }
    if ([[[self speech] valueForKey:@"busy"] boolValue]) {
        return;
    }
    // 原版按 kind == "ask" 早退（ask 要等用户点选），不是按 optionId 存在与否
    if ([[current objectForKeyedSubscript:@"kind"] isEqual:@"ask"]) {
        return;
    }
    if ([[self replyScroll] isTracking] || [[self replyScroll] isDecelerating]) {
        return;
    }

    NSNumber *beatIndex = [current objectForKeyedSubscript:@"beatIndex"];
    NSUInteger beats = [[current objectForKeyedSubscript:@"beats"] count];
    NSUInteger shown = [self shownLength];
    NSUInteger total = [[self answer] length];
    double remaining;
    if (beatIndex) {
        remaining = (double)(beats > [beatIndex unsignedIntegerValue]
                             ? beats - [beatIndex unsignedIntegerValue]
                             : 0);
    } else {
        remaining = shown < total ? (double)(total - shown) : 0.0;
    }

    double speed = [self bubbleSpeed];
    double delay = MAX(2.5, remaining / MAX(speed, 1.0));
    // 原版读 "rush"：赶进度时不等待，直接进下一拍
    if ([[current objectForKeyedSubscript:@"rush"] boolValue]) {
        delay = 0.0;
    }

    typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:delay
                                            repeats:NO
                                              block:^(NSTimer *fired) {
        typeof(self) s = weakSelf;
        if (!s) {
            return;
        }
        [s setDismissTimer:nil];
        [s beginBeat];          // 0x21cfc
    }];
    [self setDismissTimer:timer];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSDefaultRunLoopMode];
}

/// 滚动停手：如果还在减速就交给 didEndDecelerating，否则正文念完就排收起。
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    // 0x20678：拖拽结束 → 检查是否已滚到底 → 排下一次消失
    UIScrollView *scroll = [self replyScroll];
    CGFloat offsetY = scroll.contentOffset.y + scroll.bounds.size.height;
    CGFloat contentH = scroll.contentSize.height;
    NSInteger shown = [self shownLength];
    NSString *answer = [self answer];
    if ([answer length] > (NSUInteger)shown) {
        [self scheduleDismiss];
        return;
    }
    if (offsetY >= contentH - 4.0) {
        [self scheduleDismiss];
    }
}


/// 减速结束：同样只看正文是否念完。
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    // 0x20714：减速停止后同样检查是否读完，读完就排消失
    UIScrollView *scroll = [self replyScroll];
    CGFloat bottom = scroll.contentOffset.y + scroll.bounds.size.height;
    NSInteger shown = [self shownLength];
    NSString *answer = [self answer];
    if (bottom >= scroll.contentSize.height - 4.0 || [answer length] <= (NSUInteger)shown) {
        [self scheduleDismiss];
    }
}


/// 朗读入口：按 AISpeechMode 在原生 / 豆包两条链里选一条，然后把正文喂进去。
/// Observed：answer.length、speechAllowed、current 的 speechEnabled / AISpeechMode、
///           与 @"doubao" isEqual:、speech 为空时 initWithPlay:stop: + setSpeech: +
///           setUsingDoubao:、然后 speech startText:key:speaker:instruction:options:completion:。
/// Inferred：原生链的 options 字典键（voice/rate/pitch）未逐键还原。
- (void)startSpeech {
    if ([[self answer] length] == 0) {
        return;
    }
    if (![self speechAllowed]) {
        return;
    }

    NSDictionary *current = [self current];
    BOOL speechEnabled = [[current objectForKeyedSubscript:@"speechEnabled"] boolValue];
    if (!speechEnabled) {
        return;
    }
    NSString *mode = [current objectForKeyedSubscript:@"AISpeechMode"];
    BOOL doubao = [mode isEqual:@"doubao"];

    if (![self speech]) {
        typeof(self) weakSelf = self;
        PDReplySpeech *speech = [[PDReplySpeech alloc]
            initWithPlay:^(NSString *segment, void (^done)(NSError *error)) {
                (void)segment;
                typeof(self) strongSelf = weakSelf;
                if (strongSelf) {
                    [strongSelf advanceQueue];
                }
                if (done) done(nil);
            }
            stop:^{
                typeof(self) strongSelf = weakSelf;
                if (strongSelf) {
                    [strongSelf scheduleDismiss];
                }
            }];
        [self setSpeech:speech];
        [self setUsingDoubao:doubao];
    }

    NSString *key = [current objectForKeyedSubscript:@"speechKey"];
    NSString *speaker = [current objectForKeyedSubscript:@"speaker"];
    NSString *instruction = [current objectForKeyedSubscript:@"instruction"];
    [[self speech] startText:[self answer]
                         key:key
                     speaker:speaker
                 instruction:instruction
                     options:(PDReplySpeechOptions){0}   // 二进制传 24 字节结构体，全零
                  completion:^(NSError *error) {
        (void)error;
        [self setThinking:NO];
    }];
}

/// 摆放单个气泡并计算尾巴位置，返回该气泡顶部 y（下一个气泡从这里往上排）。
/// Observed（0x1bc5c–0x1bdc8）：
///   x = MAX(unit*10, MIN(center - w/2, boundsW - w))
///   y = MAX(safeArea.top, bottom - h)
///   setFrame / setUnit / setTailX / updateOutline，返回 y
///   tailX = halfW + (clamp(anchorX - x, unit*22, w - unit*22) - halfW) * clamp((anchorY + 20)/40, 0, 1)
- (double)placeBubble:(id)bubble size:(CGSize)size bottom:(double)bottom center:(double)center {
    /* 0x1bc5c  88 条指令（DFYPET/placeBubble.c + .asm 逐条核对）。
     * x = MAX(10u, MIN(viewW − w − 10u, center − w/2))
     * y = MAX(safeTop + 8u, bottom − h)
     * 尾插值系数 ratio 来自气泡宽度（(w/unit − 70)/60 截到 0..1），
     * 不是旧还原版写的 anchor.y；尾巴目标位 = clamp(anchor.x − x, 22u, w − 22u)。 */
    double unit = [self unit];
    CGFloat viewW = [[self view] bounds].size.width;
    CGFloat halfWidth = size.width * 0.5;

    CGFloat x = MAX(unit * 10.0, MIN(viewW - size.width - unit * 10.0, center - halfWidth));
    CGFloat y = MAX([[self view] safeAreaInsets].top + unit * 8.0, bottom - size.height);

    [(UIView *)bubble setFrame:CGRectMake(x, y, size.width, size.height)];

    /* anchorPoint 发给控制器；setUnit:/setTailX:/updateOutline 发给气泡本体。
     * respondsToSelector 留作防御——非 PDSpeechBubbleView 混进来时少画尾巴，
     * 不至于 unrecognized selector。 */
    if ([bubble respondsToSelector:@selector(setUnit:)]) {
        [(id)bubble setUnit:unit];
    }

    CGPoint anchor = [self anchorPoint];
    CGFloat ratio = MAX(0.0, MIN((size.width / unit - 70.0) / 60.0, 1.0));
    CGFloat tailTarget = MAX(unit * 22.0, MIN(size.width - unit * 22.0, anchor.x - x));
    CGFloat tailX = halfWidth + ratio * (tailTarget - halfWidth);
    if ([bubble respondsToSelector:@selector(setTailX:)]) {
        [(id)bubble setTailX:tailX];
    }
    if ([bubble respondsToSelector:@selector(updateOutline)]) {
        [(id)bubble updateOutline];
    }

    return y;
}

#pragma mark - 二进制存取器（逐条 8-16 指令，纯 ivar 读写）
- (void)setKeyboardFocusHandler:(void (^)(BOOL))v { _keyboardFocusHandler = [v copy]; }
- (void)setTalkHandler:(void (^)(void))v { _talkHandler = [v copy]; }
- (void)setSendHandler:(void (^)(NSString *, NSArray *))v { _sendHandler = [v copy]; }
- (void (^)(NSString *, NSArray *))sendHandler { return _sendHandler; }
- (void)setAnswerHandler:(void (^)(NSString *))v { _answerHandler = [v copy]; }
- (void)setConfirmationShownHandler:(void (^)(NSString *))v { _confirmationShownHandler = [v copy]; }
- (void)setActionsHandler:(void (^)(NSArray *))v { _actionsHandler = [v copy]; }
- (void)setBodyBusyProvider:(BOOL (^)(void))v { _bodyBusyProvider = [v copy]; }
- (void)setSoundEnabledProvider:(BOOL (^)(void))v { _soundEnabledProvider = [v copy]; }
- (void)setBeatIndex:(long long)v { _beatIndex = v; }
- (void)setAnchorIndex:(unsigned long long)v { _anchorIndex = v; }
- (void)setTurnBusy:(BOOL)v { _turnBusy = v; }
- (void)setOptionsVisible:(BOOL)v { _optionsVisible = v; }
- (void)setBubbleSize:(double)v { _bubbleSize = v; }
- (void)setFontSize:(double)v { _fontSize = v; }
- (void)setBubbleSpeed:(double)v { _bubbleSpeed = v; }
- (void)setPreparingImages:(BOOL)v { _preparingImages = v; }
- (void)setReturnSends:(BOOL)v { _returnSends = v; }
- (void)setDismissHandler:(void (^)(void))v { _dismissHandler = [v copy]; }
- (void)setAnswer:(id)v { _answer = v; }
- (void)setShownLength:(unsigned long long)v { _shownLength = v; }
- (void)setShownConfirmationID:(id)v { _shownConfirmationID = v; }
- (void)setBusy:(BOOL)v { _busy = v; }
- (void)setClosed:(BOOL)v { _closed = v; }
- (void)setTalkSound:(BOOL)v { _talkSound = v; }
- (void)setUsingDoubao:(BOOL)v { _usingDoubao = v; }
- (void)setUnit:(double)v { _unit = v; }
- (void)setPendingDictation:(BOOL)v { _pendingDictation = v; }
- (void)setDictationRequest:(unsigned long long)v { _dictationRequest = v; }
- (void)setDictationAudioLease:(unsigned long long)v { _dictationAudioLease = v; }
- (void)setDictationPrefix:(id)v { _dictationPrefix = v; }
- (void)setDictationSuffix:(id)v { _dictationSuffix = v; }
- (void)setDictationPlaceholder:(id)v { _dictationPlaceholder = v; }
- (void)setDictationManualSend:(BOOL)v { _dictationManualSend = v; }
- (void)setDictationScrollPending:(BOOL)v { _dictationScrollPending = v; }

#pragma mark - 二进制存取器（逐条 8-16 指令，纯 ivar 读写）
- (void)setQueue:(id)v { _queue = v; }
- (void)setCurrent:(id)v { _current = v; }
- (void)setBeat:(id)v { _beat = v; }
- (void)setOptionButtons:(id)v { _optionButtons = v; }
- (void)setImages:(id)v { _images = v; }
- (void)setImageButtons:(id)v { _imageButtons = v; }
- (void)setImageTray:(id)v { _imageTray = v; }
- (void)setInputBubble:(id)v { _inputBubble = v; }
- (void)setReplyBubble:(id)v { _replyBubble = v; }
- (void)setUserBubbles:(id)v { _userBubbles = v; }
- (void)setInputFrame:(id)v { _inputFrame = v; }
- (void)setInputOutline:(id)v { _inputOutline = v; }
- (void)setSendButton:(id)v { _sendButton = v; }
- (void)setCloseButton:(id)v { _closeButton = v; }
- (void)setReplyScroll:(id)v { _replyScroll = v; }
- (void)setReplyLabel:(id)v { _replyLabel = v; }
- (void)setDots:(id)v { _dots = v; }
- (void)setRevealTimer:(id)v { _revealTimer = v; }
- (void)setDismissTimer:(id)v { _dismissTimer = v; }
- (void)setSpeech:(id)v { _speech = v; }
- (void)setSpeechSettings:(id)v { _speechSettings = v; }
- (void)setDictation:(id)v { _dictation = v; }
- (void)setDictationReveal:(id)v { _dictationReveal = v; }
- (void)setDictationRevealTimer:(id)v { _dictationRevealTimer = v; }

#pragma mark - 二进制存取器（逐条 8-16 指令，纯 ivar 读写）
- (id)queue { return _queue; }
- (id)current { return _current; }
- (id)beat { return _beat; }
- (id)optionButtons { return _optionButtons; }
- (long long)beatIndex { return _beatIndex; }
- (unsigned long long)anchorIndex { return _anchorIndex; }
- (BOOL)turnBusy { return _turnBusy; }
- (BOOL)optionsVisible { return _optionsVisible; }
- (double)bubbleSize { return _bubbleSize; }
- (double)fontSize { return _fontSize; }
- (double)bubbleSpeed { return _bubbleSpeed; }
- (id)images { return _images; }
- (id)imageButtons { return _imageButtons; }
- (id)imageTray { return _imageTray; }
- (BOOL)preparingImages { return _preparingImages; }
- (BOOL)returnSends { return _returnSends; }
- (id)inputBubble { return _inputBubble; }
- (id)replyBubble { return _replyBubble; }
- (id)userBubbles { return _userBubbles; }
- (id)inputFrame { return _inputFrame; }
- (id)inputOutline { return _inputOutline; }
- (id)sendButton { return _sendButton; }
- (id)closeButton { return _closeButton; }
- (id)replyScroll { return _replyScroll; }
- (id)replyLabel { return _replyLabel; }
- (id)dots { return _dots; }
- (id)revealTimer { return _revealTimer; }
- (id)dismissTimer { return _dismissTimer; }
- (id)answer { return _answer; }
- (unsigned long long)shownLength { return _shownLength; }
- (id)shownConfirmationID { return _shownConfirmationID; }
- (BOOL)busy { return _busy; }
- (BOOL)closed { return _closed; }
- (BOOL)talkSound { return _talkSound; }
- (id)speech { return _speech; }
- (id)speechSettings { return _speechSettings; }
- (BOOL)usingDoubao { return _usingDoubao; }
- (double)unit { return _unit; }
- (BOOL)pendingDictation { return _pendingDictation; }
- (unsigned long long)dictationRequest { return _dictationRequest; }
- (unsigned long long)dictationAudioLease { return _dictationAudioLease; }
- (id)dictation { return _dictation; }
- (id)dictationPrefix { return _dictationPrefix; }
- (id)dictationSuffix { return _dictationSuffix; }
- (id)dictationPlaceholder { return _dictationPlaceholder; }
- (BOOL)dictationManualSend { return _dictationManualSend; }
- (id)dictationReveal { return _dictationReveal; }
- (id)dictationRevealTimer { return _dictationRevealTimer; }
- (BOOL)dictationScrollPending { return _dictationScrollPending; }

/// Observed @0x22714（4 条）：adrp/ldrsw 取 ivar 偏移表 + ldr x0,[x0,x8] —— 即直接读 _composer。
- (PDComposerTextView *)composer { return _composer; }

/// Observed @0x22724：mov x1,x2 后尾调用 objc_storeStrong —— 即 objc_storeStrong(&_composer, value)。
- (void)setComposer:(PDComposerTextView *)composer { _composer = composer; }

- (NSString *)lastText {
    id text = [[self current] objectForKeyedSubscript:@"text"];
    return [text isKindOfClass:[NSString class]] ? text : @"";
}

- (void)enqueueUserText:(NSString *)text images:(NSArray *)images {
    (void)text;
    (void)images;
}

- (NSArray *)bubbles {
    NSMutableArray *all = [NSMutableArray array];
    if (_replyBubble) [all addObject:_replyBubble];
    if (_inputBubble) [all addObject:_inputBubble];
    if (_userBubbles) [all addObjectsFromArray:_userBubbles];
    return all;
}

@end
