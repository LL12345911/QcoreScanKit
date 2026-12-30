//
//  ViewController.m
//  QcoreScanKitDemo
//
//  示例首页：纯 Frame 手动布局，不使用 UIStackView / xib / storyboard。
//

#import "ViewController.h"
#import "QCDemoLayout.h"
#import "QCDemoHomeComponents.h"
#import "QCDemoResultCardView.h"
#import "QCDemoResultFactory.h"
#import "QCDemoSmartImageDecoder.h"
#import "CustomScannerViewController.h"
#import "GenerateCodeViewController.h"
#import "QCDemoSampleTestViewController.h"
#import "QCDemoSettingsViewController.h"
#import <PhotosUI/PhotosUI.h>
#import <QcoreScanKit/QcoreScanKit.h>
#if __has_include(<QcoreScanKit/QCNativeVision.h>)
#import <QcoreScanKit/QCNativeVision.h>
#import "QCNativeVisionDemoViewController.h"
#define QC_DEMO_HAS_NATIVE_VISION 1
#else
#define QC_DEMO_HAS_NATIVE_VISION 0
#endif

/// 连续扫描示例最多保留的结果数量，避免长时间扫描导致结果列表无限增长。
static const NSUInteger kQCDemoMaxContinuousResults = 200;

/// 连续扫描间隔缺省值（秒），与扫描页默认值保持一致，用于推导短时间去重窗口。
static const NSTimeInterval kQCDemoContinuousScanIntervalFallback = 1.5;
/// 连续扫描短时间去重窗口系数：窗口 = max(1.0s, 扫描间隔 × 1.5)。
static const NSTimeInterval kQCDemoContinuousDuplicateWindowFactor = 1.5;

/// 首页功能入口的唯一标识：与设置页开关一一对应，用于持久化显隐状态。
static NSString * const kQCDemoEntryScan = @"home.scan";
static NSString * const kQCDemoEntryOneDScanner = @"home.scan.oned";
static NSString * const kQCDemoEntryTwoDScanner = @"home.scan.twod";
static NSString * const kQCDemoEntryMaxiCodeScanner = @"home.scan.maxicode";
static NSString * const kQCDemoEntryMixedScanner = @"home.scan.mixed";
static NSString * const kQCDemoEntrySmartImage = @"home.image.smart";
static NSString * const kQCDemoEntryQRImage = @"home.image.qr";
static NSString * const kQCDemoEntryOneDImage = @"home.image.oned";
static NSString * const kQCDemoEntryTwoDImage = @"home.image.twod";
static NSString * const kQCDemoEntryGenerate = @"home.tool.generate";
static NSString * const kQCDemoEntrySampleTest = @"home.tool.sample";
static NSString * const kQCDemoEntryWatermark = @"home.tool.watermark";
static NSString * const kQCDemoEntryNativeVision = @"home.tool.nativevision";
static NSString * const kQCDemoEntryPushScan = @"home.integration.push";
static NSString * const kQCDemoEntryCustomScan = @"home.integration.custom";
static NSString * const kQCDemoEntryManualMulti = @"home.integration.multi";

/// 解码结果区为空时的引导文案，说明可通过扫码或相册测试获取结果。
static NSString * const kQCDemoResultPlaceholder = @"暂无解码结果\n扫描或选择图片测试后，结果会显示在这里";

/// 最近一次结果会话的持久化键：保存结果条目、摘要与是否连续扫描，下次启动时恢复展示。
static NSString * const kQCDemoResultSessionKey = @"QCDemoResultSession";

/// 相册图片测试类型，用于区分共享 PHPicker 回调后执行 QR / OneD / TwoD 解码。
typedef NS_ENUM(NSInteger, QCDemoImagePickerMode) {
    QCDemoImagePickerModeNone = 0,
    QCDemoImagePickerModeOneD = 1,
    QCDemoImagePickerModeTwoD = 2,
    QCDemoImagePickerModeQR = 3,
    /// 智能识别：依次尝试全部码类，命中后停止。
    QCDemoImagePickerModeSmart = 4,
};

@interface ViewController () <PHPickerViewControllerDelegate>

/// 顶部品牌与能力概览卡片。
@property (nonatomic, strong) QCDemoHeaderView *headerView;
/// 各功能分组标题：按用户任务分为扫码、图片识别、生成与工具、接入方式示例。
@property (nonatomic, strong) UILabel *scanSectionLabel;
@property (nonatomic, strong) UILabel *imageSectionLabel;
@property (nonatomic, strong) UILabel *toolSectionLabel;
@property (nonatomic, strong) UILabel *integrationSectionLabel;
@property (nonatomic, strong) UILabel *resultSectionLabel;
/// 自定义生成码图入口：选择码类、输入自定义值并保存到相册。
@property (nonatomic, strong) UIButton *generateCardButton;
/// 连续扫描设置卡片容器。
@property (nonatomic, strong) UIView *continuousCardView;
/// 连续扫描说明文本。
@property (nonatomic, strong) UILabel *continuousDetailLabel;
@property (nonatomic, strong) UIButton *scanButton;
/// 智能识别入口：选图后自动依次尝试 QR、一维码、PDF417 / Data Matrix / Aztec、MaxiCode。
@property (nonatomic, strong) UIButton *smartImageTestButton;
@property (nonatomic, strong) UIButton *qrImageTestButton;
@property (nonatomic, strong) UIButton *pushScanButton;
@property (nonatomic, strong) UIButton *customScanButton;
/// 多码手动选择示例入口。
@property (nonatomic, strong) UIButton *manualMultiButton;
/// 一维码测试入口：选择相册图片后调用 OneD 解码。
@property (nonatomic, strong) UIButton *oneDImageTestButton;
/// 一维码相机扫描入口。
@property (nonatomic, strong) UIButton *oneDScannerButton;
/// TwoD 测试入口：选择相册图片后调用 TwoD 解码 PDF417 / Data Matrix / Aztec。
@property (nonatomic, strong) UIButton *twoDImageTestButton;
/// 二维码相机扫描入口。
@property (nonatomic, strong) UIButton *twoDScannerButton;
/// MaxiCode 独立扫描页入口。
@property (nonatomic, strong) UIButton *maxiCodeScannerButton;
/// 混合扫码入口：单页相机 / 相册识别全部支持码类。
@property (nonatomic, strong) UIButton *mixedScannerButton;
/// 水印码独立页面入口。
@property (nonatomic, strong) UIButton *watermarkPageButton;
/// 内置样本测试页入口。
@property (nonatomic, strong) UIButton *sampleTestButton;
/// Apple 原生视觉演示页入口。
@property (nonatomic, strong) QCDemoCardButton *nativeVisionButton;
/// 当前相册选图完成后要执行的测试类型。
@property (nonatomic, assign) QCDemoImagePickerMode imagePickerMode;
@property (nonatomic, strong) UILabel *continuousLabel;
@property (nonatomic, strong) UISwitch *continuousSwitch;
/// 结果区消息视图：显示占位、加载与错误提示；有结果卡片时隐藏。
@property (nonatomic, strong) UITextView *resultMessageView;
/// 结果摘要行：如「QR 识别完成（耗时 12.3 ms）· 共 2 个结果」。
@property (nonatomic, strong) UILabel *resultSummaryLabel;
/// 当前展示的结果卡片视图，顺序与结果条目一致。
@property (nonatomic, strong) NSMutableArray<QCDemoResultCardView *> *resultCardViews;
/// 复制解码结果按钮。
@property (nonatomic, strong) UIButton *resultCopyButton;
/// 分享解码结果按钮：调用系统分享面板。
@property (nonatomic, strong) UIButton *resultShareButton;
/// 清空解码结果按钮，位于结果分组标题右侧。
@property (nonatomic, strong) UIButton *resultClearButton;
/// 相册图片识别中的加载指示器，覆盖在结果消息区域中央。
@property (nonatomic, strong) UIActivityIndicatorView *resultActivityIndicator;
/// 首页右下角悬浮快捷扫码入口。
@property (nonatomic, strong) QCDemoFloatingScanButton *quickScanButton;
/// 页面内容滚动容器：内容高度超出屏幕时允许上下滚动，防止底部控件被遮挡。
@property (nonatomic, strong) UIScrollView *contentScrollView;
/// 复制结果提示（Toast），直接加在页面视图上，不随内容滚动。
@property (nonatomic, strong) UILabel *toastLabel;
/// 最近一次解码成功的结果文本；为空表示暂无可复制内容。
@property (nonatomic, copy, nullable) NSString *decodedText;
/// 连续扫描本次会话累计的结果文本，按识别顺序保留（允许相同码值重复记录）；关闭扫描页后保留用于展示与复制。
@property (nonatomic, strong) NSMutableArray<NSString *> *continuousResultTexts;
/// 连续扫描本次会话累计的结果条目，与 continuousResultTexts 顺序一致，用于渲染结果卡片。
@property (nonatomic, strong) NSMutableArray<QCDemoResultItem *> *continuousResultItems;
/// 最近一次连续扫描收到的码身份（码类 + 码值 + 附加码，含被去重项），用于相邻状态与滑动窗口去重。
@property (nonatomic, copy, nullable) NSString *continuousLastIdentity;
/// 最近一次连续扫描结果的角点包围盒（图像像素坐标）；无几何信息时为 CGRectNull。
@property (nonatomic, assign) CGRect continuousLastBounds;
/// 最近一次收到连续扫描结果的时间戳，与被去重项同步更新以延长同一码身份的抑制窗口。
@property (nonatomic, assign) CFTimeInterval continuousLastSeenTime;
/// Toast 自动隐藏任务，新提示到来时取消旧任务，避免提前隐藏新提示。
@property (nonatomic, nullable) dispatch_block_t toastHideTask;
/// 页面重新可见后是否需要自动滚动到解码结果区。
@property (nonatomic, assign) BOOL pendingResultScroll;
/// 是否有相册图片正在识别；期间禁用三个图片测试入口，避免并发回调覆盖结果。
@property (nonatomic, assign) BOOL imageDecoding;

@end

@implementation ViewController

