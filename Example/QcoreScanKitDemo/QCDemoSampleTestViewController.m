//
//  QCDemoSampleTestViewController.m
//  QcoreScanKitDemo
//
//  内置样本测试页：批量识别内置在 App 内的代表性样本图，展示每张样本的通过状态、命中数量与耗时。
//

#import "QCDemoSampleTestViewController.h"
#import "QCDemoLayout.h"
#import <ImageIO/ImageIO.h>
#import <QcoreScanKit/QcoreScanKit.h>

/// 样本条目行高。
static const CGFloat kQCDemoSampleRowHeight = 62.0;
/// 样本条目之间的垂直间距。
static const CGFloat kQCDemoSampleRowSpacing = 8.0;
/// 样本图所在资源子目录。
static NSString * const kQCDemoSampleDirectory = @"Samples";

/// 样本对应的解码引擎。
typedef NS_ENUM(NSInteger, QCDemoSampleDecoder) {
    /// 标准 QR Code，调用 QCQRDecodeAll（Deep 增强）。
    QCDemoSampleDecoderQR = 0,
    /// 一维码，调用 QC1DDecodeAll。
    QCDemoSampleDecoderOneD = 1,
    /// PDF417 / Data Matrix / Aztec，调用 QC2DDecodeAll。
    QCDemoSampleDecoderTwoD = 2,
    /// MaxiCode，调用 QCMaxiCodeDecode。
    QCDemoSampleDecoderMaxiCode = 3,
};

#pragma mark - QCDemoSampleCase

/// 单条内置样本的定义。
@interface QCDemoSampleCase : NSObject
/// 行标题，如「透视倾斜 · QR Code」。
@property (nonatomic, copy) NSString *title;
/// 资源文件名（含扩展名），如 sample_qr_14_perspective.png。
@property (nonatomic, copy) NSString *resourceName;
/// 使用的解码引擎。
@property (nonatomic, assign) QCDemoSampleDecoder decoder;
/// 判定通过所需的最少命中数量。
@property (nonatomic, assign) NSUInteger expectedMinCount;
@end

@implementation QCDemoSampleCase
@end

/// 构造单条样本定义。
/// @param title 行标题。
/// @param resourceName 资源文件名（含扩展名）。
/// @param decoder 解码引擎。
/// @param expectedMinCount 判定通过所需的最少命中数量。
/// @return 样本定义对象。
static QCDemoSampleCase *QCDemoSampleMakeCase(NSString *title,
                                              NSString *resourceName,
                                              QCDemoSampleDecoder decoder,
                                              NSUInteger expectedMinCount) {
    QCDemoSampleCase *sample = [[QCDemoSampleCase alloc] init];
    sample.title = title;
    sample.resourceName = resourceName;
    sample.decoder = decoder;
    sample.expectedMinCount = expectedMinCount;
    return sample;
}

