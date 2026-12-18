//
//  QCSamplerCommon.m
//  QCore
//
//  采样公共基础：模块采样 / 快速校验 / 尺寸估计 / 版本信息读取 / 单应构造 / 边界扫描。
//  由 Go 版 qcore/internal/detector/sampler.go 相应函数等价迁移。
//

#import "QCSamplerCommon.h"

#pragma mark - 模块采样

/// QCSampleModule：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param pt 参数 pt，用于控制当前方法的处理逻辑。
/// @param outConf 输出参数 outConf，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCSampleModule(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, QCPoint pt, uint8_t *outConf) {
    if (bm != nil) {
        if (pt.x < 0 || pt.y < 0) {
            *outConf = 0;
            return NO;
        }
        int ix = (int)pt.x;
        int iy = (int)pt.y;
        int w = bm.width, h = bm.height;
        if (ix >= w || iy >= h) {
            *outConf = 0;
            return NO;
        }
        const uint8_t *bits = bm.bits;
        int row = iy * w;
        BOOL centerOn = bits[row + ix] != 0;

        double fx = pt.x - (double)ix;
        double fy = pt.y - (double)iy;
        if (fx >= 0.25 && fx < 0.75 && fy >= 0.25 && fy < 0.75) {
            *outConf = 210;
            return centerOn;
        }

        int blackW = 0;
        if (centerOn) { blackW = 2; }
        // 左 (-0.25, 0)
        if (fx >= 0.25) {
            if (centerOn) { blackW++; }
        } else if (ix > 0) {
            if (bits[row + ix - 1] != 0) { blackW++; }
        } else if (centerOn) {
            blackW++;
        }
        // 右 (+0.25, 0)
        if (fx < 0.75) {
            if (centerOn) { blackW++; }
        } else if (ix + 1 < w) {
            if (bits[row + ix + 1] != 0) { blackW++; }
        } else if (centerOn) {
            blackW++;
        }
        // 上 (0, -0.25)
        if (fy >= 0.25) {
            if (centerOn) { blackW++; }
        } else if (iy > 0) {
            if (bits[(iy - 1) * w + ix] != 0) { blackW++; }
        } else if (centerOn) {
            blackW++;
        }
        // 下 (0, +0.25)
        if (fy < 0.75) {
            if (centerOn) { blackW++; }
        } else if (iy + 1 < h) {
            if (bits[(iy + 1) * w + ix] != 0) { blackW++; }
        } else if (centerOn) {
            blackW++;
        }

        BOOL bit = blackW >= 3;
        if (blackW == 0 || blackW == 6) {
            *outConf = 210;
            return bit;
        }
        double agree = fabs((double)(2 * blackW - 6));
        double c = 40.0 + agree * 20.0;
        if (gray != nil && gray.width > 0 && gray.height > 0 && integ != nil) {
            double v = [gray sampleBilinearX:pt.x y:pt.y];
            double thresh = QCLocalThresholdAt(gray, integ, pt.x, pt.y, 31);
            double contrast = fabs(thresh - v);
            c = agree * 16.0 + contrast * 4.0;
        }
        if (c > 255.0) { c = 255.0; }
        if (c < 1.0) { c = 1.0; }
        *outConf = (uint8_t)c;
        return bit;
    }

    if (gray != nil && gray.width > 0 && gray.height > 0) {
        if (pt.x < -2 || pt.y < -2 || pt.x > (double)gray.width + 2 || pt.y > (double)gray.height + 2) {
            *outConf = 0;
            return NO;
        }
        double v = (2.0 * [gray sampleBilinearX:pt.x y:pt.y] +
                    [gray sampleBilinearX:pt.x - 0.25 y:pt.y] +
                    [gray sampleBilinearX:pt.x + 0.25 y:pt.y] +
                    [gray sampleBilinearX:pt.x y:pt.y - 0.25] +
                    [gray sampleBilinearX:pt.x y:pt.y + 0.25]) / 6.0;
        double thresh = QCLocalThresholdAt(gray, integ, pt.x, pt.y, 31);
        double diff = thresh - v;
        BOOL bit = diff > 0;
        double c = fabs(diff) * 8.0;
        if (c > 255.0) { c = 255.0; }
        if (c < 1.0) { c = 1.0; }
        *outConf = (uint8_t)c;
        return bit;
    }

    *outConf = 0;
    return NO;
}

