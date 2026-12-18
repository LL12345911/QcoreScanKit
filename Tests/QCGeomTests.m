//
//  QCGeomTests.m
//  QCoreTests
//
//  geom 模块单元测试，移植自 Go 版 internal/geom/geom_test.go。
//

#import <XCTest/XCTest.h>
#import "QCGeom.h"
#import "QCGeomCurve.h"

static BOOL QCTestAlmostEqual(double a, double b, double tol) {
    return fabs(a - b) <= tol;
}

static BOOL QCTestPointAlmostEqual(QCPoint a, QCPoint b, double tol) {
    return QCTestAlmostEqual(a.x, b.x, tol) && QCTestAlmostEqual(a.y, b.y, tol);
}

static QCQuad QCTestMakeQuad(QCPoint p0, QCPoint p1, QCPoint p2, QCPoint p3) {
    return QCQuadMake(p0, p1, p2, p3);
}

@interface QCGeomTests : XCTestCase
@end

@implementation QCGeomTests

- (void)testPointOperations {
    QCPoint a = QCPointMake(3, 4);
    QCPoint b = QCPointMake(1, -2);

    QCPoint got = QCPointAdd(a, b);
    XCTAssertTrue(got.x == 4 && got.y == 2, @"Add = (%g,%g), want (4,2)", got.x, got.y);
    got = QCPointSub(a, b);
    XCTAssertTrue(got.x == 2 && got.y == 6, @"Sub = (%g,%g), want (2,6)", got.x, got.y);
    got = QCPointMul(a, 2.5);
    XCTAssertTrue(got.x == 7.5 && got.y == 10, @"Mul = (%g,%g), want (7.5,10)", got.x, got.y);
    got = QCPointDiv(a, 2);
    XCTAssertTrue(got.x == 1.5 && got.y == 2, @"Div = (%g,%g), want (1.5,2)", got.x, got.y);
    got = QCPointDiv(a, 0);
    XCTAssertTrue(got.x == 0 && got.y == 0, @"Div(0) = (%g,%g), want (0,0)", got.x, got.y);
    XCTAssertTrue(QCTestAlmostEqual(QCPointDot(a, b), -5, 1e-12), @"Dot");
    XCTAssertTrue(QCTestAlmostEqual(QCPointCross(a, b), -10, 1e-12), @"Cross");
    XCTAssertTrue(QCTestAlmostEqual(QCPointLen(a), 5, 1e-12), @"Len");
    XCTAssertTrue(QCTestAlmostEqual(QCPointLenSq(a), 25, 1e-12), @"LenSq");
    XCTAssertTrue(QCTestAlmostEqual(QCPointDist(a, QCPointMake(0, 0)), 5, 1e-12), @"Dist");
    XCTAssertTrue(QCTestAlmostEqual(QCPointDistSq(a, QCPointMake(0, 0)), 25, 1e-12), @"DistSq");
    got = QCPointNormalize(a);
    XCTAssertTrue(QCTestPointAlmostEqual(got, QCPointMake(0.6, 0.8), 1e-12), @"Normalize");
    got = QCPointNormalize(QCPointZero());
    XCTAssertTrue(got.x == 0 && got.y == 0, @"Normalize(0)");
    got = QCPointMidpoint(a, QCPointMake(5, 6));
    XCTAssertTrue(got.x == 4 && got.y == 5, @"Midpoint");
    QCPointI gi = QCPointToPointI(QCPointMake(2.6, 3.4));
    XCTAssertTrue(gi.x == 3 && gi.y == 3, @"ToPointI");
    got = QCPointNeg(a);
    XCTAssertTrue(got.x == -3 && got.y == -4, @"Neg");
    got = QCPointCentered((QCPointI){7, 9});
    XCTAssertTrue(got.x == 7.5 && got.y == 9.5, @"Centered");
}

