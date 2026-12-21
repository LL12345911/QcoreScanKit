//
//  QCGeomCurve.m
//  QcoreScanKit
//
//  几何曲线：圆弧、曲线拟合与采样等计算实现。
//

#import "QCGeomCurve.h"
#import <math.h>
#import <stdlib.h>

#pragma mark - 分片单应网格

typedef struct {
    QCTransform hUV;
    QCPoint p00, p10, p01, p11;
    double u0, v0;
    double invDu, invDv;
    BOOL useH;
    BOOL ok;
} QCTileEntry;

@implementation QCBilinearTileGrid {
    int *_apM;
    QCPoint *_apP;
    BOOL *_valid;
    int _m;
    QCTransform _fallback;
    BOOL _fallbackOK;
    QCTileEntry *_tiles;
    uint8_t *_tileLUT;
    int _tileLUTLen;
    int _gridDim;
}

/// 释放对象资源并清理通知监听。
- (void)dealloc {
    free(_apM);
    free(_apP);
    free(_valid);
    free(_tiles);
    free(_tileLUT);
}

/// 使用指定参数初始化对象实例。
/// @param apM 参数 apM，用于控制当前方法的处理逻辑。
/// @param m 参数 m，用于控制当前方法的处理逻辑。
/// @param apP 参数 apP，用于控制当前方法的处理逻辑。
/// @param valid 参数 valid，用于控制当前方法的处理逻辑。
/// @param fallback 参数 fallback，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithModuleCoords:(const int *)apM
                               count:(int)m
                          imagePts:(const QCPoint *)apP
                             valid:(const BOOL *)valid
                          fallback:(QCTransform)fallback {
    self = [super init];
    if (self) {
        _m = m;
        _fallback = fallback;
        _fallbackOK = QCTransformIsValid(fallback);
        if (m > 0 && apM) {
            _apM = (int *)malloc((size_t)m * sizeof(int));
            if (_apM) {
                memcpy(_apM, apM, (size_t)m * sizeof(int));
            } else {
                _m = 0;
            }
        }
        if (_m > 0 && apP) {
            size_t n = (size_t)_m * (size_t)_m;
            _apP = (QCPoint *)malloc(n * sizeof(QCPoint));
            if (_apP) {
                memcpy(_apP, apP, n * sizeof(QCPoint));
                if (valid) {
                    _valid = (BOOL *)malloc(n * sizeof(BOOL));
                    if (_valid) {
                        memcpy(_valid, valid, n * sizeof(BOOL));
                    }
                }
            }
        }
        [self buildCache];
    }
    return self;
}

/// 取网格节点 (row, col) 的图像坐标；无效节点回退到 fallback 投影。
/// @param row 参数 row，用于控制当前方法的处理逻辑。
/// @param col 参数 col，用于控制当前方法的处理逻辑。
/// @param okOut 参数 okOut，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
- (QCPoint)nodePointRow:(int)row col:(int)col ok:(BOOL *)okOut {
    BOOL hasValid = (_valid == NULL) ||
        (row >= 0 && row < _m && col >= 0 && col < _m && _valid[row * _m + col]);
    if (hasValid && row >= 0 && row < _m && col >= 0 && col < _m && _apP != NULL) {
        if (okOut) { *okOut = YES; }
        return _apP[row * _m + col];
    }
    if (_fallbackOK && col >= 0 && col < _m && row >= 0 && row < _m) {
        if (okOut) { *okOut = YES; }
        return QCTransformProject(_fallback, (double)_apM[col], (double)_apM[row]);
    }
    if (okOut) { *okOut = NO; }
    return QCPointZero();
}

/// 求模块坐标 val 所在的分片下标（升序坐标数组，上限 m-2）。
/// @param coords 参数 coords，用于控制当前方法的处理逻辑。
/// @param m 参数 m，用于控制当前方法的处理逻辑。
/// @param val 参数 val，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static int QCGeomFindTileIndex(const int *coords, int m, double val) {
    int ix = 0;
    while (ix + 1 < m - 1 && val >= (double)coords[ix + 1]) {
        ix++;
    }
    return ix;
}

