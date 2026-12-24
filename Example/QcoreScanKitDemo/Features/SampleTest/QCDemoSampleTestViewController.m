//
//  QCDemoSampleTestViewController.m
//  QcoreScanKitDemo
//
//  内置样本测试页：批量识别内置在 App 内的代表性样本图，展示每张样本的通过状态、命中数量与耗时。
//

#import "QCDemoSampleTestViewController.h"
#import "QCDemoLayout.h"
#import "QCDemoSampleTestSupport.h"

/// 样本条目行高。
static const CGFloat kQCDemoSampleRowHeight = 62.0;
/// 样本条目之间的垂直间距。
static const CGFloat kQCDemoSampleRowSpacing = 8.0;
/// 样本测试页界面与运行流程；样本定义、解码与行视图见 QCDemoSampleTestSupport。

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

    [self.view addSubview:self.summaryCardView];
    [self.summaryCardView addSubview:self.summaryLabel];
    [self.view addSubview:self.runButton];
    [self.view addSubview:self.scrollView];

    for (QCDemoSampleCase *sample in self.sampleCases) {
        QCDemoSampleRowView *row = [[QCDemoSampleRowView alloc] initWithTitle:sample.title];
        [self.scrollView addSubview:row];
        [self.rowViews addObject:row];
    }
    [self resetSummary];
}

#pragma mark - Lazy Loading

/// 顶部摘要卡片。
- (UIView *)summaryCardView {
    if (!_summaryCardView) {
        _summaryCardView = [[UIView alloc] init];
        _summaryCardView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _summaryCardView.layer.cornerRadius = 14.0;
    }
    return _summaryCardView;
}

/// 摘要文本：进度、通过率与总耗时。
- (UILabel *)summaryLabel {
    if (!_summaryLabel) {
        _summaryLabel = [[UILabel alloc] init];
        _summaryLabel.font = QCDemoScaledFont(UIFontTextStyleSubheadline, 14.0, UIFontWeightMedium, 16.0);
        _summaryLabel.textColor = [UIColor secondaryLabelColor];
        _summaryLabel.numberOfLines = 2;
        _summaryLabel.textAlignment = NSTextAlignmentCenter;
    }
    return _summaryLabel;
}

/// 开始测试按钮。
- (UIButton *)runButton {
    if (!_runButton) {
        _runButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _runButton.titleLabel.font = QCDemoScaledFont(UIFontTextStyleHeadline, 16.0, UIFontWeightSemibold, 19.0);
        _runButton.titleLabel.adjustsFontForContentSizeCategory = YES;
        [_runButton setTitle:@"开始测试" forState:UIControlStateNormal];
        [_runButton setTitle:@"测试中…" forState:UIControlStateDisabled];
        [_runButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _runButton.backgroundColor = [UIColor systemBlueColor];
        _runButton.layer.cornerRadius = 14.0;
        _runButton.layer.masksToBounds = YES;
        [_runButton addTarget:self action:@selector(runButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    }
    return _runButton;
}

/// 样本结果列表容器。
- (UIScrollView *)scrollView {
    if (!_scrollView) {
        _scrollView = [[UIScrollView alloc] init];
        _scrollView.alwaysBounceVertical = YES;
        _scrollView.showsVerticalScrollIndicator = YES;
    }
    return _scrollView;
}

/// 全部样本定义。
- (NSArray<QCDemoSampleCase *> *)sampleCases {
    if (!_sampleCases) {
        _sampleCases = QCDemoSampleCases();
    }
    return _sampleCases;
}

/// 与样本定义一一对应的行视图。
- (NSMutableArray<QCDemoSampleRowView *> *)rowViews {
    if (!_rowViews) {
        _rowViews = [NSMutableArray arrayWithCapacity:self.sampleCases.count];
    }
    return _rowViews;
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