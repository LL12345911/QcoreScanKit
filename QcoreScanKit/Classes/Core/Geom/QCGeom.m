//
//  QCGeom.m
//  QCore

#import "QCGeom.h"
#import <math.h>

#pragma mark - 四边形

QCQuad QCQuadRectangle(double w, double h, double inset) {
    return QCQuadMake(QCPointMake(inset, inset),
                      QCPointMake(w - inset, inset),
                      QCPointMake(w - inset, h - inset),
                      QCPointMake(inset, h - inset));
}

QCBBox QCQuadBoundingBox(QCQuad q) {
    QCBBox b;
    b.minX = b.maxX = q.p[0].x;
    b.minY = b.maxY = q.p[0].y;
    for (int i = 1; i < 4; i++) {
        if (q.p[i].x < b.minX) { b.minX = q.p[i].x; }
        if (q.p[i].x > b.maxX) { b.maxX = q.p[i].x; }
        if (q.p[i].y < b.minY) { b.minY = q.p[i].y; }
        if (q.p[i].y > b.maxY) { b.maxY = q.p[i].y; }
    }
    return b;
}

double QCPolygonSignedArea(const QCPoint *pts, int n) {
    if (n < 3) { return 0.0; }
    double sum = 0.0;
    int j = n - 1;
    for (int i = 0; i < n; i++) {
        sum += pts[j].x * pts[i].y - pts[i].x * pts[j].y;
        j = i;
    }
    return 0.5 * sum;
}

double QCQuadArea(QCQuad q) {
    return fabs(QCPolygonSignedArea(q.p, 4));
}

QCPoint QCQuadCenter(QCQuad q) {
    return QCPointMake((q.p[0].x + q.p[1].x + q.p[2].x + q.p[3].x) * 0.25,
                       (q.p[0].y + q.p[1].y + q.p[2].y + q.p[3].y) * 0.25);
}

BOOL QCQuadContainsPoint(QCQuad q, QCPoint p) {
    BOOL inside = NO;
    int j = 3;
    for (int i = 0; i < 4; i++) {
        double yi = q.p[i].y, yj = q.p[j].y;
        if ((yi > p.y) != (yj > p.y)) {
            double xi = q.p[i].x, xj = q.p[j].x;
            double xIntersect = (xj - xi) * (p.y - yi) / (yj - yi) + xi;
            if (p.x < xIntersect) { inside = !inside; }
        }
        j = i;
    }
    return inside;
}

QCQuad QCQuadOrderCornersClockwise(const QCPoint pts[4]) {
    QCQuad raw = QCQuadMake(pts[0], pts[1], pts[2], pts[3]);
    QCPoint c = QCQuadCenter(raw);
    // 与 Go 版相同的 4 元素排序网络：按 atan2 角度升序。
    typedef struct { QCPoint pt; double angle; } QCAngledItem;
    QCAngledItem items[4];
    for (int i = 0; i < 4; i++) {
        items[i].pt = pts[i];
        items[i].angle = atan2(pts[i].y - c.y, pts[i].x - c.x);
    }
    if (items[1].angle < items[0].angle) { QCAngledItem t = items[0]; items[0] = items[1]; items[1] = t; }
    if (items[3].angle < items[2].angle) { QCAngledItem t = items[2]; items[2] = items[3]; items[3] = t; }
    if (items[2].angle < items[0].angle) { QCAngledItem t = items[0]; items[0] = items[2]; items[2] = t; }
    if (items[3].angle < items[1].angle) { QCAngledItem t = items[1]; items[1] = items[3]; items[3] = t; }
    if (items[2].angle < items[1].angle) { QCAngledItem t = items[1]; items[1] = items[2]; items[2] = t; }

    // 旋转到左上角（X+Y 最小，并列比较 Y 再比较 X）位于索引 0。
    int start = 0;
    double bestSum = items[0].pt.x + items[0].pt.y;
    for (int i = 1; i < 4; i++) {
        double s = items[i].pt.x + items[i].pt.y;
        if (s < bestSum - 1e-9 ||
            (fabs(s - bestSum) <= 1e-9 &&
             (items[i].pt.y < items[start].pt.y ||
              (items[i].pt.y == items[start].pt.y && items[i].pt.x < items[start].pt.x)))) {
            bestSum = s;
            start = i;
        }
    }
    QCQuad out = {0};
    for (int i = 0; i < 4; i++) {
        out.p[i] = items[(start + i) % 4].pt;
    }
    return out;
}