/// 执行 buildCache 对应的业务逻辑。
- (void)buildCache {
    int m = _m;
    if (m < 2 || _apM == NULL || _apP == NULL) { return; }
    int gridDim = m - 1;
    _gridDim = gridDim;
    _tiles = (QCTileEntry *)calloc((size_t)gridDim * (size_t)gridDim, sizeof(QCTileEntry));
    if (!_tiles) { _gridDim = 0; return; }

    for (int iy = 0; iy < gridDim; iy++) {
        double v0 = (double)_apM[iy];
        double v1 = (double)_apM[iy + 1];
        double dv = v1 - v0;
        for (int ix = 0; ix < gridDim; ix++) {
            double u0 = (double)_apM[ix];
            double u1 = (double)_apM[ix + 1];
            double du = u1 - u0;
            int idx = iy * gridDim + ix;
            if (fabs(du) < 1e-12 || fabs(dv) < 1e-12) { continue; }

            BOOL ok00 = NO, ok10 = NO, ok11 = NO, ok01 = NO;
            QCPoint p00 = [self nodePointRow:iy col:ix ok:&ok00];
            QCPoint p10 = [self nodePointRow:iy col:ix + 1 ok:&ok10];
            QCPoint p11 = [self nodePointRow:iy + 1 col:ix + 1 ok:&ok11];
            QCPoint p01 = [self nodePointRow:iy + 1 col:ix ok:&ok01];
            if (!ok00 || !ok10 || !ok11 || !ok01) { continue; }

            double invDu = 1.0 / du;
            double invDv = 1.0 / dv;
            QCTileEntry entry;
            memset(&entry, 0, sizeof(entry));
            entry.p00 = p00;
            entry.p10 = p10;
            entry.p01 = p01;
            entry.p11 = p11;
            entry.u0 = u0;
            entry.v0 = v0;
            entry.invDu = invDu;
            entry.invDv = invDv;
            entry.ok = YES;

            QCTransform tileH = QCTransformSquareToQuadrilateral(p00, p10, p11, p01);
            if (QCTransformIsValid(tileH)) {
                QCTransform aff = {{invDu, 0.0, -u0 * invDu,
                                    0.0, invDv, -v0 * invDv,
                                    0.0, 0.0, 1.0}};
                entry.hUV = QCTransformMul(tileH, aff);
                entry.useH = YES;
            }
            _tiles[idx] = entry;
        }
    }

    if (_apM[0] >= 0 && gridDim <= 255) {
        int maxCoord = _apM[m - 2];
        if (maxCoord >= 0 && maxCoord <= 4096) {
            int lutLen = maxCoord + 1;
            uint8_t *lut = (uint8_t *)malloc((size_t)lutLen);
            if (lut) {
                for (int c = 0; c <= maxCoord; c++) {
                    lut[c] = (uint8_t)QCGeomFindTileIndex(_apM, m, (double)c);
                }
                _tileLUT = lut;
                _tileLUTLen = lutLen;
            }
        }
    }
}