- (void)testQuadBasicsAndOrdering {
    QCQuad q = QCQuadRectangle(100, 80, 10);
    QCQuad want = QCTestMakeQuad(QCPointMake(10, 10), QCPointMake(90, 10),
                                 QCPointMake(90, 70), QCPointMake(10, 70));
    for (int i = 0; i < 4; i++) {
        XCTAssertTrue(q.p[i].x == want.p[i].x && q.p[i].y == want.p[i].y, @"RectangleQuad[%d]", i);
    }
    QCBBox bb = QCQuadBoundingBox(q);
    XCTAssertTrue(bb.minX == 10 && bb.minY == 10 && bb.maxX == 90 && bb.maxY == 70, @"BoundingBox");
    XCTAssertTrue(QCTestAlmostEqual(QCQuadArea(q), 80 * 60, 1e-12), @"Area");
    XCTAssertTrue(QCTestPointAlmostEqual(QCQuadCenter(q), QCPointMake(50, 40), 1e-12), @"Center");
    XCTAssertTrue(QCQuadContainsPoint(q, QCPointMake(50, 40)), @"center inside");
    XCTAssertFalse(QCQuadContainsPoint(q, QCPointMake(5, 40)), @"outside point");

    // Shuffled corners should recover TL, TR, BR, BL.
    QCPoint shuffled[4] = { q.p[2], q.p[0], q.p[3], q.p[1] };
    QCQuad ordered = QCQuadOrderCornersClockwise(shuffled);
    for (int i = 0; i < 4; i++) {
        XCTAssertTrue(ordered.p[i].x == q.p[i].x && ordered.p[i].y == q.p[i].y, @"shuffled[%d]", i);
    }

    // Slightly rotated quad (15 deg).
    double angle = 15.0 * M_PI / 180.0;
    double cosA = cos(angle), sinA = sin(angle);
    QCPoint rot[5];
    QCPoint raw[4] = { QCPointMake(-40, -30), QCPointMake(40, -30), QCPointMake(40, 30), QCPointMake(-40, 30) };
    for (int i = 0; i < 4; i++) {
        rot[i] = QCPointMake(100 + raw[i].x * cosA - raw[i].y * sinA,
                             100 + raw[i].x * sinA + raw[i].y * cosA);
    }
    QCPoint rotIn[4] = { rot[3], rot[1], rot[0], rot[2] };
    QCQuad rotOrdered = QCQuadOrderCornersClockwise(rotIn);
    for (int i = 0; i < 4; i++) {
        XCTAssertTrue(QCTestPointAlmostEqual(rotOrdered.p[i], rot[i], 1e-9), @"rotated corner %d", i);
    }
    (void)rot;
}

- (void)testPolygonIoU {
    QCQuad a = QCTestMakeQuad(QCPointMake(0, 0), QCPointMake(10, 0), QCPointMake(10, 10), QCPointMake(0, 10));
    XCTAssertTrue(QCTestAlmostEqual(QCQuadPolygonIoU(a, a), 1.0, 1e-12), @"identical");

    QCQuad disjoint = QCTestMakeQuad(QCPointMake(20, 0), QCPointMake(30, 0), QCPointMake(30, 10), QCPointMake(20, 10));
    XCTAssertEqual(QCQuadPolygonIoU(a, disjoint), 0.0, @"disjoint");

    QCQuad halfShift = QCTestMakeQuad(QCPointMake(5, 0), QCPointMake(15, 0), QCPointMake(15, 10), QCPointMake(5, 10));
    XCTAssertTrue(QCTestAlmostEqual(QCQuadPolygonIoU(a, halfShift), 1.0 / 3.0, 1e-12), @"halfShift");

    QCQuad inner = QCTestMakeQuad(QCPointMake(3, 3), QCPointMake(7, 3), QCPointMake(7, 7), QCPointMake(3, 7));
    XCTAssertTrue(QCTestAlmostEqual(QCQuadPolygonIoU(a, inner), 0.16, 1e-12), @"contained");

    QCQuad sq1 = QCTestMakeQuad(QCPointMake(-1, -1), QCPointMake(1, -1), QCPointMake(1, 1), QCPointMake(-1, 1));
    double s2 = sqrt(2.0);
    QCQuad sq2 = QCTestMakeQuad(QCPointMake(0, -s2), QCPointMake(s2, 0), QCPointMake(0, s2), QCPointMake(-s2, 0));
    double wantInter = 8 * (s2 - 1);
    double wantIoU = wantInter / (4 + 4 - wantInter);
    XCTAssertTrue(QCTestAlmostEqual(QCQuadPolygonIoU(sq1, sq2), wantIoU, 1e-11), @"rotated squares");

    QCQuad dart = QCTestMakeQuad(QCPointMake(0, 0), QCPointMake(4, 0), QCPointMake(1, 1), QCPointMake(0, 4));
    QCQuad box = QCTestMakeQuad(QCPointMake(0, 0), QCPointMake(2, 0), QCPointMake(2, 2), QCPointMake(0, 2));
    XCTAssertTrue(QCTestAlmostEqual(QCQuadPolygonIoU(dart, box), 0.5, 1e-11), @"concave dart");

    QCQuad bowtie = QCTestMakeQuad(QCPointMake(0, 0), QCPointMake(10, 10), QCPointMake(10, 0), QCPointMake(0, 10));
    double biou = QCQuadPolygonIoU(bowtie, a);
    XCTAssertTrue(biou >= 0 && biou <= 1 && !isnan(biou), @"bowtie IoU");

    QCQuad degen = QCTestMakeQuad(QCPointMake(0, 0), QCPointMake(1, 1), QCPointMake(2, 2), QCPointMake(3, 3));
    XCTAssertEqual(QCQuadPolygonIoU(degen, a), 0.0, @"degenerate");
}