#pragma mark - 多边形 IoU

static BOOL segmentsProperlyIntersect(QCPoint a, QCPoint b, QCPoint c, QCPoint d) {
    QCPoint ab = QCPointSub(b, a);
    QCPoint cd = QCPointSub(d, c);
    double c1 = QCPointCross(ab, QCPointSub(c, a));
    double c2 = QCPointCross(ab, QCPointSub(d, a));
    double c3 = QCPointCross(cd, QCPointSub(a, c));
    double c4 = QCPointCross(cd, QCPointSub(b, c));
    return ((c1 > 1e-12 && c2 < -1e-12) || (c1 < -1e-12 && c2 > 1e-12)) &&
           ((c3 > 1e-12 && c4 < -1e-12) || (c3 < -1e-12 && c4 > 1e-12));
}

static BOOL isSelfIntersectingQuad(QCQuad q) {
    return segmentsProperlyIntersect(q.p[0], q.p[1], q.p[2], q.p[3]) ||
           segmentsProperlyIntersect(q.p[1], q.p[2], q.p[3], q.p[0]);
}

/// Andrew 单调链凸包（原地），返回点数。与 Go 版一致：按 (X,Y) 插入排序并去重。
static int convexHullInPlace(QCPoint *pts, int n) {
    for (int i = 1; i < n; i++) {
        QCPoint key = pts[i];
        int j = i - 1;
        while (j >= 0 && (pts[j].x > key.x || (pts[j].x == key.x && pts[j].y > key.y))) {
            pts[j + 1] = pts[j];
            j--;
        }
        pts[j + 1] = key;
    }
    int uLen = 0;
    for (int i = 0; i < n; i++) {
        if (uLen == 0 || QCPointDistSq(pts[uLen - 1], pts[i]) > 1e-18) {
            pts[uLen] = pts[i];
            uLen++;
        }
    }
    if (uLen < 3) { return uLen; }

    QCPoint hull[8];
    int hLen = 0;
    for (int i = 0; i < uLen; i++) {
        QCPoint p = pts[i];
        while (hLen >= 2 && QCPointCross(QCPointSub(hull[hLen - 1], hull[hLen - 2]), QCPointSub(p, hull[hLen - 2])) <= 0) {
            hLen--;
        }
        hull[hLen++] = p;
    }
    int lowerLen = hLen + 1;
    for (int i = uLen - 2; i >= 0; i--) {
        QCPoint p = pts[i];
        while (hLen >= lowerLen && QCPointCross(QCPointSub(hull[hLen - 1], hull[hLen - 2]), QCPointSub(p, hull[hLen - 2])) <= 0) {
            hLen--;
        }
        hull[hLen++] = p;
    }
    hLen--;
    for (int i = 0; i < hLen; i++) { pts[i] = hull[i]; }
    return hLen;
}

typedef struct {
    QCPoint polys[2][4];
    int lens[2];
    int count;
} QCQuadParts;

static QCPoint clipIntersect(QCPoint s, QCPoint e, double ds, double de) {
    double denom = ds - de;
    if (fabs(denom) < 1e-15) { return QCPointMidpoint(s, e); }
    double t = ds / denom;
    return QCPointMake(s.x + t * (e.x - s.x), s.y + t * (e.y - s.y));
}

/// Sutherland-Hodgman 裁剪：使用 8 点栈缓冲，返回写入 out 的点数。
static int sutherlandHodgman(const QCPoint *subject, int nSub, const QCPoint *clip, int nClip,
                             QCPoint *bufA, QCPoint *bufB, QCPoint **result) {
    if (nSub < 3 || nClip < 3) { *result = NULL; return 0; }
    int nOut = nSub;
    for (int i = 0; i < nSub; i++) { bufA[i] = subject[i]; }
    QCPoint *cur = bufA;
    QCPoint *nxt = bufB;

    for (int i = 0; i < nClip; i++) {
        if (nOut == 0) { *result = NULL; return 0; }
        QCPoint a = clip[i];
        QCPoint b = clip[(i + 1) % nClip];
        QCPoint edge = QCPointSub(b, a);

        int nIn = nOut;
        nOut = 0;

        QCPoint s = cur[nIn - 1];
        double ds = QCPointCross(edge, QCPointSub(s, a));
        BOOL sIn = ds >= -1e-12;

        for (int k = 0; k < nIn; k++) {
            QCPoint e = cur[k];
            double de = QCPointCross(edge, QCPointSub(e, a));
            BOOL eIn = de >= -1e-12;
            if (eIn) {
                if (!sIn) {
                    nxt[nOut++] = clipIntersect(s, e, ds, de);
                }
                nxt[nOut++] = e;
            } else if (sIn) {
                nxt[nOut++] = clipIntersect(s, e, ds, de);
            }
            s = e;
            ds = de;
            sIn = eIn;
        }
        QCPoint *tmp = cur; cur = nxt; nxt = tmp;
    }
    *result = cur;
    return nOut;
}