/// 执行 projectUncachedU:v: 对应的业务逻辑。
/// @param u 参数 u，用于控制当前方法的处理逻辑。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
- (QCPoint)projectUncachedU:(double)u v:(double)v {
    int m = _m;
    if (m < 2 || _apP == NULL || _apM == NULL) {
        if (QCTransformIsValid(_fallback)) { return QCTransformProject(_fallback, u, v); }
        return QCPointZero();
    }
    int ix = QCGeomFindTileIndex(_apM, m, u);
    int iy = QCGeomFindTileIndex(_apM, m, v);

    BOOL ok00 = NO, ok10 = NO, ok11 = NO, ok01 = NO;
    QCPoint p00 = [self nodePointRow:iy col:ix ok:&ok00];
    QCPoint p10 = [self nodePointRow:iy col:ix + 1 ok:&ok10];
    QCPoint p11 = [self nodePointRow:iy + 1 col:ix + 1 ok:&ok11];
    QCPoint p01 = [self nodePointRow:iy + 1 col:ix ok:&ok01];
    if (!ok00 || !ok10 || !ok11 || !ok01) {
        if (QCTransformIsValid(_fallback)) { return QCTransformProject(_fallback, u, v); }
        return QCPointZero();
    }

    double u0 = (double)_apM[ix], u1 = (double)_apM[ix + 1];
    double v0 = (double)_apM[iy], v1 = (double)_apM[iy + 1];
    double du = u1 - u0, dv = v1 - v0;
    if (fabs(du) < 1e-12 || fabs(dv) < 1e-12) {
        if (QCTransformIsValid(_fallback)) { return QCTransformProject(_fallback, u, v); }
        return QCPointZero();
    }

    double s = (u - u0) / du;
    double t = (v - v0) / dv;

    QCTransform tileH = QCTransformSquareToQuadrilateral(p00, p10, p11, p01);
    if (QCTransformIsValid(tileH) &&
        fabs(tileH.h[6] * s + tileH.h[7] * t + tileH.h[8]) > 1e-6) {
        return QCTransformProject(tileH, s, t);
    }

    QCPoint top = QCPointAdd(QCPointMul(p00, 1 - s), QCPointMul(p10, s));
    QCPoint bot = QCPointAdd(QCPointMul(p01, 1 - s), QCPointMul(p11, s));
    return QCPointAdd(QCPointMul(top, 1 - t), QCPointMul(bot, t));
}

/// 执行 projectU:v: 对应的业务逻辑。
/// @param u 参数 u，用于控制当前方法的处理逻辑。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
- (QCPoint)projectU:(double)u v:(double)v {
    if (_gridDim <= 0 || _tiles == NULL) {
        return [self projectUncachedU:u v:v];
    }

    int ix, iy;
    if (_tileLUT != NULL && _tileLUTLen > 0) {
        int iu = (int)u;
        if (u < 0) {
            ix = 0;
        } else if (iu >= _tileLUTLen) {
            ix = _gridDim - 1;
        } else {
            ix = (int)_tileLUT[iu];
        }
        int iv = (int)v;
        if (v < 0) {
            iy = 0;
        } else if (iv >= _tileLUTLen) {
            iy = _gridDim - 1;
        } else {
            iy = (int)_tileLUT[iv];
        }
    } else {
        ix = QCGeomFindTileIndex(_apM, _m, u);
        iy = QCGeomFindTileIndex(_apM, _m, v);
    }

    const QCTileEntry *t = &_tiles[iy * _gridDim + ix];
    if (!t->ok) {
        if (_fallbackOK) { return QCTransformProject(_fallback, u, v); }
        return QCPointZero();
    }

    if (t->useH) {
        const double *h = t->hUV.h;
        double den = h[6] * u + h[7] * v + h[8];
        if (fabs(den) > 1e-6) {
            double invDen = 1.0 / den;
            return QCPointMake((h[0] * u + h[1] * v + h[2]) * invDen,
                               (h[3] * u + h[4] * v + h[5]) * invDen);
        }
    }

    double s = (u - t->u0) * t->invDu;
    double tv = (v - t->v0) * t->invDv;
    double topX = t->p00.x + (t->p10.x - t->p00.x) * s;
    double topY = t->p00.y + (t->p10.y - t->p00.y) * s;
    double botX = t->p01.x + (t->p11.x - t->p01.x) * s;
    double botY = t->p01.y + (t->p11.y - t->p01.y) * s;
    return QCPointMake(topX + (botX - topX) * tv,
                       topY + (botY - topY) * tv);
}

@end

#pragma mark - Coons 曲面片