- (void)testPerspectiveTransform {
    QCQuad dst = QCTestMakeQuad(QCPointMake(100, 50), QCPointMake(320, 80),
                                QCPointMake(290, 310), QCPointMake(80, 260));
    QCTransform s2q = QCTransformSquareToQuadrilateral(dst.p[0], dst.p[1], dst.p[2], dst.p[3]);
    XCTAssertTrue(QCTransformIsValid(s2q), @"s2q valid");
    QCPoint unit[4] = { {0, 0}, {1, 0}, {1, 1}, {0, 1} };
    for (int i = 0; i < 4; i++) {
        QCPoint got = QCTransformProject(s2q, unit[i].x, unit[i].y);
        XCTAssertTrue(QCTestPointAlmostEqual(got, dst.p[i], 1e-9), @"s2q.Project %d", i);
    }

    QCTransform q2s = QCTransformQuadrilateralToSquare(dst.p[0], dst.p[1], dst.p[2], dst.p[3]);
    XCTAssertTrue(QCTransformIsValid(q2s), @"q2s valid");
    for (int i = 0; i < 4; i++) {
        QCPoint got = QCTransformProject(q2s, dst.p[i].x, dst.p[i].y);
        XCTAssertTrue(QCTestPointAlmostEqual(got, unit[i], 1e-9), @"q2s.Project %d", i);
    }

    QCQuad src = QCQuadRectangle(21, 21, 0);
    QCTransform gt;
    XCTAssertTrue(QCTransformGeneral(src, dst, &gt), @"GeneralTransform ok");
    XCTAssertTrue(QCTransformIsValid(gt), @"GeneralTransform valid");
    for (int i = 0; i < 4; i++) {
        QCPoint got = QCTransformProject(gt, src.p[i].x, src.p[i].y);
        XCTAssertTrue(QCTestPointAlmostEqual(got, dst.p[i], 1e-8), @"GeneralTransform corner %d", i);
    }

    QCQuad collinear = QCTestMakeQuad(QCPointMake(0, 0), QCPointMake(10, 10),
                                      QCPointMake(20, 20), QCPointMake(30, 30));
    QCTransform bad;
    XCTAssertFalse(QCTransformGeneral(src, collinear, &bad), @"collinear should fail");
    XCTAssertFalse(QCTransformIsValid(QCTransformZero()), @"zero transform invalid");
}

- (void)testRegressionLineAndIntersection {
    QCRegressionLine *l1 = [QCRegressionLine new];
    for (int i = 0; i < 10; i++) {
        [l1 addPoint:QCPointMake((double)(i * 5), 10)];
    }
    [l1 addPoint:QCPointMake(5, 50)];

    XCTAssertFalse([l1 evaluateWithMaxDistance:0.5 trim:NO], @"Evaluate(0.5,false) should fail");
    XCTAssertFalse(l1.valid, @"invalid after failed Evaluate");
    XCTAssertTrue([l1 evaluateWithMaxDistance:0.5 trim:YES], @"Evaluate(0.5,true) should succeed");
    XCTAssertTrue(l1.valid, @"valid after Evaluate");
    XCTAssertEqual(l1.points.count, (NSUInteger)10, @"trimmed points len");
    XCTAssertTrue([l1 isHighResolution], @"high-res");

    [l1 setDirectionInward:QCPointMake(0, 1)];
    XCTAssertTrue(QCPointDot(l1.normal, QCPointMake(0, 1)) > 0, @"normal +Y");
    XCTAssertTrue(QCTestAlmostEqual([l1 distanceToPoint:QCPointMake(20, 13)], 3.0, 1e-9), @"Distance");

    QCRegressionLine *l2 = [QCRegressionLine new];
    for (int i = 0; i < 6; i++) {
        [l2 addPoint:QCPointMake(25, (double)(i * 4))];
    }
    [l2 setDirectionInward:QCPointMake(1, 0)];
    XCTAssertTrue([l2 evaluateWithMaxDistance:0.5 trim:NO], @"vertical Evaluate");
    XCTAssertTrue(QCPointDot(l2.normal, QCPointMake(1, 0)) > 0, @"normal +X");

    QCPoint inter;
    XCTAssertTrue(QCRegressionLineIntersect(l1, l2, &inter), @"intersection ok");
    XCTAssertTrue(QCTestPointAlmostEqual(inter, QCPointMake(25, 10), 1e-9), @"IntersectLines");

    QCRegressionLine *l3 = [QCRegressionLine new];
    [l3 addPoint:QCPointMake(0, 20)];
    [l3 addPoint:QCPointMake(50, 20)];
    XCTAssertTrue([l3 evaluateWithMaxDistance:0.1 trim:NO], @"l3 Evaluate");
    QCPoint dummy;
    XCTAssertFalse(QCRegressionLineIntersect(l1, l3, &dummy), @"parallel lines");

    QCRegressionLine *shortLine = [QCRegressionLine new];
    [shortLine addPoint:QCPointMake(0, 0)];
    [shortLine addPoint:QCPointMake(2, 0)];
    [shortLine addPoint:QCPointMake(4, 0)];
    XCTAssertTrue([shortLine evaluateWithMaxDistance:0.1 trim:NO], @"short Evaluate");
    XCTAssertFalse([shortLine isHighResolution], @"short not high-res");
}

