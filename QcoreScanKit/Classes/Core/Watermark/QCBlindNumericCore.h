//
//  QCBlindNumericCore.h
//  QcoreScanKit
//
//  DCT / SVD 数值内核与下采样鲁棒嵌入辅助算法的单一 C 实现：
//  - Objective-C 端 QCBlindWatermark.m 直接复用本头文件（header-only static inline）；
//  - Python 端通过 C-API 扩展 qcore_watermark._numeric_c 桥接同一份源码。
//  所有循环顺序与浮点运算顺序固定，禁止用 vDSP/LAPACK/FMA 替换，保证跨端数值一致。
//

#ifndef QCBlindNumericCore_h
#define QCBlindNumericCore_h

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>

// 禁止 FMA 收缩：共享内核必须与 Python/ObjC 既有浮点舍入逐位一致（盲水印位流强耦合）。
#if defined(__clang__)
#pragma clang fp contract(off)
#endif

#define QCBLIND_CORE_JACOBI_MAX_SWEEPS 20

/// 初始化 4×4 DCT-II 正交基矩阵（与 QCBlindInitDCT / Python dct_basis_4 使用同一公式与常量）。
static inline void QCBlindCoreInitDCTBasis(double basis[4][4]) {
    const double pi = 3.14159265358979323846;
    for (int u = 0; u < 4; u++) {
        double alpha = (u == 0) ? 0.5 : sqrt(0.5);
        for (int x = 0; x < 4; x++) {
            basis[u][x] = alpha * cos(pi * (2.0 * x + 1.0) * u / 8.0);
        }
    }
}

/// 对 4×4 矩阵做正交 DCT-II：coef = C * block * C^T。
static inline void QCBlindCoreDCTForward(const double basis[4][4],
                                         const double block[4][4],
                                         double coef[4][4]) {
    double tmp[4][4];
    for (int y = 0; y < 4; y++) {
        for (int u = 0; u < 4; u++) {
            double sum = 0.0;
            for (int x = 0; x < 4; x++) {
                sum += basis[u][x] * block[y][x];
            }
            tmp[y][u] = sum;
        }
    }
    for (int v = 0; v < 4; v++) {
        for (int u = 0; u < 4; u++) {
            double sum = 0.0;
            for (int y = 0; y < 4; y++) {
                sum += basis[v][y] * tmp[y][u];
            }
            coef[v][u] = sum;
        }
    }
}

/// 对 4×4 频域系数做逆 DCT：block = C^T * coef * C。
static inline void QCBlindCoreDCTInverse(const double basis[4][4],
                                         const double coef[4][4],
                                         double block[4][4]) {
    double tmp[4][4];
    for (int y = 0; y < 4; y++) {
        for (int u = 0; u < 4; u++) {
            double sum = 0.0;
            for (int v = 0; v < 4; v++) {
                sum += basis[v][y] * coef[v][u];
            }
            tmp[y][u] = sum;
        }
    }
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            double sum = 0.0;
            for (int u = 0; u < 4; u++) {
                sum += tmp[y][u] * basis[u][x];
            }
            block[y][x] = sum;
        }
    }
}

/// 计算 4 维向量的点积。
static inline double QCBlindCoreDot4(const double a[4], const double b[4]) {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
}

/// 计算 4 维向量范数。
static inline double QCBlindCoreNorm4(const double v[4]) {
    return sqrt(QCBlindCoreDot4(v, v));
}

/// 从标准基中选出与已有基向量正交的一个单位向量，用于补全秩亏矩阵的 U 列。
static inline int QCBlindCoreFindOrthonormalColumn(const double existing[4][4],
                                                    int existingCount,
                                                    double out[4]) {
    for (int axis = 0; axis < 4; axis++) {
        double vec[4] = {0.0, 0.0, 0.0, 0.0};
        vec[axis] = 1.0;
        for (int k = 0; k < existingCount; k++) {
            double proj = 0.0;
            for (int r = 0; r < 4; r++) {
                proj += existing[r][k] * vec[r];
            }
            for (int r = 0; r < 4; r++) {
                vec[r] -= proj * existing[r][k];
            }
        }
        double norm = QCBlindCoreNorm4(vec);
        if (norm > 0.25) {
            for (int r = 0; r < 4; r++) {
                out[r] = vec[r] / norm;
            }
            return 1;
        }
    }
    return 0;
}