/// QCSampleBitFast：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param pt 参数 pt，用于控制当前方法的处理逻辑。
/// @param outBit 输出参数 outBit，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCSampleBitFast(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, QCPoint pt, BOOL *outBit) {
    if (bm != nil) {
        if (pt.x < 0 || pt.y < 0) { return NO; }
        int ix = (int)pt.x;
        int iy = (int)pt.y;
        if (ix >= bm.width || iy >= bm.height) { return NO; }
        *outBit = bm.bits[iy * bm.width + ix] != 0;
        return YES;
    }
    uint8_t conf = 0;
    BOOL b = QCSampleModule(gray, nil, integ, pt, &conf);
    *outBit = b;
    return conf > 0;
}

#pragma mark - 快速网格校验

/// QCQuickValidateGridStats：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
QCGridValidateStats QCQuickValidateGridStats(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                             int dim, QCProjection proj) {
    double d = (double)dim;
    QCGridValidateStats st;
    memset(&st, 0, sizeof(st));

    // 1) 三个定位核心至少 2 个落在图像黑像素上
    int coreHits = 0;
    double cps[3][2] = { {3.5, 3.5}, {d - 3.5, 3.5}, {3.5, d - 3.5} };
    for (int i = 0; i < 3; i++) {
        BOOL b = NO;
        if (QCSampleBitFast(gray, bm, integ, proj(cps[i][0], cps[i][1]), &b) && b) {
            coreHits++;
        }
    }
    st.coreHits = coreHits;
    if (coreHits < 2) { return st; }

    // 2) 第 6 行 / 第 6 列交替定时图案
    int step = 1;
    if (dim > 57) { step = 3; }
    int rowMatch = 0, rowTot = 0, colMatch = 0, colTot = 0;
    for (int k = 8; k <= dim - 9; k += step) {
        BOOL exp = (k & 1) == 0;
        BOOL b = NO;
        if (QCSampleBitFast(gray, bm, integ, proj((double)k + 0.5, 6.5), &b)) {
            rowTot++;
            if (b == exp) { rowMatch++; }
        }
        if (QCSampleBitFast(gray, bm, integ, proj(6.5, (double)k + 0.5), &b)) {
            colTot++;
            if (b == exp) { colMatch++; }
        }
    }
    if (rowTot == 0 && colTot == 0) { return st; }

    double rowRatio = 0.0;
    if (rowTot > 0) { rowRatio = (double)rowMatch / (double)rowTot; }
    double colRatio = 0.0;
    if (colTot > 0) { colRatio = (double)colMatch / (double)colTot; }
    st.rowRatio = rowRatio;
    st.colRatio = colRatio;

    if (dim == 21) {
        if ((rowMatch >= 3 && colMatch >= 3) || rowMatch == rowTot || colMatch == colTot) {
            st.valid = YES;
            return st;
        }
    } else {
        if ((rowRatio >= 0.62 && colRatio >= 0.50) ||
            (colRatio >= 0.62 && rowRatio >= 0.50) ||
            rowRatio >= 0.72 || colRatio >= 0.72) {
            st.valid = YES;
            return st;
        }
    }

    // 3) 定时图案受损时的回退：格式信息 <= 1 位错或版本位匹配
    uint16_t f1 = 0, f2 = 0;
    #define READ_BIT_FN(u, v) ({ BOOL _b = NO; \
        (QCSampleBitFast(gray, bm, integ, proj((double)(u) + 0.5, (double)(v) + 0.5), &_b) && _b) ? (uint16_t)1 : (uint16_t)0; })
    static const int fCoords1[15][2] = {
        {0, 8}, {1, 8}, {2, 8}, {3, 8}, {4, 8}, {5, 8}, {7, 8}, {8, 8},
        {8, 7}, {8, 5}, {8, 4}, {8, 3}, {8, 2}, {8, 1}, {8, 0},
    };
    for (int i = 0; i < 15; i++) {
        f1 = (uint16_t)((f1 << 1) | READ_BIT_FN(fCoords1[i][0], fCoords1[i][1]));
    }
    for (int r = dim - 1; r >= dim - 7; r--) {
        f2 = (uint16_t)((f2 << 1) | READ_BIT_FN(8, r));
    }
    for (int c = dim - 8; c < dim; c++) {
        f2 = (uint16_t)((f2 << 1) | READ_BIT_FN(c, 8));
    }
    #undef READ_BIT_FN

    QCFormatInfo fi;
    if (QCDecodeFormatInformation(f1, f2, &fi)) {
        st.fmtOK = YES;
        st.fmtHD = fi.hammingDist;
        if (fi.hammingDist <= 1 && (rowRatio >= 0.45 || colRatio >= 0.45)) {
            st.valid = YES;
            return st;
        }
    }

    if (dim >= 45) {
        uint32_t vb1 = 0, vb2 = 0;
        #define READ_BIT32(u, v) ({ BOOL _b = NO; \
            (QCSampleBitFast(gray, bm, integ, proj((double)(u) + 0.5, (double)(v) + 0.5), &_b) && _b) ? 1u : 0u; })
        for (int r = 0; r < 6; r++) {
            for (int c = 0; c < 3; c++) {
                if (READ_BIT32(dim - 11 + c, r) != 0) {
                    vb1 |= 1u << (r * 3 + c);
                }
            }
        }
        for (int c = 0; c < 6; c++) {
            for (int r = 0; r < 3; r++) {
                if (READ_BIT32(c, dim - 11 + r) != 0) {
                    vb2 |= 1u << (c * 3 + r);
                }
            }
        }
        #undef READ_BIT32
        int ver = 0;
        if (QCDecodeVersionInformation(vb1, vb2, &ver) && 17 + 4 * ver == dim) {
            st.verMatched = YES;
            st.valid = YES;
            return st;
        }
    }
    return st;
}

