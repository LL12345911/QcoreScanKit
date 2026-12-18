//
//  QCImageProc.m
//  QCore

#import "QCImageProc.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import <dispatch/dispatch.h>

#pragma mark - 并行辅助

static int QCWorkerCount(int n, BOOL enable) {
    if (!enable || n <= 1) { return 1; }
    int workers = (int)NSProcessInfo.processInfo.activeProcessorCount;
    if (workers <= 1) { return 1; }
    if (workers > 8) { workers = 8; }
    if (workers > n) { workers = n; }
    return workers;
}

void QCParallelFor(int n, BOOL enable, void (^body)(int start, int end)) {
    int workers = QCWorkerCount(n, enable);
    if (workers == 1) {
        body(0, n);
        return;
    }
    dispatch_apply((size_t)workers, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t w) {
        int start = ((int)w * n) / workers;
        int end = ((int)(w + 1) * n) / workers;
        body(start, end);
    });
}

#pragma mark - 位矩阵

@implementation QCBitMatrix {
    uint8_t *_bits;
    int _width;
    int _height;
}

- (void)dealloc {
    free(_bits);
}

- (instancetype)initWithWidth:(int)width height:(int)height {
    self = [super init];
    if (self) {
        if (width <= 0 || height <= 0) {
            _width = 0; _height = 0; _bits = NULL;
        } else {
            _width = width;
            _height = height;
            _bits = (uint8_t *)calloc((size_t)width * (size_t)height, 1);
            if (!_bits) { _width = 0; _height = 0; }
        }
    }
    return self;
}

- (int)width { return _width; }
- (int)height { return _height; }
- (const uint8_t *)bits { return _bits; }
- (uint8_t *)mutableBits { return _bits; }

- (BOOL)isInX:(int)x y:(int)y {
    return (uint32_t)x < (uint32_t)_width && (uint32_t)y < (uint32_t)_height;
}

- (BOOL)getX:(int)x y:(int)y {
    if ((uint32_t)x >= (uint32_t)_width || (uint32_t)y >= (uint32_t)_height || !_bits) { return NO; }
    return _bits[y * _width + x] != 0;
}

- (void)setVal:(BOOL)black x:(int)x y:(int)y {
    if (!_bits || (uint32_t)x >= (uint32_t)_width || (uint32_t)y >= (uint32_t)_height) { return; }
    _bits[y * _width + x] = black ? 1 : 0;
}

- (void)invertBits {
    if (!_bits) { return; }
    int n = _width * _height;
    for (int i = 0; i < n; i++) { _bits[i] ^= 1; }
}

- (instancetype)clone {
    if (_width <= 0 || _height <= 0 || !_bits) {
        return [[QCBitMatrix alloc] initWithWidth:0 height:0];
    }
    QCBitMatrix *out = [[QCBitMatrix alloc] initWithWidth:_width height:_height];
    memcpy(out->_bits, _bits, (size_t)_width * (size_t)_height);
    return out;
}

- (void)clearRectX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1 {
    if (!_bits || _width <= 0 || _height <= 0) { return; }
    if (x0 < 0) { x0 = 0; }
    if (y0 < 0) { y0 = 0; }
    if (x1 > _width) { x1 = _width; }
    if (y1 > _height) { y1 = _height; }
    if (x1 <= x0 || y1 <= y0) { return; }
    for (int y = y0; y < y1; y++) {
        memset(_bits + y * _width + x0, 0, (size_t)(x1 - x0));
    }
}

- (uint8_t *)rowSliceY:(int)y {
    if (!_bits || y < 0 || y >= _height || _width <= 0) { return NULL; }
    return _bits + y * _width;
}

@end

#pragma mark - 积分图

@implementation QCIntegralImage {
    uint64_t *_sum;
    uint64_t *_sqSum;
    int _width;
    int _height;
}

- (void)dealloc {
    free(_sum);
    free(_sqSum);
}

