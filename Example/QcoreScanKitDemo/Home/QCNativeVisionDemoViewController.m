//
//  QCNativeVisionDemoViewController.m
//  QcoreScanKitDemo
//

#if __has_include(<QcoreScanKit/QCNativeVision.h>)

#import "QCNativeVisionDemoViewController.h"
#import <QcoreScanKit/QCNativeVision.h>
#import <PhotosUI/PhotosUI.h>
#import <AVFoundation/AVFoundation.h>

#pragma mark - Capability Button

/// 识别能力选择卡片：图标 + 标题 + 说明，选中时高亮边框与图标底色。
@interface QCNativeVisionCapabilityButton : UIControl
@property (nonatomic, strong) UIView *iconBackgroundView;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIColor *accentColor;
- (instancetype)initWithTitle:(NSString *)title
                     subtitle:(NSString *)subtitle
                     iconName:(NSString *)iconName
                  accentColor:(UIColor *)accentColor;
@end

@implementation QCNativeVisionCapabilityButton

- (instancetype)initWithTitle:(NSString *)title
                     subtitle:(NSString *)subtitle
                     iconName:(NSString *)iconName
                  accentColor:(UIColor *)accentColor {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _accentColor = accentColor;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 14.0;
        self.layer.borderWidth = 1.5;

        _iconBackgroundView = [[UIView alloc] init];
        _iconBackgroundView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconBackgroundView.layer.cornerRadius = 10.0;
        // 子视图不接收触摸，避免点到图标/文字区域时 UIControl 收不到 TouchUpInside。
        _iconBackgroundView.userInteractionEnabled = NO;
        [self addSubview:_iconBackgroundView];

        _iconView = [[UIImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.image = [UIImage systemImageNamed:iconName];
        _iconView.userInteractionEnabled = NO;
        [_iconBackgroundView addSubview:_iconView];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.text = title;
        _titleLabel.userInteractionEnabled = NO;

        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subtitleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightRegular];
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.text = subtitle;
        _subtitleLabel.numberOfLines = 1;
        _subtitleLabel.adjustsFontSizeToFitWidth = YES;
        _subtitleLabel.minimumScaleFactor = 0.8;
        _subtitleLabel.userInteractionEnabled = NO;

        UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _subtitleLabel]];
        textStack.translatesAutoresizingMaskIntoConstraints = NO;
        textStack.axis = UILayoutConstraintAxisVertical;
        textStack.spacing = 2.0;
        textStack.alignment = UIStackViewAlignmentLeading;
        textStack.userInteractionEnabled = NO;
        [self addSubview:textStack];

        [NSLayoutConstraint activateConstraints:@[
            [self.heightAnchor constraintEqualToConstant:76.0],
            [_iconBackgroundView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10.0],
            [_iconBackgroundView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_iconBackgroundView.widthAnchor constraintEqualToConstant:34.0],
            [_iconBackgroundView.heightAnchor constraintEqualToConstant:34.0],
            [_iconView.centerXAnchor constraintEqualToAnchor:_iconBackgroundView.centerXAnchor],
            [_iconView.centerYAnchor constraintEqualToAnchor:_iconBackgroundView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:18.0],
            [_iconView.heightAnchor constraintEqualToConstant:18.0],
            [textStack.leadingAnchor constraintEqualToAnchor:_iconBackgroundView.trailingAnchor constant:8.0],
            [textStack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8.0],
            [textStack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor]
        ]];
        self.accessibilityLabel = [NSString stringWithFormat:@"%@，%@", title, subtitle];
        self.accessibilityTraits = UIAccessibilityTraitButton;
        [self updateAppearance];
    }
    return self;
}

- (void)setSelected:(BOOL)selected {
    if (self.selected == selected) {
        return;
    }
    [super setSelected:selected];
    [self updateAppearance];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.7 : 1.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateAppearance];
}

/// 整张能力卡片始终由当前 UIControl 接收点击，避免子视图偶发拦截触摸导致无法选择。
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (!self.userInteractionEnabled || self.hidden || self.alpha <= 0.01) {
        return nil;
    }
    return CGRectContainsPoint(self.bounds, point) ? self : nil;
}

- (void)updateAppearance {
    if (self.selected) {
        self.backgroundColor = [self.accentColor colorWithAlphaComponent:0.12];
        self.layer.borderColor = self.accentColor.CGColor;
        self.iconBackgroundView.backgroundColor = self.accentColor;
        self.iconView.tintColor = [UIColor whiteColor];
        self.titleLabel.textColor = [UIColor labelColor];
    } else {
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.borderColor = [UIColor clearColor].CGColor;
        self.iconBackgroundView.backgroundColor = [self.accentColor colorWithAlphaComponent:0.12];
        self.iconView.tintColor = self.accentColor;
        self.titleLabel.textColor = [UIColor labelColor];
    }
}

@end

#pragma mark - View Controller

@interface QCNativeVisionDemoViewController () <PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *contentStack;
@property (nonatomic, strong) UIView *previewCardView;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UIStackView *placeholderStack;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIButton *albumButton;
@property (nonatomic, strong) UIButton *cameraButton;
@property (nonatomic, strong) UIButton *runButton;
@property (nonatomic, strong) UIView *resultCardView;
@property (nonatomic, strong) UITextView *resultTextView;
@property (nonatomic, strong) UIButton *copyButton;
@property (nonatomic, copy) NSArray<QCNativeVisionCapabilityButton *> *capabilityButtons;
@property (nonatomic, assign) NSInteger selectedCapabilityIndex;
@property (nonatomic, strong, nullable) UIImage *selectedImage;
@end

