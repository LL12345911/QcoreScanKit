//
//  QCImageProc.m
//  QcoreScanKit
//
//  图像处理与并行计算等基础工具实现。
//

#import "QCImageProc.h"
#import "QCBinarizer.h"
#import "QCFilters.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>
#import <dispatch/dispatch.h>

#pragma mark - 并行辅助

/// QCParallelFor 的线程上下文；body 在调用返回前保持有效。
typedef struct QCParallelForContext {
    void (^body)(int start, int end);
    int n;
    int workers;
} QCParallelForContext;

/// QCWorkerCount：图像处理与特征提取计算。
/// @param n 元素数量或迭代次数。
/// @param enable 布尔开关 enable，控制对应行为是否启用。
/// @return 返回计算结果。
static int QCWorkerCount(int n, BOOL enable) {
    if (!enable || n <= 1) { return 1; }
    int workers = (int)NSProcessInfo.processInfo.activeProcessorCount;
    if (workers <= 1) { return 1; }
    if (workers > 8) { workers = 8; }
    if (workers > n) { workers = n; }
    return workers;
}

/// QCParallelFor 工作线程入口：通过裸指针取回分块闭包，避免 GCD 并发拷贝捕获 Objective-C 对象的 block。
/// @param context 指向 QCParallelForContext 的上下文指针。
/// @param w 当前工作分片下标。
static void QCParallelForWorker(void *context, size_t w) {
    QCParallelForContext *ctx = (QCParallelForContext *)context;
    int start = ((int)w * ctx->n) / ctx->workers;
    int end = ((int)(w + 1) * ctx->n) / ctx->workers;
    ctx->body(start, end);
}

/// QCParallelFor：图像处理与特征提取计算。
/// @param n 元素数量或迭代次数。
/// @param enable 布尔开关 enable，控制对应行为是否启用。
/// @param body 并行任务执行块，接收当前分段的起止索引。
void QCParallelFor(int n, BOOL enable, void (^body)(int start, int end)) {
    int workers = QCWorkerCount(n, enable);
    if (workers == 1) {
        body(0, n);
        return;
    }
    // 先显式拷贝一次 block，再以裸上下文传入 dispatch_apply_f，工作线程只读共享已拷贝的捕获数据。
    void (^bodyCopy)(int, int) = [body copy];
    QCParallelForContext ctx;
    ctx.body = bodyCopy;
    ctx.n = n;
    ctx.workers = workers;
    dispatch_apply_f((size_t)workers, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), &ctx, QCParallelForWorker);
}

#pragma mark - 位矩阵

@implementation QCBitMatrix {
    uint8_t *_bits;
    int _width;
    int _height;
}

/// 释放对象资源并清理通知监听。
- (void)dealloc {
    free(_bits);
}

/// 使用指定参数初始化对象实例。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @return 返回初始化后的对象实例；失败时返回 nil。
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

/// 执行 width 对应的业务逻辑。
/// @return 返回计算结果。
- (int)width { return _width; }
/// 执行 height 对应的业务逻辑。
/// @return 返回计算结果。
- (int)height { return _height; }
/// 执行 bits 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (const uint8_t *)bits { return _bits; }
/// 执行 mutableBits 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (uint8_t *)mutableBits { return _bits; }

/// 判断 isInX:y: 对应条件是否成立。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
- (BOOL)isInX:(int)x y:(int)y {
    return (uint32_t)x < (uint32_t)_width && (uint32_t)y < (uint32_t)_height;
}

/// 执行 getX:y: 对应的业务逻辑。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
- (BOOL)getX:(int)x y:(int)y {
    if ((uint32_t)x >= (uint32_t)_width || (uint32_t)y >= (uint32_t)_height || !_bits) { return NO; }
    return _bits[y * _width + x] != 0;
}

/// 设置 Val:x:y: 对应的属性值并刷新界面。
/// @param black 参数 black，用于控制当前方法的处理逻辑。
/// @param x 横坐标。
/// @param y 纵坐标。
- (void)setVal:(BOOL)black x:(int)x y:(int)y {
    if (!_bits || (uint32_t)x >= (uint32_t)_width || (uint32_t)y >= (uint32_t)_height) { return; }
    _bits[y * _width + x] = black ? 1 : 0;
}

/// 执行 invertBits 对应的业务逻辑。
- (void)invertBits {
    if (!_bits) { return; }
    int n = _width * _height;
    for (int i = 0; i < n; i++) { _bits[i] ^= 1; }
}

