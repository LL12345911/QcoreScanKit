//
//  ViewController.m
//  QcoreScanKitDemo
//
//  示例首页：纯 Frame 手动布局，不使用 UIStackView / xib / storyboard。
//

#import "ViewController.h"
#import "CustomScannerViewController.h"
#import <QcoreScanKit/QcoreScanKit.h>

/// 连续扫描示例最多保留的不重复结果数量，避免长时间扫描导致结果列表无限增长。
static const NSUInteger kQCDemoMaxContinuousResults = 200;

/// QCDemoMakeButton：示例工程页面逻辑处理。
/// @param title 标题文本。
/// @param backgroundColor 背景颜色。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static UIButton *QCDemoMakeButton(NSString *title, UIColor *backgroundColor) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = YES;
    button.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    button.backgroundColor = backgroundColor;
    button.layer.cornerRadius = 12.0;
    button.layer.masksToBounds = YES;
    return button;
}

@interface ViewController ()

@property (nonatomic, strong) UILabel *introLabel;
@property (nonatomic, strong) UIButton *scanButton;
@property (nonatomic, strong) UIButton *pushScanButton;
@property (nonatomic, strong) UIButton *customScanButton;
/// 多码手动选择示例入口。
@property (nonatomic, strong) UIButton *manualMultiButton;
@property (nonatomic, strong) UILabel *continuousLabel;
@property (nonatomic, strong) UISwitch *continuousSwitch;
@property (nonatomic, strong) UIButton *decodeButton;
@property (nonatomic, strong) UITextView *resultLabel;
/// 复制解码结果按钮。
@property (nonatomic, strong) UIButton *resultCopyButton;
/// 页面内容滚动容器：内容高度超出屏幕时允许上下滚动，防止底部控件被遮挡。
@property (nonatomic, strong) UIScrollView *contentScrollView;
/// 复制结果提示（Toast），直接加在页面视图上，不随内容滚动。
@property (nonatomic, strong) UILabel *toastLabel;
/// 最近一次解码成功的结果文本；为空表示暂无可复制内容。
@property (nonatomic, copy, nullable) NSString *decodedText;
/// 连续扫描本次会话累计的不重复结果文本，保持首次识别顺序；关闭扫描页后保留用于展示与复制。
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *continuousResultTexts;
/// Toast 自动隐藏任务，新提示到来时取消旧任务，避免提前隐藏新提示。
@property (nonatomic, nullable) dispatch_block_t toastHideTask;

@end

@implementation ViewController