@implementation QCNativeVisionDemoViewController

#pragma mark - Life Cycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"原生视觉";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    [self setupUI];
    [self setupConstraints];
}

#pragma mark - UI

- (void)setupUI {
    [self.view addSubview:self.scrollView];
    [self.scrollView addSubview:self.contentStack];
    [self.contentStack addArrangedSubview:[self makeHeroCard]];
    [self.contentStack addArrangedSubview:self.previewCardView];
    [self.contentStack addArrangedSubview:[self makeCapabilitySectionHeader]];
    [self.contentStack addArrangedSubview:[self makeCapabilityGrid]];
    [self.contentStack addArrangedSubview:self.runButton];
    [self.contentStack addArrangedSubview:self.resultCardView];
}

- (void)setupConstraints {
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor],

        [self.contentStack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:16.0],
        [self.contentStack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16.0],
        [self.contentStack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16.0],
        [self.contentStack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-24.0]
    ]];
}

#pragma mark - Cards

/// 顶部能力概览卡片。
- (UIView *)makeHeroCard {
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 18.0;

    UIView *iconBackground = [[UIView alloc] init];
    iconBackground.translatesAutoresizingMaskIntoConstraints = NO;
    iconBackground.backgroundColor = [UIColor systemIndigoColor];
    iconBackground.layer.cornerRadius = 14.0;

    UIImageView *iconView = [[UIImageView alloc] init];
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    iconView.image = [UIImage systemImageNamed:@"sparkles"];
    iconView.tintColor = [UIColor whiteColor];
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    [iconBackground addSubview:iconView];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightBold];
    titleLabel.textColor = [UIColor labelColor];
    titleLabel.text = @"Apple 原生视觉";

    UILabel *subtitleLabel = [[UILabel alloc] init];
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    subtitleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
    subtitleLabel.textColor = [UIColor secondaryLabelColor];
    subtitleLabel.text = @"Vision · CoreImage · CoreVideo · ARKit\n不依赖任何第三方 SDK";
    subtitleLabel.numberOfLines = 0;

    UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, subtitleLabel]];
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 3.0;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[iconBackground, textStack]];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12.0;
    [card addSubview:row];

    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:card.topAnchor constant:16.0],
        [row.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [row.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],
        [row.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16.0],
        [iconBackground.widthAnchor constraintEqualToConstant:46.0],
        [iconBackground.heightAnchor constraintEqualToConstant:46.0],
        [iconView.centerXAnchor constraintEqualToAnchor:iconBackground.centerXAnchor],
        [iconView.centerYAnchor constraintEqualToAnchor:iconBackground.centerYAnchor],
        [iconView.widthAnchor constraintEqualToConstant:24.0],
        [iconView.heightAnchor constraintEqualToConstant:24.0]
    ]];
    return card;
}

/// 图片选择与预览卡片。
- (UIView *)previewCardView {
    if (!_previewCardView) {
        _previewCardView = [[UIView alloc] init];
        _previewCardView.translatesAutoresizingMaskIntoConstraints = NO;
        _previewCardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _previewCardView.layer.cornerRadius = 18.0;

        UIImageView *imageView = self.imageView;
        [_previewCardView addSubview:imageView];
        [_previewCardView addSubview:self.placeholderStack];

        UIStackView *actionRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.albumButton, self.cameraButton]];
        actionRow.translatesAutoresizingMaskIntoConstraints = NO;
        actionRow.axis = UILayoutConstraintAxisHorizontal;
        actionRow.spacing = 10.0;
        actionRow.distribution = UIStackViewDistributionFillEqually;
        actionRow.alignment = UIStackViewAlignmentFill;
        [_previewCardView addSubview:actionRow];
        [_previewCardView addSubview:self.statusLabel];

        [NSLayoutConstraint activateConstraints:@[
            [imageView.topAnchor constraintEqualToAnchor:_previewCardView.topAnchor constant:12.0],
            [imageView.leadingAnchor constraintEqualToAnchor:_previewCardView.leadingAnchor constant:12.0],
            [imageView.trailingAnchor constraintEqualToAnchor:_previewCardView.trailingAnchor constant:-12.0],
            [imageView.heightAnchor constraintEqualToConstant:210.0],
            [self.placeholderStack.centerXAnchor constraintEqualToAnchor:imageView.centerXAnchor],
            [self.placeholderStack.centerYAnchor constraintEqualToAnchor:imageView.centerYAnchor],
            [self.placeholderStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:imageView.leadingAnchor constant:16.0],
            [self.placeholderStack.trailingAnchor constraintLessThanOrEqualToAnchor:imageView.trailingAnchor constant:-16.0],

            [actionRow.topAnchor constraintEqualToAnchor:imageView.bottomAnchor constant:12.0],
            [actionRow.leadingAnchor constraintEqualToAnchor:_previewCardView.leadingAnchor constant:12.0],
            [actionRow.trailingAnchor constraintEqualToAnchor:_previewCardView.trailingAnchor constant:-12.0],
            [self.albumButton.heightAnchor constraintEqualToConstant:44.0],
            [self.cameraButton.heightAnchor constraintEqualToConstant:44.0],

            [self.statusLabel.topAnchor constraintEqualToAnchor:actionRow.bottomAnchor constant:10.0],
            [self.statusLabel.leadingAnchor constraintEqualToAnchor:_previewCardView.leadingAnchor constant:16.0],
            [self.statusLabel.trailingAnchor constraintEqualToAnchor:_previewCardView.trailingAnchor constant:-16.0],
            [self.statusLabel.bottomAnchor constraintEqualToAnchor:_previewCardView.bottomAnchor constant:-14.0]
        ]];
    }
    return _previewCardView;
}