/// 执行 clone 对应的业务逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)clone {
    if (_width <= 0 || _height <= 0 || !_bits) {
        return [[QCBitMatrix alloc] initWithWidth:0 height:0];
    }
    QCBitMatrix *out = [[QCBitMatrix alloc] initWithWidth:_width height:_height];
    if (!out->_bits) { return [[QCBitMatrix alloc] initWithWidth:0 height:0]; }
    memcpy(out->_bits, _bits, (size_t)_width * (size_t)_height);
    return out;
}

/// 执行 clearRectX0:y0:x1:y1: 对应的业务逻辑。
/// @param x0 参数 x0，用于控制当前方法的处理逻辑。
/// @param y0 参数 y0，用于控制当前方法的处理逻辑。
/// @param x1 参数 x1，用于控制当前方法的处理逻辑。
/// @param y1 参数 y1，用于控制当前方法的处理逻辑。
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

/// 执行 rowSliceY: 对应的业务逻辑。
/// @param y 纵坐标。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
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

/// 释放对象资源并清理通知监听。
- (void)dealloc {
    free(_sum);
    free(_sqSum);
}

/// 使用指定参数初始化对象实例。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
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

/// 初始化对象实例。
/// @param g 参数 g，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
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

/// 执行 width 对应的业务逻辑。
/// @return 返回计算结果。
- (int)width { return _width; }
/// 执行 height 对应的业务逻辑。
/// @return 返回计算结果。
- (int)height { return _height; }
/// 执行 sum 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (const uint64_t *)sum { return _sum; }
/// 执行 sqSum 对应的业务逻辑。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
- (const uint64_t *)sqSum { return _sqSum; }

/// 钳制矩形到图像范围；非法或空返回 NO。
/// @param x0 参数 x0，用于控制当前方法的处理逻辑。
/// @param y0 参数 y0，用于控制当前方法的处理逻辑。
/// @param x1 参数 x1，用于控制当前方法的处理逻辑。
/// @param y1 参数 y1，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
- (BOOL)clampX0:(int *)x0 y0:(int *)y0 x1:(int *)x1 y1:(int *)y1 {
    if (_width <= 0 || _height <= 0 || !_sum) { return NO; }
    if (*x0 < 0) { *x0 = 0; }
    if (*y0 < 0) { *y0 = 0; }
    if (*x1 > _width) { *x1 = _width; }
    if (*y1 > _height) { *y1 = _height; }
    if (*x1 <= *x0 || *y1 <= *y0) { return NO; }
    return YES;
}

/// 执行 rectSumX0:y0:x1:y1: 对应的业务逻辑。
/// @param x0 参数 x0，用于控制当前方法的处理逻辑。
/// @param y0 参数 y0，用于控制当前方法的处理逻辑。
/// @param x1 参数 x1，用于控制当前方法的处理逻辑。
/// @param y1 参数 y1，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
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

/// 执行 rectMeanStdX0:y0:x1:y1:mean:std: 对应的业务逻辑。
/// @param x0 参数 x0，用于控制当前方法的处理逻辑。
/// @param y0 参数 y0，用于控制当前方法的处理逻辑。
/// @param x1 参数 x1，用于控制当前方法的处理逻辑。
/// @param y1 参数 y1，用于控制当前方法的处理逻辑。
/// @param mean 参数 mean，用于控制当前方法的处理逻辑。
/// @param std 参数 std，用于控制当前方法的处理逻辑。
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

/// QCDirectionDelta：图像处理与特征提取计算。
/// @param d 参数 d（几何点、图形或标量输入）。
/// @param dx 方向向量 X 分量。
/// @param dy 方向向量 Y 分量。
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

/// QCCursorFMake：图像处理与特征提取计算。
/// @param bm 二值位矩阵。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @param dx 方向向量 X 分量。
/// @param dy 方向向量 Y 分量。
/// @return 返回计算结果结构体。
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

/// QCCursorFIsIn：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorFIsIn(QCCursorF c) {
    if (!c.img) { return NO; }
    int ix = (int)floor(c.x);
    int iy = (int)floor(c.y);
    return [c.img isInX:ix y:iy];
}

/// QCCursorFIsBlack：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorFIsBlack(QCCursorF c) {
    if (!c.img) { return NO; }
    int ix = (int)floor(c.x);
    int iy = (int)floor(c.y);
    return [c.img getX:ix y:iy];
}

/// QCCursorFStep：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param n 元素数量或迭代次数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorFStep(QCCursorF *c, double n) {
    c->x += n * c->dx;
    c->y += n * c->dy;
    return QCCursorFIsIn(*c);
}