/// 对 4×4 矩阵做单边 Jacobi SVD：A = U * diag(sigma) * V^T，奇异值降序。
static inline void QCBlindCoreSVD(const double input[4][4],
                                  double outU[4][4],
                                  double outSigma[4],
                                  double outV[4][4]) {
    double b[4][4];
    double v[4][4];
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            b[r][c] = input[r][c];
            v[r][c] = (r == c) ? 1.0 : 0.0;
        }
    }

    for (int sweep = 0; sweep < QCBLIND_CORE_JACOBI_MAX_SWEEPS; sweep++) {
        double off = 0.0;
        for (int p = 0; p < 4; p++) {
            for (int q = p + 1; q < 4; q++) {
                double colP[4];
                double colQ[4];
                for (int r = 0; r < 4; r++) {
                    colP[r] = b[r][p];
                    colQ[r] = b[r][q];
                }
                double alpha = QCBlindCoreDot4(colP, colP);
                double beta = QCBlindCoreDot4(colQ, colQ);
                double gamma = QCBlindCoreDot4(colP, colQ);
                double denom = sqrt(alpha * beta);
                if (denom <= 1e-18) {
                    continue;
                }
                double ratio = fabs(gamma) / denom;
                off += ratio * ratio;
                if (ratio <= 1e-15) {
                    continue;
                }
                double zeta = (beta - alpha) / (2.0 * gamma);
                double t = (zeta >= 0.0 ? 1.0 : -1.0) / (fabs(zeta) + sqrt(1.0 + zeta * zeta));
                double c = 1.0 / sqrt(1.0 + t * t);
                double s = c * t;
                for (int r = 0; r < 4; r++) {
                    double bp = b[r][p];
                    double bq = b[r][q];
                    double vp = v[r][p];
                    double vq = v[r][q];
                    b[r][p] = c * bp - s * bq;
                    b[r][q] = s * bp + c * bq;
                    v[r][p] = c * vp - s * vq;
                    v[r][q] = s * vp + c * vq;
                }
            }
        }
        if (off <= 1e-24) {
            break;
        }
    }

    double norms[4];
    for (int j = 0; j < 4; j++) {
        double col[4];
        for (int r = 0; r < 4; r++) {
            col[r] = b[r][j];
        }
        norms[j] = QCBlindCoreNorm4(col);
    }
    int order[4] = {0, 1, 2, 3};
    for (int i = 0; i < 4; i++) {
        for (int j = i + 1; j < 4; j++) {
            if (norms[order[j]] > norms[order[i]]) {
                int tmp = order[i];
                order[i] = order[j];
                order[j] = tmp;
            }
        }
    }

    double u[4][4];
    memset(u, 0, sizeof(u));
    for (int k = 0; k < 4; k++) {
        int src = order[k];
        outSigma[k] = norms[src];
        for (int r = 0; r < 4; r++) {
            outV[r][k] = v[r][src];
        }
        if (norms[src] > 1e-10) {
            for (int r = 0; r < 4; r++) {
                u[r][k] = b[r][src] / norms[src];
            }
        } else {
            double extra[4] = {0.0, 0.0, 0.0, 0.0};
            if (QCBlindCoreFindOrthonormalColumn(u, k, extra)) {
                for (int r = 0; r < 4; r++) {
                    u[r][k] = extra[r];
                }
            } else {
                u[k][k] = 1.0;
            }
        }
    }
    memcpy(outU, u, sizeof(u));
}

/// 仅计算 4×4 矩阵奇异值，算法与 QCBlindCoreSVD 的单边 Jacobi 完全一致但不维护 V/U。
static inline void QCBlindCoreSingularValues4x4(const double input[4][4],
                                                double outSigma[4]) {
    double b[4][4];
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            b[r][c] = input[r][c];
        }
    }

    for (int sweep = 0; sweep < QCBLIND_CORE_JACOBI_MAX_SWEEPS; sweep++) {
        double off = 0.0;
        for (int p = 0; p < 4; p++) {
            for (int q = p + 1; q < 4; q++) {
                double colP[4];
                double colQ[4];
                for (int r = 0; r < 4; r++) {
                    colP[r] = b[r][p];
                    colQ[r] = b[r][q];
                }
                double alpha = QCBlindCoreDot4(colP, colP);
                double beta = QCBlindCoreDot4(colQ, colQ);
                double gamma = QCBlindCoreDot4(colP, colQ);
                double denom = sqrt(alpha * beta);
                if (denom <= 1e-18) {
                    continue;
                }
                double ratio = fabs(gamma) / denom;
                off += ratio * ratio;
                if (ratio <= 1e-15) {
                    continue;
                }
                double zeta = (beta - alpha) / (2.0 * gamma);
                double t = (zeta >= 0.0 ? 1.0 : -1.0) / (fabs(zeta) + sqrt(1.0 + zeta * zeta));
                double c = 1.0 / sqrt(1.0 + t * t);
                double s = c * t;
                for (int r = 0; r < 4; r++) {
                    double bp = b[r][p];
                    double bq = b[r][q];
                    b[r][p] = c * bp - s * bq;
                    b[r][q] = s * bp + c * bq;
                }
            }
        }
        if (off <= 1e-24) {
            break;
        }
    }

    double norms[4];
    for (int j = 0; j < 4; j++) {
        double col[4];
        for (int r = 0; r < 4; r++) {
            col[r] = b[r][j];
        }
        norms[j] = QCBlindCoreNorm4(col);
    }
    int order[4] = {0, 1, 2, 3};
    for (int i = 0; i < 4; i++) {
        for (int j = i + 1; j < 4; j++) {
            if (norms[order[j]] > norms[order[i]]) {
                int tmp = order[i];
                order[i] = order[j];
                order[j] = tmp;
            }
        }
    }
    for (int k = 0; k < 4; k++) {
        outSigma[k] = norms[order[k]];
    }
}