/// 「选择识别能力」分组标题。
- (UIStackView *)makeCapabilitySectionHeader {
    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    titleLabel.textColor = [UIColor labelColor];
    titleLabel.text = @"选择识别能力";

    UILabel *detailLabel = [[UILabel alloc] init];
    detailLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
    detailLabel.textColor = [UIColor secondaryLabelColor];
    detailLabel.text = @"点击卡片选择一项能力，再点击下方「开始识别」";
    detailLabel.numberOfLines = 0;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, detailLabel]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 4.0;
    return stack;
}

/// 识别能力两列网格。
- (UIStackView *)makeCapabilityGrid {
    NSArray<NSDictionary<NSString *, id> *> *specs = @[
        @{@"title": @"条码识别", @"subtitle": @"QR / 一维码 / 矩阵码", @"icon": @"barcode.viewfinder", @"color": [UIColor systemBlueColor]},
        @{@"title": @"人脸检测", @"subtitle": @"关键点 / 姿态 / 表情", @"icon": @"face.smiling", @"color": [UIColor systemPinkColor]},
        @{@"title": @"图像标签", @"subtitle": @"约 1300 类场景物体", @"icon": @"tag.fill", @"color": [UIColor systemOrangeColor]},
        @{@"title": @"对象检测", @"subtitle": @"显著候选 + 分类", @"icon": @"viewfinder", @"color": [UIColor systemPurpleColor]},
        @{@"title": @"人体姿势", @"subtitle": @"17 个关键点", @"icon": @"figure.stand", @"color": [UIColor systemGreenColor]},
        @{@"title": @"人像分割", @"subtitle": @"前景遮罩与占比", @"icon": @"person.crop.circle", @"color": [UIColor systemTealColor]},
        @{@"title": @"文字识别", @"subtitle": @"中英文 OCR", @"icon": @"text.viewfinder", @"color": [UIColor systemIndigoColor]},
        @{@"title": @"人脸网格", @"subtitle": @"ARKit 实时（真机）", @"icon": @"faceid", @"color": [UIColor systemRedColor]}
    ];

    NSMutableArray<QCNativeVisionCapabilityButton *> *buttons = [NSMutableArray arrayWithCapacity:specs.count];
    for (NSUInteger index = 0; index < specs.count; index++) {
        NSDictionary<NSString *, id> *spec = specs[index];
        QCNativeVisionCapabilityButton *button = [[QCNativeVisionCapabilityButton alloc] initWithTitle:spec[@"title"]
                                                                                              subtitle:spec[@"subtitle"]
                                                                                              iconName:spec[@"icon"]
                                                                                           accentColor:spec[@"color"]];
        button.tag = (NSInteger)index;
        [button addTarget:self action:@selector(capabilityTapped:) forControlEvents:UIControlEventTouchUpInside];
        [buttons addObject:button];
    }
    self.capabilityButtons = [buttons copy];

    UIStackView *grid = [[UIStackView alloc] init];
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = 10.0;
    for (NSUInteger index = 0; index < buttons.count; index += 2) {
        QCNativeVisionCapabilityButton *left = buttons[index];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:(index + 1 < buttons.count)
            ? @[left, buttons[index + 1]]
            : @[left, [[UIView alloc] init]]];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.spacing = 10.0;
        row.distribution = UIStackViewDistributionFillEqually;
        row.alignment = UIStackViewAlignmentFill;
        [grid addArrangedSubview:row];
    }
    [self selectCapabilityAtIndex:0];
    return grid;
}