/// QCCursorFTurnBack：图像处理与特征提取计算。
/// @param c 列索引或计数。
void QCCursorFTurnBack(QCCursorF *c) {
    c->dx = -c->dx;
    c->dy = -c->dy;
}

/// QCCursorFStepToEdge：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param nth 参数 nth，用于控制当前方法的处理逻辑。
/// @param maxSteps 边界参数 maxSteps。
/// @param backup 参数 backup，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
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

/// QCCursorFReadSymmetricPattern5：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param maxTotal 边界参数 maxTotal。
/// @param out 输出结果指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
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

/// QCCursorIMake：图像处理与特征提取计算。
/// @param bm 二值位矩阵。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @param dir 参数 dir，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
QCCursorI QCCursorIMake(QCBitMatrix *bm, int x, int y, QCDirection dir) {
    int dx = 0, dy = 0;
    QCDirectionDelta(dir, &dx, &dy);
    QCCursorI c;
    c.img = bm;
    c.x = x; c.y = y; c.dx = dx; c.dy = dy;
    return c;
}

/// QCCursorIIsIn：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorIIsIn(QCCursorI c) {
    return c.img != nil && [c.img isInX:c.x y:c.y];
}

/// QCCursorIIsBlack：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorIIsBlack(QCCursorI c) {
    return c.img != nil && [c.img getX:c.x y:c.y];
}

/// QCCursorIStep：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param n 元素数量或迭代次数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorIStep(QCCursorI *c, int n) {
    c->x += n * c->dx;
    c->y += n * c->dy;
    return QCCursorIIsIn(*c);
}

/// QCCursorITurnLeft：图像处理与特征提取计算。
/// @param c 列索引或计数。
void QCCursorITurnLeft(QCCursorI *c) {
    int dx = c->dx;
    c->dx = c->dy;
    c->dy = -dx;
}

/// QCCursorITurnRight：图像处理与特征提取计算。
/// @param c 列索引或计数。
void QCCursorITurnRight(QCCursorI *c) {
    int dx = c->dx;
    c->dx = -c->dy;
    c->dy = dx;
}

/// QCCursorITurnBack：图像处理与特征提取计算。
/// @param c 列索引或计数。
void QCCursorITurnBack(QCCursorI *c) {
    c->dx = -c->dx;
    c->dy = -c->dy;
}

/// QCCursorIEdgeAt：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param ox 参数 ox，用于控制当前方法的处理逻辑。
/// @param oy 参数 oy，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static BOOL QCCursorIEdgeAt(QCCursorI c, int ox, int oy) {
    if (!QCCursorIIsIn(c)) { return NO; }
    int nx = c.x + ox, ny = c.y + oy;
    if (![c.img isInX:nx y:ny]) { return NO; }
    return [c.img getX:c.x y:c.y] != [c.img getX:nx y:ny];
}

/// QCCursorIEdgeAtFront：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorIEdgeAtFront(QCCursorI c) { return QCCursorIEdgeAt(c, c.dx, c.dy); }
/// QCCursorIEdgeAtBack：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorIEdgeAtBack(QCCursorI c) { return QCCursorIEdgeAt(c, -c.dx, -c.dy); }
/// QCCursorIEdgeAtLeft：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorIEdgeAtLeft(QCCursorI c) { return QCCursorIEdgeAt(c, c.dy, -c.dx); }
/// QCCursorIEdgeAtRight：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCCursorIEdgeAtRight(QCCursorI c) { return QCCursorIEdgeAt(c, -c.dy, c.dx); }

/// QCCursorITurn：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param dir 参数 dir，用于控制当前方法的处理逻辑。
static void QCCursorITurn(QCCursorI *c, int dir) {
    if (dir < 0) { QCCursorITurnLeft(c); } else { QCCursorITurnRight(c); }
}

/// QCCursorIEdgeAtSide：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param dir 参数 dir，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static BOOL QCCursorIEdgeAtSide(QCCursorI c, int dir) {
    return dir < 0 ? QCCursorIEdgeAtLeft(c) : QCCursorIEdgeAtRight(c);
}

/// QCCursorIEdgeAtFrontDiag：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param dir 参数 dir，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static BOOL QCCursorIEdgeAtFrontDiag(QCCursorI c, int dir) {
    if (dir < 0) { return QCCursorIEdgeAt(c, c.dx + c.dy, c.dy - c.dx); }
    return QCCursorIEdgeAt(c, c.dx - c.dy, c.dy + c.dx);
}

/// QCCursorIStepAlongEdge：图像处理与特征提取计算。
/// @param c 列索引或计数。
/// @param dir 参数 dir，用于控制当前方法的处理逻辑。
/// @param straight 参数 straight，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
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