- (instancetype)initWithGrayImage:(QCGrayImage *)g {
    self = [super init];
    if (!self) { return self; }
    if (!g || g.width <= 0 || g.height <= 0 || !g.pix) { return self; }
    int w = g.width, h = g.height;
    int stride = w + 1;
    size_t n = (size_t)stride * (size_t)(h + 1);
    _sum = (uint64_t *)calloc(n, sizeof(uint64_t));
    _sqSum = (uint64_t *)calloc(n, sizeof(uint64_t));
    if (!_sum || !_sqSum) { free(_sum); free(_sqSum); _sum = NULL; _sqSum = NULL; return self; }
    _width = w; _height = h;
    const uint8_t *pix = g.pix;

    for (int y = 0; y < h; y++) {
        uint64_t rowSum = 0, rowSqSum = 0;
        const uint8_t *srcRow = pix + y * w;
        const uint64_t *prevSum = _sum + y * stride;
        uint64_t *curSum = _sum + (y + 1) * stride;
        const uint64_t *prevSq = _sqSum + y * stride;
        uint64_t *curSq = _sqSum + (y + 1) * stride;
        for (int x = 0; x < w; x++) {
            uint64_t v = srcRow[x];
            rowSum += v;
            rowSqSum += v * v;
            curSum[x + 1] = prevSum[x + 1] + rowSum;
            curSq[x + 1] = prevSq[x + 1] + rowSqSum;
        }
    }
    return self;
}

- (instancetype)initSumOnlyWithGrayImage:(QCGrayImage *)g {
    self = [super init];
    if (!self) { return self; }
    if (!g || g.width <= 0 || g.height <= 0 || !g.pix) { return self; }
    int w = g.width, h = g.height;
    int stride = w + 1;
    _sum = (uint64_t *)calloc((size_t)stride * (size_t)(h + 1), sizeof(uint64_t));
    if (!_sum) { return self; }
    _width = w; _height = h;
    const uint8_t *pix = g.pix;
    for (int y = 0; y < h; y++) {
        uint64_t rowSum = 0;
        const uint8_t *srcRow = pix + y * w;
        const uint64_t *prevSum = _sum + y * stride;
        uint64_t *curSum = _sum + (y + 1) * stride;
        for (int x = 0; x < w; x++) {
            rowSum += srcRow[x];
            curSum[x + 1] = prevSum[x + 1] + rowSum;
        }
    }
    return self;
}

- (int)width { return _width; }
- (int)height { return _height; }
- (const uint64_t *)sum { return _sum; }
- (const uint64_t *)sqSum { return _sqSum; }

/// 钳制矩形到图像范围；非法或空返回 NO。
- (BOOL)clampX0:(int *)x0 y0:(int *)y0 x1:(int *)x1 y1:(int *)y1 {
    if (_width <= 0 || _height <= 0 || !_sum) { return NO; }
    if (*x0 < 0) { *x0 = 0; }
    if (*y0 < 0) { *y0 = 0; }
    if (*x1 > _width) { *x1 = _width; }
    if (*y1 > _height) { *y1 = _height; }
    if (*x1 <= *x0 || *y1 <= *y0) { return NO; }
    return YES;
}

- (uint64_t)rectSumX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1 {
    if (_width <= 0 || _height <= 0 || !_sum) { return 0; }
    if ((uint32_t)x0 <= (uint32_t)x1 && (uint32_t)x1 <= (uint32_t)_width &&
        (uint32_t)y0 <= (uint32_t)y1 && (uint32_t)y1 <= (uint32_t)_height) {
        int stride = _width + 1;
        size_t i11 = (size_t)y1 * (size_t)stride + (size_t)x1;
        if (i11 < (size_t)stride * (size_t)(_height + 1)) {
            return _sum[i11] - _sum[y0 * stride + x1] - _sum[y1 * stride + x0] + _sum[y0 * stride + x0];
        }
        return 0;
    }
    int cx0 = x0, cy0 = y0, cx1 = x1, cy1 = y1;
    if (![self clampX0:&cx0 y0:&cy0 x1:&cx1 y1:&cy1]) { return 0; }
    int stride = _width + 1;
    return _sum[cy1 * stride + cx1] - _sum[cy0 * stride + cx1] - _sum[cy1 * stride + cx0] + _sum[cy0 * stride + cx0];
}

- (void)rectMeanStdX0:(int)x0 y0:(int)y0 x1:(int)x1 y1:(int)y1 mean:(double *)mean std:(double *)std {
    int cx0 = x0, cy0 = y0, cx1 = x1, cy1 = y1;
    if (![self clampX0:&cx0 y0:&cy0 x1:&cx1 y1:&cy1]) {
        if (mean) { *mean = 0.0; }
        if (std) { *std = 0.0; }
        return;
    }
    double area = (double)((cx1 - cx0) * (cy1 - cy0));
    int stride = _width + 1;
    int i00 = cy0 * stride + cx0;
    int i01 = cy0 * stride + cx1;
    int i10 = cy1 * stride + cx0;
    int i11 = cy1 * stride + cx1;
    uint64_t sum = _sum[i11] - _sum[i01] - _sum[i10] + _sum[i00];
    uint64_t sqSum = 0;
    if (_sqSum) {
        sqSum = _sqSum[i11] - _sqSum[i01] - _sqSum[i10] + _sqSum[i00];
    }
    double m = (double)sum / area;
    double variance = (double)sqSum / area - m * m;
    if (variance < 0.0) { variance = 0.0; }
    if (mean) { *mean = m; }
    if (std) { *std = sqrt(variance); }
}