/// 折线按参数 param ∈ [0,1] 线性采样。
/// @param poly 参数 poly，用于控制当前方法的处理逻辑。
/// @param n 元素数量或迭代次数。
/// @param param 参数 param，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
static QCPoint QCSamplePolyline(const QCPoint *poly, int n, double param) {
    if (n <= 0 || poly == NULL) { return QCPointZero(); }
    if (n == 1) { return poly[0]; }
    double f = param * (double)(n - 1);
    int idx = (int)floor(f);
    if (idx < 0) {
        idx = 0;
    } else if (idx > n - 2) {
        idx = n - 2;
    }
    double frac = f - (double)idx;
    QCPoint p0 = poly[idx], p1 = poly[idx + 1];
    return QCPointMake(p0.x + (p1.x - p0.x) * frac,
                       p0.y + (p1.y - p0.y) * frac);
}

/// 角点混合：两条边界折线端点存在时取中点，否则取存在的端点，都不存在返回原点。
/// @param polyA 参数 polyA，用于控制当前方法的处理逻辑。
/// @param nA 参数 nA，用于控制当前方法的处理逻辑。
/// @param endA 参数 endA，用于控制当前方法的处理逻辑。
/// @param polyB 参数 polyB，用于控制当前方法的处理逻辑。
/// @param nB 参数 nB，用于控制当前方法的处理逻辑。
/// @param endB 参数 endB，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
static QCPoint QCBlendCorner(const QCPoint *polyA, int nA, BOOL endA,
                             const QCPoint *polyB, int nB, BOOL endB) {
    BOOL okA = nA > 0 && polyA != NULL;
    BOOL okB = nB > 0 && polyB != NULL;
    QCPoint a = okA ? (endA ? polyA[nA - 1] : polyA[0]) : QCPointZero();
    QCPoint b = okB ? (endB ? polyB[nB - 1] : polyB[0]) : QCPointZero();
    if (okA && okB) { return QCPointMidpoint(a, b); }
    if (okA) { return a; }
    if (okB) { return b; }
    return QCPointZero();
}

@implementation QCCoonsPatchGrid {
    int _dim;
    double _invDim;
    double _lutScale;
    int _lutMax;
    QCPoint *_topLUT;
    QCPoint *_botLUT;
    QCPoint *_leftLUT;
    QCPoint *_rightLUT;
    QCPoint _c00, _c10, _c11, _c01;
}

/// 释放对象资源并清理通知监听。
- (void)dealloc {
    free(_topLUT);
    free(_botLUT);
    free(_leftLUT);
    free(_rightLUT);
}

/// 使用指定参数初始化对象实例。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param top 顶部坐标或上边距。
/// @param topCount 数量参数 topCount。
/// @param bottom 底部坐标或下边距。
/// @param bottomCount 数量参数 bottomCount。
/// @param left 左侧坐标或左边距。
/// @param leftCount 数量参数 leftCount。
/// @param right 右侧坐标或右边距。
/// @param rightCount 数量参数 rightCount。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithDim:(int)dim
                        top:(const QCPoint *)top topCount:(int)topCount
                     bottom:(const QCPoint *)bottom bottomCount:(int)bottomCount
                       left:(const QCPoint *)left leftCount:(int)leftCount
                      right:(const QCPoint *)right rightCount:(int)rightCount {
    self = [super init];
    if (self) {
        _dim = dim;
        _c00 = QCBlendCorner(top, topCount, NO, left, leftCount, NO);
        _c10 = QCBlendCorner(top, topCount, YES, right, rightCount, NO);
        _c11 = QCBlendCorner(bottom, bottomCount, YES, right, rightCount, YES);
        _c01 = QCBlendCorner(bottom, bottomCount, NO, left, leftCount, YES);

        if (dim <= 0) { return self; }

        _invDim = 1.0 / (double)dim;
        int lutSteps = 2 * dim;
        if (lutSteps > 1024) { lutSteps = 1024; }
        int lutN = lutSteps + 1;
        _lutMax = lutSteps - 1;
        _lutScale = (double)lutSteps * _invDim;

        _topLUT = (QCPoint *)malloc((size_t)lutN * sizeof(QCPoint));
        _botLUT = (QCPoint *)malloc((size_t)lutN * sizeof(QCPoint));
        _leftLUT = (QCPoint *)malloc((size_t)lutN * sizeof(QCPoint));
        _rightLUT = (QCPoint *)malloc((size_t)lutN * sizeof(QCPoint));
        if (!_topLUT || !_botLUT || !_leftLUT || !_rightLUT) {
            free(_topLUT); _topLUT = NULL;
            free(_botLUT); _botLUT = NULL;
            free(_leftLUT); _leftLUT = NULL;
            free(_rightLUT); _rightLUT = NULL;
            _dim = 0;
            return self;
        }

        double invSteps = 1.0 / (double)lutSteps;
        for (int i = 0; i <= lutSteps; i++) {
            double param = (double)i * invSteps;
            _topLUT[i] = QCSamplePolyline(top, topCount, param);
            _botLUT[i] = QCSamplePolyline(bottom, bottomCount, param);
            _leftLUT[i] = QCSamplePolyline(left, leftCount, param);
            _rightLUT[i] = QCSamplePolyline(right, rightCount, param);
        }
    }
    return self;
}

