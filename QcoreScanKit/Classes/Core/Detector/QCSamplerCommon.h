//
//  QCSamplerCommon.h
//  QCore
//
//  采样公共逻辑：单点采样、网格校验、解码、版本信息读取与单应构造。
//

#import "QCSamplerInternal.h"
#import "QCDecoderInternal.h"
#import <math.h>

// 实现区指针空值语义以函数注释中的可为 NULL / 返回 nil 说明为准，避免 header-only 实现区重复标注。
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"

#pragma mark - 模块采样

/// QCSampleModule：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param pt 参数 pt，用于控制当前方法的处理逻辑。
/// @param outConf 输出参数 outConf，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCSampleModule(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, QCPoint pt, uint8_t *outConf) {
    if (!isfinite(pt.x) || !isfinite(pt.y)) {
        *outConf = 0;
        return NO;
    }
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
static inline BOOL QCSampleBitFast(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, QCPoint pt, BOOL *outBit) {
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
static inline QCGridValidateStats QCQuickValidateGridStats(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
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
static inline BOOL QCQuickValidateGrid(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, int dim, QCProjection proj) {
    return QCQuickValidateGridStats(gray, bm, integ, dim, proj).valid;
}

#pragma mark - 采样与解码

/// 采样单个投影模块：模块投影足够大时沿局部模块基向量取 5 点加权投票，
/// 降低斜拍/模糊/污渍边界处单点采样误判；投票分歧越大置信度越低，供 RS 擦除排序使用。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图，用于局部阈值。
/// @param proj 模块坐标到图像坐标的投影。
/// @param c 模块列索引。
/// @param r 模块行索引。
/// @param outLuma 非空时输出模块中心灰度（用于平坦遮挡区域检测）。
/// @param outConf 输出采样置信度 1..255，越界为 0。
/// @return 返回采样位值；完全越界时返回 NO 且 outConf=0。
static inline BOOL QCSampleProjectedModule(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                    QCProjection proj, int c, int r,
                                    double *outLuma, uint8_t *outConf) {
    QCPoint p0 = proj((double)c + 0.5, (double)r + 0.5);
    if (!isfinite(p0.x) || !isfinite(p0.y)) {
        if (outLuma) { *outLuma = 0.0; }
        *outConf = 0;
        return NO;
    }
    if (outLuma) {
        *outLuma = (gray != nil) ? [gray sampleBilinearX:p0.x y:p0.y] : 0.0;
    }
    if (gray == nil) {
        return QCSampleModule(gray, bm, integ, p0, outConf);
    }

    // 用相邻模块中心差分估计局部模块基向量；单应投影在模块网格外仍解析有效。
    QCPoint px = proj((double)c + 1.5, (double)r + 0.5);
    QCPoint py = proj((double)c + 0.5, (double)r + 1.5);
    QCPoint du = QCPointSub(px, p0);
    QCPoint dv = QCPointSub(py, p0);
    double foot = fmax(hypot(du.x, du.y), hypot(dv.x, dv.y));
    if (foot < 2.4) {
        return QCSampleModule(gray, bm, integ, p0, outConf);
    }

    static const double offsets[5][2] = {
        { 0.0, 0.0 }, { 0.22, 0.0 }, { -0.22, 0.0 }, { 0.0, 0.22 }, { 0.0, -0.22 },
    };
    int ones = 0, valid = 0;
    double confSum = 0.0;
    BOOL centerBit = NO;
    for (int i = 0; i < 5; i++) {
        QCPoint pt = QCPointAdd(p0, QCPointAdd(QCPointMul(du, offsets[i][0]), QCPointMul(dv, offsets[i][1])));
        uint8_t cf = 0;
        BOOL bit = QCSampleModule(gray, bm, integ, pt, &cf);
        if (cf == 0) { continue; }
        valid++;
        confSum += (double)cf;
        if (bit) { ones++; }
        if (i == 0) { centerBit = bit; }
    }
    if (valid == 0) {
        *outConf = 0;
        return NO;
    }
    BOOL bit = centerBit;
    if (ones * 2 > valid) {
        bit = YES;
    } else if (ones * 2 < valid) {
        bit = NO;
    }
    int agree = bit ? ones : (valid - ones);
    double ratio = (double)agree / (double)valid;
    double conf = (confSum / (double)valid) * ratio * ratio;
    if (valid < 5) { conf *= 0.75; }
    if (conf > 255.0) { conf = 255.0; }
    if (conf < 1.0) { conf = 1.0; }
    *outConf = (uint8_t)lrint(conf);
    return bit;
}

/// 用给定投影采样完整模块矩阵并填充位、置信度与中心灰度数组。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图，用于局部阈值。
/// @param dim 模块矩阵边长。
/// @param proj 模块坐标到图像坐标的投影。
/// @param bits 输出位矩阵，长度 dim*dim。
/// @param conf 输出置信度矩阵，长度 dim*dim。
/// @param luma 非空时输出模块中心灰度矩阵，长度 dim*dim。
static inline void QCSampleProjectedGrid(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                  int dim, QCProjection proj,
                                  bool *bits, uint8_t *conf, double *luma) {
    for (int r = 0; r < dim; r++) {
        int off = r * dim;
        for (int c = 0; c < dim; c++) {
            bits[off + c] = QCSampleProjectedModule(gray, bm, integ, proj, c, r,
                                                    luma ? &luma[off + c] : NULL, &conf[off + c]);
        }
    }
}

/// 低置信度模块按 3x3 邻域多数翻转，生成供 RS 验证的修复候选矩阵。
/// @param bits 输入位矩阵，长度 dim*dim。
/// @param conf 输入置信度矩阵，长度 dim*dim。
/// @param dim 模块矩阵边长。
/// @param outBits 输出候选位矩阵，长度 dim*dim。
static inline void QCBuildMajorityRepairGrid(const bool *bits, const uint8_t *conf, int dim, bool *outBits) {
    memcpy(outBits, bits, (size_t)(dim * dim) * sizeof(bool));
    for (int r = 1; r < dim - 1; r++) {
        for (int c = 1; c < dim - 1; c++) {
            int idx = r * dim + c;
            if (conf[idx] >= 48) { continue; }
            int ones = 0;
            for (int dy = -1; dy <= 1; dy++) {
                for (int dx = -1; dx <= 1; dx++) {
                    if (dx == 0 && dy == 0) { continue; }
                    if (bits[(r + dy) * dim + (c + dx)]) { ones++; }
                }
            }
            if (ones >= 6) {
                outBits[idx] = YES;
            } else if (ones <= 2) {
                outBits[idx] = NO;
            }
        }
    }
}

/// 计算已采样网格右下角对齐图案的 5x5 匹配得分（0..25）。
/// 用于识别版本估计错误导致的“另一合法码字”误判：错误维度网格通常无法命中对齐图案。
/// @param bits 已采样模块矩阵（行优先，true 表示黑模块）。
/// @param dim 模块矩阵边长。
/// @return 返回 0..25 的匹配点数；版本 1 或参数非法返回 -1。
static inline int QCAlignmentPatternScore(const bool *bits, int dim) {
    if (dim < 25 || bits == NULL) { return -1; }
    int c = dim - 7;
    if (c < 2 || c + 2 >= dim) { return -1; }
    int score = 0;
    for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
            int r = abs(dx) > abs(dy) ? abs(dx) : abs(dy);
            bool expectedDark = (r == 0 || r == 2);
            bool got = bits[(c + dy) * dim + (c + dx)];
            if (got == expectedDark) { score++; }
        }
    }
    return score;
}