/// 初始化页面基础配置与界面元素。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"QcoreScanKit Demo";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    [self setupSettingsBarButton];

    // 所有内容控件加在滚动容器内；导航栏与 Home Indicator 的避让由系统自动调整内容边距。
    [self.view addSubview:self.contentScrollView];
    [self.contentScrollView addSubview:self.headerView];
    [self.contentScrollView addSubview:self.continuousCardView];
    [self.continuousCardView addSubview:self.continuousLabel];
    [self.continuousCardView addSubview:self.continuousDetailLabel];
    [self.continuousCardView addSubview:self.continuousSwitch];
    [self.contentScrollView addSubview:self.scanSectionLabel];
    [self.contentScrollView addSubview:self.scanButton];
    [self.contentScrollView addSubview:self.smartImageTestButton];
    [self.contentScrollView addSubview:self.qrImageTestButton];
    [self.contentScrollView addSubview:self.pushScanButton];
    [self.contentScrollView addSubview:self.customScanButton];
    [self.contentScrollView addSubview:self.manualMultiButton];
    [self.contentScrollView addSubview:self.imageSectionLabel];
    [self.contentScrollView addSubview:self.oneDImageTestButton];
    [self.contentScrollView addSubview:self.oneDScannerButton];
    [self.contentScrollView addSubview:self.twoDImageTestButton];
    [self.contentScrollView addSubview:self.twoDScannerButton];
    [self.contentScrollView addSubview:self.maxiCodeScannerButton];
    [self.contentScrollView addSubview:self.mixedScannerButton];
    [self.contentScrollView addSubview:self.watermarkPageButton];
    [self.contentScrollView addSubview:self.sampleTestButton];
    [self.contentScrollView addSubview:self.nativeVisionButton];
    [self.contentScrollView addSubview:self.toolSectionLabel];
    [self.contentScrollView addSubview:self.integrationSectionLabel];
    [self.contentScrollView addSubview:self.generateCardButton];
    [self.contentScrollView addSubview:self.resultSectionLabel];
    [self.contentScrollView addSubview:self.resultMessageView];
    [self.contentScrollView addSubview:self.resultSummaryLabel];
    [self.contentScrollView addSubview:self.resultActivityIndicator];
    [self.contentScrollView addSubview:self.resultCopyButton];
    [self.contentScrollView addSubview:self.resultShareButton];
    [self.contentScrollView addSubview:self.resultClearButton];
    [self refreshCopyButtonState];
    [self.view addSubview:self.toastLabel];
    [self.view addSubview:self.quickScanButton];
    [self applyEntryVisibility];
    [self restoreResultSession];
}

#pragma mark - Lazy Loading

- (NSMutableArray<NSString *> *)continuousResultTexts {
    if (!_continuousResultTexts) {
        _continuousResultTexts = [NSMutableArray array];
    }
    return _continuousResultTexts;
}

- (NSMutableArray<QCDemoResultItem *> *)continuousResultItems {
    if (!_continuousResultItems) {
        _continuousResultItems = [NSMutableArray array];
    }
    return _continuousResultItems;
}

- (NSMutableArray<QCDemoResultCardView *> *)resultCardViews {
    if (!_resultCardViews) {
        _resultCardViews = [NSMutableArray array];
    }
    return _resultCardViews;
}

- (UIScrollView *)contentScrollView {
    if (!_contentScrollView) {
        _contentScrollView = [[UIScrollView alloc] init];
        _contentScrollView.translatesAutoresizingMaskIntoConstraints = YES;
        _contentScrollView.backgroundColor = [UIColor clearColor];
        _contentScrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
        _contentScrollView.alwaysBounceVertical = YES;
    }
    return _contentScrollView;
}

- (QCDemoHeaderView *)headerView {
    if (!_headerView) {
        _headerView = [[QCDemoHeaderView alloc] initWithFrame:CGRectZero];
    }
    return _headerView;
}

- (UIView *)continuousCardView {
    if (!_continuousCardView) {
        _continuousCardView = [[UIView alloc] init];
        _continuousCardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _continuousCardView.layer.cornerRadius = 16.0;
        _continuousCardView.layer.shadowColor = [UIColor blackColor].CGColor;
        _continuousCardView.layer.shadowOpacity = 0.05;
        _continuousCardView.layer.shadowRadius = 8.0;
        _continuousCardView.layer.shadowOffset = CGSizeMake(0.0, 2.0);
    }
    return _continuousCardView;
}

- (UILabel *)continuousLabel {
    if (!_continuousLabel) {
        _continuousLabel = [[UILabel alloc] init];
        _continuousLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        _continuousLabel.textColor = [UIColor labelColor];
        _continuousLabel.text = @"连续扫描";
    }
    return _continuousLabel;
}

- (UILabel *)continuousDetailLabel {
    if (!_continuousDetailLabel) {
        _continuousDetailLabel = [[UILabel alloc] init];
        _continuousDetailLabel.font = [UIFont systemFontOfSize:12.5];
        _continuousDetailLabel.textColor = [UIColor secondaryLabelColor];
        _continuousDetailLabel.text = @"连续相同码短时间去重，最多保留 200 条";
    }
    return _continuousDetailLabel;
}

- (UISwitch *)continuousSwitch {
    if (!_continuousSwitch) {
        _continuousSwitch = [[UISwitch alloc] init];
    }
    return _continuousSwitch;
}

- (UILabel *)scanSectionLabel {
    if (!_scanSectionLabel) {
        _scanSectionLabel = QCDemoMakeSectionLabel(@"扫码");
    }
    return _scanSectionLabel;
}

- (UIButton *)scanButton {
    if (!_scanButton) {
        _scanButton = [[QCDemoCardButton alloc] initWithTitle:@"二维码扫描"
                                                     subtitle:@"打开相机实时识别二维码，支持手电筒与相册选图"
                                                     iconName:@"viewfinder"
                                                  accentColor:[UIColor systemBlueColor]];
        [_scanButton addTarget:self action:@selector(openScanner) forControlEvents:UIControlEventTouchUpInside];
    }
    return _scanButton;
}

- (UIButton *)smartImageTestButton {
    if (!_smartImageTestButton) {
        _smartImageTestButton = [[QCDemoCardButton alloc] initWithTitle:@"智能识别（自动判断码类）"
                                                               subtitle:@"无需选择码类，自动依次尝试 QR、一维码、PDF417 等 11 种码类"
                                                               iconName:@"sparkles"
                                                            accentColor:[UIColor systemBlueColor]];
        [_smartImageTestButton addTarget:self action:@selector(openSmartImagePicker) forControlEvents:UIControlEventTouchUpInside];
    }
    return _smartImageTestButton;
}

- (UIButton *)qrImageTestButton {
    if (!_qrImageTestButton) {
        _qrImageTestButton = [[QCDemoCardButton alloc] initWithTitle:@"QR 图片识别"
                                                            subtitle:@"相册选图识别标准 QR Code，支持深度增强；多码可在设置开启"
                                                            iconName:@"photo.on.rectangle"
                                                         accentColor:[UIColor systemIndigoColor]];
        [_qrImageTestButton addTarget:self action:@selector(openQRImagePicker) forControlEvents:UIControlEventTouchUpInside];
    }
    return _qrImageTestButton;
}

- (UIButton *)pushScanButton {
    if (!_pushScanButton) {
        _pushScanButton = [[QCDemoCardButton alloc] initWithTitle:@"Push 打开扫描页"
                                                         subtitle:@"导航栈 push 进入标准扫描页"
                                                         iconName:@"arrow.up.right.square"
                                                      accentColor:[UIColor systemIndigoColor]];
        [_pushScanButton addTarget:self action:@selector(pushScanner) forControlEvents:UIControlEventTouchUpInside];
    }
    return _pushScanButton;
}

- (UIButton *)customScanButton {
    if (!_customScanButton) {
        _customScanButton = [[QCDemoCardButton alloc] initWithTitle:@"自定义扫描页"
                                                           subtitle:@"继承 QCScannerViewController 自定义样式"
                                                           iconName:@"slider.horizontal.3"
                                                        accentColor:[UIColor systemTealColor]];
        [_customScanButton addTarget:self action:@selector(openCustomScanner) forControlEvents:UIControlEventTouchUpInside];
    }
    return _customScanButton;
}

- (UIButton *)manualMultiButton {
    if (!_manualMultiButton) {
        _manualMultiButton = [[QCDemoCardButton alloc] initWithTitle:@"多码手动选择（点击候选）"
                                                            subtitle:@"同屏多码时不自动回调，由用户点选"
                                                            iconName:@"square.grid.2x2"
                                                         accentColor:[UIColor systemOrangeColor]];
        [_manualMultiButton addTarget:self action:@selector(openManualMultiScanner) forControlEvents:UIControlEventTouchUpInside];
    }
    return _manualMultiButton;
}

- (UILabel *)imageSectionLabel {
    if (!_imageSectionLabel) {
        _imageSectionLabel = QCDemoMakeSectionLabel(@"图片识别");
    }
    return _imageSectionLabel;
}

- (UIButton *)oneDImageTestButton {
    if (!_oneDImageTestButton) {
        _oneDImageTestButton = [[QCDemoCardButton alloc] initWithTitle:@"一维码图片识别"
                                                              subtitle:@"EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar"
                                                              iconName:@"photo.on.rectangle"
                                                           accentColor:[UIColor systemPurpleColor]];
        [_oneDImageTestButton addTarget:self action:@selector(openOneDImagePicker) forControlEvents:UIControlEventTouchUpInside];
    }
    return _oneDImageTestButton;
}

- (UIButton *)oneDScannerButton {
    if (!_oneDScannerButton) {
        _oneDScannerButton = [[QCDemoCardButton alloc] initWithTitle:@"一维码扫描"
                                                            subtitle:@"实时 Y 平面扫描，支持手电筒与相册选图"
                                                            iconName:@"barcode.viewfinder"
                                                         accentColor:[UIColor systemPinkColor]];
        [_oneDScannerButton addTarget:self action:@selector(openOneDScanner) forControlEvents:UIControlEventTouchUpInside];
    }
    return _oneDScannerButton;
}

- (UIButton *)twoDImageTestButton {
    if (!_twoDImageTestButton) {
        _twoDImageTestButton = [[QCDemoCardButton alloc] initWithTitle:@"PDF417 / Data Matrix / Aztec 图片识别"
                                                              subtitle:@"PDF417 / Data Matrix / Aztec"
                                                              iconName:@"photo.on.rectangle.angled"
                                                           accentColor:[UIColor systemBrownColor]];
        [_twoDImageTestButton addTarget:self action:@selector(openTwoDImagePicker) forControlEvents:UIControlEventTouchUpInside];
    }
    return _twoDImageTestButton;
}

- (UIButton *)twoDScannerButton {
    if (!_twoDScannerButton) {
        _twoDScannerButton = [[QCDemoCardButton alloc] initWithTitle:@"PDF417 / Data Matrix / Aztec 扫描"
                                                            subtitle:@"实时识别 PDF417 / Data Matrix / Aztec"
                                                            iconName:@"qrcode.viewfinder"
                                                         accentColor:[UIColor systemRedColor]];
        [_twoDScannerButton addTarget:self action:@selector(openTwoDScanner) forControlEvents:UIControlEventTouchUpInside];
    }
    return _twoDScannerButton;
}