/* 下采样鲁棒嵌入（downscaleRobust）共享像素辅助 */

/// downscaleRobust 常量：基准对比度压缩比例、极端亮度占比阈值、高对比样本幅度增益。
#define QCBLIND_CORE_DOWNSCALE_CONTRAST_SCALE 0.9
#define QCBLIND_CORE_DOWNSCALE_EXTREME_FRACTION 0.5
#define QCBLIND_CORE_DOWNSCALE_AMPLIFY 1.7

/// 对单个 RGB 通道做对比度压缩（v' = round(128 + (v - 128) * 0.9)）。
static inline uint8_t QCBlindCoreCompressDownscaleChannel(uint8_t value) {
    double v = 128.0 + ((double)value - 128.0) * QCBLIND_CORE_DOWNSCALE_CONTRAST_SCALE;
    double rounded = floor(v + 0.5);
    if (rounded <= 0.0) {
        return 0;
    }
    if (rounded >= 255.0) {
        return 255;
    }
    return (uint8_t)rounded;
}

/// 生成 downscaleRobust 基准图：RGB 做 0.9 对比度压缩、alpha 原样保留；
/// 同时输出压缩后 RGB 中任一通道 <16 或 >239 的像素占比（决定高对比样本幅度增益）。
static inline void QCBlindCorePrepareDownscaleBaseRGB(const uint8_t *srcRGBA,
                                                      uint8_t *dstRGBA,
                                                      int width,
                                                      int height,
                                                      double *outExtremeFraction) {
    size_t pixels = (size_t)width * (size_t)height;
    size_t extreme = 0;
    for (size_t i = 0; i < pixels; i++) {
        const uint8_t *s = srcRGBA + i * 4;
        uint8_t *d = dstRGBA + i * 4;
        uint8_t r = QCBlindCoreCompressDownscaleChannel(s[0]);
        uint8_t g = QCBlindCoreCompressDownscaleChannel(s[1]);
        uint8_t b = QCBlindCoreCompressDownscaleChannel(s[2]);
        d[0] = r;
        d[1] = g;
        d[2] = b;
        d[3] = s[3];
        if (r < 16 || r > 239 || g < 16 || g > 239 || b < 16 || b > 239) {
            extreme++;
        }
    }
    if (outExtremeFraction) {
        *outExtremeFraction = pixels > 0 ? (double)extreme / (double)pixels : 0.0;
    }
}

/// 2×2 盒式下采样（floor(平均 + 0.5)），取左上 floor(w/2)×floor(h/2) 像素，alpha 同样平均。
static inline void QCBlindCoreHalfBoxRGBA(const uint8_t *src,
                                          int width,
                                          int height,
                                          uint8_t *dst) {
    int halfW = width / 2;
    int halfH = height / 2;
    for (int y = 0; y < halfH; y++) {
        for (int x = 0; x < halfW; x++) {
            const uint8_t *p00 = src + ((size_t)(2 * y) * (size_t)width + (size_t)(2 * x)) * 4;
            const uint8_t *p01 = p00 + 4;
            const uint8_t *p10 = p00 + (size_t)width * 4;
            const uint8_t *p11 = p10 + 4;
            uint8_t *d = dst + ((size_t)y * (size_t)halfW + (size_t)x) * 4;
            for (int c = 0; c < 4; c++) {
                double avg = ((double)p00[c] + (double)p01[c] + (double)p10[c] + (double)p11[c]) / 4.0;
                double rounded = floor(avg + 0.5);
                if (rounded <= 0.0) {
                    rounded = 0.0;
                } else if (rounded >= 255.0) {
                    rounded = 255.0;
                }
                d[c] = (uint8_t)rounded;
            }
        }
    }
}

