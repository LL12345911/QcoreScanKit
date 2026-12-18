//
//  QCSamplerTiled.m
//  QCore
//
//  Tier 2：基于 NxN 对齐图案中心的分片单应（BilinearTileGrid）采样解码。
//  由 Go 版 qcore/internal/detector/sampler.go（SampleTiled / sampleTiledWithAlign）等价迁移。
//

#import "QCSamplerTiled.h"

/// QCSampleTiledInternal：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param brAlign 参数 brAlign，用于控制当前方法的处理逻辑。
/// @param brAlignFound 参数 brAlignFound，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCDecodeResult *QCSampleTiledInternal(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                             QCFinderPatternSet set, int dim, QCTransform baseH,
                                             QCPoint brAlign, BOOL brAlignFound, QCQuad *outQuad) {
    if (dim < 25 || !QCTransformIsValid(baseH)) { return nil; }
    int version = (dim - 17) / 4;
    int m = 0;
    const int *centers = QCAlignmentPatternCenters(version, &m);
    if (centers == NULL || m < 2 || (m == 2 && brAlignFound)) { return nil; }

    double avgMS = (set.tl.moduleSize + set.tr.moduleSize + set.bl.moduleSize) / 3.0;
    double searchR = fmax(4.5, avgMS * 4.2);

    double d = (double)dim;
    QCTransform shiftedFallback;
    QCQuad srcShift = QCQuadMake(QCPointMake(0, 0), QCPointMake(d - 1, 0), QCPointMake(d - 1, d - 1), QCPointMake(0, d - 1));
    QCQuad dstShift = QCQuadMake(QCTransformProject(baseH, 0.5, 0.5), QCTransformProject(baseH, d - 0.5, 0.5),
                                 QCTransformProject(baseH, d - 0.5, d - 0.5), QCTransformProject(baseH, 0.5, d - 0.5));
    if (!QCTransformGeneral(srcShift, dstShift, &shiftedFallback)) {
        shiftedFallback = baseH;
    }

    QCPoint apP[49];
    BOOL valid[49];
    memset(apP, 0, sizeof(apP));
    memset(valid, 0, sizeof(valid));
    #define APP_(r, c) apP[(r) * m + (c)]
    #define VALID_(r, c) valid[(r) * m + (c)]

    QCPoint uVec = QCPointSub(set.tr.center, set.tl.center);
    QCPoint vVec = QCPointSub(set.bl.center, set.tl.center);

    APP_(0, 0) = QCTransformProject(baseH, (double)centers[0] + 0.5, (double)centers[0] + 0.5);
    {
        QCTransform hTL;
        if (QCFinderCornerTransform(set.tl, uVec, vVec, &hTL)) {
            QCPoint pt = QCTransformProject(hTL, 6.5, 6.5);
            if (QCDist(pt, APP_(0, 0)) <= avgMS * 3.0) { APP_(0, 0) = pt; }
        }
    }
    APP_(0, m - 1) = QCTransformProject(baseH, (double)centers[m - 1] + 0.5, (double)centers[0] + 0.5);
    {
        QCTransform hTR;
        if (QCFinderCornerTransform(set.tr, uVec, vVec, &hTR)) {
            QCPoint pt = QCTransformProject(hTR, 0.5, 6.5);
            if (QCDist(pt, APP_(0, m - 1)) <= avgMS * 3.0) { APP_(0, m - 1) = pt; }
        }
    }
    APP_(m - 1, 0) = QCTransformProject(baseH, (double)centers[0] + 0.5, (double)centers[m - 1] + 0.5);
    {
        QCTransform hBL;
        if (QCFinderCornerTransform(set.bl, uVec, vVec, &hBL)) {
            QCPoint pt = QCTransformProject(hBL, 6.5, 0.5);
            if (QCDist(pt, APP_(m - 1, 0)) <= avgMS * 3.0) { APP_(m - 1, 0) = pt; }
        }
    }
    VALID_(0, 0) = YES;
    VALID_(0, m - 1) = YES;
    VALID_(m - 1, 0) = YES;

    int foundCount = 0;
    int searchHits = 0;
    if (brAlignFound) {
        APP_(m - 1, m - 1) = brAlign;
        VALID_(m - 1, m - 1) = YES;
        foundCount++;
    }

    for (int r = 0; r < m; r++) {
        for (int c = 0; c < m; c++) {
            BOOL isFinderCorner = (r == 0 && c == 0) || (r == 0 && c == m - 1) || (r == m - 1 && c == 0);
            if (isFinderCorner || VALID_(r, c)) { continue; }

            QCPoint est = QCTransformProject(baseH, (double)centers[c] + 0.5, (double)centers[r] + 0.5);
            double localR = searchR;
            if (r > 0 && c > 0 && VALID_(r - 1, c) && VALID_(r, c - 1) && VALID_(r - 1, c - 1)) {
                est = QCPointSub(QCPointAdd(APP_(r - 1, c), APP_(r, c - 1)), APP_(r - 1, c - 1));
            } else if (r == 0 && c >= 2 && VALID_(0, c - 1) && VALID_(0, c - 2)) {
                double ratio = (double)(centers[c] - centers[c - 1]) / (double)(centers[c - 1] - centers[c - 2]);
                est = QCPointAdd(APP_(0, c - 1), QCPointMul(QCPointSub(APP_(0, c - 1), APP_(0, c - 2)), ratio));
            } else if (c == 0 && r >= 2 && VALID_(r - 1, 0) && VALID_(r - 2, 0)) {
                double ratio = (double)(centers[r] - centers[r - 1]) / (double)(centers[r - 1] - centers[r - 2]);
                est = QCPointAdd(APP_(r - 1, 0), QCPointMul(QCPointSub(APP_(r - 1, 0), APP_(r - 2, 0)), ratio));
            } else if (r == 0 || c == 0) {
                localR = fmax(5.5, avgMS * 5.5);
            }

            QCPoint pt;
            BOOL ok = QCLocateAlignmentPatternImpl(bm, gray, avgMS, est, localR, &pt);
            if (!ok && r == 0 && centers[m - 1] > centers[0]) {
                double t = (double)(centers[c] - centers[0]) / (double)(centers[m - 1] - centers[0]);
                QCPoint lin = QCPointAdd(QCPointMul(APP_(0, 0), 1.0 - t), QCPointMul(APP_(0, m - 1), t));
                if (QCDist(lin, est) > localR * 0.35) {
                    ok = QCLocateAlignmentPatternImpl(bm, gray, avgMS, lin, localR, &pt);
                }
            } else if (!ok && c == 0 && centers[m - 1] > centers[0]) {
                double t = (double)(centers[r] - centers[0]) / (double)(centers[m - 1] - centers[0]);
                QCPoint lin = QCPointAdd(QCPointMul(APP_(0, 0), 1.0 - t), QCPointMul(APP_(m - 1, 0), t));
                if (QCDist(lin, est) > localR * 0.35) {
                    ok = QCLocateAlignmentPatternImpl(bm, gray, avgMS, lin, localR, &pt);
                }
            }
            if (ok) {
                APP_(r, c) = pt;
                VALID_(r, c) = YES;
                foundCount++;
                searchHits++;
            }
        }
        if (m >= 3 && r == 1 && searchHits == 0) {
            return nil;
        }
    }

    if (foundCount == 0) { return nil; }

    // 补全缺失节点（2 轮）
    for (int pass = 0; pass < 2; pass++) {
        for (int r = 0; r < m; r++) {
            for (int c = 0; c < m; c++) {
                if (VALID_(r, c)) { continue; }
                QCPoint pt;
                if (QCInterpolateMissingNode(centers, m, apP, valid, r, c, &pt)) {
                    APP_(r, c) = pt;
                    VALID_(r, c) = YES;
                }
            }
        }
    }

    QCBilinearTileGrid *grid = [[QCBilinearTileGrid alloc] initWithModuleCoords:centers
                                                                           count:m
                                                                        imagePts:apP
                                                                           valid:valid
                                                                        fallback:shiftedFallback];

    QCTransform tileH[36];
    BOOL tileOK[36];
    memset(tileH, 0, sizeof(tileH));
    memset(tileOK, 0, sizeof(tileOK));
    #define TILE_(r, c) ((r) * (m - 1) + (c))
    for (int r = 0; r < m - 1; r++) {
        for (int c = 0; c < m - 1; c++) {
            if (VALID_(r, c) && VALID_(r, c + 1) && VALID_(r + 1, c + 1) && VALID_(r + 1, c)) {
                QCTransform h = QCTransformSquareToQuadrilateral(APP_(r, c), APP_(r, c + 1),
                                                                 APP_(r + 1, c + 1), APP_(r + 1, c));
                if (QCTransformIsValid(h)) {
                    tileH[TILE_(r, c)] = h;
                    tileOK[TILE_(r, c)] = YES;
                }
            }
        }
    }
    #undef TILE_

    int *centersCopy = (int *)malloc((size_t)m * sizeof(int));
    for (int i = 0; i < m; i++) { centersCopy[i] = centers[i]; }
    QCTransform *tileHPtr = tileH;
    BOOL *tileOKPtr = tileOK;
    int mCopy = m;

    QCProjection fastProj = ^QCPoint(double u, double v) {
        int m = mCopy;
        const QCTransform *th = tileHPtr;
        double um = u - 0.5, vm = v - 0.5;
        int ix = 0;
        while (ix + 1 < m - 1 && um >= (double)centersCopy[ix + 1]) { ix++; }
        int iy = 0;
        while (iy + 1 < m - 1 && vm >= (double)centersCopy[iy + 1]) { iy++; }
        int ti = iy * (m - 1) + ix;
        if (tileOKPtr[ti]) {
            double s = (um - (double)centersCopy[ix]) / (double)(centersCopy[ix + 1] - centersCopy[ix]);
            double t = (vm - (double)centersCopy[iy]) / (double)(centersCopy[iy + 1] - centersCopy[iy]);
            QCTransform h = th[ti];
            if (fabs(h.h[6] * s + h.h[7] * t + h.h[8]) > 1e-6) {
                return QCTransformProject(h, s, t);
            }
        }
        return [grid projectU:um v:vm];
    };

    QCDecodeResult *res = QCSampleAndDecode(gray, bm, integ, dim, fastProj, outQuad);
    free(centersCopy);
    return res;
    #undef APP_
    #undef VALID_
}

