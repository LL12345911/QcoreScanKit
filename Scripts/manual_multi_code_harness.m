#import <UIKit/UIKit.h>
#import <QCoreScanner/QCScannerViewController.h>
#import <QCoreScanner/QCQR.h>

// 测试桩：声明扫描页的私有方法，便于直接驱动手动多码选择流程。
@interface QCScannerViewController (Harness)
- (void)showMultiCodeCandidates:(NSArray<QCQRResult *> *)candidates bufferSize:(CGSize)bufferSize;
- (void)clearMultiCodeCandidates;
@end

static int failures = 0;
static void CHECK(BOOL ok, NSString *msg) {
    if (!ok) { failures++; printf("FAIL: %s\n", msg.UTF8String); } else { printf("ok:   %s\n", msg.UTF8String); }
}

static QCQRResult *Make(NSString *text, double x, double y, double side) {
    QCQuad q;
    q.p[0] = QCPointMake(x, y); q.p[1] = QCPointMake(x + side, y);
    q.p[2] = QCPointMake(x + side, y + side); q.p[3] = QCPointMake(x, y + side);
    return [[QCQRResult alloc] initWithText:text rawBytes:nil quad:q version:2 ecLevel:@"M" orientation:0 decoded:YES];
}

int main(void) {
    @autoreleasepool {
        QCScannerViewController *vc = [[QCScannerViewController alloc] init];
        [vc loadViewIfNeeded];
        vc.view.frame = CGRectMake(0, 0, 390, 844);
        [vc.view layoutIfNeeded];
        UIView *container = [vc valueForKey:@"previewContainer"];
        CHECK(container != nil, @"previewContainer 存在");
        [vc setValue:@YES forKey:@"scanning"];

        __block NSUInteger handlerCalls = 0;
        __block NSArray *lastCandidates = nil;
        vc.multiCodeCandidatesHandler = ^(QCScannerViewController *s, NSArray<QCQRResult *> *cands) {
            handlerCalls++; lastCandidates = cands; (void)s;
        };
        __block QCQRResult *delivered = nil;
        vc.resultsHandler = ^(NSArray<QCQRResult *> * _Nullable results, QCScanResultSource source, QCScanCallbackEvent event) {
            if (event == QCScanCallbackEventResults) {
                delivered = results.firstObject;
            }
        };

        CGSize buf = CGSizeMake(1080, 1920);
        NSArray *cands = @[ Make(@"A", 100, 200, 400), Make(@"B", 560, 200, 400), Make(@"C", 330, 1300, 400) ];
        [vc showMultiCodeCandidates:cands bufferSize:buf];
        NSMutableDictionary *boxes = [vc valueForKey:@"multiCodeBoxes"];
        CHECK(boxes.count == 3, [NSString stringWithFormat:@"候选框数量为 3（实际 %lu）", (unsigned long)boxes.count]);
        CHECK(handlerCalls == 1 && lastCandidates.count == 3, @"候选回调触发 1 次并带 3 个候选");
        CHECK([[vc valueForKey:@"waitingForManualSelection"] boolValue], @"进入等待点选状态");
        CHECK([((UILabel *)[vc valueForKey:@"hintLabel"]).text containsString:@"多个"], @"提示文案切换为多码提示");

        [vc showMultiCodeCandidates:cands bufferSize:buf];
        CHECK(handlerCalls == 1, @"相同候选不重复回调");

        // 画面中心 400x400 的码：预览容器中心应与候选框中心重合（等比填充，纵向裁切）。
        CGRect r = [vc rectForMultiCodeCandidate:cands[2]];
        CGRect centerRect = [vc rectForMultiCodeCandidate:Make(@"X", 0, 0, 10)];
        CHECK(CGRectEqualToRect(centerRect, CGRectZero), @"非当前候选返回 CGRectZero");
        QCQRResult *mid = Make(@"M", 340, 760, 400);
        [vc showMultiCodeCandidates:@[ mid, cands[0] ] bufferSize:buf];
        CGRect mr = [vc rectForMultiCodeCandidate:mid];
        CGRect cr = [container.superview convertRect:container.bounds toView:vc.view];
        CHECK(fabs(CGRectGetMidX(mr) - CGRectGetMidX(cr)) < 1.0 && fabs(CGRectGetMidY(mr) - CGRectGetMidY(cr)) < 1.0,
              [NSString stringWithFormat:@"画面中心的码映射到预览中心 (%.1f,%.1f) vs (%.1f,%.1f)", CGRectGetMidX(mr), CGRectGetMidY(mr), CGRectGetMidX(cr), CGRectGetMidY(cr)]);
        CGFloat expectScale = MAX(CGRectGetWidth(container.bounds) / 1080.0, CGRectGetHeight(container.bounds) / 1920.0);
        CHECK(fabs(CGRectGetWidth(mr) - 400 * expectScale) < 1.0, @"映射比例与等比填充一致");

        [vc showMultiCodeCandidates:cands bufferSize:buf];
        QCQRResult *foreign = Make(@"Z", 0, 0, 100);
        [vc selectMultiCodeResult:foreign];
        CHECK(delivered == nil && [[vc valueForKey:@"waitingForManualSelection"] boolValue], @"非候选结果被忽略");
        [vc selectMultiCodeResult:cands[1]];
        CHECK([delivered.text isEqualToString:@"B"], @"点选第二个候选后回调 B");
        CHECK(![[vc valueForKey:@"waitingForManualSelection"] boolValue], @"点选后退出等待状态");
        CHECK(((NSMutableDictionary *)[vc valueForKey:@"multiCodeBoxes"]).count == 0, @"点选后候选框已清空");
        CHECK([((UILabel *)[vc valueForKey:@"hintLabel"]).text isEqualToString:vc.hintText], @"提示文案已恢复");
        CHECK(![[vc valueForKey:@"scanning"] boolValue], @"非连续扫描模式点选后停止扫描");

        [vc setValue:@YES forKey:@"scanning"];
        [vc showMultiCodeCandidates:cands bufferSize:buf];
        [vc cancelMultiCodeSelection];
        CHECK(![[vc valueForKey:@"waitingForManualSelection"] boolValue] && delivered.text.length == 1 + 0 && [delivered.text isEqualToString:@"B"], @"取消选择清空状态且不回调");
        printf("%s\n", failures == 0 ? "ALL PASS" : "HAS FAILURES");
    }
    return failures == 0 ? 0 : 1;
}
