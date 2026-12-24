//
//  QCDemoSampleTestSupport.m
//  QcoreScanKitDemo
//
//  样本测试支撑实现：样本定义与列表、图片加载解码、样本结果行视图。
//

#import "QCDemoSampleTestSupport.h"
#import "QCDemoLayout.h"
#import <ImageIO/ImageIO.h>
#import <QcoreScanKit/QcoreScanKit.h>

/// 样本图所在资源子目录。
static NSString * const kQCDemoSampleDirectory = @"Samples";

#pragma mark - QCDemoSampleCase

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
NSArray<QCDemoSampleCase *> *QCDemoSampleCases(void) {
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
NSString * _Nullable QCDemoSamplePathForResource(NSString *resourceName) {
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
CGImageRef _Nullable QCDemoSampleCreateImage(NSString *path) {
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
void QCDemoSampleDecode(QCDemoSampleCase *sample,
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

@interface QCDemoSampleRowView ()

/// 行标题文本，懒加载标题标签时使用。
@property (nonatomic, copy) NSString *rowTitle;
/// 标题标签。
@property (nonatomic, strong) UILabel *titleLabel;
/// 明细标签：命中数量、耗时与解码文本预览。
@property (nonatomic, strong) UILabel *detailLabel;
/// 状态标签：待测试 / 测试中 / 通过 / 未通过。
@property (nonatomic, strong) UILabel *statusLabel;

@end

@implementation QCDemoSampleRowView

/// 以样本定义初始化行视图，初始状态为「待测试」。
- (instancetype)initWithTitle:(NSString *)title {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _rowTitle = [title copy];
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 12.0;
        self.layer.masksToBounds = YES;

        [self addSubview:self.titleLabel];
        [self addSubview:self.detailLabel];
        [self addSubview:self.statusLabel];

        [self applyStatus:@"待测试" color:[UIColor tertiaryLabelColor] detail:@"尚未运行"];
    }
    return self;
}

#pragma mark - Lazy Loading

/// 行标题标签。
- (UILabel *)titleLabel {
    if (!_titleLabel) {
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = QCDemoScaledFont(UIFontTextStyleSubheadline, 15.0, UIFontWeightMedium, 17.0);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.text = self.rowTitle;
    }
    return _titleLabel;
}

/// 明细标签。
- (UILabel *)detailLabel {
    if (!_detailLabel) {
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = QCDemoScaledFont(UIFontTextStyleCaption1, 12.0, UIFontWeightRegular, 13.5);
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    }
    return _detailLabel;
}

/// 状态标签。
- (UILabel *)statusLabel {
    if (!_statusLabel) {
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = QCDemoScaledFont(UIFontTextStyleFootnote, 13.0, UIFontWeightSemibold, 15.0);
        _statusLabel.adjustsFontForContentSizeCategory = YES;
        _statusLabel.textAlignment = NSTextAlignmentRight;
    }
    return _statusLabel;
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