/// 内置的 18 张代表性样本：覆盖 QR 常规 / 链接 / 密集版本 / 透视 / 曲面 / 反光 / 褶皱 / 远小 / 多码 / 实拍，
/// 一维码 EAN-13 / Code 128 / ITF-14 / Codabar，二维 PDF417 / Data Matrix / Aztec 与 MaxiCode。
/// @return 样本定义列表。
static NSArray<QCDemoSampleCase *> *QCDemoSampleCases(void) {
    return @[
        QCDemoSampleMakeCase(@"常规数字 · QR Code", @"sample_qr_01_clean_numeric.png", QCDemoSampleDecoderQR, 1),
        QCDemoSampleMakeCase(@"链接内容 · QR Code", @"sample_qr_03_clean_url.png", QCDemoSampleDecoderQR, 1),
        QCDemoSampleMakeCase(@"密集版本 V40 · QR Code", @"sample_qr_08_dense_v40.png", QCDemoSampleDecoderQR, 1),
        QCDemoSampleMakeCase(@"透视倾斜 · QR Code", @"sample_qr_14_perspective.png", QCDemoSampleDecoderQR, 1),
        QCDemoSampleMakeCase(@"曲面变形 · QR Code", @"sample_qr_16_curved.png", QCDemoSampleDecoderQR, 1),
        QCDemoSampleMakeCase(@"高反光 · QR Code", @"sample_qr_23_glare.png", QCDemoSampleDecoderQR, 1),
        QCDemoSampleMakeCase(@"褶皱折痕 · QR Code", @"sample_qr_26_wrinkle.png", QCDemoSampleDecoderQR, 1),
        QCDemoSampleMakeCase(@"远距离小码模糊 · QR Code", @"sample_qr_28_far_small.png", QCDemoSampleDecoderQR, 1),
        QCDemoSampleMakeCase(@"同屏多码（4 个）· QR Code", @"sample_qr_30_multi.png", QCDemoSampleDecoderQR, 2),
        QCDemoSampleMakeCase(@"实拍桥梁二维码 · QR Code", @"sample_qr_53_real_bridge.jpg", QCDemoSampleDecoderQR, 1),
        QCDemoSampleMakeCase(@"商品条码 · EAN-13", @"sample_oned_01_ean13.png", QCDemoSampleDecoderOneD, 1),
        QCDemoSampleMakeCase(@"快递面单 · Code 128", @"sample_oned_03_code128.png", QCDemoSampleDecoderOneD, 1),
        QCDemoSampleMakeCase(@"物流外箱 · ITF-14", @"sample_oned_12_itf14.png", QCDemoSampleDecoderOneD, 1),
        QCDemoSampleMakeCase(@"血袋 / 图书馆 · Codabar", @"sample_oned_13_codabar.png", QCDemoSampleDecoderOneD, 1),
        QCDemoSampleMakeCase(@"堆叠式二维码 · PDF417", @"sample_twod_01_pdf417.png", QCDemoSampleDecoderTwoD, 1),
        QCDemoSampleMakeCase(@"小零件微型码 · Data Matrix", @"sample_twod_02_datamatrix.png", QCDemoSampleDecoderTwoD, 1),
        QCDemoSampleMakeCase(@"登机牌 / 车票 · Aztec", @"sample_twod_03_aztec.png", QCDemoSampleDecoderTwoD, 1),
        QCDemoSampleMakeCase(@"UPS 快递码 · MaxiCode Mode 4", @"sample_maxicode_01_mode4.png", QCDemoSampleDecoderMaxiCode, 1),
    ];
}

/// 在 App 资源中查找内置样本图路径：优先 Samples 子目录，其次资源根目录（同步文件夹可能被平铺复制）。
/// @param resourceName 资源文件名（含扩展名）。
/// @return 样本图路径；找不到时返回 nil。
static NSString * _Nullable QCDemoSamplePathForResource(NSString *resourceName) {
    NSString *name = [resourceName stringByDeletingPathExtension];
    NSString *extension = [resourceName pathExtension];
    NSBundle *bundle = [NSBundle mainBundle];
    NSString *path = [bundle pathForResource:name ofType:extension inDirectory:kQCDemoSampleDirectory];
    if (path.length == 0) {
        path = [bundle pathForResource:name ofType:extension];
    }
    return path.length > 0 ? path : nil;
}

/// 加载样本图片为 CGImageRef。
/// @param path 图片文件路径。
/// @return 返回 CGImageRef；失败返回 NULL。
static CGImageRef _Nullable QCDemoSampleCreateImage(NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (source == NULL) {
        return NULL;
    }
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    return image;
}

/// 对单张样本执行对应引擎解码，只统计解码文本非空的结果。
/// @param sample 样本定义。
/// @param image 样本图片。
/// @param outCount 输出：非空文本的结果数量。
/// @param outFirstText 输出：第一条非空文本，便于核对解码值。
static void QCDemoSampleDecode(QCDemoSampleCase *sample,
                               CGImageRef image,
                               NSUInteger *outCount,
                               NSString * _Nullable * _Nullable outFirstText) {
    NSUInteger count = 0;
    NSString *firstText = nil;
    NSError *error = nil;
    switch (sample.decoder) {
        case QCDemoSampleDecoderQR: {
            QCQROptions options = QCQROptionsDefault();
            options.multi = YES;
            options.maxResults = 8;
            options.effort = QCDetectorEffortDeep;
            options.timeBudgetMs = 15000.0;
            NSArray<QCQRResult *> *results = QCQRDecodeAll(image, &options, &error);
            for (QCQRResult *item in results) {
                if (item.text.length == 0) {
                    continue;
                }
                count++;
                if (firstText == nil) {
                    firstText = item.text;
                }
            }
            break;
        }
        case QCDemoSampleDecoderOneD: {
            QC1DOptions options = QC1DOptionsDefault();
            options.multi = YES;
            options.maxResults = 8;
            NSArray<QC1DResult *> *results = QC1DDecodeAll(image, &options, &error);
            for (QC1DResult *item in results) {
                if (item.text.length == 0) {
                    continue;
                }
                count++;
                if (firstText == nil) {
                    firstText = item.text;
                }
            }
            break;
        }
        case QCDemoSampleDecoderTwoD: {
            QC2DOptions options = QC2DOptionsDefault();
            options.multi = YES;
            options.maxResults = 8;
            NSArray<QC2DResult *> *results = QC2DDecodeAll(image, &options, &error);
            for (QC2DResult *item in results) {
                if (item.text.length == 0) {
                    continue;
                }
                count++;
                if (firstText == nil) {
                    firstText = item.text;
                }
            }
            break;
        }
        case QCDemoSampleDecoderMaxiCode: {
            QCMaxiCodeResult *result = QCMaxiCodeDecode(image, &error);
            if (result.text.length > 0) {
                count = 1;
                firstText = result.text;
            }
            break;
        }
        default:
            break;
    }
    if (outCount != NULL) {
        *outCount = count;
    }
    if (outFirstText != NULL) {
        *outFirstText = firstText;
    }
}