@end

#pragma mark - 游标方向

static void QCDirectionDelta(QCDirection d, int *dx, int *dy) {
    switch (((int)d) & 3) {
        case QCDirRight: *dx = 1; *dy = 0; break;
        case QCDirDown: *dx = 0; *dy = 1; break;
        case QCDirLeft: *dx = -1; *dy = 0; break;
        case QCDirUp: *dx = 0; *dy = -1; break;
        default: *dx = 0; *dy = 0; break;
    }
}

#pragma mark - 浮点游标

QCCursorF QCCursorFMake(QCBitMatrix *bm, double x, double y, double dx, double dy) {
    double length = hypot(dx, dy);
    if (length > 0.0) {
        dx /= length;
        dy /= length;
    } else {
        dx = 0.0; dy = 0.0;
    }
    QCCursorF c;
    c.img = bm;
    c.x = x; c.y = y; c.dx = dx; c.dy = dy;
    return c;
}

BOOL QCCursorFIsIn(QCCursorF c) {
    if (!c.img) { return NO; }
    int ix = (int)floor(c.x);
    int iy = (int)floor(c.y);
    return [c.img isInX:ix y:iy];
}

BOOL QCCursorFIsBlack(QCCursorF c) {
    if (!c.img) { return NO; }
    int ix = (int)floor(c.x);
    int iy = (int)floor(c.y);
    return [c.img getX:ix y:iy];
}

BOOL QCCursorFStep(QCCursorF *c, double n) {
    c->x += n * c->dx;
    c->y += n * c->dy;
    return QCCursorFIsIn(*c);
}

void QCCursorFTurnBack(QCCursorF *c) {
    c->dx = -c->dx;
    c->dy = -c->dy;
}

int QCCursorFStepToEdge(QCCursorF *c, int nth, int maxSteps, BOOL backup) {
    if (!QCCursorFIsIn(*c) || nth <= 0 || maxSteps <= 0 || (c->dx == 0.0 && c->dy == 0.0)) {
        return 0;
    }
    BOOL lastColor = QCCursorFIsBlack(*c);
    int steps = 0;
    while (steps < maxSteps) {
        if (!QCCursorFStep(c, 1.0)) { return 0; }
        steps++;
        BOOL curColor = QCCursorFIsBlack(*c);
        if (curColor != lastColor) {
            nth--;
            if (nth == 0) {
                if (backup) { QCCursorFStep(c, -1.0); }
                return steps;
            }
            lastColor = curColor;
        }
    }
    return 0;
}

BOOL QCCursorFReadSymmetricPattern5(QCCursorF *c, int maxTotal, int out[5]) {
    if (out) { memset(out, 0, sizeof(int) * 5); }
    if (!QCCursorFIsIn(*c) || !QCCursorFIsBlack(*c) || (c->dx == 0.0 && c->dy == 0.0)) {
        return NO;
    }
    int limit = maxTotal;
    if (limit <= 0) { limit = c->img.width + c->img.height; }

    QCCursorF fwd = *c;
    int f2 = QCCursorFStepToEdge(&fwd, 1, limit, NO);
    if (f2 == 0) { return NO; }
    int f3 = QCCursorFStepToEdge(&fwd, 1, limit - f2, NO);
    if (f3 == 0) { return NO; }
    int f4 = QCCursorFStepToEdge(&fwd, 1, limit - f2 - f3, NO);
    if (f4 == 0) { return NO; }

    QCCursorF bwd = *c;
    QCCursorFTurnBack(&bwd);
    int b2 = QCCursorFStepToEdge(&bwd, 1, limit, NO);
    if (b2 == 0) { return NO; }
    int b1 = QCCursorFStepToEdge(&bwd, 1, limit - b2, NO);
    if (b1 == 0) { return NO; }
    int b0 = QCCursorFStepToEdge(&bwd, 1, limit - b2 - b1, NO);
    if (b0 == 0) { return NO; }

    int w2 = f2 + b2 - 1;
    int total = b0 + b1 + w2 + f3 + f4;
    if (maxTotal > 0 && total > maxTotal) { return NO; }
    if (out) {
        out[0] = b0; out[1] = b1; out[2] = w2; out[3] = f3; out[4] = f4;
    }
    return YES;
}