/// 计算三个 7x7 定位图案的匹配得分（0..147），用于过滤错误版本或错误尺度网格。
/// @param bits 已采样模块矩阵（行优先，true 表示黑模块）。
/// @param dim 模块矩阵边长。
/// @return 返回 0..147 的匹配点数。
static inline int QCFinderPatternScore(const bool *bits, int dim) {
    if (bits == NULL || dim < 21) { return 0; }
    int centers[3][2] = { {3, 3}, {dim - 4, 3}, {3, dim - 4} };
    int score = 0;
    for (int k = 0; k < 3; k++) {
        int cx = centers[k][0], cy = centers[k][1];
        for (int dy = -3; dy <= 3; dy++) {
            for (int dx = -3; dx <= 3; dx++) {
                int x = cx + dx, y = cy + dy;
                if (x < 0 || x >= dim || y < 0 || y >= dim) { continue; }
                int maxAbs = abs(dx) > abs(dy) ? abs(dx) : abs(dy);
                bool expectedDark = (maxAbs == 3 || maxAbs <= 1);
                bool got = bits[y * dim + x];
                if (got == expectedDark) { score++; }
            }
        }
    }
    return score;
}

/// 校验解码结果与采样网格是否结构一致，抑制错误版本网格或过擦除产生的合法但错误码字。
/// @param res 待校验的解码结果。
/// @param bits 已采样模块矩阵。
/// @param dim 模块矩阵边长。
/// @return 结构可信返回 YES，否则返回 NO。
static inline BOOL QCResultPlausibleOnGrid(QCDecodeResult *res, const bool *bits, int dim) {
    if (res == nil) { return NO; }
    int limit = (dim <= 21) ? 24 : QCClampInt(dim, 24, 48);
    if (res.bitErrors <= limit) { return YES; }
    // 纠错量较大时必须确认采样网格仍命中定位图案/对齐图案，避免错误维度网格经 RS
    // 恰好纠成另一个合法码字而被误认为有效二维码。
    if (QCFinderPatternScore(bits, dim) < 115) { return NO; }
    if (dim < 25) { return YES; }
    return QCAlignmentPatternScore(bits, dim) >= 18;
}