/// QCQuickValidateGrid：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCQuickValidateGrid(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, int dim, QCProjection proj) {
    return QCQuickValidateGridStats(gray, bm, integ, dim, proj).valid;
}

#pragma mark - 采样与解码

/// QCSampleAndDecodeValidated：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDecodeResult *QCSampleAndDecodeValidated(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                           int dim, QCProjection proj, QCQuad *outQuad) {
    if (dim < 21 || dim > 177 || (dim - 21) % 4 != 0) { return nil; }

    bool *flatBits = (bool *)calloc((size_t)(dim * dim), sizeof(bool));
    uint8_t *flatConf = (uint8_t *)calloc((size_t)(dim * dim), sizeof(uint8_t));
    for (int r = 0; r < dim; r++) {
        int off = r * dim;
        double v = (double)r + 0.5;
        for (int c = 0; c < dim; c++) {
            QCPoint pt = proj((double)c + 0.5, v);
            flatBits[off + c] = QCSampleModule(gray, bm, integ, pt, &flatConf[off + c]);
        }
    }

    NSError *err = nil;
    QCDecodeResult *res = QCDecodeMatrix(flatBits, flatConf, dim, &err);
    free(flatBits);
    free(flatConf);
    if (err != nil || res == nil) {
        return nil;
    }

    if (outQuad) {
        *outQuad = QCQuadMake(proj(0, 0), proj((double)dim, 0), proj((double)dim, (double)dim), proj(0, (double)dim));
    }
    return res;
}