/// 结果展示卡片：标题 + 复制按钮 + 可滚动文本区域。
- (UIView *)resultCardView {
    if (!_resultCardView) {
        _resultCardView = [[UIView alloc] init];
        _resultCardView.translatesAutoresizingMaskIntoConstraints = NO;
        _resultCardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _resultCardView.layer.cornerRadius = 18.0;

        UILabel *titleLabel = [[UILabel alloc] init];
        titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
        titleLabel.textColor = [UIColor labelColor];
        titleLabel.text = @"识别结果";

        UIButton *copyButton = self.copyButton;
        [_resultCardView addSubview:titleLabel];
        [_resultCardView addSubview:copyButton];
        [_resultCardView addSubview:self.resultTextView];

        [NSLayoutConstraint activateConstraints:@[
            [titleLabel.topAnchor constraintEqualToAnchor:_resultCardView.topAnchor constant:14.0],
            [titleLabel.leadingAnchor constraintEqualToAnchor:_resultCardView.leadingAnchor constant:16.0],
            [copyButton.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
            [copyButton.trailingAnchor constraintEqualToAnchor:_resultCardView.trailingAnchor constant:-12.0],
            [copyButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:titleLabel.trailingAnchor constant:8.0],

            [self.resultTextView.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:8.0],
            [self.resultTextView.leadingAnchor constraintEqualToAnchor:_resultCardView.leadingAnchor constant:12.0],
            [self.resultTextView.trailingAnchor constraintEqualToAnchor:_resultCardView.trailingAnchor constant:-12.0],
            [self.resultTextView.bottomAnchor constraintEqualToAnchor:_resultCardView.bottomAnchor constant:-12.0],
            [self.resultTextView.heightAnchor constraintEqualToConstant:300.0]
        ]];
    }
    return _resultCardView;
}

#pragma mark - Event Response

- (void)takePhoto {
    if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypeCamera]) {
        [self setStatusText:@"当前设备不支持拍照" color:[UIColor systemOrangeColor]];
        [self showAlertWithTitle:@"无法拍照" message:@"当前设备没有可用相机（模拟器不支持拍照，请在真机测试）。"];
        return;
    }
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusDenied || status == AVAuthorizationStatusRestricted) {
        [self setStatusText:@"相机权限未开启" color:[UIColor systemOrangeColor]];
        [self showCameraPermissionAlert];
        return;
    }
    if (status == AVAuthorizationStatusNotDetermined) {
        __weak typeof(self) weakSelf = self;
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                QCNativeVisionDemoViewController *strongSelf = weakSelf;
                if (strongSelf == nil) {
                    return;
                }
                if (granted) {
                    [strongSelf presentCameraPicker];
                } else {
                    [strongSelf setStatusText:@"相机权限未开启" color:[UIColor systemOrangeColor]];
                    [strongSelf showCameraPermissionAlert];
                }
            });
        }];
        return;
    }
    [self presentCameraPicker];
}

- (void)presentCameraPicker {
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.sourceType = UIImagePickerControllerSourceTypeCamera;
    picker.cameraCaptureMode = UIImagePickerControllerCameraCaptureModePhoto;
    picker.allowsEditing = NO;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)showCameraPermissionAlert {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"需要相机权限"
                                                                   message:@"请在系统设置中允许 QcoreScanKit 访问相机后再拍照。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"去设置" style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
        NSURL *url = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
        if (url != nil && [UIApplication.sharedApplication canOpenURL:url]) {
            [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)pickImage {
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)capabilityTapped:(QCNativeVisionCapabilityButton *)sender {
    [self selectCapabilityAtIndex:sender.tag];
}

- (void)selectCapabilityAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.capabilityButtons.count) {
        return;
    }
    self.selectedCapabilityIndex = index;
    for (NSUInteger i = 0; i < self.capabilityButtons.count; i++) {
        self.capabilityButtons[i].selected = ((NSInteger)i == index);
    }
}

- (void)runButtonTapped {
    switch (self.selectedCapabilityIndex) {
        case 0: [self runBarcode]; break;
        case 1: [self runFace]; break;
        case 2: [self runLabels]; break;
        case 3: [self runObjects]; break;
        case 4: [self runPose]; break;
        case 5: [self runSegmentation]; break;
        case 6: [self runText]; break;
        case 7: [self runFaceMeshInfo]; break;
        default: break;
    }
}

- (void)copyButtonTapped {
    if (self.resultTextView.text.length == 0) {
        return;
    }
    UIPasteboard.generalPasteboard.string = self.resultTextView.text;
    [self setStatusText:@"已复制识别结果到剪贴板" color:[UIColor systemGreenColor]];
}

#pragma mark - 状态与按钮

- (void)setStatusText:(NSString *)text color:(nullable UIColor *)color {
    self.statusLabel.text = text;
    self.statusLabel.textColor = color ?: [UIColor secondaryLabelColor];
}

- (void)setResultText:(NSString *)text {
    self.resultTextView.text = text;
    self.resultTextView.contentOffset = CGPointZero;
    BOOL hasText = text.length > 0;
    self.copyButton.enabled = hasText;
    self.copyButton.alpha = hasText ? 1.0 : 0.5;
    self.resultTextView.textColor = hasText ? [UIColor labelColor] : [UIColor secondaryLabelColor];
}

- (void)setProcessing:(BOOL)processing title:(nullable NSString *)title {
    self.runButton.enabled = !processing;
    self.albumButton.enabled = !processing;
    self.cameraButton.enabled = !processing;
    UIButtonConfiguration *configuration = self.runButton.configuration;
    if (processing) {
        configuration.title = title ?: @"识别中…";
        configuration.image = nil;
        configuration.showsActivityIndicator = YES;
    } else {
        configuration.title = @"开始识别";
        configuration.image = [UIImage systemImageNamed:@"sparkles"];
        configuration.showsActivityIndicator = NO;
    }
    self.runButton.configuration = configuration;
}

#pragma mark - 识图操作

/// 统一处理相册选择或拍照得到的图片。
- (void)applySelectedImage:(UIImage *)image {
    self.selectedImage = image;
    self.imageView.image = image;
    self.placeholderStack.hidden = YES;
    [self setResultText:@"图片已就绪，请选择识别能力并点击「开始识别」。"];
    [self setStatusText:[NSString stringWithFormat:@"已选择图片：%.0f × %.0f",
                         image.size.width * image.scale,
                         image.size.height * image.scale]
                  color:nil];
}

