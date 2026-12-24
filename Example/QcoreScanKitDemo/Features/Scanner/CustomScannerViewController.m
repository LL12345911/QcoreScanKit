//
//  CustomScannerViewController.m
//  QcoreScanKitDemo
//
//  展示如何基于 QCScannerViewController 自定义扫描页：
//  主题色、取景框、按钮文案与颜色、自定义返回图片与二次确认关闭、安全区内叠加自定义控件。
//

#import "CustomScannerViewController.h"

@interface CustomScannerViewController ()

/// 顶部右侧自定义角标，用于演示安全区内叠加控件。
@property (nonatomic, strong) UILabel *brandLabel;

@end

@implementation CustomScannerViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.titleText = @"自定义扫描页";
    self.hintText = @"对准二维码，保持手机稳定";
    self.accentColor = [UIColor colorWithRed:0.16 green:0.78 blue:0.52 alpha:1.0];
    self.scanAreaMaxSide = 260.0;
    self.scanAreaHorizontalInset = 32.0;
    self.continuousScanInterval = 1.2;

    // 自定义返回按钮图片、标题与无障碍文案。
    self.backButtonImage = [UIImage systemImageNamed:@"chevron.left"];
    self.backButtonTitle = @"返回";
    self.backButtonAccessibilityLabel = @"退出扫描";

    // 自定义返回行为：设置后不再自动关闭，由回调决定何时调用 closeScanner。
    __weak typeof(self) weakSelf = self;
    self.backButtonTapHandler = ^(QCScannerViewController *scannerController) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"退出扫描？"
                                                                       message:@"确认后结束当前扫码页面"
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"继续扫描" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"退出" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [scannerController closeScanner];
        }]];
        [strongSelf presentViewController:alert animated:YES completion:nil];
    };

    self.torchButtonTitle = @"照明";
    self.albumButtonTitle = @"相册";
    self.buttonBackgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    self.buttonTintColor = [UIColor whiteColor];

    [self.view addSubview:self.brandLabel];
}

#pragma mark - Lazy Loading

/// 顶部右侧自定义角标，按需创建。
- (UILabel *)brandLabel {
    if (!_brandLabel) {
        _brandLabel = [[UILabel alloc] init];
        _brandLabel.text = @"LIVE";
        _brandLabel.textAlignment = NSTextAlignmentRight;
        _brandLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
        _brandLabel.textColor = self.accentColor;
        _brandLabel.userInteractionEnabled = NO;
    }
    return _brandLabel;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat viewWidth = CGRectGetWidth(self.view.bounds);
    // 顶部右侧安全区内布局，避开刘海 / 灵动岛与横屏左右安全区。
    self.brandLabel.frame = CGRectMake(viewWidth - insets.right - 16.0 - 64.0,
                                       insets.top + 8.0,
                                       64.0,
                                       44.0);
}

@end