/// QCSampleAndDecode：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDecodeResult *QCSampleAndDecode(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                  int dim, QCProjection proj, QCQuad *outQuad) {
    return QCSampleAndDecodeWithStats(gray, bm, integ, dim, proj, NULL, outQuad);
}

/// QCSampleAndDecodeWithStats：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outStats 输出参数 outStats，用于接收处理结果。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDecodeResult *QCSampleAndDecodeWithStats(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                           int dim, QCProjection proj, QCGridValidateStats *outStats,
                                           QCQuad *outQuad) {
    QCGridValidateStats st;
    memset(&st, 0, sizeof(st));
    if (dim < 21 || dim > 177 || (dim - 21) % 4 != 0) {
        if (outStats) { *outStats = st; }
        return nil;
    }
    st = QCQuickValidateGridStats(gray, bm, integ, dim, proj);
    if (outStats) { *outStats = st; }
    if (!st.valid) { return nil; }
    return QCSampleAndDecodeValidated(gray, bm, integ, dim, proj, outQuad);
}

#pragma mark - 模块尺寸与候选维度

/// QCEstimateModuleSizeAlongRay：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @param fallbackMS 参数 fallbackMS，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
double QCEstimateModuleSizeAlongRay(QCBitMatrix *bm, QCPoint a, QCPoint b, double fallbackMS) {
    if (bm == nil) { return fallbackMS; }
    QCPoint dir = QCPointNormalize(QCPointSub(b, a));
    if (QCPointLenSq(dir) == 0) { return fallbackMS; }

    QCCursorF cur = QCCursorFMake(bm, a.x, a.y, dir.x, dir.y);
    int maxLen = (int)ceil(fmax(14.0, fallbackMS * 18.0));
    int counts[5];
    if (!QCCursorFReadSymmetricPattern5(&cur, maxLen, counts) || !QCFindPattern(counts, YES)) {
        return fallbackMS;
    }
    int total = counts[0] + counts[1] + counts[2] + counts[3] + counts[4];
    double ms = (2.0 * (double)total - (double)counts[0] - (double)counts[4]) / 12.0;
    if (ms <= 0.5 || (fallbackMS > 0 && (ms < fallbackMS * 0.45 || ms > fallbackMS * 2.1))) {
        return fallbackMS;
    }
    return ms;
}

/// QCSnapDim：二维码检测相关计算。
/// @param raw 参数 raw，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static int QCSnapDim(double raw) {
    int v = (int)round((raw - 17.0) / 4.0);
    if (v < 1) { v = 1; }
    else if (v > 40) { v = 40; }
    return 17 + 4 * v;
}