/// 将选中图片规范化为正向 UIImage，避免 EXIF 方向导致 Vision 坐标与显示不一致。
- (nullable UIImage *)normalizedSelectedImage {
    UIImage *image = self.selectedImage;
    if (image == nil) {
        return nil;
    }
    if (image.imageOrientation == UIImageOrientationUp) {
        return image;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = image.scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull context) {
        [image drawInRect:CGRectMake(0, 0, image.size.width, image.size.height)];
    }];
}

- (void)performVisionTaskWithTitle:(NSString *)title
                            action:(void (^)(CGImageRef image, NSMutableString *output))action {
    UIImage *normalized = [self normalizedSelectedImage];
    if (normalized == nil || normalized.CGImage == NULL) {
        [self setStatusText:@"请先选择图片或拍照" color:[UIColor systemOrangeColor]];
        return;
    }
    [self setStatusText:[NSString stringWithFormat:@"%@处理中…", title] color:nil];
    [self setResultText:@""];
    [self setProcessing:YES title:[NSString stringWithFormat:@"%@中…", title]];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CGImageRef image = normalized.CGImage;
        CGImageRetain(image);
        NSMutableString *output = [NSMutableString string];
        action(image, output);
        CGImageRelease(image);
        dispatch_async(dispatch_get_main_queue(), ^{
            QCNativeVisionDemoViewController *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            [strongSelf setProcessing:NO title:nil];
            if (output.length > 0) {
                [strongSelf setResultText:[output copy]];
                BOOL failed = [output hasPrefix:@"识别失败"] || [output hasPrefix:@"检测失败"] ||
                              [output hasPrefix:@"分类失败"] || [output hasPrefix:@"分割失败"];
                [strongSelf setStatusText:failed ? [NSString stringWithFormat:@"%@失败", title]
                                                : [NSString stringWithFormat:@"%@完成", title]
                                   color:failed ? [UIColor systemRedColor] : [UIColor systemGreenColor]];
            } else {
                [strongSelf setResultText:@""];
                [strongSelf setStatusText:@"未识别到结果" color:[UIColor systemOrangeColor]];
            }
        });
    });
}

- (void)runBarcode {
    [self performVisionTaskWithTitle:@"条码识别" action:^(CGImageRef image, NSMutableString *output) {
        NSError *error = nil;
        QCNativeVisionBarcodeScanner *scanner = [[QCNativeVisionBarcodeScanner alloc] init];
        NSArray<QCNativeVisionBarcodeResult *> *results = [scanner detectInCGImage:image symbologies:nil error:&error];
        if (results == nil) {
            [output appendFormat:@"识别失败：%@\n", error.localizedDescription ?: @"未知错误"];
            return;
        }
        if (results.count == 0) {
            [output appendString:@"未检测到 Vision 支持的条码。"];
            return;
        }
        [output appendFormat:@"共检测到 %lu 个条码（Vision 原生不支持 MaxiCode）\n\n", (unsigned long)results.count];
        for (NSUInteger index = 0; index < results.count; index++) {
            QCNativeVisionBarcodeResult *item = results[index];
            [output appendFormat:@"#%lu %@ (%.3f)\n内容：%@\n位置：x=%.1f y=%.1f w=%.1f h=%.1f\n\n",
             (unsigned long)(index + 1), item.symbologyDisplayName, item.confidence,
             item.payload.length > 0 ? item.payload : @"（无字符串载荷）",
             item.boundingBox.origin.x, item.boundingBox.origin.y,
             item.boundingBox.size.width, item.boundingBox.size.height];
        }
    }];
}

- (void)runFace {
    [self performVisionTaskWithTitle:@"人脸检测" action:^(CGImageRef image, NSMutableString *output) {
        NSError *error = nil;
        QCNativeVisionFaceDetector *detector = [[QCNativeVisionFaceDetector alloc] init];
        NSArray<QCNativeVisionFaceResult *> *results = [detector detectInCGImage:image
                                                                  detectLandmarks:YES
                                                                detectExpressions:YES
                                                                            error:&error];
        if (results == nil) {
            [output appendFormat:@"检测失败：%@\n", error.localizedDescription ?: @"未知错误"];
            return;
        }
        if (results.count == 0) {
            [output appendString:@"未检测到人脸。"];
            return;
        }
        [output appendFormat:@"共检测到 %lu 张人脸\n\n", (unsigned long)results.count];
        for (NSUInteger index = 0; index < results.count; index++) {
            QCNativeVisionFaceResult *face = results[index];
            NSUInteger pointCount = 0;
            for (QCNativeVisionFaceLandmark *region in face.landmarks) {
                pointCount += region.points.count;
            }
            [output appendFormat:@"#%lu 位置：x=%.1f y=%.1f w=%.1f h=%.1f\n置信度：%.3f\nroll=%.3f yaw=%.3f pitch=%.3f\n表情数据：%@ smile=%@ leftEyeClosed=%@ rightEyeClosed=%@\n关键点：%lu 个（%lu 个区域）\n\n",
             (unsigned long)(index + 1),
             face.boundingBox.origin.x, face.boundingBox.origin.y,
             face.boundingBox.size.width, face.boundingBox.size.height,
             face.confidence,
             face.roll.doubleValue, face.yaw.doubleValue, face.pitch.doubleValue,
             face.hasExpressionData ? @"有" : @"无",
             face.hasSmile ? @"是" : @"否",
             face.leftEyeClosed ? @"是" : @"否",
             face.rightEyeClosed ? @"是" : @"否",
             (unsigned long)pointCount, (unsigned long)face.landmarks.count];
        }
    }];
}