- (UIButton *)maxiCodeScannerButton {
    if (!_maxiCodeScannerButton) {
        _maxiCodeScannerButton = [[QCDemoCardButton alloc] initWithTitle:@"MaxiCode 扫描"
                                                                subtitle:@"独立相机 / 相册识别页，不影响默认扫码链路"
                                                                iconName:@"hexagon"
                                                             accentColor:[UIColor systemTealColor]];
        [_maxiCodeScannerButton addTarget:self action:@selector(openMaxiCodeScanner) forControlEvents:UIControlEventTouchUpInside];
    }
    return _maxiCodeScannerButton;
}

- (UIButton *)mixedScannerButton {
    if (!_mixedScannerButton) {
        _mixedScannerButton = [[QCDemoCardButton alloc] initWithTitle:@"混合扫码（全部码类）"
                                                             subtitle:@"单页相机识别 QR / 一维码 / PDF417 / Data Matrix / Aztec / MaxiCode，相册含隐藏水印"
                                                             iconName:@"viewfinder.circle"
                                                          accentColor:[UIColor systemGreenColor]];
        [_mixedScannerButton addTarget:self action:@selector(openMixedScanner) forControlEvents:UIControlEventTouchUpInside];
    }
    return _mixedScannerButton;
}

- (UIButton *)watermarkPageButton {
    if (!_watermarkPageButton) {
        _watermarkPageButton = [[QCDemoCardButton alloc] initWithTitle:@"水印码（生成 / 提取）"
                                                              subtitle:@"隐藏式数字水印独立页面，支持标准 DCT / 抗攻击盲水印 / 多层叠加 / 下采样鲁棒"
                                                              iconName:@"lock.doc"
                                                           accentColor:[UIColor systemPurpleColor]];
        [_watermarkPageButton addTarget:self action:@selector(openWatermarkPage) forControlEvents:UIControlEventTouchUpInside];
    }
    return _watermarkPageButton;
}

- (QCDemoCardButton *)nativeVisionButton {
    if (!_nativeVisionButton) {
        _nativeVisionButton = [[QCDemoCardButton alloc] initWithTitle:@"原生视觉（Vision / ARKit）"
                                                             subtitle:@"不依赖第三方：条码、人脸、图像标签、对象、姿势、人像分割、文字识别"
                                                             iconName:@"eye"
                                                          accentColor:[UIColor systemTealColor]];
        [_nativeVisionButton addTarget:self action:@selector(openNativeVisionPage) forControlEvents:UIControlEventTouchUpInside];
#if !QC_DEMO_HAS_NATIVE_VISION
        _nativeVisionButton.hidden = YES;
#endif
    }
    return _nativeVisionButton;
}

- (UIButton *)sampleTestButton {
    if (!_sampleTestButton) {
        _sampleTestButton = [[QCDemoCardButton alloc] initWithTitle:@"样本测试（内置 18 张样本）"
                                                           subtitle:@"批量识别反光、褶皱、多码、一维码、PDF417 等样本，显示通过率与耗时"
                                                           iconName:@"checklist"
                                                        accentColor:[UIColor systemGreenColor]];
        [_sampleTestButton addTarget:self action:@selector(openSampleTestPage) forControlEvents:UIControlEventTouchUpInside];
    }
    return _sampleTestButton;
}

- (UILabel *)toolSectionLabel {
    if (!_toolSectionLabel) {
        _toolSectionLabel = QCDemoMakeSectionLabel(@"生成与工具");
    }
    return _toolSectionLabel;
}

- (UILabel *)integrationSectionLabel {
    if (!_integrationSectionLabel) {
        _integrationSectionLabel = QCDemoMakeSectionLabel(@"接入方式示例");
    }
    return _integrationSectionLabel;
}

- (UIButton *)generateCardButton {
    if (!_generateCardButton) {
        _generateCardButton = [[QCDemoCardButton alloc] initWithTitle:@"自定义生成码图"
                                                             subtitle:@"选择码类、输入自定义值，预览并保存到相册"
                                                             iconName:@"plus.viewfinder"
                                                          accentColor:[UIColor systemGreenColor]];
        [_generateCardButton addTarget:self action:@selector(openGenerateCodePage) forControlEvents:UIControlEventTouchUpInside];
    }
    return _generateCardButton;
}

- (UILabel *)resultSectionLabel {
    if (!_resultSectionLabel) {
        _resultSectionLabel = QCDemoMakeSectionLabel(@"解码结果");
    }
    return _resultSectionLabel;
}

- (UITextView *)resultMessageView {
    if (!_resultMessageView) {
        _resultMessageView = [[UITextView alloc] init];
        _resultMessageView.editable = NO;
        _resultMessageView.selectable = YES;
        _resultMessageView.scrollEnabled = YES;
        _resultMessageView.font = [UIFont systemFontOfSize:14.0];
        _resultMessageView.textColor = [UIColor secondaryLabelColor];
        _resultMessageView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _resultMessageView.textContainerInset = UIEdgeInsetsMake(14.0, 14.0, 14.0, 14.0);
        _resultMessageView.textContainer.lineFragmentPadding = 0.0;
        _resultMessageView.layer.cornerRadius = 16.0;
        _resultMessageView.layer.masksToBounds = YES;
        _resultMessageView.text = kQCDemoResultPlaceholder;
    }
    return _resultMessageView;
}

- (UILabel *)resultSummaryLabel {
    if (!_resultSummaryLabel) {
        _resultSummaryLabel = [[UILabel alloc] init];
        _resultSummaryLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        _resultSummaryLabel.textColor = [UIColor secondaryLabelColor];
        _resultSummaryLabel.numberOfLines = 0;
        _resultSummaryLabel.hidden = YES;
    }
    return _resultSummaryLabel;
}

- (UIActivityIndicatorView *)resultActivityIndicator {
    if (!_resultActivityIndicator) {
        _resultActivityIndicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _resultActivityIndicator.color = [UIColor secondaryLabelColor];
        _resultActivityIndicator.hidesWhenStopped = YES;
        _resultActivityIndicator.userInteractionEnabled = NO;
    }
    return _resultActivityIndicator;
}