/// QCGuessCandidateDims：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param outCount 输出结果数量指针。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
int *_Nullable QCGuessCandidateDims(QCBitMatrix *bm, QCFinderPatternSet set, int *outCount) {
    *outCount = 0;
    double dTop = QCDist(set.tl.center, set.tr.center);
    double dLeft = QCDist(set.tl.center, set.bl.center);

    double msTLTop = QCEstimateModuleSizeAlongRay(bm, set.tl.center, set.tr.center, set.tl.moduleSize);
    double msTRTop = QCEstimateModuleSizeAlongRay(bm, set.tr.center, set.tl.center, set.tr.moduleSize);
    double msTop = 0.5 * (msTLTop + msTRTop);

    double msTLLeft = QCEstimateModuleSizeAlongRay(bm, set.tl.center, set.bl.center, set.tl.moduleSize);
    double msBLLeft = QCEstimateModuleSizeAlongRay(bm, set.bl.center, set.tl.center, set.bl.moduleSize);
    double msLeft = 0.5 * (msTLLeft + msBLLeft);

    if (msTop <= 0 || msLeft <= 0) { return NULL; }

    double rawTop = dTop / msTop + 7.0;
    double rawLeft = dLeft / msLeft + 7.0;
    double rawAvg = (rawTop + rawLeft) * 0.5;

    int dimAvg = QCSnapDim(rawAvg);
    int dimTop = QCSnapDim(rawTop);
    int dimLeft = QCSnapDim(rawLeft);

    int *dims = (int *)malloc(8 * sizeof(int));
    int n = 0;
    BOOL seen[178];
    memset(seen, 0, sizeof(seen));
    #define ADD_DIM_(dv) do { \
        int _d = (dv); \
        if (_d >= 21 && _d <= 177 && (_d - 21) % 4 == 0 && !seen[_d]) { \
            seen[_d] = YES; \
            if (n < 8) { dims[n++] = _d; } \
        } \
    } while (0)

    ADD_DIM_(dimAvg);
    if (dimTop != dimLeft) {
        ADD_DIM_(dimTop);
        ADD_DIM_(dimLeft);
        ADD_DIM_(dimAvg - 4);
        ADD_DIM_(dimAvg + 4);
        if (abs(dimTop - dimLeft) >= 4) {
            ADD_DIM_(dimAvg - 8);
            ADD_DIM_(dimAvg + 8);
        }
    } else {
        double mod = fmod(rawAvg - 21.0, 4.0);
        if (mod > 1.0 && mod < 3.0) {
            ADD_DIM_(dimAvg - 4);
            ADD_DIM_(dimAvg + 4);
        }
    }
    #undef ADD_DIM_
    *outCount = n;
    return dims;
}

#pragma mark - 版本信息读取

/// QCReadVersionBits：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param h 高度。
/// @param outVersion 输出参数 outVersion，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCReadVersionBits(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, int dim, QCTransform h,
                       int *outVersion) {
    if (dim < 45) { return NO; }
    uint32_t bits1 = 0, bits2 = 0;
    for (int r = 0; r < 6; r++) {
        for (int c = 0; c < 3; c++) {
            QCPoint pt = QCTransformProject(h, (double)(dim - 11 + c) + 0.5, (double)r + 0.5);
            uint8_t conf = 0;
            BOOL bit = QCSampleModule(gray, bm, integ, pt, &conf);
            if (bit) { bits1 |= 1u << (r * 3 + c); }
        }
    }
    for (int c = 0; c < 6; c++) {
        for (int r = 0; r < 3; r++) {
            QCPoint pt = QCTransformProject(h, (double)c + 0.5, (double)(dim - 11 + r) + 0.5);
            uint8_t conf = 0;
            BOOL bit = QCSampleModule(gray, bm, integ, pt, &conf);
            if (bit) { bits2 |= 1u << (c * 3 + r); }
        }
    }
    return QCDecodeVersionInformation(bits1, bits2, outVersion);
}

/// QCFinderCornerTransform：二维码检测相关计算。
/// @param p 输入点。
/// @param uVec 参数 uVec，用于控制当前方法的处理逻辑。
/// @param vVec 参数 vVec，用于控制当前方法的处理逻辑。
/// @param outH 输出参数 outH，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCFinderCornerTransform(QCConcentricPattern p, QCPoint uVec, QCPoint vVec, QCTransform *outH) {
    if (!p.hasCorners) { return NO; }
    QCPoint uDir = QCPointNormalize(uVec);
    QCPoint vDir = QCPointNormalize(vVec);
    if (QCPointLenSq(uDir) == 0 || QCPointLenSq(vDir) == 0) { return NO; }

    QCPoint tlC = QCPointZero(), trC = QCPointZero(), brC = QCPointZero(), blC = QCPointZero();
    double bestTL = -1e18, bestTR = -1e18, bestBR = -1e18, bestBL = -1e18;
    for (int i = 0; i < 4; i++) {
        QCPoint c = p.corners[i];
        QCPoint d = QCPointSub(c, p.center);
        double du = d.x * uDir.x + d.y * uDir.y;
        double dv = d.x * vDir.x + d.y * vDir.y;
        double s = -du - dv;
        if (s > bestTL) { bestTL = s; tlC = c; }
        s = du - dv;
        if (s > bestTR) { bestTR = s; trC = c; }
        s = du + dv;
        if (s > bestBR) { bestBR = s; brC = c; }
        s = -du + dv;
        if (s > bestBL) { bestBL = s; blC = c; }
    }
    if ((tlC.x == trC.x && tlC.y == trC.y) || (trC.x == brC.x && trC.y == brC.y) ||
        (brC.x == blC.x && brC.y == blC.y) || (blC.x == tlC.x && blC.y == tlC.y)) {
        return NO;
    }
    QCQuad src = QCQuadMake(QCPointMake(0, 0), QCPointMake(7, 0), QCPointMake(7, 7), QCPointMake(0, 7));
    QCQuad dst = QCQuadMake(tlC, trC, brC, blC);
    return QCTransformGeneral(src, dst, outH);
}