/// 执行 projectU:v: 对应的业务逻辑。
/// @param u 参数 u，用于控制当前方法的处理逻辑。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
- (QCPoint)projectU:(double)u v:(double)v {
    if (_dim <= 0) { return QCPointZero(); }
    double s = u * _invDim;
    double t = v * _invDim;

    double fu = u * _lutScale;
    int idxU = (int)fu;
    if (fu < 0) {
        idxU = 0;
    } else if (idxU > _lutMax) {
        idxU = _lutMax;
    }
    double fracU = fu - (double)idxU;

    double fv = v * _lutScale;
    int idxV = (int)fv;
    if (fv < 0) {
        idxV = 0;
    } else if (idxV > _lutMax) {
        idxV = _lutMax;
    }
    double fracV = fv - (double)idxV;

    QCPoint t0 = _topLUT[idxU], t1 = _topLUT[idxU + 1];
    double topX = t0.x + (t1.x - t0.x) * fracU;
    double topY = t0.y + (t1.y - t0.y) * fracU;

    QCPoint b0 = _botLUT[idxU], b1 = _botLUT[idxU + 1];
    double botX = b0.x + (b1.x - b0.x) * fracU;
    double botY = b0.y + (b1.y - b0.y) * fracU;

    QCPoint l0 = _leftLUT[idxV], l1 = _leftLUT[idxV + 1];
    double leftX = l0.x + (l1.x - l0.x) * fracV;
    double leftY = l0.y + (l1.y - l0.y) * fracV;

    QCPoint r0 = _rightLUT[idxV], r1 = _rightLUT[idxV + 1];
    double rightX = r0.x + (r1.x - r0.x) * fracV;
    double rightY = r0.y + (r1.y - r0.y) * fracV;

    double omS = 1.0 - s;
    double omT = 1.0 - t;
    double w00 = omS * omT;
    double w10 = s * omT;
    double w01 = omS * t;
    double w11 = s * t;

    double bilX = _c00.x * w00 + _c10.x * w10 + _c01.x * w01 + _c11.x * w11;
    double bilY = _c00.y * w00 + _c10.y * w10 + _c01.y * w01 + _c11.y * w11;

    return QCPointMake(topX * omT + botX * t + leftX * omS + rightX * s - bilX,
                       topY * omT + botY * t + leftY * omS + rightY * s - bilY);
}

@end

#pragma mark - 径向畸变

@implementation QCRadialTransform {
    double _cx, _cy;
    double _normW, _normH;
    double _invNormW, _invNormH;
    double _k1, _k2;
    double _k1Mul3, _k2Mul5;
}