#pragma mark - 整数游标

QCCursorI QCCursorIMake(QCBitMatrix *bm, int x, int y, QCDirection dir) {
    int dx = 0, dy = 0;
    QCDirectionDelta(dir, &dx, &dy);
    QCCursorI c;
    c.img = bm;
    c.x = x; c.y = y; c.dx = dx; c.dy = dy;
    return c;
}

BOOL QCCursorIIsIn(QCCursorI c) {
    return c.img != nil && [c.img isInX:c.x y:c.y];
}

BOOL QCCursorIIsBlack(QCCursorI c) {
    return c.img != nil && [c.img getX:c.x y:c.y];
}

BOOL QCCursorIStep(QCCursorI *c, int n) {
    c->x += n * c->dx;
    c->y += n * c->dy;
    return QCCursorIIsIn(*c);
}

void QCCursorITurnLeft(QCCursorI *c) {
    int dx = c->dx;
    c->dx = c->dy;
    c->dy = -dx;
}

void QCCursorITurnRight(QCCursorI *c) {
    int dx = c->dx;
    c->dx = -c->dy;
    c->dy = dx;
}

void QCCursorITurnBack(QCCursorI *c) {
    c->dx = -c->dx;
    c->dy = -c->dy;
}

static BOOL QCCursorIEdgeAt(QCCursorI c, int ox, int oy) {
    if (!QCCursorIIsIn(c)) { return NO; }
    int nx = c.x + ox, ny = c.y + oy;
    if (![c.img isInX:nx y:ny]) { return NO; }
    return [c.img getX:c.x y:c.y] != [c.img getX:nx y:ny];
}

BOOL QCCursorIEdgeAtFront(QCCursorI c) { return QCCursorIEdgeAt(c, c.dx, c.dy); }
BOOL QCCursorIEdgeAtBack(QCCursorI c) { return QCCursorIEdgeAt(c, -c.dx, -c.dy); }
BOOL QCCursorIEdgeAtLeft(QCCursorI c) { return QCCursorIEdgeAt(c, c.dy, -c.dx); }
BOOL QCCursorIEdgeAtRight(QCCursorI c) { return QCCursorIEdgeAt(c, -c.dy, c.dx); }

static void QCCursorITurn(QCCursorI *c, int dir) {
    if (dir < 0) { QCCursorITurnLeft(c); } else { QCCursorITurnRight(c); }
}

static BOOL QCCursorIEdgeAtSide(QCCursorI c, int dir) {
    return dir < 0 ? QCCursorIEdgeAtLeft(c) : QCCursorIEdgeAtRight(c);
}

static BOOL QCCursorIEdgeAtFrontDiag(QCCursorI c, int dir) {
    if (dir < 0) { return QCCursorIEdgeAt(c, c.dx + c.dy, c.dy - c.dx); }
    return QCCursorIEdgeAt(c, c.dx - c.dy, c.dy + c.dx);
}

BOOL QCCursorIStepAlongEdge(QCCursorI *c, int dir, BOOL straight) {
    if (!QCCursorIIsIn(*c) || dir == 0 || (c->dx == 0 && c->dy == 0)) { return NO; }

    if (!QCCursorIEdgeAtSide(*c, dir)) {
        if (!straight || QCCursorIEdgeAtFront(*c) || !QCCursorIEdgeAtFrontDiag(*c, dir)) {
            QCCursorITurn(c, dir);
        }
    } else if (QCCursorIEdgeAtFront(*c)) {
        QCCursorITurn(c, -dir);
        if (QCCursorIEdgeAtFront(*c)) { QCCursorITurn(c, -dir); }
        if (QCCursorIEdgeAtFront(*c)) { return NO; }
    }

    int nx = c->x + c->dx;
    int ny = c->y + c->dy;
    if (![c->img isInX:nx y:ny]) { return NO; }
    if ([c->img getX:nx y:ny] != [c->img getX:c->x y:c->y]) { return NO; }
    c->x = nx;
    c->y = ny;
    return YES;
}