/// QCReadVersionBitsFromFinders：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param outVersion 输出参数 outVersion，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCReadVersionBitsFromFinders(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                  QCFinderPatternSet set, int *outVersion) {
    QCPoint uVec = QCPointSub(set.tr.center, set.tl.center);
    QCPoint vVec = QCPointSub(set.bl.center, set.tl.center);
    QCPoint uDir = QCPointNormalize(uVec);
    QCPoint vDir = QCPointNormalize(vVec);
    if (QCPointLenSq(uDir) == 0 || QCPointLenSq(vDir) == 0) { return NO; }

    QCTransform hTR, hBL;
    BOOL okTR = QCFinderCornerTransform(set.tr, uVec, vVec, &hTR);
    BOOL okBL = QCFinderCornerTransform(set.bl, uVec, vVec, &hBL);
    if (okTR || okBL) {
        uint32_t c1 = 0, c2 = 0;
        if (okTR) {
            for (int r = 0; r < 6; r++) {
                for (int c = 0; c < 3; c++) {
                    QCPoint pt = QCTransformProject(hTR, (double)(c - 4) + 0.5, (double)r + 0.5);
                    BOOL b = NO;
                    if (QCSampleBitFast(gray, bm, integ, pt, &b) && b) {
                        c1 |= 1u << (r * 3 + c);
                    }
                }
            }
        }
        if (okBL) {
            for (int c = 0; c < 6; c++) {
                for (int r = 0; r < 3; r++) {
                    QCPoint pt = QCTransformProject(hBL, (double)c + 0.5, (double)(r - 4) + 0.5);
                    BOOL b = NO;
                    if (QCSampleBitFast(gray, bm, integ, pt, &b) && b) {
                        c2 |= 1u << (c * 3 + r);
                    }
                }
            }
        }
        int ver = 0;
        if (QCDecodeVersionInformation(c1, c2, &ver) && ver >= 7) {
            if (outVersion) { *outVersion = ver; }
            return YES;
        }
    }

    double msTRu = QCEstimateModuleSizeAlongRay(bm, set.tr.center, set.tl.center, set.tr.moduleSize);
    double msTRv = QCEstimateModuleSizeAlongRay(bm, set.tr.center,
                                               QCPointAdd(set.tr.center, QCPointMul(vDir, 20)), msTRu);
    double msBLu = QCEstimateModuleSizeAlongRay(bm, set.bl.center,
                                               QCPointAdd(set.bl.center, QCPointMul(uDir, 20)), set.bl.moduleSize);
    double msBLv = QCEstimateModuleSizeAlongRay(bm, set.bl.center, set.tl.center, msBLu);

    uint32_t bits1 = 0, bits2 = 0;
    for (int r = 0; r < 6; r++) {
        for (int c = 0; c < 3; c++) {
            double du = (double)c - 7.0;
            double dv = (double)r - 3.0;
            QCPoint pt = QCPointAdd(QCPointAdd(set.tr.center, QCPointMul(uDir, du * msTRu)),
                                    QCPointMul(vDir, dv * msTRv));
            BOOL bit = NO;
            QCSampleBitFast(gray, bm, integ, pt, &bit);
            if (bit) { bits1 |= 1u << (r * 3 + c); }
        }
    }
    for (int c = 0; c < 6; c++) {
        for (int r = 0; r < 3; r++) {
            double du = (double)c - 3.0;
            double dv = (double)r - 7.0;
            QCPoint pt = QCPointAdd(QCPointAdd(set.bl.center, QCPointMul(uDir, du * msBLu)),
                                    QCPointMul(vDir, dv * msBLv));
            BOOL bit = NO;
            QCSampleBitFast(gray, bm, integ, pt, &bit);
            if (bit) { bits2 |= 1u << (c * 3 + r); }
        }
    }
    return QCDecodeVersionInformation(bits1, bits2, outVersion);
}