/// 对已采样网格执行主解码与遮挡修复候选解码：先正常解码；失败后把灰度平坦区块
/// 视为可疑遮挡并压低置信度，再尝试低置信度多数修复，全部结果均由 RS 校验。
/// @param gray 预提取的灰度图像。
/// @param bits 位矩阵。
/// @param conf 置信度矩阵。
/// @param luma 模块中心灰度矩阵；可为 NULL。
/// @param dim 模块矩阵边长。
/// @param outAltConf 非空时输出平坦遮挡修正后的置信度数组（长度 dim*dim，调用方 free）。
/// @param outAltConfChanged 输出平坦遮挡修正的模块数。
/// @return 解码成功返回结果对象，失败返回 nil。
static inline QCDecodeResult *QCDecodeSampledGridWithRecovery(QCGrayImage *gray, const bool *bits,
                                                       const uint8_t *conf, const double *luma, int dim,
                                                       uint8_t **outAltConf, int *outAltConfChanged) {
    if (outAltConf) { *outAltConf = NULL; }
    if (outAltConfChanged) { *outAltConfChanged = 0; }
    NSError *err = nil;
    QCDecodeResult *res = QCDecodeMatrix(bits, conf, dim, &err);
    if (res != nil) {
        if (QCResultPlausibleOnGrid(res, bits, dim)) { return res; }
        res = nil;
    }
    if (conf == NULL) { return nil; }

    uint8_t *altConf = (uint8_t *)malloc((size_t)(dim * dim) * sizeof(uint8_t));
    if (!altConf) { return nil; }
    memcpy(altConf, conf, (size_t)(dim * dim) * sizeof(uint8_t));
    int changed = 0;
    if (gray != nil && luma != NULL) {
        // 真实 QR 数据区相邻模块存在黑白跳变；大面积纯色遮挡内部 5x5 灰度范围很小。
        // 仅在常规解码失败后启用，避免影响正常路径的置信度排序。
        int n = dim * dim;
        uint8_t *flatMask = (uint8_t *)calloc((size_t)n, 1);
        if (!flatMask) {
            free(altConf);
            return nil;
        }
        int flatCount = 0;
        for (int r = 0; r < dim; r++) {
            for (int c = 0; c < dim; c++) {
                int r0 = r - 2 < 0 ? 0 : r - 2;
                int r1 = r + 2 >= dim ? dim - 1 : r + 2;
                int c0 = c - 2 < 0 ? 0 : c - 2;
                int c1 = c + 2 >= dim ? dim - 1 : c + 2;
                double lo = luma[r * dim + c], hi = lo;
                for (int rr = r0; rr <= r1; rr++) {
                    for (int cc = c0; cc <= c1; cc++) {
                        double v = luma[rr * dim + cc];
                        if (v < lo) { lo = v; }
                        if (v > hi) { hi = v; }
                    }
                }
                // 平坦遮挡表现为极低极差；强反光洗白区域则整体抬亮且对比被压缩，
                // 表现为接近饱和高亮下的低-中极差，同样应作为可疑遮挡进入擦除候选。
                // 阈值需明显高于普通低对比码（如亮模块 140±噪声），否则会把正常亮模块
                // 误判为反光洗白并触发过度擦除，导致 RS 解出合法但错误的“乱码”码字。
                BOOL isFlat = (hi - lo < 18.0);
                BOOL isWashout = (lo >= 190.0 && (hi - lo) < 95.0);
                if (isFlat || isWashout) {
                    flatMask[r * dim + c] = 1;
                    flatCount++;
                }
            }
        }
        // 外扩 2 个模块，把遮挡边缘的抗锯齿/混合像素以及 5x5 窗口未判为平坦的边界模块
        // 一并纳入擦除候选；否则边界上的错误码字未被标记会导致擦除位置不准确。
        if (flatCount >= 4) {
            uint8_t *dilated = (uint8_t *)calloc((size_t)n, 1);
            if (!dilated) {
                free(flatMask);
                free(altConf);
                return nil;
            }
            for (int r = 0; r < dim; r++) {
                for (int c = 0; c < dim; c++) {
                    if (!flatMask[r * dim + c]) { continue; }
                    int r0 = r - 2 < 0 ? 0 : r - 2;
                    int r1 = r + 2 >= dim ? dim - 1 : r + 2;
                    int c0 = c - 2 < 0 ? 0 : c - 2;
                    int c1 = c + 2 >= dim ? dim - 1 : c + 2;
                    for (int rr = r0; rr <= r1; rr++) {
                        for (int cc = c0; cc <= c1; cc++) {
                            dilated[rr * dim + cc] = 1;
                        }
                    }
                }
            }
            for (int idx = 0; idx < n; idx++) {
                if (dilated[idx] && altConf[idx] > 4) {
                    altConf[idx] = 4;
                    changed++;
                }
            }
            free(dilated);
        }
        free(flatMask);
    }
    if (outAltConf) {
        *outAltConf = altConf;
    }
    if (outAltConfChanged) { *outAltConfChanged = changed; }

    // 只有格式信息仍可信（汉明距离 <= 1）时才启用激进擦除/多数修复，
    // 避免大面积破坏或垃圾图被过度擦除解码成另一个合法 RS 码字造成误识别。
    int fmtHD = QCFormatHammingDistanceForMatrix(bits, dim);
    if (fmtHD > 1) {
        if (!outAltConf) { free(altConf); }
        return nil;
    }

    // 仅当确实存在成片平坦遮挡候选时才发起第二次 RS 解码，避免对噪声图重复耗时。
    if (changed >= 8) {
        res = QCDecodeMatrix(bits, altConf, dim, &err);
        if (res != nil && QCResultPlausibleOnGrid(res, bits, dim)) {
            if (!outAltConf) { free(altConf); }
            return res;
        }
        res = nil;
    }

    bool *repairBits = (bool *)malloc((size_t)(dim * dim) * sizeof(bool));
    if (repairBits) {
        QCBuildMajorityRepairGrid(bits, altConf, dim, repairBits);
        BOOL repairChanged = memcmp(repairBits, bits, (size_t)(dim * dim) * sizeof(bool)) != 0;
        if (repairChanged) {
            res = QCDecodeMatrix(repairBits, altConf, dim, &err);
            if (res != nil && !QCResultPlausibleOnGrid(res, repairBits, dim)) {
                res = nil;
            }
        }
        free(repairBits);
    }
    if (!outAltConf) { free(altConf); }
    return res;
}