#pragma mark - QCDemoSampleRowView

/// 样本结果行：左侧标题与明细，右侧通过状态。
@interface QCDemoSampleRowView : UIView
/// 标题标签。
@property (nonatomic, strong) UILabel *titleLabel;
/// 明细标签：命中数量、耗时与解码文本预览。
@property (nonatomic, strong) UILabel *detailLabel;
/// 状态标签：待测试 / 测试中 / 通过 / 未通过。
@property (nonatomic, strong) UILabel *statusLabel;

/// 以样本定义初始化行视图，初始状态为「待测试」。
/// @param title 行标题。
- (instancetype)initWithTitle:(NSString *)title;
/// 刷新行状态与明细。
/// @param status 状态文案。
/// @param color 状态颜色。
/// @param detail 明细文案。
- (void)applyStatus:(NSString *)status color:(UIColor *)color detail:(NSString *)detail;
@end

@implementation QCDemoSampleRowView

/// 以样本定义初始化行视图，初始状态为「待测试」。
- (instancetype)initWithTitle:(NSString *)title {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 12.0;
        self.layer.masksToBounds = YES;

        self.titleLabel = [[UILabel alloc] init];
        self.titleLabel.font = QCDemoScaledFont(UIFontTextStyleSubheadline, 15.0, UIFontWeightMedium, 17.0);
        self.titleLabel.adjustsFontForContentSizeCategory = YES;
        self.titleLabel.textColor = [UIColor labelColor];
        self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        self.titleLabel.text = title;
        [self addSubview:self.titleLabel];

        self.detailLabel = [[UILabel alloc] init];
        self.detailLabel.font = QCDemoScaledFont(UIFontTextStyleCaption1, 12.0, UIFontWeightRegular, 13.5);
        self.detailLabel.adjustsFontForContentSizeCategory = YES;
        self.detailLabel.textColor = [UIColor secondaryLabelColor];
        self.detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:self.detailLabel];

        self.statusLabel = [[UILabel alloc] init];
        self.statusLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 13.0, UIFontWeightSemibold, 15.0);
        self.statusLabel.adjustsFontForContentSizeCategory = YES;
        self.statusLabel.textAlignment = NSTextAlignmentRight;
        [self addSubview:self.statusLabel];

        [self applyStatus:@"待测试" color:[UIColor tertiaryLabelColor] detail:@"尚未运行"];
    }
    return self;
}

/// 同步子视图 Frame。
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat statusWidth = 62.0;
    self.statusLabel.frame = CGRectMake(width - 14.0 - statusWidth, 11.0, statusWidth, 18.0);
    CGFloat titleWidth = MAX(CGRectGetMinX(self.statusLabel.frame) - 8.0 - 14.0, 0.0);
    self.titleLabel.frame = CGRectMake(14.0, 10.0, titleWidth, 20.0);
    self.detailLabel.frame = CGRectMake(14.0, 34.0, width - 28.0, 16.0);
}

/// 刷新行状态与明细。
- (void)applyStatus:(NSString *)status color:(UIColor *)color detail:(NSString *)detail {
    self.statusLabel.text = status;
    self.statusLabel.textColor = color;
    self.detailLabel.text = detail;
}

@end

#pragma mark - QCDemoSampleTestViewController