- (void)runLabels {
    [self performVisionTaskWithTitle:@"图像标签分类" action:^(CGImageRef image, NSMutableString *output) {
        NSError *error = nil;
        QCNativeVisionImageClassifier *classifier = [[QCNativeVisionImageClassifier alloc] init];
        NSArray<QCNativeVisionImageLabel *> *labels = [classifier classifyCGImage:image
                                                                    maximumResults:15
                                                                 minimumConfidence:0.1f
                                                                             error:&error];
        if (labels == nil) {
            [output appendFormat:@"分类失败：%@\n", error.localizedDescription ?: @"未知错误"];
            return;
        }
        if (labels.count == 0) {
            [output appendString:@"未得到置信度高于 0.1 的标签。"];
            return;
        }
        [output appendString:@"图像标签（identifier / confidence）：\n\n"];
        for (QCNativeVisionImageLabel *label in labels) {
            [output appendFormat:@"%@  %.3f\n", label.identifier, label.confidence];
        }
    }];
}

- (void)runObjects {
    [self performVisionTaskWithTitle:@"对象检测" action:^(CGImageRef image, NSMutableString *output) {
        NSError *error = nil;
        QCNativeVisionObjectDetector *detector = [[QCNativeVisionObjectDetector alloc] init];
        NSArray<QCNativeVisionDetectedObject *> *objects = [detector detectObjectsInCGImage:image
                                                                             maximumObjects:8
                                                                            minimumConfidence:0.1f
                                                                                        error:&error];
        if (objects == nil) {
            [output appendFormat:@"检测失败：%@\n", error.localizedDescription ?: @"未知错误"];
            return;
        }
        if (objects.count == 0) {
            [output appendString:@"未检测到显著对象，整图分类也没有可用标签。"];
            return;
        }
        [output appendFormat:@"共得到 %lu 个对象候选\n\n", (unsigned long)objects.count];
        for (NSUInteger index = 0; index < objects.count; index++) {
            QCNativeVisionDetectedObject *object = objects[index];
            [output appendFormat:@"#%lu 位置：x=%.1f y=%.1f w=%.1f h=%.1f 显著性=%.3f\n",
             (unsigned long)(index + 1),
             object.boundingBox.origin.x, object.boundingBox.origin.y,
             object.boundingBox.size.width, object.boundingBox.size.height,
             object.confidence];
            if (object.labels.count == 0) {
                [output appendString:@"标签：（无）\n\n"];
            } else {
                NSMutableArray<NSString *> *parts = [NSMutableArray array];
                for (QCNativeVisionImageLabel *label in object.labels) {
                    [parts addObject:[NSString stringWithFormat:@"%@(%.2f)", label.identifier, label.confidence]];
                }
                [output appendFormat:@"标签：%@\n\n", [parts componentsJoinedByString:@", "]];
            }
        }
    }];
}

- (void)runPose {
    [self performVisionTaskWithTitle:@"人体姿势" action:^(CGImageRef image, NSMutableString *output) {
        NSError *error = nil;
        QCNativeVisionPoseDetector *detector = [[QCNativeVisionPoseDetector alloc] init];
        NSArray<QCNativeVisionPoseResult *> *poses = [detector detectPosesInCGImage:image
                                                           minimumJointConfidence:0.3f
                                                                               error:&error];
        if (poses == nil) {
            [output appendFormat:@"检测失败：%@\n", error.localizedDescription ?: @"未知错误"];
            return;
        }
        if (poses.count == 0) {
            [output appendString:@"未检测到人体姿势。"];
            return;
        }
        [output appendFormat:@"共检测到 %lu 个人体\n\n", (unsigned long)poses.count];
        for (NSUInteger index = 0; index < poses.count; index++) {
            QCNativeVisionPoseResult *pose = poses[index];
            [output appendFormat:@"#%lu 外接框：x=%.1f y=%.1f w=%.1f h=%.1f 置信度=%.3f\n",
             (unsigned long)(index + 1),
             pose.boundingBox.origin.x, pose.boundingBox.origin.y,
             pose.boundingBox.size.width, pose.boundingBox.size.height,
             pose.confidence];
            for (QCNativeVisionPoseJoint *joint in pose.joints) {
                [output appendFormat:@"  %@  x=%.1f y=%.1f  %.3f\n",
                 joint.name, joint.pixelPoint.x, joint.pixelPoint.y, joint.confidence];
            }
            [output appendString:@"\n"];
        }
    }];
}