/// 将半分辨率 (hw×hh) float64 delta 以像素中心对齐双线性上采样到 2hw×2hh。
static inline void QCBlindCoreUpsampleBilinearDelta(const double *src,
                                                    int halfWidth,
                                                    int halfHeight,
                                                    double *dst,
                                                    int dstWidth) {
    int width = halfWidth * 2;
    int height = halfHeight * 2;
    double *tmp = (double *)malloc((size_t)width * (size_t)height * 4 * sizeof(double));
    if (!tmp) {
        return;
    }
    for (int dy = 0; dy < height; dy++) {
        double sy = ((double)dy + 0.5) / 2.0 - 0.5;
        int y0 = (int)floor(sy);
        double ty = sy - (double)y0;
        int y1 = y0 + 1;
        if (y0 < 0) {
            y0 = 0;
        }
        if (y0 >= halfHeight) {
            y0 = halfHeight - 1;
        }
        if (y1 < 0) {
            y1 = 0;
        }
        if (y1 >= halfHeight) {
            y1 = halfHeight - 1;
        }
        double wy0 = 1.0 - ty;
        for (int x = 0; x < halfWidth; x++) {
            const double *r0 = src + ((size_t)y0 * (size_t)halfWidth + (size_t)x) * 4;
            const double *r1 = src + ((size_t)y1 * (size_t)halfWidth + (size_t)x) * 4;
            double *out = tmp + ((size_t)dy * (size_t)width + (size_t)x) * 4;
            for (int c = 0; c < 4; c++) {
                out[c] = r0[c] * wy0 + r1[c] * ty;
            }
        }
    }
    for (int dy = 0; dy < height; dy++) {
        const double *row = tmp + (size_t)dy * (size_t)width * 4;
        for (int dx = 0; dx < width; dx++) {
            double sx = ((double)dx + 0.5) / 2.0 - 0.5;
            int x0 = (int)floor(sx);
            double tx = sx - (double)x0;
            int x1 = x0 + 1;
            if (x0 < 0) {
                x0 = 0;
            }
            if (x0 >= halfWidth) {
                x0 = halfWidth - 1;
            }
            if (x1 < 0) {
                x1 = 0;
            }
            if (x1 >= halfWidth) {
                x1 = halfWidth - 1;
            }
            double wx0 = 1.0 - tx;
            const double *p0 = row + (size_t)x0 * 4;
            const double *p1 = row + (size_t)x1 * 4;
            double *out = dst + ((size_t)dy * (size_t)dstWidth + (size_t)dx) * 4;
            for (int c = 0; c < 4; c++) {
                out[c] = p0[c] * wx0 + p1[c] * tx;
            }
        }
    }
    free(tmp);
}

/// 合成 downscaleRobust 输出：out = round(clamp(base + bilinear2(amp * (halfEmbedded - halfBase))))。
static inline void QCBlindCoreComposeDownscaleRobust(const uint8_t *baseFullRGBA,
                                                     const uint8_t *halfBaseRGBA,
                                                     const uint8_t *halfEmbeddedRGBA,
                                                     int width,
                                                     int height,
                                                     double amplitude,
                                                     uint8_t *outRGBA) {
    int halfWidth = width / 2;
    int halfHeight = height / 2;
    size_t halfCount = (size_t)halfWidth * (size_t)halfHeight * 4;
    double *delta = (double *)malloc(halfCount * sizeof(double));
    // calloc：宽高为奇数时 2× 上采样只覆盖前 (width/2*2, height/2*2) 区域，其余边缘保持 0 偏移。
    double *deltaUp = (double *)calloc((size_t)width * (size_t)height * 4, sizeof(double));
    if (!delta || !deltaUp) {
        free(delta);
        free(deltaUp);
        return;
    }
    for (size_t i = 0; i < halfCount; i++) {
        delta[i] = ((double)halfEmbeddedRGBA[i] - (double)halfBaseRGBA[i]) * amplitude;
    }
    QCBlindCoreUpsampleBilinearDelta(delta, halfWidth, halfHeight, deltaUp, width);
    size_t pixels = (size_t)width * (size_t)height;
    for (size_t i = 0; i < pixels; i++) {
        for (int c = 0; c < 4; c++) {
            size_t idx = i * 4 + (size_t)c;
            double v = (double)baseFullRGBA[idx] + deltaUp[idx];
            if (v < 0.0) {
                v = 0.0;
            } else if (v > 255.0) {
                v = 255.0;
            }
            double rounded = floor(v + 0.5);
            outRGBA[idx] = (uint8_t)rounded;
        }
    }
    free(delta);
    free(deltaUp);
}

#endif /* QCBlindNumericCore_h */