/// 采样并解码，可按 maxShifts 启用亚像素网格平移兜底。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图，用于局部阈值。
/// @param dim 模块矩阵边长。
/// @param proj 模块坐标到图像坐标的投影。
/// @param outQuad 输出二维码四角；可为 NULL。
/// @param maxShifts 最大平移重采样次数，0 表示不启用。
/// @return 返回解码结果；失败返回 nil。
static inline QCDecodeResult *QCSampleAndDecodeValidatedImpl(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                                       int dim, QCProjection proj, QCQuad *outQuad, int maxShifts) {
    if (dim < 21 || dim > 177 || (dim - 21) % 4 != 0) { return nil; }

    int n = dim * dim;
    bool *flatBits = (bool *)malloc((size_t)n * sizeof(bool));
    uint8_t *flatConf = (uint8_t *)malloc((size_t)n * sizeof(uint8_t));
    double *flatLuma = (gray != nil) ? (double *)malloc((size_t)n * sizeof(double)) : NULL;
    if (!flatBits || !flatConf || (gray != nil && !flatLuma)) {
        free(flatBits); free(flatConf); free(flatLuma);
        return nil;
    }

    QCSampleProjectedGrid(gray, bm, integ, dim, proj, flatBits, flatConf, flatLuma);
    uint8_t *altConf = NULL;
    int altConfChanged = 0;
    QCDecodeResult *res = QCDecodeSampledGridWithRecovery(gray, flatBits, flatConf, flatLuma, dim,
                                                          &altConf, &altConfChanged);
    if (res != nil) {
        if (outQuad) {
            *outQuad = QCQuadMake(proj(0, 0), proj((double)dim, 0), proj((double)dim, (double)dim), proj(0, (double)dim));
        }
        free(altConf); free(flatBits); free(flatConf); free(flatLuma);
        return res;
    }

    BOOL recoveryFormatTrusted = (QCFormatHammingDistanceForMatrix(flatBits, dim) <= 1);
    // 平移重采样会复用 flatBits/flatConf；若后续需要回到原网格做遮挡修复，
    // 仅在有平坦遮挡候选时备份一次原采样结果，避免复用到最后一次偏移的网格。
    bool *origBits = NULL;
    uint8_t *origConf = NULL;
    if (altConf != NULL) {
        origBits = (bool *)malloc((size_t)n * sizeof(bool));
        origConf = (uint8_t *)malloc((size_t)n * sizeof(uint8_t));
        if (origBits && origConf) {
            memcpy(origBits, flatBits, (size_t)n * sizeof(bool));
            memcpy(origConf, flatConf, (size_t)n * sizeof(uint8_t));
        } else {
            free(origBits); origBits = NULL;
            free(origConf); origConf = NULL;
        }
    }
    // 斜拍网格相位误差兜底：调用方按 Tier 给出平移预算，仅尝试直接 RS 解码。
    static const double shifts[6][2] = {
        { 0.12, 0.0 }, { -0.12, 0.0 }, { 0.0, 0.12 }, { 0.0, -0.12 },
        { 0.15, 0.15 }, { -0.15, -0.15 },
    };
    if (maxShifts > 6) { maxShifts = 6; }
    if (maxShifts < 0) { maxShifts = 0; }

    for (int si = 0; si < maxShifts; si++) {
        double sx = shifts[si][0], sy = shifts[si][1];
        QCProjection shifted = ^QCPoint(double u, double v) {
            return proj(u + sx, v + sy);
        };
        QCSampleProjectedGrid(gray, bm, integ, dim, shifted, flatBits, flatConf, flatLuma);
        NSError *shiftErr = nil;
        res = QCDecodeMatrix(flatBits, flatConf, dim, &shiftErr);
        if (res != nil && !QCResultPlausibleOnGrid(res, flatBits, dim)) {
            res = nil;
        }
        if (res != nil) {
            if (outQuad) {
                *outQuad = QCQuadMake(proj(0, 0), proj((double)dim, 0), proj((double)dim, (double)dim), proj(0, (double)dim));
            }
            break;
        }
    }

    // 所有网格偏移失败后，若存在平坦遮挡候选且格式信息可信，再基于原网格试一次擦除修复。
    if (res == nil && altConf != NULL && altConfChanged >= 8 && recoveryFormatTrusted) {
        if (origBits && origConf) {
            memcpy(flatBits, origBits, (size_t)n * sizeof(bool));
            memcpy(flatConf, origConf, (size_t)n * sizeof(uint8_t));
        }
        bool *repairBits = (bool *)malloc((size_t)n * sizeof(bool));
        NSError *repairErr = nil;
        res = QCDecodeMatrix(flatBits, altConf, dim, &repairErr);
        if (res != nil && !QCResultPlausibleOnGrid(res, flatBits, dim)) {
            res = nil;
        }
        if (res == nil && repairBits) {
            QCBuildMajorityRepairGrid(flatBits, flatConf, dim, repairBits);
            res = QCDecodeMatrix(repairBits, altConf, dim, &repairErr);
            if (res != nil && !QCResultPlausibleOnGrid(res, repairBits, dim)) {
                res = nil;
            }
        }
        free(repairBits);
        if (res != nil && outQuad) {
            *outQuad = QCQuadMake(proj(0, 0), proj((double)dim, 0), proj((double)dim, (double)dim), proj(0, (double)dim));
        }
    }

    free(origBits);
    free(origConf);
    free(altConf);
    free(flatBits);
    free(flatConf);
    free(flatLuma);
    return res;
}