#pragma mark - 变换构造

/// QCMakeFinderTransform：二维码检测相关计算。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param tl 参数 tl，用于控制当前方法的处理逻辑。
/// @param tr 参数 tr，用于控制当前方法的处理逻辑。
/// @param br 参数 br，用于控制当前方法的处理逻辑。
/// @param bl 参数 bl，用于控制当前方法的处理逻辑。
/// @param brIsOuterCorner 参数 brIsOuterCorner，用于控制当前方法的处理逻辑。
/// @param outH 输出参数 outH，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCMakeFinderTransform(int dim, QCPoint tl, QCPoint tr, QCPoint br, QCPoint bl, BOOL brIsOuterCorner,
                           QCTransform *outH) {
    double d = (double)dim;
    QCPoint brCoord = QCPointMake(d - 3.5, d - 3.5);
    if (brIsOuterCorner) { brCoord = QCPointMake(d, d); }
    QCQuad src = QCQuadMake(QCPointMake(3.5, 3.5), QCPointMake(d - 3.5, 3.5), brCoord, QCPointMake(3.5, d - 3.5));
    QCQuad dst = QCQuadMake(tl, tr, br, bl);
    return QCTransformGeneral(src, dst, outH);
}

/// QCMakeAlignTransform：二维码检测相关计算。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param tl 参数 tl，用于控制当前方法的处理逻辑。
/// @param tr 参数 tr，用于控制当前方法的处理逻辑。
/// @param brAlign 参数 brAlign，用于控制当前方法的处理逻辑。
/// @param bl 参数 bl，用于控制当前方法的处理逻辑。
/// @param outH 输出参数 outH，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCMakeAlignTransform(int dim, QCPoint tl, QCPoint tr, QCPoint brAlign, QCPoint bl, QCTransform *outH) {
    double d = (double)dim;
    QCQuad src = QCQuadMake(QCPointMake(3.5, 3.5), QCPointMake(d - 3.5, 3.5),
                            QCPointMake(d - 6.5, d - 6.5), QCPointMake(3.5, d - 3.5));
    QCQuad dst = QCQuadMake(tl, tr, brAlign, bl);
    return QCTransformGeneral(src, dst, outH);
}