- (void)runSegmentation {
    [self performVisionTaskWithTitle:@"人像分割" action:^(CGImageRef image, NSMutableString *output) {
        NSError *error = nil;
        QCNativeVisionPersonSegmenter *segmenter = [[QCNativeVisionPersonSegmenter alloc] init];
        QCNativeVisionSegmentationMask *mask = [segmenter generateMaskForCGImage:image
                                                                         quality:QCNativeVisionSegmentationQualityAccurate
                                                                           error:&error];
        if (mask == nil) {
            [output appendFormat:@"分割失败：%@\n", error.localizedDescription ?: @"未知错误"];
            return;
        }
        [output appendFormat:@"分割成功\n遮罩尺寸：%lu × %lu\n前景占比：%.2f%%\n",
         (unsigned long)mask.width, (unsigned long)mask.height, mask.foregroundRatio * 100.0f];
        CGImageRef maskImage = [mask createMaskCGImage];
        if (maskImage != NULL) {
            NSUInteger maskPixelCount = CGImageGetWidth(maskImage) * CGImageGetHeight(maskImage);
            [output appendFormat:@"可导出灰度遮罩图：%lu 像素\n", (unsigned long)maskPixelCount];
            CGImageRelease(maskImage);
        }
    }];
}

- (void)runText {
    [self performVisionTaskWithTitle:@"文字识别" action:^(CGImageRef image, NSMutableString *output) {
        NSError *error = nil;
        QCNativeVisionTextRecognizer *recognizer = [[QCNativeVisionTextRecognizer alloc] init];
        QCNativeVisionTextResult *result = [recognizer recognizeChineseAndEnglishTextInCGImage:image error:&error];
        if (result == nil) {
            [output appendFormat:@"识别失败：%@\n", error.localizedDescription ?: @"未知错误"];
            return;
        }
        if (result.lines.count == 0) {
            [output appendString:@"未识别到文字。"];
            return;
        }
        [output appendFormat:@"共识别 %lu 行文字\n\n", (unsigned long)result.lines.count];
        for (NSUInteger index = 0; index < result.lines.count; index++) {
            QCNativeVisionTextLine *line = result.lines[index];
            [output appendFormat:@"[%lu] (%.3f) %@\n", (unsigned long)(index + 1), line.confidence, line.text];
        }
    }];
}

- (void)runFaceMeshInfo {
    BOOL supported = [QCNativeVisionFaceMeshTracker isFaceMeshSupported];
    NSString *message = supported
        ? @"当前设备支持 ARKit 人脸追踪（TrueDepth 真机）。\nQCNativeVisionFaceMeshTracker 可通过 ARSession 实时输出约 1220 个网格顶点投影坐标与表情系数。\n\n注意：Apple 原生方案不支持任意静态照片生成人脸网格，本演示页不启动相机预览。"
        : @"当前设备不支持 ARKit 人脸追踪（需要 TrueDepth 相机真机；模拟器不支持）。\n\nApple 原生没有静态照片人脸网格 API，ML Kit Face Mesh 在 iOS 也没有官方支持；请改用本库的人脸检测关键点能力（QCNativeVisionFaceDetector）。";
    [self setResultText:message];
    [self setStatusText:supported ? @"ARKit 人脸网格可用" : @"ARKit 人脸网格不可用"
                  color:supported ? [UIColor systemGreenColor] : [UIColor systemOrangeColor]];
}

#pragma mark - PHPickerViewControllerDelegate

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *result = results.firstObject;
    if (result == nil) {
        return;
    }
    NSItemProvider *provider = result.itemProvider;
    if (![provider canLoadObjectOfClass:[UIImage class]]) {
        [self setStatusText:@"所选项目不是可读取的图片" color:[UIColor systemOrangeColor]];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self setStatusText:@"正在读取图片…" color:nil];
    [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object, NSError * _Nullable error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            QCNativeVisionDemoViewController *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            if (![object isKindOfClass:[UIImage class]]) {
                [strongSelf setStatusText:error.localizedDescription ?: @"图片读取失败" color:[UIColor systemRedColor]];
                return;
            }
            [strongSelf applySelectedImage:(UIImage *)object];
        });
    }];
}

#pragma mark - UIImagePickerControllerDelegate

- (void)imagePickerController:(UIImagePickerController *)picker
didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    [picker dismissViewControllerAnimated:YES completion:^{
        if (image != nil) {
            [self applySelectedImage:image];
        }
    }];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    [picker dismissViewControllerAnimated:YES completion:nil];
    [self setStatusText:@"已取消拍照" color:nil];
}

#pragma mark - Lazy Load

- (UIScrollView *)scrollView {
    if (!_scrollView) {
        _scrollView = [[UIScrollView alloc] init];
        _scrollView.alwaysBounceVertical = YES;
        _scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
        _scrollView.showsVerticalScrollIndicator = YES;
        // 让卡片与按钮点击立即响应；滚动时 UIScrollView 仍可按默认规则取消控件触摸。
        _scrollView.delaysContentTouches = NO;
        _scrollView.canCancelContentTouches = YES;
    }
    return _scrollView;
}

- (UIStackView *)contentStack {
    if (!_contentStack) {
        _contentStack = [[UIStackView alloc] init];
        _contentStack.axis = UILayoutConstraintAxisVertical;
        _contentStack.spacing = 18.0;
        _contentStack.alignment = UIStackViewAlignmentFill;
    }
    return _contentStack;
}