- (void)testBilinearTileGrid {
    QCQuad src = QCQuadRectangle(45, 45, 0);
    QCQuad dst = QCTestMakeQuad(QCPointMake(50, 40), QCPointMake(500, 60),
                                QCPointMake(480, 490), QCPointMake(30, 460));
    QCTransform h;
    XCTAssertTrue(QCTransformGeneral(src, dst, &h), @"reference homography");

    int apM[3] = { 6, 22, 38 };
    QCPoint apP[9];
    BOOL valid[9];
    for (int r = 0; r < 3; r++) {
        for (int c = 0; c < 3; c++) {
            apP[r * 3 + c] = QCTransformProject(h, (double)apM[c], (double)apM[r]);
            valid[r * 3 + c] = YES;
        }
    }
    QCBilinearTileGrid *grid = [[QCBilinearTileGrid alloc] initWithModuleCoords:apM count:3 imagePts:apP valid:valid fallback:h];

    QCPoint pts[4] = { {0.5, 6.0}, {14.5, 18.5}, {30.5, 30.5}, {44.5, 44.5} };
    for (int i = 0; i < 4; i++) {
        QCPoint got = [grid projectU:pts[i].x v:pts[i].y];
        QCPoint want = QCTransformProject(h, pts[i].x, pts[i].y);
        XCTAssertTrue(QCTestPointAlmostEqual(got, want, 1e-6), @"unperturbed grid %d", i);
    }

    apP[1 * 3 + 1] = QCPointAdd(apP[1 * 3 + 1], QCPointMake(3, -2));
    valid[2 * 3 + 2] = NO;
    grid = [[QCBilinearTileGrid alloc] initWithModuleCoords:apM count:3 imagePts:apP valid:valid fallback:h];

    QCPoint got = [grid projectU:22 v:22];
    XCTAssertTrue(QCTestPointAlmostEqual(got, apP[1 * 3 + 1], 1e-6), @"center perturbed");
    got = [grid projectU:38 v:38];
    QCPoint want = QCTransformProject(h, 38, 38);
    XCTAssertTrue(QCTestPointAlmostEqual(got, want, 1e-6), @"missing node fallback");
}

- (void)testCoonsPatchGrid {
    int dim = 21;
    int n = 22;
    QCPoint top[22], bottom[22], left[22], right[22];
    for (int i = 0; i < n; i++) {
        double s = (double)i / (double)(n - 1);
        double bow = 20.0 * 4.0 * s * (1.0 - s);
        top[i] = QCPointMake(100 + 200 * s, 100 - bow);
        bottom[i] = QCPointMake(100 + 200 * s, 300 + bow);
        left[i] = QCPointMake(100 - bow, 100 + 200 * s);
        right[i] = QCPointMake(300 + bow, 100 + 200 * s);
    }
    QCCoonsPatchGrid *patch = [[QCCoonsPatchGrid alloc] initWithDim:dim
                                                                 top:top topCount:n
                                                              bottom:bottom bottomCount:n
                                                                left:left leftCount:n
                                                               right:right rightCount:n];
    for (int i = 0; i < n; i++) {
        double u = (double)i;
        XCTAssertTrue(QCTestPointAlmostEqual([patch projectU:u v:0], top[i], 1e-9), @"top(%d)", i);
        XCTAssertTrue(QCTestPointAlmostEqual([patch projectU:u v:(double)dim], bottom[i], 1e-9), @"bottom(%d)", i);
        XCTAssertTrue(QCTestPointAlmostEqual([patch projectU:0 v:u], left[i], 1e-9), @"left(%d)", i);
        XCTAssertTrue(QCTestPointAlmostEqual([patch projectU:(double)dim v:u], right[i], 1e-9), @"right(%d)", i);
    }
    QCPoint center = [patch projectU:(double)dim / 2.0 v:(double)dim / 2.0];
    XCTAssertTrue(QCTestPointAlmostEqual(center, QCPointMake(200, 200), 1e-9), @"center");
}