/// QCInterpolateMissingNode：二维码检测相关计算。
/// @param centers 参数 centers，用于控制当前方法的处理逻辑。
/// @param m 参数 m，用于控制当前方法的处理逻辑。
/// @param apP 参数 apP，用于控制当前方法的处理逻辑。
/// @param valid 参数 valid，用于控制当前方法的处理逻辑。
/// @param r 半径或行索引。
/// @param c 列索引或计数。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCInterpolateMissingNode(const int *centers, int m, const QCPoint *apP, const BOOL *valid,
                              int r, int c, QCPoint *outPoint) {
    // 水平邻居
    int prevC = -1, nextC = -1;
    for (int cc = c - 1; cc >= 0; cc--) {
        if (valid[r * m + cc]) { prevC = cc; break; }
    }
    for (int cc = c + 1; cc < m; cc++) {
        if (valid[r * m + cc]) { nextC = cc; break; }
    }
    if (prevC >= 0 && nextC >= 0) {
        double t = (double)(centers[c] - centers[prevC]) / (double)(centers[nextC] - centers[prevC]);
        *outPoint = QCPointAdd(QCPointMul(apP[r * m + prevC], 1.0 - t), QCPointMul(apP[r * m + nextC], t));
        return YES;
    }

    // 垂直邻居
    int prevR = -1, nextR = -1;
    for (int rr = r - 1; rr >= 0; rr--) {
        if (valid[rr * m + c]) { prevR = rr; break; }
    }
    for (int rr = r + 1; rr < m; rr++) {
        if (valid[rr * m + c]) { nextR = rr; break; }
    }
    if (prevR >= 0 && nextR >= 0) {
        double t = (double)(centers[r] - centers[prevR]) / (double)(centers[nextR] - centers[prevR]);
        *outPoint = QCPointAdd(QCPointMul(apP[prevR * m + c], 1.0 - t), QCPointMul(apP[nextR * m + c], t));
        return YES;
    }

    // 平行四边形补全
    if (r > 0 && c > 0 && valid[(r - 1) * m + c] && valid[r * m + (c - 1)] && valid[(r - 1) * m + (c - 1)]) {
        *outPoint = QCPointSub(QCPointAdd(apP[(r - 1) * m + c], apP[r * m + (c - 1)]), apP[(r - 1) * m + (c - 1)]);
        return YES;
    }
    return NO;
}

#pragma mark - 边界判定与扫描

/// QCIsFinderEdgePoint：二维码检测相关计算。
/// @param u 参数 u，用于控制当前方法的处理逻辑。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @param d 参数 d（几何点、图形或标量输入）。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCIsFinderEdgePoint(double u, double v, double d) {
    const double eps = 0.5;
    if (v <= eps || v >= d - eps) {
        if (v <= eps) {
            return u <= 7.0 || u >= d - 7.0;
        }
        return u <= 7.0;
    }
    if (u <= eps || u >= d - eps) {
        if (u <= eps) {
            return v <= 7.0 || v >= d - 7.0;
        }
        return v <= 7.0;
    }
    return NO;
}

/// QCFindOuterEdgeOffset：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param pNom 参数 pNom，用于控制当前方法的处理逻辑。
/// @param outDir 输出参数 outDir，用于接收处理结果。
/// @param maxSag 边界参数 maxSag。
/// @param ms 参数 ms，用于控制当前方法的处理逻辑。
/// @param outOffset 输出参数 outOffset，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCFindOuterEdgeOffset(QCBitMatrix *bm, QCPoint pNom, QCPoint outDir, double maxSag, double ms,
                           double *outOffset) {
    double step = fmax(0.5, fmin(1.0, ms * 0.3));
    double quietNeed = fmax(2.0, ms * 1.2);

    double lastBlackOff = 0.0;
    BOOL foundBlack = NO;
    double whiteRun = 0.0;

    double startOff = -maxSag * 0.6;
    for (double off = startOff; off <= maxSag; off += step) {
        QCPoint pt = QCPointAdd(pNom, QCPointMul(outDir, off));
        int ix = (int)floor(pt.x);
        int iy = (int)floor(pt.y);
        if (![bm isInX:ix y:iy]) { break; }
        if ([bm getX:ix y:iy]) {
            lastBlackOff = off;
            foundBlack = YES;
            whiteRun = 0;
        } else if (foundBlack) {
            whiteRun += step;
            if (whiteRun >= quietNeed) {
                *outOffset = lastBlackOff + step * 0.5;
                return YES;
            }
        }
    }
    return NO;
}