/// 初始化页面基础配置与界面元素。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"QcoreScanKit Demo";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.continuousResultTexts = [NSMutableOrderedSet orderedSet];

    // 所有内容控件加在滚动容器内；导航栏与 Home Indicator 的避让由系统自动调整内容边距。
    self.contentScrollView = [[UIScrollView alloc] init];
    self.contentScrollView.translatesAutoresizingMaskIntoConstraints = YES;
    self.contentScrollView.backgroundColor = [UIColor clearColor];
    self.contentScrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:self.contentScrollView];

    self.introLabel = [[UILabel alloc] init];
    self.introLabel.numberOfLines = 0;
    self.introLabel.font = [UIFont systemFontOfSize:15.0];
    self.introLabel.textColor = [UIColor secondaryLabelColor];
    self.introLabel.text = @"标准扫描页面：支持模态与 Push 两种跳转方式，实时相机预览、取景框动画、手电筒、相册选图与权限引导。";
    [self.contentScrollView addSubview:self.introLabel];

    self.scanButton = QCDemoMakeButton(@"模态打开扫描页", [UIColor systemBlueColor]);
    [self.scanButton addTarget:self action:@selector(openScanner) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.scanButton];

    self.pushScanButton = QCDemoMakeButton(@"Push 打开扫描页", [UIColor systemIndigoColor]);
    [self.pushScanButton addTarget:self action:@selector(pushScanner) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.pushScanButton];

    self.customScanButton = QCDemoMakeButton(@"自定义扫描页", [UIColor systemTealColor]);
    [self.customScanButton addTarget:self action:@selector(openCustomScanner) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.customScanButton];

    self.manualMultiButton = QCDemoMakeButton(@"多码手动选择（点击候选）", [UIColor systemOrangeColor]);
    [self.manualMultiButton addTarget:self action:@selector(openManualMultiScanner) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.manualMultiButton];

    self.continuousLabel = [[UILabel alloc] init];
    self.continuousLabel.font = [UIFont systemFontOfSize:15.0];
    self.continuousLabel.textColor = [UIColor labelColor];
    self.continuousLabel.text = @"连续扫描";
    [self.contentScrollView addSubview:self.continuousLabel];

    self.continuousSwitch = [[UISwitch alloc] init];
    [self.contentScrollView addSubview:self.continuousSwitch];

    self.decodeButton = QCDemoMakeButton(@"生成二维码图片（600px）并保存", [UIColor systemGreenColor]);
    [self.decodeButton addTarget:self action:@selector(decodeSampleQRCode) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.decodeButton];

    self.resultLabel = [[UITextView alloc] init];
    self.resultLabel.editable = NO;
    self.resultLabel.selectable = YES;
    self.resultLabel.scrollEnabled = YES;
    self.resultLabel.font = [UIFont systemFontOfSize:14.0];
    self.resultLabel.textColor = [UIColor labelColor];
    self.resultLabel.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.resultLabel.textContainerInset = UIEdgeInsetsMake(12.0, 12.0, 12.0, 12.0);
    self.resultLabel.textContainer.lineFragmentPadding = 0.0;
    self.resultLabel.layer.cornerRadius = 12.0;
    self.resultLabel.layer.masksToBounds = YES;
    self.resultLabel.text = @"解码结果会显示在这里。";
    [self.contentScrollView addSubview:self.resultLabel];

    self.resultCopyButton = QCDemoMakeButton(@"复制解码结果", [UIColor systemGrayColor]);
    [self.resultCopyButton addTarget:self action:@selector(resultCopyButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.contentScrollView addSubview:self.resultCopyButton];
    [self refreshCopyButtonState];

    self.toastLabel = [[UILabel alloc] init];
    self.toastLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    self.toastLabel.textColor = [UIColor whiteColor];
    self.toastLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.78];
    self.toastLabel.textAlignment = NSTextAlignmentCenter;
    self.toastLabel.layer.cornerRadius = 10.0;
    self.toastLabel.layer.masksToBounds = YES;
    self.toastLabel.hidden = YES;
    [self.view addSubview:self.toastLabel];
}