/// QCSampleAndDecodeValidated：二维码检测相关计算（不启用网格平移，保持 Tier 2-4 延迟稳定）。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static inline QCDecodeResult *QCSampleAndDecodeValidated(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                           int dim, QCProjection proj, QCQuad *outQuad) {
    return QCSampleAndDecodeValidatedImpl(gray, bm, integ, dim, proj, outQuad, 0);
}

/// QCSampleAndDecodeWithStatsShifts：校验 + 采样解码，可按 maxShifts 启用平面网格平移兜底。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 积分图，用于局部阈值。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 模块坐标到图像坐标的投影。
/// @param outStats 输出校验统计；可为 NULL。
/// @param outQuad 输出二维码四角；可为 NULL。
/// @param maxShifts 最大亚像素平移重采样次数（0..6）。
/// @return 返回解码结果对象；校验失败或解码失败返回 nil。
static inline QCDecodeResult *QCSampleAndDecodeWithStatsShifts(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                                 int dim, QCProjection proj, QCGridValidateStats *outStats,
                                                 QCQuad *outQuad, int maxShifts) {
    QCGridValidateStats st;
    memset(&st, 0, sizeof(st));
    if (dim < 21 || dim > 177 || (dim - 21) % 4 != 0) {
        if (outStats) { *outStats = st; }
        return nil;
    }
    st = QCQuickValidateGridStats(gray, bm, integ, dim, proj);
    if (outStats) { *outStats = st; }
    if (!st.valid) { return nil; }
    return QCSampleAndDecodeValidatedImpl(gray, bm, integ, dim, proj, outQuad, maxShifts);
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
static inline QCDecodeResult *QCSampleAndDecodeWithStats(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                           int dim, QCProjection proj, QCGridValidateStats *outStats,
                                           QCQuad *outQuad) {
    return QCSampleAndDecodeWithStatsShifts(gray, bm, integ, dim, proj, outStats, outQuad, 0);
}

/// QCSampleAndDecode：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param proj 参数 proj，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static inline QCDecodeResult *QCSampleAndDecode(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                  int dim, QCProjection proj, QCQuad *outQuad) {
    return QCSampleAndDecodeWithStats(gray, bm, integ, dim, proj, NULL, outQuad);
}

