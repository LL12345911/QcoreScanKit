//
//  ViewController.m
//  QcoreScanKitDemo
//
//  示例首页：纯 Frame 手动布局，不使用 UIStackView / xib / storyboard。
//

#import "ViewController.h"
#import <QcoreScanKit/QcoreScanKit.h>
#import <CoreImage/CoreImage.h>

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

/// 用 CoreImage 生成带 4 模块白色静区、最近邻放大的二维码，供无相机场景演示核心解码 API。
/// @param text 输入文本。
/// @return 返回 CGImageRef 图像对象；失败时返回 NULL，调用方负责释放。
static CGImageRef _Nullable QCDemoCreateQRCodeImage(NSString *text) {
    if (text.length == 0) {
        return NULL;
    }
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:[text dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
    [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *outputImage = filter.outputImage;
    if (!outputImage) {
        return NULL;
    }
    CIContext *ciContext = [CIContext contextWithOptions:nil];
    CGImageRef moduleImage = [ciContext createCGImage:outputImage fromRect:outputImage.extent];
    if (!moduleImage) {
        return NULL;
    }
    size_t moduleWidth = CGImageGetWidth(moduleImage);
    size_t moduleHeight = CGImageGetHeight(moduleImage);
    CGFloat scale = 8.0;
    CGFloat border = 4.0 * scale;
    size_t width = (size_t)lround(moduleWidth * scale + border * 2.0);
    size_t height = (size_t)lround(moduleHeight * scale + border * 2.0);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, 0, colorSpace,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        CGImageRelease(moduleImage);
        return NULL;
    }
    CGContextSetRGBFillColor(context, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(context, CGRectMake(0.0, 0.0, width, height));
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextDrawImage(context, CGRectMake(border, border, moduleWidth * scale, moduleHeight * scale), moduleImage);
    CGImageRef result = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    CGImageRelease(moduleImage);
    return result;
}

@interface ViewController ()

@property (nonatomic, strong) UILabel *introLabel;
@property (nonatomic, strong) UIButton *scanButton;
@property (nonatomic, strong) UIButton *pushScanButton;
@property (nonatomic, strong) UILabel *continuousLabel;
@property (nonatomic, strong) UISwitch *continuousSwitch;
@property (nonatomic, strong) UIButton *decodeButton;
@property (nonatomic, strong) UILabel *resultLabel;

@end

@implementation ViewController

/// 初始化页面基础配置与界面元素。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"QcoreScanKit Demo";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.introLabel = [[UILabel alloc] init];
    self.introLabel.numberOfLines = 0;
    self.introLabel.font = [UIFont systemFontOfSize:15.0];
    self.introLabel.textColor = [UIColor secondaryLabelColor];
    self.introLabel.text = @"标准扫描页面：支持模态与 Push 两种跳转方式，实时相机预览、取景框动画、手电筒、相册选图与权限引导。";
    [self.view addSubview:self.introLabel];

    self.scanButton = QCDemoMakeButton(@"模态打开扫描页", [UIColor systemBlueColor]);
    [self.scanButton addTarget:self action:@selector(openScanner) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.scanButton];

    self.pushScanButton = QCDemoMakeButton(@"Push 打开扫描页", [UIColor systemIndigoColor]);
    [self.pushScanButton addTarget:self action:@selector(pushScanner) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.pushScanButton];

    self.continuousLabel = [[UILabel alloc] init];
    self.continuousLabel.font = [UIFont systemFontOfSize:15.0];
    self.continuousLabel.textColor = [UIColor labelColor];
    self.continuousLabel.text = @"连续扫描";
    [self.view addSubview:self.continuousLabel];

    self.continuousSwitch = [[UISwitch alloc] init];
    [self.view addSubview:self.continuousSwitch];

    self.decodeButton = QCDemoMakeButton(@"识别内置示例二维码", [UIColor systemGreenColor]);
    [self.decodeButton addTarget:self action:@selector(decodeSampleQRCode) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.decodeButton];

    self.resultLabel = [[UILabel alloc] init];
    self.resultLabel.numberOfLines = 0;
    self.resultLabel.font = [UIFont systemFontOfSize:14.0];
    self.resultLabel.textColor = [UIColor labelColor];
    self.resultLabel.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.resultLabel.layer.cornerRadius = 12.0;
    self.resultLabel.layer.masksToBounds = YES;
    self.resultLabel.text = @"  解码结果会显示在这里。";
    [self.view addSubview:self.resultLabel];
}

/// 视图完成布局后同步更新子控件 Frame。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat left = 24.0 + insets.left;
    CGFloat contentWidth = width - left - 24.0 - insets.right;

    CGFloat y = insets.top + 20.0;
    self.introLabel.frame = CGRectMake(left, y, contentWidth, 88.0);
    y = CGRectGetMaxY(self.introLabel.frame) + 20.0;
    self.scanButton.frame = CGRectMake(left, y, contentWidth, 52.0);
    y = CGRectGetMaxY(self.scanButton.frame) + 12.0;
    self.pushScanButton.frame = CGRectMake(left, y, contentWidth, 52.0);
    y = CGRectGetMaxY(self.pushScanButton.frame) + 16.0;
    self.continuousLabel.frame = CGRectMake(left, y, contentWidth - 70.0, 31.0);
    self.continuousSwitch.frame = CGRectMake(CGRectGetMaxX(self.continuousLabel.frame) + 8.0,
                                             y,
                                             51.0,
                                             31.0);
    y = CGRectGetMaxY(self.continuousLabel.frame) + 16.0;
    self.decodeButton.frame = CGRectMake(left, y, contentWidth, 48.0);
    y = CGRectGetMaxY(self.decodeButton.frame) + 20.0;
    self.resultLabel.frame = CGRectMake(left, y, contentWidth, 132.0);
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

    __weak typeof(self) weakSelf = self;
    __weak QCScannerViewController *weakScanner = scanner;
    scanner.completion = ^(QCQRResult * _Nullable result) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!result) {
            strongSelf.resultLabel.text = @"  已取消扫描。";
            return;
        }
        strongSelf.resultLabel.text = [NSString stringWithFormat:@"  识别成功：%@\n  版本：%d  纠错：%@",
                                       result.text, result.version, result.ecLevel];
        QCScannerViewController *strongScanner = weakScanner;
        if (strongScanner && !strongScanner.continuousScan) {
            UIViewController *presentingViewController = strongScanner.presentingViewController;
            if (presentingViewController) {
                [presentingViewController dismissViewControllerAnimated:YES completion:nil];
            } else if (strongScanner.navigationController.viewControllers.count > 1) {
                [strongScanner.navigationController popViewControllerAnimated:YES];
            }
        }
    };
    return scanner;
}