static QCQuadParts decomposeQuad(QCQuad q, double *outArea) {
    QCQuadParts out;
    memset(&out, 0, sizeof(out));
    if (isSelfIntersectingQuad(q)) {
        QCPoint hullBuf[4];
        for (int i = 0; i < 4; i++) { hullBuf[i] = q.p[i]; }
        int n = convexHullInPlace(hullBuf, 4);
        if (n < 3) { *outArea = 0.0; return out; }
        for (int i = 0; i < n; i++) { out.polys[0][i] = hullBuf[i]; }
        out.lens[0] = n;
        out.count = 1;
        *outArea = fabs(QCPolygonSignedArea(out.polys[0], n));
        return out;
    }

    QCPoint pts[4];
    for (int i = 0; i < 4; i++) { pts[i] = q.p[i]; }
    double sa = QCPolygonSignedArea(pts, 4);
    if (fabs(sa) < 1e-12) { *outArea = 0.0; return out; }
    if (sa < 0) {
        QCPoint t = pts[1]; pts[1] = pts[3]; pts[3] = t;
        sa = -sa;
    }

    int reflexIdx = -1;
    for (int i = 0; i < 4; i++) {
        QCPoint prev = pts[(i + 3) % 4];
        QCPoint curr = pts[i];
        QCPoint next = pts[(i + 1) % 4];
        double cross = QCPointCross(QCPointSub(curr, prev), QCPointSub(next, curr));
        if (cross < -1e-12) { reflexIdx = i; break; }
    }

    if (reflexIdx < 0) {
        for (int i = 0; i < 4; i++) { out.polys[0][i] = pts[i]; }
        out.lens[0] = 4;
        out.count = 1;
        *outArea = sa;
        return out;
    }

    int k = reflexIdx;
    out.polys[0][0] = pts[k];
    out.polys[0][1] = pts[(k + 1) % 4];
    out.polys[0][2] = pts[(k + 2) % 4];
    out.lens[0] = 3;
    out.polys[1][0] = pts[k];
    out.polys[1][1] = pts[(k + 2) % 4];
    out.polys[1][2] = pts[(k + 3) % 4];
    out.lens[1] = 3;
    out.count = 2;
    *outArea = sa;
    return out;
}

double QCQuadPolygonIoU(QCQuad a, QCQuad b) {
    QCBBox ab = QCQuadBoundingBox(a);
    QCBBox bb = QCQuadBoundingBox(b);
    if (ab.maxX <= bb.minX || bb.maxX <= ab.minX || ab.maxY <= bb.minY || bb.maxY <= ab.minY) {
        return 0.0;
    }

    double areaA = 0.0, areaB = 0.0;
    QCQuadParts partsA = decomposeQuad(a, &areaA);
    QCQuadParts partsB = decomposeQuad(b, &areaB);
    if (areaA <= 0.0 || areaB <= 0.0) { return 0.0; }

    QCPoint bufA[8], bufB[8];
    double interArea = 0.0;
    for (int i = 0; i < partsA.count; i++) {
        for (int j = 0; j < partsB.count; j++) {
            QCPoint *clipped = NULL;
            int n = sutherlandHodgman(partsA.polys[i], partsA.lens[i],
                                      partsB.polys[j], partsB.lens[j],
                                      bufA, bufB, &clipped);
            if (n >= 3) {
                interArea += fabs(QCPolygonSignedArea(clipped, n));
            }
        }
    }

    if (interArea <= 0.0) { return 0.0; }
    double unionArea = areaA + areaB - interArea;
    if (unionArea <= 0.0) { return 0.0; }
    double iou = interArea / unionArea;
    if (iou > 1.0) { iou = 1.0; }
    return iou;
}