#pragma mark - 模块尺寸与候选维度

/// QCEstimateModuleSizeAlongRay：二维码检测相关计算。
/// @param bm 二值位矩阵。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @param fallbackMS 参数 fallbackMS，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static inline double QCEstimateModuleSizeAlongRay(QCBitMatrix *bm, QCPoint a, QCPoint b, double fallbackMS) {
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
static inline int QCSnapDim(double raw) {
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
static inline int *_Nullable QCGuessCandidateDims(QCBitMatrix *bm, QCFinderPatternSet set, int *outCount) {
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
    if (!dims) { return NULL; }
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
static inline BOOL QCReadVersionBits(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ, int dim, QCTransform h,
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
static inline BOOL QCFinderCornerTransform(QCConcentricPattern p, QCPoint uVec, QCPoint vVec, QCTransform *outH) {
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
static inline BOOL QCReadVersionBitsFromFinders(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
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
static inline BOOL QCMakeFinderTransform(int dim, QCPoint tl, QCPoint tr, QCPoint br, QCPoint bl, BOOL brIsOuterCorner,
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
static inline BOOL QCMakeAlignTransform(int dim, QCPoint tl, QCPoint tr, QCPoint brAlign, QCPoint bl, QCTransform *outH) {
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
static inline BOOL QCInterpolateMissingNode(const int *centers, int m, const QCPoint *apP, const BOOL *valid,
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
static inline BOOL QCIsFinderEdgePoint(double u, double v, double d) {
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
static inline BOOL QCFindOuterEdgeOffset(QCBitMatrix *bm, QCPoint pNom, QCPoint outDir, double maxSag, double ms,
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

#pragma clang diagnostic pop