- (UIButton *)resultCopyButton {
    if (!_resultCopyButton) {
        _resultCopyButton = QCDemoMakeButton(@"复制解码结果", [UIColor systemGrayColor]);
        [_resultCopyButton addTarget:self action:@selector(resultCopyButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _resultCopyButton;
}

- (UIButton *)resultShareButton {
    if (!_resultShareButton) {
        _resultShareButton = QCDemoMakeButton(@"分享", [UIColor systemGrayColor]);
        _resultShareButton.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
        _resultShareButton.accessibilityLabel = @"分享解码结果";
        [_resultShareButton addTarget:self action:@selector(resultShareButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _resultShareButton;
}

- (UIButton *)resultClearButton {
    if (!_resultClearButton) {
        _resultClearButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _resultClearButton.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
        [_resultClearButton setTitle:@"清空" forState:UIControlStateNormal];
        [_resultClearButton setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
        _resultClearButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
        _resultClearButton.accessibilityLabel = @"清空解码结果";
        [_resultClearButton addTarget:self action:@selector(resultClearButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _resultClearButton;
}

- (UILabel *)toastLabel {
    if (!_toastLabel) {
        _toastLabel = [[UILabel alloc] init];
        _toastLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
        _toastLabel.textColor = [UIColor whiteColor];
        _toastLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.78];
        _toastLabel.textAlignment = NSTextAlignmentCenter;
        _toastLabel.layer.cornerRadius = 10.0;
        _toastLabel.layer.masksToBounds = YES;
        _toastLabel.hidden = YES;
    }
    return _toastLabel;
}

- (QCDemoFloatingScanButton *)quickScanButton {
    if (!_quickScanButton) {
        _quickScanButton = [[QCDemoFloatingScanButton alloc] initWithFrame:CGRectZero];
        [_quickScanButton addTarget:self action:@selector(openScanner) forControlEvents:UIControlEventTouchUpInside];
    }
    return _quickScanButton;
}

/// 页面重新出现时同步一次入口显隐，确保从设置页返回后首页立即按最新开关布局。
/// @param animated 是否带动画。
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyEntryVisibility];
}

/// 页面重新显示时滚动到最新解码结果，确保扫描页关闭后无需手动滚动即可看到结果。
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.pendingResultScroll && self.decodedText.length > 0) {
        self.pendingResultScroll = NO;
        [self.view layoutIfNeeded];
        [self scrollToResultAnimated:YES];
        [self highlightResultCard];
    }
}

/// 视图完成布局后同步更新子控件 Frame。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat left = 0.0;
    CGFloat contentWidth = 0.0;
    QCDemoContentMetrics(width, insets, 20.0, &left, &contentWidth);

    // 滚动容器铺满页面；顶部导航栏与底部安全区由 contentInset 自动避让，内容从顶部 16pt 开始。
    self.contentScrollView.frame = self.view.bounds;
    CGFloat y = 16.0;
    CGFloat headerHeight = [self.headerView preferredHeightForWidth:contentWidth];
    self.headerView.frame = CGRectMake(left, y, contentWidth, headerHeight);
    y = CGRectGetMaxY(self.headerView.frame) + 24.0;
    self.continuousCardView.frame = CGRectMake(left, y, contentWidth, 64.0);
    self.continuousLabel.frame = CGRectMake(16.0, 12.0, contentWidth - 92.0, 22.0);
    self.continuousDetailLabel.frame = CGRectMake(16.0, 35.0, contentWidth - 92.0, 17.0);
    self.continuousSwitch.frame = CGRectMake(contentWidth - 16.0 - 51.0, 16.5, 51.0, 31.0);
    y = CGRectGetMaxY(self.continuousCardView.frame) + 24.0;

    // 按用户任务分组：相机扫码、图片识别、生成与工具在前，接入方式示例下沉到结果区之前。
    y = [self layoutSection:self.scanSectionLabel
                    buttons:@[self.scanButton, self.mixedScannerButton, self.oneDScannerButton, self.twoDScannerButton, self.maxiCodeScannerButton]
                       left:left width:contentWidth top:y];
    y = [self layoutSection:self.imageSectionLabel
                    buttons:@[self.smartImageTestButton, self.qrImageTestButton, self.oneDImageTestButton, self.twoDImageTestButton]
                       left:left width:contentWidth top:y];
    y = [self layoutSection:self.toolSectionLabel
                    buttons:@[self.generateCardButton, self.sampleTestButton, self.watermarkPageButton, self.nativeVisionButton]
                       left:left width:contentWidth top:y];
    y = [self layoutSection:self.integrationSectionLabel
                    buttons:@[self.pushScanButton, self.customScanButton, self.manualMultiButton]
                       left:left width:contentWidth top:y];

    self.resultSectionLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 72.0, 20.0);
    self.resultClearButton.frame = CGRectMake(left + contentWidth - 68.0, y - 2.0, 64.0, 24.0);
    y = CGRectGetMaxY(self.resultSectionLabel.frame) + 10.0;
    if (self.resultCardViews.count > 0) {
        // 有结果时按卡片纵向排布：摘要行 + 每张码值卡片，技术详情展开后由卡片自身高度驱动重新布局。
        self.resultMessageView.hidden = YES;
        self.resultActivityIndicator.center = CGPointMake(left + contentWidth * 0.5, y + 48.0);
        if (self.resultSummaryLabel.text.length > 0) {
            self.resultSummaryLabel.hidden = NO;
            CGSize fit = [self.resultSummaryLabel sizeThatFits:CGSizeMake(contentWidth - 8.0, CGFLOAT_MAX)];
            self.resultSummaryLabel.frame = CGRectMake(left + 4.0, y, contentWidth - 8.0, ceil(fit.height));
            y = CGRectGetMaxY(self.resultSummaryLabel.frame) + 10.0;
        } else {
            self.resultSummaryLabel.hidden = YES;
        }
        for (QCDemoResultCardView *card in self.resultCardViews) {
            CGFloat cardHeight = [QCDemoResultCardView heightForItem:card.item width:contentWidth expanded:card.expanded];
            card.frame = CGRectMake(left, y, contentWidth, cardHeight);
            y = CGRectGetMaxY(card.frame) + kQCDemoCardSpacing;
        }
    } else {
        self.resultSummaryLabel.hidden = YES;
        self.resultMessageView.hidden = NO;
        CGSize fit = [self.resultMessageView sizeThatFits:CGSizeMake(contentWidth, CGFLOAT_MAX)];
        CGFloat messageHeight = MAX(ceil(fit.height), 96.0);
        self.resultMessageView.frame = CGRectMake(left, y, contentWidth, messageHeight);
        self.resultActivityIndicator.center = CGPointMake(CGRectGetMidX(self.resultMessageView.frame),
                                                          CGRectGetMidY(self.resultMessageView.frame));
        y = CGRectGetMaxY(self.resultMessageView.frame) + 12.0;
    }
    CGFloat shareWidth = 92.0;
    CGFloat actionSpacing = 10.0;
    self.resultCopyButton.frame = CGRectMake(left, y, contentWidth - shareWidth - actionSpacing, 48.0);
    self.resultShareButton.frame = CGRectMake(CGRectGetMaxX(self.resultCopyButton.frame) + actionSpacing, y, shareWidth, 48.0);
    // 底部额外留出悬浮扫码按钮的高度，保证滚到底部时复制按钮不被遮挡。
    y = CGRectGetMaxY(self.resultCopyButton.frame) + 92.0;
    // 内容高度不足一屏时也按一屏计算，避免底部出现可回弹的空白。
    self.contentScrollView.contentSize = CGSizeMake(width, MAX(y, CGRectGetHeight(self.view.bounds)));
    // Toast 位于悬浮扫码按钮上方并水平居中。
    CGFloat toastWidth = MIN(contentWidth, 220.0);
    self.toastLabel.frame = CGRectMake((width - toastWidth) * 0.5,
                                       CGRectGetHeight(self.view.bounds) - insets.bottom - 80.0 - 36.0,
                                       toastWidth,
                                       36.0);
    // 悬浮扫码按钮固定在右下角安全区上方，不随内容滚动。
    CGFloat floatingWidth = 104.0;
    CGFloat floatingHeight = 52.0;
    self.quickScanButton.frame = CGRectMake(width - insets.right - 20.0 - floatingWidth,
                                            CGRectGetHeight(self.view.bounds) - insets.bottom - 16.0 - floatingHeight,
                                            floatingWidth,
                                            floatingHeight);
}

/// 根据是否存在可复制的解码结果更新复制按钮与清空按钮的可用状态。
- (void)refreshCopyButtonState {
    BOOL hasResult = (self.decodedText.length > 0);
    self.resultCopyButton.enabled = hasResult;
    self.resultCopyButton.backgroundColor = hasResult ? [UIColor systemBlueColor] : [UIColor systemGrayColor];
    self.resultCopyButton.alpha = hasResult ? 1.0 : 0.45;
    self.resultClearButton.enabled = hasResult;
    self.resultClearButton.alpha = hasResult ? 1.0 : 0.35;
    self.resultShareButton.enabled = hasResult;
    self.resultShareButton.backgroundColor = hasResult ? [UIColor systemIndigoColor] : [UIColor systemGrayColor];
    self.resultShareButton.alpha = hasResult ? 1.0 : 0.45;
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

/// 将内容滚动到解码结果区域，结果区较高时预留底部安全区。
/// @param animated 是否执行滚动动画。
- (void)scrollToResultAnimated:(BOOL)animated {
    if (!self.isViewLoaded || !self.resultMessageView) {
        return;
    }
    [self.view layoutIfNeeded];
    UIEdgeInsets insets = self.contentScrollView.adjustedContentInset;
    CGFloat contentHeight = self.contentScrollView.contentSize.height;
    if (contentHeight <= 0.0) {
        return;
    }
    CGFloat maxOffsetY = MAX(-insets.top, contentHeight - CGRectGetHeight(self.contentScrollView.bounds) + insets.bottom);
    CGFloat targetY = CGRectGetMinY(self.resultSectionLabel.frame) - 12.0 - insets.top;
    targetY = MAX(-insets.top, MIN(targetY, maxOffsetY));
    [self.contentScrollView setContentOffset:CGPointMake(0.0, targetY) animated:animated];
    [self.contentScrollView flashScrollIndicators];
}

/// 短暂高亮结果卡片，提示用户最新结果已经显示在当前屏幕。
- (void)highlightResultCard {
    UIView *target = self.resultCardViews.firstObject ?: self.resultMessageView;
    if (!target) {
        return;
    }
    target.layer.borderWidth = 2.0;
    target.layer.borderColor = [UIColor systemBlueColor].CGColor;
    target.transform = CGAffineTransformMakeScale(0.985, 0.985);
    [UIView animateWithDuration:0.22 delay:0.0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        target.transform = CGAffineTransformIdentity;
    } completion:nil];
    [UIView animateWithDuration:0.45 delay:0.9 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        target.layer.borderColor = [UIColor clearColor].CGColor;
    } completion:^(BOOL finished) {
        target.layer.borderWidth = 0.0;
    }];
}

/// 记录最近一次解码结果并刷新复制按钮状态；有结果时自动定位到结果区。
/// @param text 复制用的完整文本；传 nil 表示清空。
- (void)setDecodedText:(NSString *)text {
    _decodedText = [text copy];
    [self refreshCopyButtonState];
    if (_decodedText.length == 0) {
        return;
    }
    BOOL isPageVisible = self.view.window != nil
        && self.presentedViewController == nil
        && (self.navigationController == nil || self.navigationController.topViewController == self);
    // 页面不可见时由 viewDidAppear 统一滚动；可见时立即滚动并清除待处理标记，避免重复触发。
    self.pendingResultScroll = !isPageVisible;
    if (!isPageVisible) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf scrollToResultAnimated:YES];
        [strongSelf highlightResultCard];
    });
}

/// 移除当前全部结果卡片并清空卡片列表。
- (void)removeResultCards {
    for (QCDemoResultCardView *card in self.resultCardViews) {
        [card removeFromSuperview];
    }
    [self.resultCardViews removeAllObjects];
}

/// 结果区以纯消息形式展示（占位、加载中、未识别、已取消等），同时清空结果卡片与复制内容。
/// @param message 提示文案。
- (void)showResultMessage:(NSString *)message {
    [self removeResultCards];
    self.resultSummaryLabel.text = nil;
    self.resultSummaryLabel.hidden = YES;
    self.resultMessageView.hidden = NO;
    self.resultMessageView.textColor = [UIColor labelColor];
    self.resultMessageView.text = message;
    [self.resultMessageView setContentOffset:CGPointZero animated:NO];
    self.decodedText = nil;
    [self.view setNeedsLayout];
}

/// 结果区以「摘要 + 码值卡片」形式展示单次识别结果；结果为空时退回占位提示。
/// @param items 结果条目列表。
/// @param summary 摘要行文案，可为 nil。
- (void)showResultItems:(NSArray<QCDemoResultItem *> *)items summary:(nullable NSString *)summary {
    [self showResultItems:items summary:summary continuous:NO];
}

/// 结果区以「摘要 + 码值卡片」形式展示识别结果，并保存为最近一次结果会话。
/// @param items 结果条目列表。
/// @param summary 摘要行文案，可为 nil。
/// @param continuous 是否来自连续扫描累计。
- (void)showResultItems:(NSArray<QCDemoResultItem *> *)items
                summary:(nullable NSString *)summary
             continuous:(BOOL)continuous {
    if (items.count == 0) {
        [self showResultMessage:kQCDemoResultPlaceholder];
        return;
    }
    [self removeResultCards];
    __weak typeof(self) weakSelf = self;
    BOOL showsSequenceNumber = (items.count > 1);
    [items enumerateObjectsUsingBlock:^(QCDemoResultItem *item, NSUInteger idx, BOOL *stop) {
        (void)stop;
        QCDemoResultCardView *card = [[QCDemoResultCardView alloc] initWithItem:item];
        card.sequenceNumber = showsSequenceNumber ? (idx + 1) : 0;
        card.onCopy = ^(QCDemoResultItem *copiedItem) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf copySingleResultValue:copiedItem.value];
        };
        card.onOpenLink = ^(NSURL *url) {
            [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
        };
        card.onExpansionChange = ^(QCDemoResultCardView *changedCard) {
            (void)changedCard;
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf.view setNeedsLayout];
            [strongSelf.view layoutIfNeeded];
        };
        [self.contentScrollView addSubview:card];
        [self.resultCardViews addObject:card];
    }];
    self.resultMessageView.hidden = YES;
    self.resultSummaryLabel.text = summary;
    self.resultSummaryLabel.hidden = (summary.length == 0);
    NSMutableArray<NSString *> *values = [NSMutableArray arrayWithCapacity:items.count];
    for (QCDemoResultItem *item in items) {
        [values addObject:item.value];
    }
    [self.view setNeedsLayout];
    self.decodedText = [values componentsJoinedByString:@"\n"];
    [self saveResultSessionWithItems:items summary:summary continuous:continuous];
}

/// 保存最近一次结果会话到 NSUserDefaults，下次启动时恢复展示。
/// @param items 结果条目列表。
/// @param summary 摘要行文案，可为 nil。
/// @param continuous 是否来自连续扫描累计。
- (void)saveResultSessionWithItems:(NSArray<QCDemoResultItem *> *)items
                           summary:(nullable NSString *)summary
                        continuous:(BOOL)continuous {
    NSMutableArray<NSDictionary<NSString *, id> *> *itemDicts = [NSMutableArray arrayWithCapacity:items.count];
    for (QCDemoResultItem *item in items) {
        [itemDicts addObject:[item dictionaryRepresentation]];
    }
    NSDictionary<NSString *, id> *session = @{
        @"items": itemDicts,
        @"summary": summary ?: @"",
        @"continuous": @(continuous),
    };
    [[NSUserDefaults standardUserDefaults] setObject:session forKey:kQCDemoResultSessionKey];
}