- (void)testRadialTransform {
    struct { double k1, k2; } cases[2] = { {-0.28, 0.08}, {0.25, 0.05} };
    for (int c = 0; c < 2; c++) {
        double k1 = cases[c].k1, k2 = cases[c].k2;
        QCRadialTransform *rt = [[QCRadialTransform alloc] initWithCx:320 cy:240 normW:320 normH:240 k1:k1 k2:k2];
        QCPoint p = QCPointMake(480, 360);
        double r2 = 0.5;
        double factor = 1.0 + k1 * r2 + k2 * r2 * r2;
        QCPoint wantFwd = QCPointMake(320 + 320 * 0.5 * factor, 240 + 240 * 0.5 * factor);
        QCPoint gotFwd = [rt forward:p];
        XCTAssertTrue(QCTestPointAlmostEqual(gotFwd, wantFwd, 1e-12), @"Forward case %d", c);

        for (double x = 80.0; x <= 560.0; x += 60.0) {
            for (double y = 60.0; y <= 420.0; y += 60.0) {
                QCPoint pt = QCPointMake(x, y);
                QCPoint distorted = [rt forward:pt];
                QCPoint recovered = [rt inverse:distorted];
                XCTAssertTrue(QCTestPointAlmostEqual(recovered, pt, 1e-8), @"roundtrip case %d (%g,%g)", c, x, y);
            }
        }
    }
}

- (void)testCylindricalTransform {
    QCCylindricalTransform *ct = [[QCCylindricalTransform alloc] initWithCx:300 cy:200 radius:150 tiltX:0 tiltY:0];
    QCPoint p = QCPointMake(375, 280);
    double theta = 0.5;
    QCPoint wantFwd = QCPointMake(300 + 150 * sin(theta), 200 + 80 * cos(theta));
    QCPoint gotFwd = [ct forward:p];
    XCTAssertTrue(QCTestPointAlmostEqual(gotFwd, wantFwd, 1e-12), @"Forward");

    QCPoint gotInv;
    XCTAssertTrue([ct inverse:gotFwd result:&gotInv], @"Inverse succeeds");
    XCTAssertTrue(QCTestPointAlmostEqual(gotInv, p, 1e-9), @"Inverse value");

    QCPoint dummy;
    XCTAssertFalse([ct inverse:QCPointMake(300 + 150 * 0.9995, 200) result:&dummy], @"|arg|>=0.999 fails");

    QCCylindricalTransform *tilted = [[QCCylindricalTransform alloc] initWithCx:300 cy:200 radius:180 tiltX:0.25 tiltY:-0.15];
    for (double dx = -120.0; dx <= 120.0; dx += 40.0) {
        for (double dy = -90.0; dy <= 90.0; dy += 45.0) {
            QCPoint pt = QCPointMake(300 + dx, 200 + dy);
            QCPoint fwd = [tilted forward:pt];
            QCPoint back;
            XCTAssertTrue([tilted inverse:fwd result:&back], @"tilted inverse ok (%g,%g)", dx, dy);
            XCTAssertTrue(QCTestPointAlmostEqual(back, pt, 1e-9), @"tilted roundtrip (%g,%g)", dx, dy);
        }
    }
}

- (void)testWaveTransform {
    QCWaveTransform *wt = [[QCWaveTransform alloc] initWithAmpX:12.0 freqX:0.02 phaseX:0.5
                                                           ampY:8.0 freqY:0.015 phaseY:1.1];
    for (double x = 50.0; x <= 450.0; x += 50.0) {
        for (double y = 50.0; y <= 450.0; y += 50.0) {
            QCPoint p = QCPointMake(x, y);
            QCPoint warped = [wt forward:p];
            QCPoint recovered = [wt inverse:warped];
            XCTAssertTrue(QCTestPointAlmostEqual(recovered, p, 1e-8), @"Wave roundtrip (%g,%g)", x, y);
        }
    }
}

@end