#pragma mark - 透视变换

QCTransform QCTransformZero(void) {
    QCTransform t;
    memset(t.h, 0, sizeof(t.h));
    return t;
}

QCTransform QCTransformSquareToQuadrilateral(QCPoint p0, QCPoint p1, QCPoint p2, QCPoint p3) {
    double dx3 = p0.x - p1.x + p2.x - p3.x;
    double dy3 = p0.y - p1.y + p2.y - p3.y;
    if (fabs(dx3) < 1e-12 && fabs(dy3) < 1e-12) {
        // 仿射情形。
        QCTransform t = {{p1.x - p0.x, p2.x - p1.x, p0.x,
                          p1.y - p0.y, p2.y - p1.y, p0.y,
                          0.0, 0.0, 1.0}};
        return t;
    }
    double dx1 = p1.x - p2.x;
    double dx2 = p3.x - p2.x;
    double dy1 = p1.y - p2.y;
    double dy2 = p3.y - p2.y;
    double den = dx1 * dy2 - dx2 * dy1;
    if (fabs(den) < 1e-15) { return QCTransformZero(); }

    double invDen = 1.0 / den;
    double g = (dx3 * dy2 - dx2 * dy3) * invDen;
    double h = (dx1 * dy3 - dx3 * dy1) * invDen;
    QCTransform t = {{p1.x - p0.x + g * p1.x, p3.x - p0.x + h * p3.x, p0.x,
                      p1.y - p0.y + g * p1.y, p3.y - p0.y + h * p3.y, p0.y,
                      g, h, 1.0}};
    return t;
}

static double QCTransformDeterminant(QCTransform t) {
    const double *h = t.h;
    return h[0] * (h[4] * h[8] - h[5] * h[7]) -
           h[1] * (h[3] * h[8] - h[5] * h[6]) +
           h[2] * (h[3] * h[7] - h[4] * h[6]);
}

BOOL QCTransformIsValid(QCTransform t) {
    const double *h = t.h;
    double normSq = h[0] * h[0] + h[1] * h[1] + h[2] * h[2] +
                    h[3] * h[3] + h[4] * h[4] + h[5] * h[5] +
                    h[6] * h[6] + h[7] * h[7] + h[8] * h[8];
    if (isnan(normSq) || isinf(normSq) || normSq == 0.0) { return NO; }
    double det = QCTransformDeterminant(t);
    if (normSq < 1e90) {
        return det * det > 1e-28 * normSq * normSq * normSq;
    }
    double norm = sqrt(normSq);
    return fabs(det) > 1e-14 * norm * norm * norm;
}

/// 无前置有效性检查的求逆；奇异或非有限返回 NO。
static BOOL QCTransformInvertNoCheck(QCTransform t, QCTransform *out) {
    const double *h = t.h;
    double c00 = h[4] * h[8] - h[5] * h[7];
    double c01 = -(h[3] * h[8] - h[5] * h[6]);
    double c02 = h[3] * h[7] - h[4] * h[6];
    double c10 = -(h[1] * h[8] - h[2] * h[7]);
    double c11 = h[0] * h[8] - h[2] * h[6];
    double c12 = -(h[0] * h[7] - h[1] * h[6]);
    double c20 = h[1] * h[5] - h[2] * h[4];
    double c21 = -(h[0] * h[5] - h[2] * h[3]);
    double c22 = h[0] * h[4] - h[1] * h[3];

    double det = h[0] * c00 + h[1] * c01 + h[2] * c02;
    if (isnan(det) || isinf(det) || fabs(det) < 1e-30) { return NO; }
    double invDet = 1.0 / det;
    *out = (QCTransform){{c00 * invDet, c10 * invDet, c20 * invDet,
                          c01 * invDet, c11 * invDet, c21 * invDet,
                          c02 * invDet, c12 * invDet, c22 * invDet}};
    return YES;
}

BOOL QCTransformInvert(QCTransform t, QCTransform *out) {
    if (!QCTransformIsValid(t)) { return NO; }
    QCTransform res;
    if (!QCTransformInvertNoCheck(t, &res) || !QCTransformIsValid(res)) { return NO; }
    if (out) { *out = res; }
    return YES;
}