/// 使用指定参数初始化对象实例。
/// @param cx 中心横坐标。
/// @param cy 中心纵坐标。
/// @param normW 参数 normW，用于控制当前方法的处理逻辑。
/// @param normH 参数 normH，用于控制当前方法的处理逻辑。
/// @param k1 参数 k1，用于控制当前方法的处理逻辑。
/// @param k2 参数 k2，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithCx:(double)cx cy:(double)cy normW:(double)normW normH:(double)normH k1:(double)k1 k2:(double)k2 {
    self = [super init];
    if (self) {
        _cx = cx; _cy = cy;
        _normW = normW; _normH = normH;
        if (normW != 0.0 && normH != 0.0) {
            _invNormW = 1.0 / normW;
            _invNormH = 1.0 / normH;
        }
        _k1 = k1; _k2 = k2;
        _k1Mul3 = 3.0 * k1;
        _k2Mul5 = 5.0 * k2;
    }
    return self;
}

/// 执行 forward: 对应的业务逻辑。
/// @param p 输入点。
/// @return 返回计算结果结构体。
- (QCPoint)forward:(QCPoint)p {
    if (_invNormW == 0.0 || _invNormH == 0.0) { return p; }
    double xn = (p.x - _cx) * _invNormW;
    double yn = (p.y - _cy) * _invNormH;
    double r2 = xn * xn + yn * yn;
    double factor = 1.0 + r2 * (_k1 + _k2 * r2);
    return QCPointMake(_cx + _normW * xn * factor,
                       _cy + _normH * yn * factor);
}

/// 执行 inverse: 对应的业务逻辑。
/// @param src 参数 src，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
- (QCPoint)inverse:(QCPoint)src {
    if (_invNormW == 0.0 || _invNormH == 0.0) { return src; }
    double xd = (src.x - _cx) * _invNormW;
    double yd = (src.y - _cy) * _invNormH;
    double rdSq = xd * xd + yd * yd;
    if (rdSq < 1e-24) { return src; }
    double rd = sqrt(rdSq);

    double r = rd;
    for (int i = 0; i < 8; i++) {
        double r2 = r * r;
        double f = r * (1.0 + r2 * (_k1 + _k2 * r2)) - rd;
        double df = 1.0 + r2 * (_k1Mul3 + _k2Mul5 * r2);
        if (fabs(df) < 1e-12) { break; }
        double delta = f / df;
        r -= delta;
        if (r < 0.0) { r = 0.0; }
        if (fabs(delta) < 1e-12) { break; }
    }

    double scale = r / rd;
    return QCPointMake(_cx + _normW * xd * scale,
                       _cy + _normH * yd * scale);
}

@end

#pragma mark - 柱面变换

@implementation QCCylindricalTransform {
    double _cx, _cy;
    double _radius, _invRadius;
    double _tiltX, _tiltY;
    double _rTiltY;
    double _sinTiltX, _cosTiltX;
    BOOL _hasTiltX;
}

/// 使用指定参数初始化对象实例。
/// @param cx 中心横坐标。
/// @param cy 中心纵坐标。
/// @param radius 参数 radius，用于控制当前方法的处理逻辑。
/// @param tiltX 参数 tiltX，用于控制当前方法的处理逻辑。
/// @param tiltY 参数 tiltY，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithCx:(double)cx cy:(double)cy radius:(double)radius tiltX:(double)tiltX tiltY:(double)tiltY {
    self = [super init];
    if (self) {
        _cx = cx; _cy = cy;
        _radius = radius;
        if (radius > 0.0) { _invRadius = 1.0 / radius; }
        _tiltX = tiltX;
        _tiltY = tiltY;
        _rTiltY = radius * tiltY;
        _hasTiltX = tiltX != 0.0;
        _sinTiltX = 0.0;
        _cosTiltX = 1.0;
        if (_hasTiltX) {
            _sinTiltX = sin(tiltX);
            _cosTiltX = cos(tiltX);
        }
    }
    return self;
}