/// 启动时恢复最近一次结果会话：恢复卡片列表、复制/分享内容与连续扫描累计状态，不自动滚动。
- (void)restoreResultSession {
    NSDictionary<NSString *, id> *session = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kQCDemoResultSessionKey];
    if (![session isKindOfClass:[NSDictionary class]]) {
        return;
    }
    id rawItems = session[@"items"];
    if (![rawItems isKindOfClass:[NSArray class]]) {
        return;
    }
    NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray array];
    for (id rawDict in (NSArray *)rawItems) {
        if (![rawDict isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        QCDemoResultItem *item = [QCDemoResultItem itemWithDictionary:(NSDictionary<NSString *, id> *)rawDict];
        if (item != nil) {
            [items addObject:item];
        }
    }
    if (items.count == 0) {
        return;
    }
    BOOL continuous = [session[@"continuous"] boolValue];
    if (continuous) {
        for (QCDemoResultItem *item in items) {
            [self.continuousResultTexts addObject:item.value ?: @""];
            [self.continuousResultItems addObject:item];
        }
        while (self.continuousResultItems.count > kQCDemoMaxContinuousResults) {
            [self.continuousResultTexts removeObjectAtIndex:0];
            [self.continuousResultItems removeObjectAtIndex:0];
        }
    }
    id rawSummary = session[@"summary"];
    NSString *summary = [rawSummary isKindOfClass:[NSString class]] ? (NSString *)rawSummary : nil;
    [self showResultItems:[items copy] summary:summary continuous:continuous];
    // 启动恢复只展示历史结果，不自动滚动到结果区；清空标记避免 viewDidAppear 触发滚动与高亮。
    self.pendingResultScroll = NO;
}

/// 清除持久化的最近一次结果会话。
- (void)clearResultSession {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kQCDemoResultSessionKey];
}

/// 复制单条结果卡片的码值，并提示被复制的码值摘要。
/// @param value 码值文本。
- (void)copySingleResultValue:(NSString *)value {
    if (value.length == 0) {
        [self showToast:@"暂无可复制的解码结果"];
        return;
    }
    [UIPasteboard generalPasteboard].string = value;
    NSString *preview = value.length > 14 ? [[value substringToIndex:14] stringByAppendingString:@"…"] : value;
    [self showToast:[NSString stringWithFormat:@"已复制「%@」", preview]];
}

/// 把连续扫描累计的结果条目渲染为结果卡片。
/// @param prefix 摘要前缀，如「连续扫描结果」。
- (void)showContinuousResultItemsWithPrefix:(NSString *)prefix {
    NSString *summary = [NSString stringWithFormat:@"%@（%lu）· 点击卡片右上角可单独复制",
                         prefix, (unsigned long)self.continuousResultItems.count];
    [self showResultItems:[self.continuousResultItems copy] summary:summary continuous:YES];
}

/// 向连续扫描累计列表追加一条结果：短时间窗口内相邻的同一码身份去重，其余按识别顺序保留，超过上限时移除最早一条。
/// 去重规则：码类 + 码值 + 附加码作为身份；仅相邻同身份、处于自适应滑动窗口且角点位置/尺寸连续时视为重复；
/// 切换不同码身份、位置/尺寸明显变化或超过窗口后再次识别均作为新结果保留。
/// @param item 结果条目。
/// @param prefix 摘要前缀。
/// @param dedupBounds 当前结果的角点包围盒；无几何信息时传 CGRectNull。
/// @param scanInterval 当前扫描页的连续扫描间隔（秒）。
/// @return YES 表示新增了结果卡片；NO 表示空码值或在短时间去重窗口内被忽略。
- (BOOL)appendContinuousResultItem:(QCDemoResultItem *)item
                            prefix:(NSString *)prefix
                       dedupBounds:(CGRect)dedupBounds
                      scanInterval:(NSTimeInterval)scanInterval {
    NSString *text = item.value ?: @"";
    if (text.length == 0) {
        return NO;
    }
    CFTimeInterval now = CFAbsoluteTimeGetCurrent();
    NSTimeInterval baseInterval = scanInterval > 0.0 ? scanInterval : kQCDemoContinuousScanIntervalFallback;
    NSTimeInterval dedupWindow = MAX(1.0, baseInterval * kQCDemoContinuousDuplicateWindowFactor);
    NSString *identity = QCDemoContinuousIdentity(item);
    BOOL sameIdentityInWindow = (self.continuousLastIdentity != nil &&
                                 [self.continuousLastIdentity isEqualToString:identity] &&
                                 now - self.continuousLastSeenTime <= dedupWindow);
    BOOL samePlacement = QCDemoBoundsAreSpatiallyContinuous(self.continuousLastBounds, dedupBounds);
    BOOL rapidDuplicate = sameIdentityInWindow && samePlacement;
    // 被去重的重复识别也刷新状态，持续对着同一码时形成滑动抑制窗口；切换不同码身份后可立即重新累计。
    self.continuousLastIdentity = identity;
    self.continuousLastSeenTime = now;
    self.continuousLastBounds = dedupBounds;
    if (rapidDuplicate) {
        return NO;
    }
    [self.continuousResultTexts addObject:text];
    [self.continuousResultItems addObject:item];
    if (self.continuousResultItems.count > kQCDemoMaxContinuousResults) {
        [self.continuousResultTexts removeObjectAtIndex:0];
        [self.continuousResultItems removeObjectAtIndex:0];
    }
    [self showContinuousResultItemsWithPrefix:prefix];
    return YES;
}

/// 点击“复制解码结果”按钮（仅当有解码结果时可用）：复制最近一次解码成功的文本。
- (void)resultCopyButtonTapped {
    [self writeDecodedTextToPasteboard];
}

/// 点击“分享”：弹出系统分享面板分享最近一次解码结果文本。
- (void)resultShareButtonTapped {
    if (self.decodedText.length == 0) {
        [self showToast:@"暂无可分享的解码结果"];
        return;
    }
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[self.decodedText]
                                                                          applicationActivities:nil];
    UIPopoverPresentationController *popover = activity.popoverPresentationController;
    if (popover != nil) {
        popover.sourceView = self.resultShareButton;
        popover.sourceRect = self.resultShareButton.bounds;
    }
    [self presentViewController:activity animated:YES completion:nil];
}

/// 点击“清空”：清除最近结果与连续扫描累计内容，恢复结果区空状态提示。
- (void)resultClearButtonTapped {
    [self.continuousResultTexts removeAllObjects];
    [self.continuousResultItems removeAllObjects];
    self.continuousLastIdentity = nil;
    self.continuousLastBounds = CGRectNull;
    self.continuousLastSeenTime = 0;
    [self removeResultCards];
    self.resultSummaryLabel.text = nil;
    self.resultSummaryLabel.hidden = YES;
    self.resultMessageView.hidden = NO;
    self.resultMessageView.textColor = [UIColor secondaryLabelColor];
    self.resultMessageView.text = kQCDemoResultPlaceholder;
    [self.resultMessageView setContentOffset:CGPointZero animated:NO];
    self.decodedText = nil;
    [self clearResultSession];
    [self.view setNeedsLayout];
    [self showToast:@"已清空解码结果"];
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

/// 将设置页的「多码点击返回」开关应用到标准二维码扫描页。
/// 开启（默认）：启用多码检测并采用手动候选框，多码时不自动返回，点击候选返回对应码值；
/// 关闭：仍启用多码检测，但按最近中心策略自动返回单个结果。
/// @param scanner 待应用配置的二维码扫描页。
- (void)applyLiveMultiCodeSelectionSettingToScanner:(QCScannerViewController *)scanner {
    if (!scanner) {
        return;
    }
    BOOL manualSelection = [QCDemoSettingsViewController isLiveMultiCodeSelectionEnabled];
    QCQROptions options = scanner.qrOptions;
    options.multi = YES;
    options.maxResults = MAX(options.maxResults, 8);
    scanner.qrOptions = options;
    scanner.multiCodeStrategy = manualSelection
        ? QCScannerMultiCodeStrategyManual
        : QCScannerMultiCodeStrategyNearestCenter;
    scanner.showsMultiCodeCandidateBoxes = manualSelection;
}

/// 创建并返回 makeScanner 所需对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (QCScannerViewController *)makeScanner {
    QCScannerViewController *scanner = [[QCScannerViewController alloc] init];
    scanner.titleText = @"扫描二维码";
    scanner.hintText = @"将二维码放入框内，即可自动扫描";
    scanner.continuousScan = self.continuousSwitch.isOn;
    scanner.albumMultiCodeEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    [self applyLiveMultiCodeSelectionSettingToScanner:scanner];
    scanner.showsBackButton = YES;
    scanner.backButtonTitle = @"返回";
    scanner.showsTorchButton = YES;
    scanner.showsAlbumButton = YES;
    scanner.modalPresentationStyle = UIModalPresentationFullScreen;
    // scanner.albumDecodeTimeBudget = 15.0; // 建议 15 秒或 20 秒

    [self attachCompletionToScanner:scanner];
    return scanner;
}

/// 将每次连续扫描识别结果按顺序累计到结果区，并在扫描页更新已扫描数量提示。
/// @param result 本次识别结果。
/// @param scanner 当前扫描页。
- (void)appendContinuousResult:(QCQRResult *)result scanner:(QCScannerViewController *)scanner {
    NSString *text = result.text ?: @"";
    if (text.length == 0 || scanner == nil) {
        return;
    }
    BOOL added = [self appendContinuousResultItem:QCDemoResultItemFromQR(result, @"连续扫描")
                                           prefix:@"连续扫描结果"
                                      dedupBounds:QCDemoBoundingRectFromQRQuad(result.quad)
                                     scanInterval:scanner.continuousScanInterval];
    NSUInteger count = self.continuousResultItems.count;
    NSString *hint = added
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
        [self.continuousResultItems removeAllObjects];
    }
    __weak typeof(self) weakSelf = self;
    __weak QCScannerViewController *weakScanner = scanner;
    // 识别成功与取消统一由 resultsHandler 投递。
    scanner.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        QCScannerViewController *strongScanner = weakScanner;
        if (event == QCScanCallbackEventCancelled) {
            strongSelf.continuousLastIdentity = nil;
            strongSelf.continuousLastBounds = CGRectNull;
            strongSelf.continuousLastSeenTime = 0;
            if (strongScanner.continuousScan && strongSelf.continuousResultTexts.count > 0) {
                return;
            }
            [strongSelf showResultMessage:@"已取消扫描。"];
            return;
        }
        if (!results || results.count == 0) {
            return;
        }
        if (strongScanner.continuousScan) {
            for (QCQRResult *result in results) {
                [strongSelf appendContinuousResult:result scanner:strongScanner];
            }
            return;
        }
        NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray array];
        for (QCQRResult *result in results) {
            if (result.text.length == 0) {
                continue;
            }
            [items addObject:QCDemoResultItemFromQR(result, source == QCScanResultSourceAlbum ? @"相册选图" : @"二维码扫描")];
        }
        if (items.count == 0) {
            return;
        }
        NSString *summary = items.count > 1
            ? [NSString stringWithFormat:@"识别成功 · 共 %lu 个结果 · 来自%@", (unsigned long)items.count,
               source == QCScanResultSourceAlbum ? @"相册选图" : @"二维码扫描"]
            : [NSString stringWithFormat:@"识别成功 · 来自%@",
               source == QCScanResultSourceAlbum ? @"相册选图" : @"二维码扫描"];
        [strongSelf showResultItems:[items copy] summary:summary];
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
    qrOptions.maxResults = 0; // 手动多码示例不限制候选数量，避免设置上限截断候选框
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
    scanner.albumMultiCodeEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    [self applyLiveMultiCodeSelectionSettingToScanner:scanner];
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