QCTransform QCTransformQuadrilateralToSquare(QCPoint p0, QCPoint p1, QCPoint p2, QCPoint p3) {
    QCTransform s = QCTransformSquareToQuadrilateral(p0, p1, p2, p3);
    QCTransform inv;
    if (!QCTransformInvert(s, &inv)) { return QCTransformZero(); }
    return inv;
}

QCTransform QCTransformMul(QCTransform a, QCTransform b) {
    const double *x = a.h, *y = b.h;
    QCTransform r = {{
        x[0] * y[0] + x[1] * y[3] + x[2] * y[6],
        x[0] * y[1] + x[1] * y[4] + x[2] * y[7],
        x[0] * y[2] + x[1] * y[5] + x[2] * y[8],
        x[3] * y[0] + x[4] * y[3] + x[5] * y[6],
        x[3] * y[1] + x[4] * y[4] + x[5] * y[7],
        x[3] * y[2] + x[4] * y[5] + x[5] * y[8],
        x[6] * y[0] + x[7] * y[3] + x[8] * y[6],
        x[6] * y[1] + x[7] * y[4] + x[8] * y[7],
        x[6] * y[2] + x[7] * y[5] + x[8] * y[8],
    }};
    return r;
}

BOOL QCTransformGeneral(QCQuad src, QCQuad dst, QCTransform *out) {
    QCTransform sSrc = QCTransformSquareToQuadrilateral(src.p[0], src.p[1], src.p[2], src.p[3]);
    QCTransform srcToSq;
    if (!QCTransformInvertNoCheck(sSrc, &srcToSq)) { return NO; }
    QCTransform sqToDst = QCTransformSquareToQuadrilateral(dst.p[0], dst.p[1], dst.p[2], dst.p[3]);
    if (!QCTransformIsValid(sqToDst)) { return NO; }
    QCTransform res = QCTransformMul(sqToDst, srcToSq);
    if (!QCTransformIsValid(res)) { return NO; }
    if (out) { *out = res; }
    return YES;
}

QCPoint QCTransformProject(QCTransform t, double u, double v) {
    const double *h = t.h;
    double den = h[6] * u + h[7] * v + h[8];
    if (fabs(den) < 1e-15) { return QCPointZero(); }
    return QCPointMake((h[0] * u + h[1] * v + h[2]) / den,
                       (h[3] * u + h[4] * v + h[5]) / den);
}

QCPoint QCTransformProjectPoint(QCTransform t, QCPoint p) {
    return QCTransformProject(t, p.x, p.y);
}

#pragma mark - 正交回归直线

@implementation QCRegressionLine {
    QCPoint *_points;
    NSInteger _count;
    NSInteger _capacity;
    QCPoint _normal;
    double _c;
    QCPoint _dirInward;
    BOOL _valid;
}

- (void)dealloc {
    free(_points);
}

- (void)addPoint:(QCPoint)p {
    if (_count == _capacity) {
        NSInteger newCap = _capacity == 0 ? 16 : _capacity * 2;
        QCPoint *np = (QCPoint *)realloc(_points, (size_t)newCap * sizeof(QCPoint));
        if (!np) { return; }
        _points = np;
        _capacity = newCap;
    }
    _points[_count++] = p;
    _valid = NO;
}

- (NSInteger)count { return _count; }

- (NSArray<NSValue *> *)points {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:(NSUInteger)_count];
    for (NSInteger i = 0; i < _count; i++) {
        [arr addObject:[NSValue valueWithBytes:&_points[i] objCType:@encode(QCPoint)]];
    }
    return arr;
}

- (BOOL)valid { return _valid; }
- (QCPoint)normal { return _normal; }
- (double)c { return _c; }

- (double)distanceToPoint:(QCPoint)p {
    return fabs(QCPointDot(_normal, p) - _c);
}

- (void)setDirectionInward:(QCPoint)d {
    _dirInward = d;
    if (_valid && QCPointDot(_normal, d) < 0.0) {
        _normal = QCPointNeg(_normal);
        _c = -_c;
    }
}

- (BOOL)isHighResolution {
    if (!_valid || _count < 5) { return NO; }
    QCPoint tangent = QCPointMake(-_normal.y, _normal.x);
    double minProj = QCPointDot(tangent, _points[0]);
    double maxProj = minProj;
    for (NSInteger i = 1; i < _count; i++) {
        double proj = QCPointDot(tangent, _points[i]);
        if (proj < minProj) { minProj = proj; }
        if (proj > maxProj) { maxProj = proj; }
    }
    return maxProj - minProj >= 8.0;
}