@interface QCDemoSampleTestViewController ()
/// 顶部摘要卡片。
@property (nonatomic, strong) UIView *summaryCardView;
/// 摘要文本：进度、通过率与总耗时。
@property (nonatomic, strong) UILabel *summaryLabel;
/// 开始测试按钮。
@property (nonatomic, strong) UIButton *runButton;
/// 样本结果列表容器。
@property (nonatomic, strong) UIScrollView *scrollView;
/// 全部样本定义。
@property (nonatomic, copy) NSArray<QCDemoSampleCase *> *sampleCases;
/// 与样本定义一一对应的行视图。
@property (nonatomic, strong) NSMutableArray<QCDemoSampleRowView *> *rowViews;
/// 是否正在测试；期间禁用开始按钮，防止并发重入。
@property (nonatomic, assign) BOOL running;
@end

@implementation QCDemoSampleTestViewController

/// 初始化标题、样本定义与界面元素。
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"样本测试";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.sampleCases = QCDemoSampleCases();
    self.rowViews = [NSMutableArray arrayWithCapacity:self.sampleCases.count];

    self.summaryCardView = [[UIView alloc] init];
    self.summaryCardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.summaryCardView.layer.cornerRadius = 14.0;
    [self.view addSubview:self.summaryCardView];

    self.summaryLabel = [[UILabel alloc] init];
    self.summaryLabel.font = QCDemoScaledFont(UIFontTextStyleSubheadline, 14.0, UIFontWeightMedium, 16.0);
    self.summaryLabel.textColor = [UIColor secondaryLabelColor];
    self.summaryLabel.numberOfLines = 2;
    self.summaryLabel.textAlignment = NSTextAlignmentCenter;
    [self.summaryCardView addSubview:self.summaryLabel];

    self.runButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.runButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
    self.runButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [self.runButton setTitle:@"开始测试" forState:UIControlStateNormal];
    [self.runButton setTitle:@"测试中…" forState:UIControlStateDisabled];
    [self.runButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.runButton.backgroundColor = [UIColor systemBlueColor];
    self.runButton.layer.cornerRadius = 14.0;
    self.runButton.layer.masksToBounds = YES;
    [self.runButton addTarget:self action:@selector(runButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.runButton];

    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.showsVerticalScrollIndicator = YES;
    [self.view addSubview:self.scrollView];

    for (QCDemoSampleCase *sample in self.sampleCases) {
        QCDemoSampleRowView *row = [[QCDemoSampleRowView alloc] initWithTitle:sample.title];
        [self.scrollView addSubview:row];
        [self.rowViews addObject:row];
    }
    [self resetSummary];
}

/// 视图完成布局后同步更新子控件 Frame。
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGFloat width = CGRectGetWidth(self.view.bounds);
    CGFloat left = 0.0;
    CGFloat contentWidth = 0.0;
    QCDemoContentMetrics(width, insets, 20.0, &left, &contentWidth);
    CGFloat y = insets.top + 12.0;

    self.summaryCardView.frame = CGRectMake(left, y, contentWidth, 68.0);
    self.summaryLabel.frame = CGRectMake(14.0, 0.0, contentWidth - 28.0, 68.0);
    y = CGRectGetMaxY(self.summaryCardView.frame) + 12.0;
    self.runButton.frame = CGRectMake(left, y, contentWidth, 48.0);
    y = CGRectGetMaxY(self.runButton.frame) + 16.0;

    CGFloat scrollHeight = MAX(CGRectGetHeight(self.view.bounds) - y - insets.bottom, 1.0);
    self.scrollView.frame = CGRectMake(left, y, contentWidth, scrollHeight);
    CGFloat rowY = 0.0;
    for (QCDemoSampleRowView *row in self.rowViews) {
        row.frame = CGRectMake(0.0, rowY, contentWidth, kQCDemoSampleRowHeight);
        rowY = CGRectGetMaxY(row.frame) + kQCDemoSampleRowSpacing;
    }
    self.scrollView.contentSize = CGSizeMake(contentWidth, MAX(rowY, scrollHeight));
}

/// 恢复摘要为未测试状态。
- (void)resetSummary {
    self.summaryLabel.textColor = [UIColor secondaryLabelColor];
    self.summaryLabel.text = [NSString stringWithFormat:@"共 %lu 张内置样本\n点击「开始测试」批量识别并统计通过率与耗时",
                              (unsigned long)self.sampleCases.count];
}