/// 视图完成布局后同步更新子控件 Frame。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat left = 24.0 + insets.left;
    CGFloat contentWidth = width - left - 24.0 - insets.right;

    // 滚动容器铺满页面；顶部导航栏与底部安全区由 contentInset 自动避让，内容从顶部 20pt 开始。
    self.contentScrollView.frame = self.view.bounds;
    CGFloat y = 20.0;
    self.introLabel.frame = CGRectMake(left, y, contentWidth, 88.0);
    y = CGRectGetMaxY(self.introLabel.frame) + 20.0;
    self.scanButton.frame = CGRectMake(left, y, contentWidth, 52.0);
    y = CGRectGetMaxY(self.scanButton.frame) + 12.0;
    self.pushScanButton.frame = CGRectMake(left, y, contentWidth, 52.0);
    y = CGRectGetMaxY(self.pushScanButton.frame) + 12.0;
    self.customScanButton.frame = CGRectMake(left, y, contentWidth, 52.0);
    y = CGRectGetMaxY(self.customScanButton.frame) + 12.0;
    self.manualMultiButton.frame = CGRectMake(left, y, contentWidth, 52.0);
    y = CGRectGetMaxY(self.manualMultiButton.frame) + 16.0;
    self.continuousLabel.frame = CGRectMake(left, y, contentWidth - 70.0, 31.0);
    self.continuousSwitch.frame = CGRectMake(CGRectGetMaxX(self.continuousLabel.frame) + 8.0,
                                             y,
                                             51.0,
                                             31.0);
    y = CGRectGetMaxY(self.continuousLabel.frame) + 16.0;
    self.decodeButton.frame = CGRectMake(left, y, contentWidth, 48.0);
    y = CGRectGetMaxY(self.decodeButton.frame) + 20.0;
    self.resultLabel.frame = CGRectMake(left, y, contentWidth, 132.0);
    y = CGRectGetMaxY(self.resultLabel.frame) + 12.0;
    self.resultCopyButton.frame = CGRectMake(left, y, contentWidth, 44.0);
    y = CGRectGetMaxY(self.resultCopyButton.frame) + 24.0;
    // 内容高度不足一屏时也按一屏计算，避免底部出现可回弹的空白。
    self.contentScrollView.contentSize = CGSizeMake(width, MAX(y, CGRectGetHeight(self.view.bounds)));
    // Toast 水平居中，底部对齐在 Home Indicator 安全区上方。
    CGFloat toastWidth = MIN(contentWidth, 220.0);
    self.toastLabel.frame = CGRectMake((width - toastWidth) * 0.5,
                                       CGRectGetHeight(self.view.bounds) - insets.bottom - 36.0 - 36.0,
                                       toastWidth,
                                       36.0);
}

/// 根据是否存在可复制的解码结果更新复制按钮的可用状态与高亮颜色：有结果时高亮为蓝色，无结果时置灰禁用。
- (void)refreshCopyButtonState {
    BOOL hasResult = (self.decodedText.length > 0);
    self.resultCopyButton.enabled = hasResult;
    self.resultCopyButton.backgroundColor = hasResult ? [UIColor systemBlueColor] : [UIColor systemGrayColor];
    self.resultCopyButton.alpha = hasResult ? 1.0 : 0.45;
}

/// 显示复制结果提示，1.5 秒后自动隐藏；连续触发时取消上一次隐藏任务。
/// @param message 提示文案。
- (void)showToast:(NSString *)message {
    if (self.toastHideTask) {
        dispatch_block_cancel(self.toastHideTask);
        self.toastHideTask = nil;
    }
    self.toastLabel.text = message;
    self.toastLabel.hidden = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_block_t hideTask = dispatch_block_create(DISPATCH_BLOCK_INHERIT_QOS_CLASS, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        strongSelf.toastLabel.hidden = YES;
        strongSelf.toastHideTask = nil;
    });
    self.toastHideTask = hideTask;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), hideTask);
}

/// 记录最近一次解码结果并刷新复制按钮状态。
/// @param text 解码得到的文本；传 nil 表示清空。
- (void)setDecodedText:(NSString *)text {
    _decodedText = [text copy];
    [self refreshCopyButtonState];
}

/// 点击“复制解码结果”按钮（仅当有解码结果时可用）：复制最近一次解码成功的文本。
- (void)resultCopyButtonTapped {
    [self writeDecodedTextToPasteboard];
}

/// 把最近一次解码成功的文本写入系统剪贴板并提示结果。
- (void)writeDecodedTextToPasteboard {
    if (self.decodedText.length == 0) {
        [self showToast:@"暂无可复制的解码结果"];
        return;
    }
    [UIPasteboard generalPasteboard].string = self.decodedText;
    [self showToast:@"已复制到剪贴板"];
}

/// 创建并返回 makeScanner 所需对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (QCScannerViewController *)makeScanner {
    QCScannerViewController *scanner = [[QCScannerViewController alloc] init];
    scanner.titleText = @"扫描二维码";
    scanner.hintText = @"将二维码放入框内，即可自动扫描";
    scanner.continuousScan = self.continuousSwitch.isOn;
    scanner.showsBackButton = YES;
    scanner.backButtonTitle = @"返回";
    scanner.showsTorchButton = YES;
    scanner.showsAlbumButton = YES;
    scanner.modalPresentationStyle = UIModalPresentationFullScreen;
    // scanner.albumDecodeTimeBudget = 15.0; // 建议 15 秒或 20 秒

    [self attachCompletionToScanner:scanner];
    return scanner;
}