/// 执行 openScanner 对应的业务逻辑。
- (void)openScanner {
    [self presentViewController:[self makeScanner] animated:YES completion:nil];
}

/// 执行 pushScanner 对应的业务逻辑。
- (void)pushScanner {
    [self.navigationController pushViewController:[self makeScanner] animated:YES];
}

/// 对输入图像执行二维码解码流程。
- (void)decodeSampleQRCode {
    NSString *payload = @"https://example.com/qcore-scankit-demo";
    CGImageRef image = QCDemoCreateQRCodeImage(payload);
    if (!image) {
        self.resultLabel.text = @"  生成示例二维码失败。";
        return;
    }
    QCQROptions options = QCQROptionsDefault();
    options.multi = NO;
    options.pureBarcode = NO;
    options.maxResults = 1;
    options.returnUnreadableDetections = NO;
    NSError *error = nil;
    QCQRResult *result = QCQRDecode(image, &options, &error);
    CGImageRelease(image);
    if (result && result.decoded) {
        self.resultLabel.text = [NSString stringWithFormat:@"  内置示例解码成功：%@\n  版本：%d  纠错：%@",
                                 result.text, result.version, result.ecLevel];
    } else {
        self.resultLabel.text = [NSString stringWithFormat:@"  内置示例解码失败：%@",
                                 error.localizedDescription ?: @"未知错误"];
    }
}

@end