/// 正交最小二乘拟合，返回法向量与偏移量；方差过小返回 NO。
static BOOL fitOrthogonalLine(const QCPoint *pts, int n, QCPoint *outNormal, double *outC) {
    if (n < 2) { return NO; }
    QCPoint mean = QCPointZero();
    for (int i = 0; i < n; i++) {
        mean.x += pts[i].x;
        mean.y += pts[i].y;
    }
    double invN = 1.0 / (double)n;
    mean.x *= invN;
    mean.y *= invN;

    double sumXX = 0.0, sumYY = 0.0, sumXY = 0.0;
    for (int i = 0; i < n; i++) {
        double dx = pts[i].x - mean.x;
        double dy = pts[i].y - mean.y;
        sumXX += dx * dx;
        sumYY += dy * dy;
        sumXY += dx * dy;
    }
    if (sumXX + sumYY < 1e-18) { return NO; }

    double angle = 0.5 * atan2(2.0 * sumXY, sumXX - sumYY);
    QCPoint normal = QCPointMake(-sin(angle), cos(angle));
    *outNormal = normal;
    *outC = QCPointDot(normal, mean);
    return YES;
}

/// 找到距直线最远的点下标与距离。
static void worstPointDist(const QCPoint *pts, int n, QCPoint normal, double c, int *outIdx, double *outDist) {
    int worstIdx = 0;
    double worstDist = -1.0;
    for (int i = 0; i < n; i++) {
        double d = fabs(QCPointDot(normal, pts[i]) - c);
        if (d > worstDist) { worstDist = d; worstIdx = i; }
    }
    *outIdx = worstIdx;
    *outDist = worstDist;
}

- (BOOL)evaluateWithMaxDistance:(double)maxDist trim:(BOOL)trim {
    _valid = NO;
    if (_count < 2) { return NO; }

    int n = (int)_count;
    QCPoint *pts = (QCPoint *)malloc((size_t)n * sizeof(QCPoint));
    if (!pts) { return NO; }
    memcpy(pts, _points, (size_t)n * sizeof(QCPoint));

    QCPoint normal;
    double c;
    if (!fitOrthogonalLine(pts, n, &normal, &c)) { free(pts); return NO; }

    if (maxDist > 0.0) {
        int worstIdx;
        double worstDist;
        worstPointDist(pts, n, normal, c, &worstIdx, &worstDist);
        if (worstDist > maxDist) {
            if (!trim) { free(pts); return NO; }
            int minPts = ((int)_count + 1) / 2;
            if (minPts < 2) { minPts = 2; }
            while (worstDist > maxDist && n > minPts) {
                for (int i = worstIdx; i < n - 1; i++) { pts[i] = pts[i + 1]; }
                n--;
                if (!fitOrthogonalLine(pts, n, &normal, &c)) { free(pts); return NO; }
                worstPointDist(pts, n, normal, c, &worstIdx, &worstDist);
            }
            if (worstDist > maxDist) { free(pts); return NO; }
            // 用裁剪后的点集替换原有点集。
            if (n != _count) {
                QCPoint *shrunk = (QCPoint *)realloc(_points, (size_t)n * sizeof(QCPoint));
                if (shrunk) { _points = shrunk; _capacity = n; }
                memcpy(_points, pts, (size_t)n * sizeof(QCPoint));
                _count = n;
            }
        }
    }
    free(pts);

    if (QCPointLenSq(_dirInward) > 0.0 && QCPointDot(normal, _dirInward) < 0.0) {
        normal = QCPointNeg(normal);
        c = -c;
    }
    _normal = normal;
    _c = c;
    _valid = YES;
    return YES;
}

@end

BOOL QCRegressionLineIntersect(QCRegressionLine *l1, QCRegressionLine *l2, QCPoint *outPoint) {
    if (!l1.valid || !l2.valid) { return NO; }
    QCPoint n1 = l1.normal, n2 = l2.normal;
    double det = n1.x * n2.y - n1.y * n2.x;
    if (fabs(det) < 1e-9) { return NO; }
    double x = (l1.c * n2.y - l2.c * n1.y) / det;
    double y = (n1.x * l2.c - n2.x * l1.c) / det;
    if (outPoint) { *outPoint = QCPointMake(x, y); }
    return YES;
}