/// 将连续扫描结果去重累计到结果区，并在扫描页更新已扫描数量提示。
/// @param result 本次识别结果。
/// @param scanner 当前扫描页。
- (void)appendContinuousResult:(QCQRResult *)result scanner:(QCScannerViewController *)scanner {
    NSString *text = result.text ?: @"";
    if (text.length == 0 || scanner == nil) {
        return;
    }
    BOOL isNew = ![self.continuousResultTexts containsObject:text];
    if (isNew) {
        [self.continuousResultTexts addObject:text];
        if (self.continuousResultTexts.count > kQCDemoMaxContinuousResults) {
            [self.continuousResultTexts removeObjectAtIndex:0];
        }
        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:self.continuousResultTexts.count + 1];
        [lines addObject:[NSString stringWithFormat:@"连续扫描结果（%lu）：",
                          (unsigned long)self.continuousResultTexts.count]];
        NSUInteger index = 1;
        for (NSString *item in self.continuousResultTexts) {
            [lines addObject:[NSString stringWithFormat:@"%lu. %@", (unsigned long)index++, item]];
        }
        self.resultLabel.text = [lines componentsJoinedByString:@"\n"];
        self.decodedText = [[self.continuousResultTexts array] componentsJoinedByString:@"\n"];
    }
    NSUInteger count = self.continuousResultTexts.count;
    NSString *hint = isNew
        ? [NSString stringWithFormat:@"已扫描 %lu 个，继续扫描下一个二维码", (unsigned long)count]
        : [NSString stringWithFormat:@"已扫描 %lu 个（重复码），继续扫描下一个二维码", (unsigned long)count];
    if (![scanner.hintText isEqualToString:hint]) {
        scanner.hintText = hint;
    }
}

/// 为扫描页绑定统一的完成回调。
/// @param scanner 扫描页实例。
- (void)attachCompletionToScanner:(QCScannerViewController *)scanner {
    if (scanner.continuousScan) {
        [self.continuousResultTexts removeAllObjects];
    }
    __weak typeof(self) weakSelf = self;
    __weak QCScannerViewController *weakScanner = scanner;
    scanner.completion = ^(QCQRResult * _Nullable result) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        QCScannerViewController *strongScanner = weakScanner;
        if (!result) {
            // 连续扫描已收集结果时关闭页面保留结果与复制状态，避免被“已取消扫描”覆盖。
            if (strongScanner.continuousScan && strongSelf.continuousResultTexts.count > 0) {
                return;
            }
            strongSelf.resultLabel.text = @"已取消扫描。";
            strongSelf.decodedText = nil;
            return;
        }
        if (strongScanner.continuousScan) {
            [strongSelf appendContinuousResult:result scanner:strongScanner];
            return;
        }
        strongSelf.resultLabel.text = [NSString stringWithFormat:@"识别成功：%@\n版本：%d  纠错：%@",
                                       result.text, result.version, result.ecLevel];
        // 记录解码文本，供复制按钮使用。
        strongSelf.decodedText = result.text;
        if (strongScanner) {
            UIViewController *presentingViewController = strongScanner.presentingViewController;
            if (presentingViewController) {
                [presentingViewController dismissViewControllerAnimated:YES completion:nil];
            } else if (strongScanner.navigationController.viewControllers.count > 1) {
                [strongScanner.navigationController popViewControllerAnimated:YES];
            }
        }
    };
}