/// 打开相册图片选择器，选择图片后自动判断码类并识别。
- (void)openSmartImagePicker {
    [self presentImagePickerWithMode:QCDemoImagePickerModeSmart];
}

/// 打开相册图片选择器，选择图片后执行标准 QR Code 识别测试。
- (void)openQRImagePicker {
    [self presentImagePickerWithMode:QCDemoImagePickerModeQR];
}

/// 打开相册图片选择器，选择图片后执行一维码识别测试。
- (void)openOneDImagePicker {
    [self presentImagePickerWithMode:QCDemoImagePickerModeOneD];
}

/// 打开相册图片选择器，选择图片后执行 PDF417 / Data Matrix / Aztec 识别测试。
- (void)openTwoDImagePicker {
    [self presentImagePickerWithMode:QCDemoImagePickerModeTwoD];
}

/// 在结果区展示识别中状态、禁用三个图片测试入口，并立即滚动到结果区让用户看到进度。
/// @param message 加载提示文案。
- (void)beginImageDecodeWithMessage:(NSString *)message {
    self.imageDecoding = YES;
    [self setImageTestButtonsEnabled:NO];
    [self showResultMessage:message];
    [self.resultActivityIndicator startAnimating];
    [self scrollToResultAnimated:YES];
}

/// 结束图片识别状态，恢复图片测试入口并停止加载指示器。
- (void)finishImageDecoding {
    self.imageDecoding = NO;
    [self setImageTestButtonsEnabled:YES];
    [self.resultActivityIndicator stopAnimating];
}

/// 统一启用或禁用三个相册图片测试入口，避免识别期间并发触发覆盖结果。
/// @param enabled 是否允许点击。
- (void)setImageTestButtonsEnabled:(BOOL)enabled {
    self.smartImageTestButton.enabled = enabled;
    self.qrImageTestButton.enabled = enabled;
    self.oneDImageTestButton.enabled = enabled;
    self.twoDImageTestButton.enabled = enabled;
}

/// 按测试类型弹出单张相册图片选择器。
/// @param mode 选图完成后要执行的测试类型。
- (void)presentImagePickerWithMode:(QCDemoImagePickerMode)mode {
    // 已有页面或图片选择器展示中时直接忽略，避免快速连点重复 present。
    if (self.presentedViewController != nil) {
        return;
    }
    // 上一张图片仍在识别时拦截新选图，防止两个后台解码任务竞争结果区。
    if (self.imageDecoding) {
        [self showToast:@"正在识别上一张图片，请稍候"];
        return;
    }
    self.imagePickerMode = mode;
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

/// 相册选图完成回调：整理图片方向后按当前测试类型执行 QCQRDecodeAll / QC1DDecodeAll / QC2DDecodeAll 并展示结果。
/// @param picker 图片选择器。
/// @param results 用户选择的图片结果。
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    QCDemoImagePickerMode mode = self.imagePickerMode;
    self.imagePickerMode = QCDemoImagePickerModeNone;
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (results.count == 0 || mode == QCDemoImagePickerModeNone) {
        return;
    }
    NSString *testName = @"QR 测试";
    NSString *loadingName = @"QR Code";
    if (mode == QCDemoImagePickerModeSmart) {
        testName = @"智能识别";
        loadingName = @"全部码类";
    } else if (mode == QCDemoImagePickerModeTwoD) {
        testName = @"TwoD 测试";
        loadingName = @"PDF417 / Data Matrix / Aztec";
    } else if (mode == QCDemoImagePickerModeOneD) {
        testName = @"一维码测试";
        loadingName = @"一维码";
    }
    PHPickerResult *result = results.firstObject;
    if (![result.itemProvider canLoadObjectOfClass:[UIImage class]]) {
        [self showResultMessage:[NSString stringWithFormat:@"%@：所选文件不是可用图片。", testName]];
        return;
    }
    [self beginImageDecodeWithMessage:[NSString stringWithFormat:@"正在识别%@，请稍候...", loadingName]];
    __weak typeof(self) weakSelf = self;
    [result.itemProvider loadObjectOfClass:[UIImage class]
                         completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object,
                                             NSError * _Nullable error) {
        UIImage *image = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (!image) {
                [strongSelf finishImageDecoding];
                [strongSelf showResultMessage:[NSString stringWithFormat:@"%@：读取图片失败（%@）。",
                                               testName, error.localizedDescription ?: @"未知错误"]];
                return;
            }
            if (mode == QCDemoImagePickerModeSmart) {
                [strongSelf decodeSmartImage:image];
            } else if (mode == QCDemoImagePickerModeTwoD) {
                [strongSelf decodeTwoDImage:image];
            } else if (mode == QCDemoImagePickerModeOneD) {
                [strongSelf decodeOneDImage:image];
            } else {
                [strongSelf decodeQRImage:image];
            }
        });
    }];
}

/// 智能识别的判定规则：
/// 1. 先尝试 QR，命中即返回。QR 引擎在全部样本图上没有误检，对非 QR 图的耗时也可控；
/// 2. 未命中时依次运行一维码、PDF417 / Data Matrix / Aztec、MaxiCode；
/// 3. 二维引擎（PDF417 / Data Matrix / Aztec、MaxiCode）任意一个命中就采用二维结果，全部未命中才采用一维码结果。
/// 一维码引擎在 PDF417、MaxiCode 等二维图上会给出非空误检文本，因此不能按“先命中先得”判定码类。
/// @param image 已整理方向的相册图片。
- (void)decodeSmartImage:(UIImage *)image {
    CGImageRef cgImage = QCDemoCreateCGImageWithOrientation(image);
    if (!cgImage) {
        [self finishImageDecoding];
        [self showResultMessage:@"智能识别：无法解析图片。"];
        return;
    }
    BOOL multiCodeEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFTimeInterval begin = CFAbsoluteTimeGetCurrent();
        NSError *lastError = nil;
        NSString *engineName = nil;
        NSArray<QCDemoResultItem *> *items = QCDemoSmartDecodeImage(cgImage, multiCodeEnabled, &engineName, &lastError);
        double elapsedMs = (CFAbsoluteTimeGetCurrent() - begin) * 1000.0;
        CGImageRelease(cgImage);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf finishImageDecoding];
            if (items.count == 0) {
                [strongSelf showResultMessage:[NSString stringWithFormat:@"智能识别完成（耗时 %.1f ms），未识别到任何支持的码类：%@",
                                               elapsedMs, lastError.localizedDescription ?: @"未知原因"]];
                return;
            }
            NSString *summary = [NSString stringWithFormat:@"智能识别完成（耗时 %.1f ms）· 命中引擎：%@ · 共 %lu 个结果",
                                 elapsedMs, engineName ?: @"未知", (unsigned long)items.count];
            [strongSelf showResultItems:[items copy] summary:summary];
        });
    });
}

/// 在后台解码选定图片中的标准 QR Code 并回到主线程展示结果。
/// @param image 已整理方向的相册图片。
- (void)decodeQRImage:(UIImage *)image {
    CGImageRef cgImage = QCDemoCreateCGImageWithOrientation(image);
    if (!cgImage) {
        [self finishImageDecoding];
        [self showResultMessage:@"QR 测试：无法解析图片。"];
        return;
    }
    BOOL multiCodeEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFTimeInterval begin = CFAbsoluteTimeGetCurrent();
        QCQROptions options = QCQROptionsDefault();
        options.multi = multiCodeEnabled;
        options.maxResults = multiCodeEnabled ? 8 : 1;
        options.effort = QCDetectorEffortDeep;
        options.timeBudgetMs = 15000.0;
        NSError *decodeError = nil;
        NSArray<QCQRResult *> *decodedResults = QCQRDecodeAll(cgImage, &options, &decodeError);
        double elapsedMs = (CFAbsoluteTimeGetCurrent() - begin) * 1000.0;
        CGImageRelease(cgImage);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf finishImageDecoding];
            if (decodedResults.count == 0) {
                [strongSelf showResultMessage:[NSString stringWithFormat:@"QR 识别完成（耗时 %.1f ms），未识别到 QR Code：%@",
                                               elapsedMs, decodeError.localizedDescription ?: @"未知原因"]];
                return;
            }
            NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray arrayWithCapacity:decodedResults.count];
            for (QCQRResult *item in decodedResults) {
                [items addObject:QCDemoResultItemFromQR(item, @"QR 图片识别")];
            }
            NSString *summary = [NSString stringWithFormat:@"QR 识别完成（耗时 %.1f ms）· 共 %lu 个结果",
                                 elapsedMs, (unsigned long)items.count];
            [strongSelf showResultItems:[items copy] summary:summary];
        });
    });
}

/// 在后台解码选定图片中的一维码并回到主线程展示结果。
/// @param image 已整理方向的相册图片。
- (void)decodeOneDImage:(UIImage *)image {
    CGImageRef cgImage = QCDemoCreateCGImageWithOrientation(image);
    if (!cgImage) {
        [self finishImageDecoding];
        [self showResultMessage:@"一维码测试：无法解析图片。"];
        return;
    }
    BOOL multiCodeEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFTimeInterval begin = CFAbsoluteTimeGetCurrent();
        QC1DOptions options = QC1DOptionsDefault();
        options.multi = multiCodeEnabled;
        options.maxResults = multiCodeEnabled ? 8 : 1;
        NSError *decodeError = nil;
        NSArray<QC1DResult *> *decodedResults = QC1DDecodeAll(cgImage, &options, &decodeError);
        double elapsedMs = (CFAbsoluteTimeGetCurrent() - begin) * 1000.0;
        CGImageRelease(cgImage);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf finishImageDecoding];
            if (decodedResults.count == 0) {
                [strongSelf showResultMessage:[NSString stringWithFormat:@"一维码识别完成（耗时 %.1f ms），未识别到一维码：%@",
                                               elapsedMs, decodeError.localizedDescription ?: @"未知原因"]];
                return;
            }
            NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray arrayWithCapacity:decodedResults.count];
            for (QC1DResult *item in decodedResults) {
                [items addObject:QCDemoResultItemFromOneD(item, @"一维码图片识别")];
            }
            NSString *summary = [NSString stringWithFormat:@"一维码识别完成（耗时 %.1f ms）· 共 %lu 个结果",
                                 elapsedMs, (unsigned long)items.count];
            [strongSelf showResultItems:[items copy] summary:summary];
        });
    });
}