/// 点击「开始测试」：后台串行跑完所有样本，逐个回主线程刷新行状态与进度。
- (void)runButtonTapped {
    if (self.running) {
        return;
    }
    self.running = YES;
    self.runButton.enabled = NO;
    self.summaryLabel.textColor = [UIColor secondaryLabelColor];
    self.summaryLabel.text = [NSString stringWithFormat:@"正在测试 0/%lu…", (unsigned long)self.sampleCases.count];
    for (QCDemoSampleRowView *row in self.rowViews) {
        [row applyStatus:@"待测试" color:[UIColor tertiaryLabelColor] detail:@"排队中"];
    }

    NSArray<QCDemoSampleCase *> *cases = self.sampleCases;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFTimeInterval totalBegin = CFAbsoluteTimeGetCurrent();
        NSUInteger passedCount = 0;
        for (NSUInteger index = 0; index < cases.count; index++) {
            QCDemoSampleCase *sample = cases[index];
            NSString *path = QCDemoSamplePathForResource(sample.resourceName);
            NSUInteger count = 0;
            NSString *firstText = nil;
            CFTimeInterval begin = CFAbsoluteTimeGetCurrent();
            if (path.length > 0) {
                CGImageRef image = QCDemoSampleCreateImage(path);
                if (image != NULL) {
                    QCDemoSampleDecode(sample, image, &count, &firstText);
                    CGImageRelease(image);
                }
            }
            double elapsedMs = (CFAbsoluteTimeGetCurrent() - begin) * 1000.0;
            BOOL passed = (count >= sample.expectedMinCount);
            if (passed) {
                passedCount++;
            }
            NSUInteger completed = index + 1;
            NSUInteger passedSnapshot = passedCount;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                [strongSelf updateRowAtIndex:index
                                      passed:passed
                                       count:count
                                   elapsedMs:elapsedMs
                                   firstText:firstText
                                    expected:sample.expectedMinCount];
                strongSelf.summaryLabel.text = [NSString stringWithFormat:@"正在测试 %lu/%lu · 已通过 %lu",
                                                (unsigned long)completed,
                                                (unsigned long)cases.count,
                                                (unsigned long)passedSnapshot];
            });
        }
        double totalMs = (CFAbsoluteTimeGetCurrent() - totalBegin) * 1000.0;
        NSUInteger finalPassed = passedCount;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            strongSelf.running = NO;
            strongSelf.runButton.enabled = YES;
            BOOL allPassed = (finalPassed == cases.count);
            strongSelf.summaryLabel.textColor = allPassed ? [UIColor systemGreenColor] : [UIColor systemOrangeColor];
            strongSelf.summaryLabel.text = [NSString stringWithFormat:@"通过 %lu/%lu · 总耗时 %.2f 秒",
                                            (unsigned long)finalPassed,
                                            (unsigned long)cases.count,
                                            totalMs / 1000.0];
        });
    });
}

/// 刷新单行样本的测试结果。
/// @param index 行索引。
/// @param passed 是否通过。
/// @param count 命中数量。
/// @param elapsedMs 耗时（毫秒）。
/// @param firstText 第一条解码文本；为空表示未解码到内容。
/// @param expected 期望至少命中的数量。
- (void)updateRowAtIndex:(NSUInteger)index
                  passed:(BOOL)passed
                   count:(NSUInteger)count
               elapsedMs:(double)elapsedMs
               firstText:(nullable NSString *)firstText
                expected:(NSUInteger)expected {
    if (index >= self.rowViews.count) {
        return;
    }
    QCDemoSampleRowView *row = self.rowViews[index];
    NSMutableString *detail = [NSMutableString string];
    if (passed) {
        [detail appendFormat:@"命中 %lu 个 · %.1f ms", (unsigned long)count, elapsedMs];
    } else {
        [detail appendFormat:@"命中 %lu 个（期望 ≥ %lu）· %.1f ms", (unsigned long)count, (unsigned long)expected, elapsedMs];
    }
    if (firstText.length > 0) {
        NSString *preview = firstText.length > 26 ? [[firstText substringToIndex:26] stringByAppendingString:@"…"] : firstText;
        [detail appendFormat:@" · %@", preview];
    }
    [row applyStatus:passed ? @"通过" : @"未通过"
               color:passed ? [UIColor systemGreenColor] : [UIColor systemRedColor]
              detail:detail];
}

@end