/// 打开多码手动选择扫描页：同一帧出现多个二维码时不自动回调，用户点击候选框后再回调。
- (void)openManualMultiScanner {
    QCScannerViewController *scanner = [self makeScanner];
    // qrOptions 是结构体属性，需先取出副本修改后再整体赋回，不能直接对属性返回值链式赋值。
    QCQROptions qrOptions = scanner.qrOptions;
    qrOptions.multi = YES;
    qrOptions.maxResults = 0; // 或不小于候选数量
    scanner.qrOptions = qrOptions;
   // scanner.multiCodeStrategy = QCScannerMultiCodeStrategyNearestCenter;
    scanner.multiCodeStrategy = QCScannerMultiCodeStrategyManual;
    scanner.showsMultiCodeCandidateBoxes = YES;
    // 候选变化时只在控制台打印，内置候选框负责点选；关闭内置候选框时可在此自定义列表 UI。
    scanner.multiCodeCandidatesHandler = ^(QCScannerViewController * _Nonnull s, NSArray<QCQRResult *> *_Nonnull candidates) {
        NSLog(@"检测到 %lu 个二维码候选：%@", (unsigned long)candidates.count,
              [candidates valueForKeyPath:@"text"]);
        (void)s;
    };
    [self presentViewController:scanner animated:YES completion:nil];
}

/// 打开自定义样式扫描页（演示继承与属性自定义）。
- (void)openCustomScanner {
    CustomScannerViewController *scanner = [[CustomScannerViewController alloc] init];
    scanner.continuousScan = self.continuousSwitch.isOn;
    scanner.modalPresentationStyle = UIModalPresentationFullScreen;
    [self attachCompletionToScanner:scanner];
    [self presentViewController:scanner animated:YES completion:nil];
}

/// 执行 openScanner 对应的业务逻辑。
- (void)openScanner {
    [self presentViewController:[self makeScanner] animated:YES completion:nil];
}

/// 执行 pushScanner 对应的业务逻辑。
- (void)pushScanner {
    [self.navigationController pushViewController:[self makeScanner] animated:YES];
}

/// 使用生成码 API 按自定义尺寸生成图片并保存为 PNG，再从保存的文件解码验证完整闭环。
- (void)decodeSampleQRCode {
    NSString *payload = @"https://example.com/qcore-scankit-demo";
    QCQRGenerateOptions options = QCQRGenerateOptionsDefault();
    options.errorCorrectionLevel = QCQRErrorCorrectionLevelM;
    options.version = 0;      // 0 表示自动选择最小版本
    options.quietZone = 4;    // 四周各留 4 个模块白边
    options.pixelSize = 600;  // 输出 600×600 像素图片

    NSError *error = nil;
    UIImage *qrImage = [UIImage qc_imageWithQRText:payload options:&options error:&error];
    if (qrImage == nil) {
        self.resultLabel.text = [NSString stringWithFormat:@"生成二维码图片失败：%@",
                                 error.localizedDescription ?: @"未知错误"];
        self.decodedText = nil;
        return;
    }

    NSString *filePath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"qcore_demo_qr.png"];
    error = nil;
    if (![qrImage qc_writePNGToFile:filePath error:&error]) {
        self.resultLabel.text = [NSString stringWithFormat:@"保存二维码图片失败：%@",
                                 error.localizedDescription ?: @"未知错误"];
        self.decodedText = nil;
        return;
    }

    NSData *savedData = [NSData dataWithContentsOfFile:filePath];
    error = nil;
    QCQRResult *result = QCQRDecodeData(savedData, NULL, &error);
    if (result && result.decoded) {
        self.resultLabel.text = [NSString stringWithFormat:@"已生成并保存 600×600 图片\n解码成功：%@\n版本：%d  纠错：%@",
                                 result.text, result.version, result.ecLevel];
        self.decodedText = result.text;
    } else {
        self.resultLabel.text = [NSString stringWithFormat:@"已保存图片但解码失败：%@",
                                 error.localizedDescription ?: @"未知错误"];
        self.decodedText = nil;
    }
}

@end