- (UIImageView *)imageView {
    if (!_imageView) {
        _imageView = [[UIImageView alloc] init];
        _imageView.translatesAutoresizingMaskIntoConstraints = NO;
        _imageView.backgroundColor = [UIColor tertiarySystemFillColor];
        _imageView.contentMode = UIViewContentModeScaleAspectFit;
        _imageView.layer.cornerRadius = 14.0;
        _imageView.clipsToBounds = YES;
    }
    return _imageView;
}

- (UIStackView *)placeholderStack {
    if (!_placeholderStack) {
        UIImageView *iconView = [[UIImageView alloc] init];
        iconView.image = [UIImage systemImageNamed:@"photo.on.rectangle.angled"];
        iconView.tintColor = [UIColor tertiaryLabelColor];
        iconView.contentMode = UIViewContentModeScaleAspectFit;
        [iconView.heightAnchor constraintEqualToConstant:38.0].active = YES;
        [iconView.widthAnchor constraintEqualToConstant:38.0].active = YES;

        UILabel *titleLabel = [[UILabel alloc] init];
        titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
        titleLabel.textColor = [UIColor secondaryLabelColor];
        titleLabel.text = @"尚未选择图片";
        titleLabel.textAlignment = NSTextAlignmentCenter;

        UILabel *detailLabel = [[UILabel alloc] init];
        detailLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
        detailLabel.textColor = [UIColor tertiaryLabelColor];
        detailLabel.text = @"从相册选择或拍照开始";
        detailLabel.textAlignment = NSTextAlignmentCenter;

        _placeholderStack = [[UIStackView alloc] initWithArrangedSubviews:@[iconView, titleLabel, detailLabel]];
        _placeholderStack.translatesAutoresizingMaskIntoConstraints = NO;
        _placeholderStack.axis = UILayoutConstraintAxisVertical;
        _placeholderStack.alignment = UIStackViewAlignmentCenter;
        _placeholderStack.spacing = 6.0;
    }
    return _placeholderStack;
}

- (UILabel *)statusLabel {
    if (!_statusLabel) {
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _statusLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.numberOfLines = 0;
        _statusLabel.text = @"请从相册选择图片或拍照，再选择识别能力开始测试";
    }
    return _statusLabel;
}

- (UIButton *)albumButton {
    if (!_albumButton) {
        _albumButton = [self makeActionButtonWithTitle:@"相册" imageName:@"photo.on.rectangle" action:@selector(pickImage)];
    }
    return _albumButton;
}

- (UIButton *)cameraButton {
    if (!_cameraButton) {
        _cameraButton = [self makeActionButtonWithTitle:@"拍照" imageName:@"camera.fill" action:@selector(takePhoto)];
    }
    return _cameraButton;
}

- (UIButton *)makeActionButtonWithTitle:(NSString *)title imageName:(NSString *)imageName action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *configuration = [UIButtonConfiguration tintedButtonConfiguration];
    configuration.title = title;
    configuration.image = [UIImage systemImageNamed:imageName];
    configuration.imagePadding = 6.0;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    configuration.baseForegroundColor = [UIColor systemBlueColor];
    button.configuration = configuration;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UIButton *)runButton {
    if (!_runButton) {
        _runButton = [UIButton buttonWithType:UIButtonTypeSystem];
        UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
        configuration.title = @"开始识别";
        configuration.image = [UIImage systemImageNamed:@"sparkles"];
        configuration.imagePadding = 6.0;
        configuration.cornerStyle = UIButtonConfigurationCornerStyleMedium;
        configuration.baseBackgroundColor = [UIColor systemBlueColor];
        configuration.baseForegroundColor = [UIColor whiteColor];
        _runButton.configuration = configuration;
        _runButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_runButton.heightAnchor constraintEqualToConstant:50.0].active = YES;
        [_runButton addTarget:self action:@selector(runButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _runButton;
}

- (UITextView *)resultTextView {
    if (!_resultTextView) {
        _resultTextView = [[UITextView alloc] init];
        _resultTextView.translatesAutoresizingMaskIntoConstraints = NO;
        _resultTextView.editable = NO;
        _resultTextView.selectable = YES;
        _resultTextView.alwaysBounceVertical = YES;
        _resultTextView.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
        _resultTextView.backgroundColor = [UIColor tertiarySystemFillColor];
        _resultTextView.layer.cornerRadius = 12.0;
        _resultTextView.textContainerInset = UIEdgeInsetsMake(12.0, 10.0, 12.0, 10.0);
        _resultTextView.text = @"识别结果会显示在这里，可长按选择或点击「复制」。";
        _resultTextView.textColor = [UIColor secondaryLabelColor];
    }
    return _resultTextView;
}

- (UIButton *)copyButton {
    if (!_copyButton) {
        _copyButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _copyButton.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *configuration = [UIButtonConfiguration tintedButtonConfiguration];
        configuration.title = @"复制";
        configuration.image = [UIImage systemImageNamed:@"doc.on.doc"];
        configuration.imagePadding = 4.0;
        configuration.contentInsets = NSDirectionalEdgeInsetsMake(6.0, 10.0, 6.0, 10.0);
        configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        configuration.baseForegroundColor = [UIColor systemBlueColor];
        _copyButton.configuration = configuration;
        _copyButton.enabled = NO;
        _copyButton.alpha = 0.5;
        [_copyButton addTarget:self action:@selector(copyButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _copyButton;
}

@end

#endif