/// 执行 forward: 对应的业务逻辑。
/// @param p 输入点。
/// @return 返回计算结果结构体。
- (QCPoint)forward:(QCPoint)p {
    if (_radius <= 0.0) { return p; }
    double theta = (p.x - _cx) * _invRadius;
    double sinT = sin(theta), cosT = cos(theta);
    double ux = _radius * sinT;
    double uy = (p.y - _cy) * cosT + _rTiltY * (1.0 - cosT);

    if (_hasTiltX) {
        double rx = ux * _cosTiltX - uy * _sinTiltX;
        double ry = ux * _sinTiltX + uy * _cosTiltX;
        ux = rx; uy = ry;
    }
    return QCPointMake(_cx + ux, _cy + uy);
}

/// 执行 inverse:result: 对应的业务逻辑。
/// @param p 输入点。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
- (BOOL)inverse:(QCPoint)p result:(QCPoint *)outPoint {
    if (_radius <= 0.0) { return NO; }
    double ux = p.x - _cx;
    double uy = p.y - _cy;
    if (_hasTiltX) {
        double rx = ux * _cosTiltX + uy * _sinTiltX;
        double ry = -ux * _sinTiltX + uy * _cosTiltX;
        ux = rx; uy = ry;
    }
    double arg = ux * _invRadius;
    if (fabs(arg) >= 0.999) { return NO; }
    double theta = asin(arg);
    double cosT = sqrt(1.0 - arg * arg);
    double xd = _cx + _radius * theta;
    double yd = _cy + (uy - _rTiltY * (1.0 - cosT)) / cosT;
    if (outPoint) { *outPoint = QCPointMake(xd, yd); }
    return YES;
}

@end

#pragma mark - 正弦波位移

@implementation QCWaveTransform {
    double _ampX, _freqX, _phaseX;
    double _ampY, _freqY, _phaseY;
}

/// 使用指定参数初始化对象实例。
/// @param ampX 参数 ampX，用于控制当前方法的处理逻辑。
/// @param freqX 参数 freqX，用于控制当前方法的处理逻辑。
/// @param phaseX 参数 phaseX，用于控制当前方法的处理逻辑。
/// @param ampY 参数 ampY，用于控制当前方法的处理逻辑。
/// @param freqY 参数 freqY，用于控制当前方法的处理逻辑。
/// @param phaseY 参数 phaseY，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithAmpX:(double)ampX freqX:(double)freqX phaseX:(double)phaseX
                        ampY:(double)ampY freqY:(double)freqY phaseY:(double)phaseY {
    self = [super init];
    if (self) {
        _ampX = ampX; _freqX = freqX; _phaseX = phaseX;
        _ampY = ampY; _freqY = freqY; _phaseY = phaseY;
    }
    return self;
}

/// 执行 forward: 对应的业务逻辑。
/// @param p 输入点。
/// @return 返回计算结果结构体。
- (QCPoint)forward:(QCPoint)p {
    return QCPointMake(p.x + _ampX * sin(_freqX * p.y + _phaseX),
                       p.y + _ampY * sin(_freqY * p.x + _phaseY));
}

/// 执行 inverse: 对应的业务逻辑。
/// @param p 输入点。
/// @return 返回计算结果结构体。
- (QCPoint)inverse:(QCPoint)p {
    if (_ampX == 0.0 && _ampY == 0.0) { return p; }
    if (_ampY == 0.0) {
        return QCPointMake(p.x - _ampX * sin(_freqX * p.y + _phaseX), p.y);
    }
    if (_ampX == 0.0) {
        return QCPointMake(p.x, p.y - _ampY * sin(_freqY * p.x + _phaseY));
    }
    double x = p.x, y = p.y;
    for (int i = 0; i < 32; i++) {
        double nx = p.x - _ampX * sin(_freqX * y + _phaseX);
        double ny = p.y - _ampY * sin(_freqY * nx + _phaseY);
        if (fabs(nx - x) < 1e-10 && fabs(ny - y) < 1e-10) {
            x = nx; y = ny;
            break;
        }
        x = nx; y = ny;
    }
    return QCPointMake(x, y);
}

@end