/// 在后台解码选定图片中的 PDF417 / Data Matrix / Aztec 并回到主线程展示结果。
/// @param image 已整理方向的相册图片。
- (void)decodeTwoDImage:(UIImage *)image {
    CGImageRef cgImage = QCDemoCreateCGImageWithOrientation(image);
    if (!cgImage) {
        [self finishImageDecoding];
        [self showResultMessage:@"二维码测试：无法解析图片。"];
        return;
    }
    BOOL multiCodeEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFTimeInterval begin = CFAbsoluteTimeGetCurrent();
        QC2DOptions options = QC2DOptionsDefault();
        options.multi = multiCodeEnabled;
        options.maxResults = multiCodeEnabled ? 8 : 1;
        NSError *decodeError = nil;
        NSArray<QC2DResult *> *decodedResults = QC2DDecodeAll(cgImage, &options, &decodeError);
        double elapsedMs = (CFAbsoluteTimeGetCurrent() - begin) * 1000.0;
        CGImageRelease(cgImage);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf finishImageDecoding];
            if (decodedResults.count == 0) {
                [strongSelf showResultMessage:[NSString stringWithFormat:@"二维码识别完成（耗时 %.1f ms），未识别到 PDF417 / Data Matrix / Aztec：%@",
                                               elapsedMs, decodeError.localizedDescription ?: @"未知原因"]];
                return;
            }
            NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray arrayWithCapacity:decodedResults.count];
            for (QC2DResult *item in decodedResults) {
                [items addObject:QCDemoResultItemFromTwoD(item, @"PDF417 / Data Matrix / Aztec 图片识别")];
            }
            NSString *summary = [NSString stringWithFormat:@"PDF417 / Data Matrix / Aztec 识别完成（耗时 %.1f ms）· 共 %lu 个结果",
                                 elapsedMs, (unsigned long)items.count];
            [strongSelf showResultItems:[items copy] summary:summary];
        });
    });
}

/// 打开独立一维码相机扫描页。
- (void)openOneDScanner {
    QC1DScannerViewController *scanner = [[QC1DScannerViewController alloc] init];
    scanner.scanOptions = QC1DOptionsDefault();
    scanner.continuousScan = self.continuousSwitch.isOn;
    scanner.albumMultiCodeEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    scanner.titleText = @"扫描一维码";
    scanner.hintText = @"将一维码横向放入框内，即可自动扫描";
    scanner.modalPresentationStyle = UIModalPresentationFullScreen;
    if (scanner.continuousScan) {
        [self.continuousResultTexts removeAllObjects];
        [self.continuousResultItems removeAllObjects];
    }
    __weak typeof(self) weakSelf = self;
    __weak QC1DScannerViewController *weakScanner = scanner;
    // 识别成功与取消统一由 resultsHandler 投递。
    scanner.resultsHandler = ^(NSArray<QC1DResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        QC1DScannerViewController *strongScanner = weakScanner;
        if (event == QCScanCallbackEventCancelled) {
            strongSelf.continuousLastIdentity = nil;
            strongSelf.continuousLastBounds = CGRectNull;
            strongSelf.continuousLastSeenTime = 0;
            if (strongScanner.continuousScan && strongSelf.continuousResultTexts.count > 0) {
                return;
            }
            [strongSelf showResultMessage:@"已取消扫描。"];
            return;
        }
        if (!results || results.count == 0) {
            return;
        }
        if (strongScanner.continuousScan) {
            for (QC1DResult *item in results) {
                [strongSelf appendContinuousResultItem:QCDemoResultItemFromOneD(item, @"连续扫描")
                                               prefix:@"连续扫描结果"
                                          dedupBounds:QCDemoBoundingRectFromOneDQuad(item.quad)
                                         scanInterval:strongScanner.continuousScanInterval];
            }
            return;
        }
        NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray array];
        for (QC1DResult *item in results) {
            if (item.text.length == 0) {
                continue;
            }
            [items addObject:QCDemoResultItemFromOneD(item, source == QCScanResultSourceAlbum ? @"相册选图" : @"一维码扫描")];
        }
        if (items.count == 0) {
            return;
        }
        NSString *origin = source == QCScanResultSourceAlbum ? @"相册选图" : @"一维码扫描";
        NSString *summary = items.count > 1
            ? [NSString stringWithFormat:@"识别成功 · 共 %lu 个结果 · 来自%@", (unsigned long)items.count, origin]
            : [NSString stringWithFormat:@"识别成功 · 来自%@", origin];
        [strongSelf showResultItems:[items copy] summary:summary];
    };
    [self presentViewController:scanner animated:YES completion:nil];
}

/// 打开独立二维码相机扫描页。
- (void)openTwoDScanner {
    QC2DScannerViewController *scanner = [[QC2DScannerViewController alloc] init];
    scanner.scanOptions = QC2DOptionsDefault();
    scanner.continuousScan = self.continuousSwitch.isOn;
    scanner.albumMultiCodeEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    scanner.titleText = @"扫描二维码";
    scanner.hintText = @"将 PDF417 / Data Matrix / Aztec 码完整放入框内，即可自动扫描";
    scanner.modalPresentationStyle = UIModalPresentationFullScreen;
    if (scanner.continuousScan) {
        [self.continuousResultTexts removeAllObjects];
        [self.continuousResultItems removeAllObjects];
    }
    __weak typeof(self) weakSelf = self;
    __weak QC2DScannerViewController *weakScanner = scanner;
    // 识别成功与取消统一由 resultsHandler 投递。
    scanner.resultsHandler = ^(NSArray<QC2DResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        QC2DScannerViewController *strongScanner = weakScanner;
        if (event == QCScanCallbackEventCancelled) {
            strongSelf.continuousLastIdentity = nil;
            strongSelf.continuousLastBounds = CGRectNull;
            strongSelf.continuousLastSeenTime = 0;
            if (strongScanner.continuousScan && strongSelf.continuousResultTexts.count > 0) {
                return;
            }
            [strongSelf showResultMessage:@"已取消扫描。"];
            return;
        }
        if (!results || results.count == 0) {
            return;
        }
        if (strongScanner.continuousScan) {
            for (QC2DResult *item in results) {
                [strongSelf appendContinuousResultItem:QCDemoResultItemFromTwoD(item, @"连续扫描")
                                               prefix:@"连续扫描结果"
                                          dedupBounds:QCDemoBoundingRectFromTwoDQuad(item.quad)
                                         scanInterval:strongScanner.continuousScanInterval];
            }
            return;
        }
        NSString *origin = source == QCScanResultSourceAlbum ? @"相册选图" : @"PDF417 / Data Matrix / Aztec 扫描";
        NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray array];
        for (QC2DResult *item in results) {
            if (item.text.length == 0) {
                continue;
            }
            [items addObject:QCDemoResultItemFromTwoD(item, origin)];
        }
        if (items.count == 0) {
            return;
        }
        NSString *summary = items.count > 1
            ? [NSString stringWithFormat:@"识别成功 · 共 %lu 个结果 · 来自%@", (unsigned long)items.count, origin]
            : [NSString stringWithFormat:@"识别成功 · 来自%@", origin];
        [strongSelf showResultItems:[items copy] summary:summary];
    };
    [self presentViewController:scanner animated:YES completion:nil];
}

/// 打开独立 MaxiCode 相机扫描页（可选模块；不参与默认扫码链路）。
- (void)openMaxiCodeScanner {
    QCMaxiCodeScannerViewController *scanner = [[QCMaxiCodeScannerViewController alloc] init];
    scanner.continuousScan = self.continuousSwitch.isOn;
    scanner.modalPresentationStyle = UIModalPresentationFullScreen;
    if (scanner.continuousScan) {
        [self.continuousResultTexts removeAllObjects];
        [self.continuousResultItems removeAllObjects];
    }
    __weak typeof(self) weakSelf = self;
    __weak QCMaxiCodeScannerViewController *weakScanner = scanner;
    // 识别成功与取消统一由 resultsHandler 投递。
    scanner.resultsHandler = ^(NSArray<QCMaxiCodeResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        QCMaxiCodeScannerViewController *strongScanner = weakScanner;
        if (event == QCScanCallbackEventCancelled) {
            strongSelf.continuousLastIdentity = nil;
            strongSelf.continuousLastBounds = CGRectNull;
            strongSelf.continuousLastSeenTime = 0;
            if (strongScanner.continuousScan && strongSelf.continuousResultTexts.count > 0) {
                return;
            }
            [strongSelf showResultMessage:@"已取消 MaxiCode 扫描。"];
            return;
        }
        if (!results || results.count == 0) {
            return;
        }
        if (strongScanner.continuousScan) {
            for (QCMaxiCodeResult *item in results) {
                [strongSelf appendContinuousResultItem:QCDemoResultItemFromMaxiCode(item, @"连续扫描")
                                               prefix:@"MaxiCode 连续扫描结果"
                                          dedupBounds:QCDemoBoundingRectFromMaxiQuad(item.quad)
                                         scanInterval:strongScanner.continuousScanInterval];
            }
            return;
        }
        NSString *origin = source == QCScanResultSourceAlbum ? @"相册选图" : @"MaxiCode 扫描";
        NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray array];
        for (QCMaxiCodeResult *item in results) {
            if (item.text.length == 0) {
                continue;
            }
            [items addObject:QCDemoResultItemFromMaxiCode(item, origin)];
        }
        if (items.count == 0) {
            return;
        }
        NSString *summary = items.count > 1
            ? [NSString stringWithFormat:@"识别成功 · 共 %lu 个结果 · 来自%@", (unsigned long)items.count, origin]
            : [NSString stringWithFormat:@"识别成功 · 来自%@", origin];
        [strongSelf showResultItems:[items copy] summary:summary];
    };
    [self presentViewController:scanner animated:YES completion:nil];
}

