//
//  QCNativeVisionDemoViewController.m
//  QcoreScanKitDemo
//

#if __has_include(<QcoreScanKit/QCNativeVision.h>)

#import "QCNativeVisionDemoViewController.h"
#import <QcoreScanKit/QCNativeVision.h>
#import <PhotosUI/PhotosUI.h>
#import <AVFoundation/AVFoundation.h>

typedef NS_ENUM(NSInteger, QCNativeVisionDemoAction) {
    QCNativeVisionDemoActionBarcode = 1,
    QCNativeVisionDemoActionFace,
    QCNativeVisionDemoActionLabels,
    QCNativeVisionDemoActionObjects,
    QCNativeVisionDemoActionPose,
    QCNativeVisionDemoActionSegmentation,
    QCNativeVisionDemoActionText,
    QCNativeVisionDemoActionFaceMesh
};

@interface QCNativeVisionDemoViewController () <PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *contentStack;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UITextView *resultTextView;
@property (nonatomic, strong) UIButton *copyButton;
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
    [self.contentStack addArrangedSubview:self.imageView];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"选择图片（相册）" action:@selector(pickImage)]];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"拍照" action:@selector(takePhoto)]];
    [self.contentStack addArrangedSubview:self.statusLabel];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"条码识别（Vision）" action:@selector(runBarcode)]];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"人脸检测 + 关键点 + 表情" action:@selector(runFace)]];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"图像标签分类" action:@selector(runLabels)]];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"显著对象检测 + 分类" action:@selector(runObjects)]];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"人体姿势（17 关键点）" action:@selector(runPose)]];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"人像前景分割" action:@selector(runSegmentation)]];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"文字识别（中英文）" action:@selector(runText)]];
    [self.contentStack addArrangedSubview:[self makeButtonWithTitle:@"人脸网格（ARKit 支持检测）" action:@selector(runFaceMeshInfo)]];
    [self.contentStack addArrangedSubview:self.copyButton];
    [self.contentStack addArrangedSubview:self.resultTextView];
}

- (void)setupConstraints {
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.imageView.translatesAutoresizingMaskIntoConstraints = NO;
    self.resultTextView.translatesAutoresizingMaskIntoConstraints = NO;
    self.copyButton.translatesAutoresizingMaskIntoConstraints = NO;

    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor],

        [self.contentStack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:16.0],
        [self.contentStack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16.0],
        [self.contentStack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16.0],
        [self.contentStack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-24.0],

        [self.imageView.heightAnchor constraintEqualToConstant:200.0],
        [self.resultTextView.heightAnchor constraintEqualToConstant:280.0]
    ]];
}

- (UIButton *)makeButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    button.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    button.layer.cornerRadius = 10.0;
    [button.heightAnchor constraintEqualToConstant:44.0].active = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

#pragma mark - Event Response

- (void)takePhoto {
    if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypeCamera]) {
        self.statusLabel.text = @"当前设备不支持拍照";
        [self showAlertWithTitle:@"无法拍照" message:@"当前设备没有可用相机（模拟器不支持拍照，请在真机测试）。"];
        return;
    }
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusDenied || status == AVAuthorizationStatusRestricted) {
        self.statusLabel.text = @"相机权限未开启";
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
                    strongSelf.statusLabel.text = @"相机权限未开启";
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

/// 统一处理相册选择或拍照得到的图片。
- (void)applySelectedImage:(UIImage *)image {
    self.selectedImage = image;
    self.imageView.image = image;
    self.resultTextView.text = @"图片已就绪，请点击下方功能按钮识别。";
    self.statusLabel.text = [NSString stringWithFormat:@"已选择图片：%.0f × %.0f",
                             image.size.width * image.scale,
                             image.size.height * image.scale];
}

- (void)pickImage {
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)copyButtonTapped {
    if (self.resultTextView.text.length == 0) {
        return;
    }
    UIPasteboard.generalPasteboard.string = self.resultTextView.text;
    self.statusLabel.text = @"已复制识别结果到剪贴板";
}

#pragma mark - 识图操作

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
        self.statusLabel.text = @"请先选择一张图片";
        return;
    }
    self.statusLabel.text = [NSString stringWithFormat:@"%@处理中…", title];
    self.resultTextView.text = @"";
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
            strongSelf.resultTextView.text = [output copy];
            strongSelf.statusLabel.text = output.length > 0 ? [NSString stringWithFormat:@"%@完成", title] : @"未识别到结果";
            strongSelf.resultTextView.contentOffset = CGPointZero;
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
    self.statusLabel.text = supported ? @"ARKit 人脸网格可用" : @"ARKit 人脸网格不可用";
    self.resultTextView.text = message;
    self.resultTextView.contentOffset = CGPointZero;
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
        self.statusLabel.text = @"所选项目不是可读取的图片";
        return;
    }
    __weak typeof(self) weakSelf = self;
    self.statusLabel.text = @"正在读取图片…";
    [provider loadObjectOfClass:[UIImage class] completionHandler:^(__kindof id<NSItemProviderReading> _Nullable object, NSError * _Nullable error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            QCNativeVisionDemoViewController *strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            if (![object isKindOfClass:[UIImage class]]) {
                strongSelf.statusLabel.text = error.localizedDescription ?: @"图片读取失败";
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
    self.statusLabel.text = @"已取消拍照";
}

#pragma mark - Lazy Load

- (UIScrollView *)scrollView {
    if (!_scrollView) {
        _scrollView = [[UIScrollView alloc] init];
        _scrollView.alwaysBounceVertical = YES;
        _scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    }
    return _scrollView;
}

- (UIStackView *)contentStack {
    if (!_contentStack) {
        _contentStack = [[UIStackView alloc] init];
        _contentStack.axis = UILayoutConstraintAxisVertical;
        _contentStack.spacing = 10.0;
        _contentStack.alignment = UIStackViewAlignmentFill;
    }
    return _contentStack;
}

- (UIImageView *)imageView {
    if (!_imageView) {
        _imageView = [[UIImageView alloc] init];
        _imageView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _imageView.contentMode = UIViewContentModeScaleAspectFit;
        _imageView.layer.cornerRadius = 12.0;
        _imageView.clipsToBounds = YES;
        _imageView.image = [UIImage systemImageNamed:@"photo.on.rectangle"];
        _imageView.tintColor = [UIColor tertiaryLabelColor];
    }
    return _imageView;
}

- (UILabel *)statusLabel {
    if (!_statusLabel) {
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = [UIFont systemFontOfSize:13.0];
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.numberOfLines = 0;
        _statusLabel.text = @"请选择一张图片开始测试";
    }
    return _statusLabel;
}

- (UITextView *)resultTextView {
    if (!_resultTextView) {
        _resultTextView = [[UITextView alloc] init];
        _resultTextView.editable = NO;
        _resultTextView.selectable = YES;
        _resultTextView.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
        _resultTextView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _resultTextView.layer.cornerRadius = 10.0;
        _resultTextView.textContainerInset = UIEdgeInsetsMake(12.0, 10.0, 12.0, 10.0);
        _resultTextView.text = @"识别结果会显示在这里，可长按选择或点击复制。";
    }
    return _resultTextView;
}

- (UIButton *)copyButton {
    if (!_copyButton) {
        _copyButton = [self makeButtonWithTitle:@"复制结果" action:@selector(copyButtonTapped)];
    }
    return _copyButton;
}

@end

#endif