/// QCSampleTiled：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDecodeResult *QCSampleTiled(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                              QCFinderPatternSet set, int dim, QCTransform baseH, QCQuad *outQuad) {
    return QCSampleTiledInternal(gray, bm, integ, set, dim, baseH, QCPointZero(), NO, outQuad);
}

/// QCSampleTiledWithAlign：二维码检测相关计算。
/// @param gray 预提取的灰度图像。
/// @param bm 二值位矩阵。
/// @param integ 参数 integ，用于控制当前方法的处理逻辑。
/// @param set 参数 set，用于控制当前方法的处理逻辑。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param baseH 参数 baseH，用于控制当前方法的处理逻辑。
/// @param brAlign 参数 brAlign，用于控制当前方法的处理逻辑。
/// @param brAlignFound 参数 brAlignFound，用于控制当前方法的处理逻辑。
/// @param outQuad 输出参数 outQuad，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDecodeResult *QCSampleTiledWithAlign(QCGrayImage *gray, QCBitMatrix *bm, QCIntegralImage *integ,
                                       QCFinderPatternSet set, int dim, QCTransform baseH, QCPoint brAlign,
                                       BOOL brAlignFound, QCQuad *outQuad) {
    return QCSampleTiledInternal(gray, bm, integ, set, dim, baseH, brAlign, brAlignFound, outQuad);
}