/// 打开混合扫码页：单页相机按帧调度全部码类，相册静态图额外尝试隐藏水印。
- (void)openMixedScanner {
    QCMixedScannerViewController *scanner = [[QCMixedScannerViewController alloc] init];
    scanner.continuousScan = self.continuousSwitch.isOn;
    scanner.albumMultiCodeEnabled = [QCDemoSettingsViewController isAlbumMultiCodeEnabled];
    scanner.modalPresentationStyle = UIModalPresentationFullScreen;
    if (scanner.continuousScan) {
        [self.continuousResultTexts removeAllObjects];
        [self.continuousResultItems removeAllObjects];
    }
    __weak typeof(self) weakSelf = self;
    __weak QCMixedScannerViewController *weakScanner = scanner;
    // 识别成功与取消统一由 resultsHandler 投递。
    scanner.resultsHandler = ^(NSArray<QCMixedScanResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        QCMixedScannerViewController *strongScanner = weakScanner;
        if (event == QCScanCallbackEventCancelled) {
            strongSelf.continuousLastIdentity = nil;
            strongSelf.continuousLastBounds = CGRectNull;
            strongSelf.continuousLastSeenTime = 0;
            if (strongScanner.continuousScan && strongSelf.continuousResultTexts.count > 0) {
                return;
            }
            [strongSelf showResultMessage:@"已取消混合扫码。"];
            return;
        }
        if (!results || results.count == 0) {
            return;
        }
        if (strongScanner.continuousScan) {
            for (QCMixedScanResult *item in results) {
                [strongSelf appendContinuousResultItem:QCDemoResultItemFromMixed(item, @"连续扫描")
                                               prefix:[NSString stringWithFormat:@"%@ 连续扫描结果", item.symbologyName]
                                          dedupBounds:QCDemoBoundingRectFromMixedResult(item)
                                         scanInterval:strongScanner.continuousScanInterval];
            }
            return;
        }
        NSString *origin = source == QCScanResultSourceAlbum ? @"相册选图" : @"混合扫码";
        NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray array];
        for (QCMixedScanResult *item in results) {
            if (item.text.length == 0) {
                continue;
            }
            [items addObject:QCDemoResultItemFromMixed(item, origin)];
        }
        if (items.count == 0) {
            return;
        }
        NSString *summary = items.count > 1
            ? [NSString stringWithFormat:@"识别成功 · 共 %lu 个结果 · 来自%@", (unsigned long)items.count, origin]
            : [NSString stringWithFormat:@"识别成功 · %@ · 来自%@", items.firstObject.symbology, origin];
        [strongSelf showResultItems:[items copy] summary:summary];
    };
    [self presentViewController:scanner animated:YES completion:nil];
}

/// 打开 Apple 原生视觉演示页。
- (void)openNativeVisionPage {
#if QC_DEMO_HAS_NATIVE_VISION
    QCNativeVisionDemoViewController *page = [[QCNativeVisionDemoViewController alloc] init];
    if (self.navigationController != nil) {
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    UINavigationController *navigationController = [[UINavigationController alloc] initWithRootViewController:page];
    navigationController.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigationController animated:YES completion:nil];
#endif
}

/// 打开内置样本测试页：批量识别内置样本并展示通过率与耗时。
#pragma mark - Settings

/// 配置导航栏右侧设置按钮。
- (void)setupSettingsBarButton {
    UIImage *gearImage = [UIImage systemImageNamed:@"gearshape"];
    UIBarButtonItem *settingsItem = [[UIBarButtonItem alloc] initWithImage:gearImage
                                                                     style:UIBarButtonItemStylePlain
                                                                    target:self
                                                                    action:@selector(openSettingsPage)];
    settingsItem.accessibilityLabel = @"设置";
    self.navigationItem.rightBarButtonItem = settingsItem;
}

/// 入口标识与入口卡片按钮的映射表，用于按设置统一控制显隐。
/// @return 标识到按钮的字典。
- (NSDictionary<NSString *, QCDemoCardButton *> *)entryButtonsByIdentifier {
    NSMutableDictionary<NSString *, QCDemoCardButton *> *map = [@{
        kQCDemoEntryScan: self.scanButton,
        kQCDemoEntryOneDScanner: self.oneDScannerButton,
        kQCDemoEntryTwoDScanner: self.twoDScannerButton,
        kQCDemoEntryMaxiCodeScanner: self.maxiCodeScannerButton,
        kQCDemoEntryMixedScanner: self.mixedScannerButton,
        kQCDemoEntrySmartImage: self.smartImageTestButton,
        kQCDemoEntryQRImage: self.qrImageTestButton,
        kQCDemoEntryOneDImage: self.oneDImageTestButton,
        kQCDemoEntryTwoDImage: self.twoDImageTestButton,
        kQCDemoEntryGenerate: self.generateCardButton,
        kQCDemoEntrySampleTest: self.sampleTestButton,
        kQCDemoEntryWatermark: self.watermarkPageButton,
        kQCDemoEntryPushScan: self.pushScanButton,
        kQCDemoEntryCustomScan: self.customScanButton,
        kQCDemoEntryManualMulti: self.manualMultiButton,
    } mutableCopy];
#if QC_DEMO_HAS_NATIVE_VISION
    map[kQCDemoEntryNativeVision] = self.nativeVisionButton;
#else
    self.nativeVisionButton.hidden = YES;
#endif
    return [map copy];
}

/// 提供给设置页的入口分组描述，分组与标题和首页保持一致。
/// @return 设置分组列表。
- (NSArray<QCDemoSettingSection *> *)configurableSections {
    return @[
        [[QCDemoSettingSection alloc] initWithTitle:@"扫码" items:@[
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryScan title:@"二维码扫描"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryOneDScanner title:@"一维码扫描"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryTwoDScanner title:@"PDF417 / Data Matrix / Aztec 扫描"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryMaxiCodeScanner title:@"MaxiCode 扫描"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryMixedScanner title:@"混合扫码（全部码类）"],
        ]],
        [[QCDemoSettingSection alloc] initWithTitle:@"图片识别" items:@[
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntrySmartImage title:@"智能识别"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryQRImage title:@"二维码图片识别"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryOneDImage title:@"一维码图片识别"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryTwoDImage title:@"PDF417 / Data Matrix / Aztec 图片识别"],
        ]],
        [[QCDemoSettingSection alloc] initWithTitle:@"生成与工具" items:@[
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryGenerate title:@"自定义生成码图"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntrySampleTest title:@"样本测试"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryWatermark title:@"水印码（生成 / 提取）"],
#if QC_DEMO_HAS_NATIVE_VISION
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryNativeVision title:@"原生视觉（Vision / ARKit）"],
#endif
        ]],
        [[QCDemoSettingSection alloc] initWithTitle:@"接入方式示例" items:@[
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryPushScan title:@"Push 扫描页"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryCustomScan title:@"自定义扫描页"],
            [[QCDemoSettingItem alloc] initWithIdentifier:kQCDemoEntryManualMulti title:@"手动多码示例"],
        ]],
    ];
}

/// 按设置同步首页各入口卡片与悬浮扫一扫按钮的显隐，并触发布局刷新。
- (void)applyEntryVisibility {
    NSSet<NSString *> *hidden = [QCDemoSettingsViewController hiddenEntryIdentifiers];
    NSDictionary<NSString *, QCDemoCardButton *> *buttons = [self entryButtonsByIdentifier];
    for (NSString *identifier in buttons) {
        QCDemoCardButton *button = buttons[identifier];
        button.hidden = [hidden containsObject:identifier];
    }
    self.quickScanButton.hidden = [QCDemoSettingsViewController isFloatingScanButtonHidden];
    [self.view setNeedsLayout];
}

/// 排布一个分组：跳过被设置隐藏的卡片，分组内卡片全部隐藏时同时隐藏分组标题。
/// @param label 分组标题。
/// @param buttons 分组内全部入口卡片。
/// @param left 内容左边距。
/// @param width 内容宽度。
/// @param top 分组顶部位置。
/// @return 返回分组排布后的下一个顶部位置。
- (CGFloat)layoutSection:(UILabel *)label
                 buttons:(NSArray<QCDemoCardButton *> *)buttons
                    left:(CGFloat)left
                   width:(CGFloat)width
                     top:(CGFloat)top {
    NSMutableArray<UIButton *> *visibleButtons = [NSMutableArray array];
    for (QCDemoCardButton *button in buttons) {
        if (!button.hidden) {
            [visibleButtons addObject:button];
        }
    }
    label.hidden = (visibleButtons.count == 0);
    if (visibleButtons.count == 0) {
        return top;
    }
    return QCDemoLayoutSection(label, [visibleButtons copy], left, width, top);
}

/// 打开首页设置页：配置首页显示哪些功能入口与悬浮扫一扫按钮。
- (void)openSettingsPage {
    QCDemoSettingsViewController *page =
        [[QCDemoSettingsViewController alloc] initWithSections:[self configurableSections]];
    if (self.navigationController != nil) {
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    UINavigationController *navigationController = [[UINavigationController alloc] initWithRootViewController:page];
    navigationController.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigationController animated:YES completion:nil];
}

- (void)openSampleTestPage {
    QCDemoSampleTestViewController *page = [[QCDemoSampleTestViewController alloc] init];
    if (self.navigationController != nil) {
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    UINavigationController *navigationController = [[UINavigationController alloc] initWithRootViewController:page];
    navigationController.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigationController animated:YES completion:nil];
}

/// 打开隐藏水印独立页面（相册提取 / 生成水印图）。
- (void)openWatermarkPage {
    QCWatermarkViewController *page = [[QCWatermarkViewController alloc] init];
    page.modalPresentationStyle = UIModalPresentationFullScreen;
    __weak typeof(self) weakSelf = self;
    page.completion = ^(QCWatermarkResult * _Nullable result) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!result) {
            [strongSelf showResultMessage:@"水印提取失败：未检测到有效水印。"];
            return;
        }
        NSArray<NSString *> *details = @[
            [NSString stringWithFormat:@"置信度 %.2f", result.confidence],
            [NSString stringWithFormat:@"参与分块 %lu", (unsigned long)result.blockCount],
        ];
        QCDemoResultItem *item = [[QCDemoResultItem alloc] initWithValue:result.text ?: @""
                                                               symbology:@"水印码"
                                                                  source:@"水印提取"
                                                             detailLines:details];
        [strongSelf showResultItems:@[item] summary:@"水印提取成功"];
    };
    [self presentViewController:page animated:YES completion:nil];
}

/// 打开自定义生成码图页面：选择码类、输入自定义值、预览并保存到相册。
- (void)openGenerateCodePage {
    GenerateCodeViewController *generator = [[GenerateCodeViewController alloc] init];
    if (self.navigationController != nil) {
        [self.navigationController pushViewController:generator animated:YES];
        return;
    }
    UINavigationController *navigationController = [[UINavigationController alloc] initWithRootViewController:generator];
    navigationController.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigationController animated:YES completion:nil];
}

@end
