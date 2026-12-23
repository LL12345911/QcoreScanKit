//
//  QCReedSolomon.h
//  QCore
//
//  Reed-Solomon 纠错（硬判决与软置信擦除重试）。
//

#import "QCDecoderInternal.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"

typedef NS_ENUM(int, QCRSError) {
    QCRSErrorNone = 0,
    QCRSErrorInvalidParams,
    QCRSErrorTooManyErasures,
    QCRSErrorUncorrectable,
    QCRSErrorSyndromeCheckFail,
};

/// 计算 R(alpha^j), j = 0..numECCodewords-1，任一校验子非零返回 YES。
/// @param codewords 参数 codewords，用于控制当前方法的处理逻辑。
/// @param len 数据长度。
/// @param numECCodewords 数量参数 numECCodewords。
/// @param dst 输出缓冲区或目标数组。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCComputeSyndromesInto(const uint8_t *codewords, int len, int numECCodewords, uint8_t *dst) {
    uint8_t anyNonZero = 0;
    for (int j = 0; j < numECCodewords; j++) {
        uint8_t s = 0;
        for (int i = 0; i < len; i++) {
            uint8_t cw = codewords[i];
            if (s != 0) {
                s = QCGFExp[(int)QCGLog[s] + j];
            }
            s ^= cw;
        }
        dst[j] = s;
        anyNonZero |= s;
    }
    return anyNonZero != 0;
}

/// QCPolyDegree：二维码解码相关计算。
/// @param p 输入点。
/// @param len 数据长度。
/// @return 返回计算结果。
static inline int QCPolyDegree(const uint8_t *p, int len) {
    for (int i = len - 1; i >= 0; i--) {
        if (p[i] != 0) { return i; }
    }
    return -1;
}

/// p 乘以 (1 + xCoef*x)（原地），返回新的长度（maxLen > 0 时截断到 maxLen）。
/// @param p 输入点。
/// @param curLen 参数 curLen，用于控制当前方法的处理逻辑。
/// @param xCoef 参数 xCoef，用于控制当前方法的处理逻辑。
/// @param maxLen 边界参数 maxLen。
/// @return 返回计算结果。
static inline int QCMulLinearInPlace(uint8_t *p, int curLen, uint8_t xCoef, int maxLen) {
    int newLen = curLen + 1;
    if (maxLen > 0 && newLen > maxLen) {
        newLen = maxLen;
    }
    if (newLen > curLen) {
        p[newLen - 1] = 0;
    }
    for (int i = newLen - 1; i >= 1; i--) {
        uint8_t prev = p[i - 1];
        if (prev != 0) {
            p[i] ^= QCGFMul(prev, xCoef);
        }
    }
    return newLen;
}

/// QCEvalPolyLog：二维码解码相关计算。
/// @param p 输入点。
/// @param deg 参数 deg，用于控制当前方法的处理逻辑。
/// @param logX 参数 logX，用于控制当前方法的处理逻辑。
/// @return 返回计算结果。
static inline uint8_t QCEvalPolyLog(const uint8_t *p, int deg, int logX) {
    if (deg < 0) { return 0; }
    uint8_t acc = p[deg];
    for (int i = deg - 1; i >= 0; i--) {
        if (acc != 0) {
            acc = QCGFExp[(int)QCGLog[acc] + logX];
        }
        acc ^= p[i];
    }
    return acc;
}

/// out 已包含接收码字。返回错误码；成功时 *outNumErrors 为修正符号数。
/// @param out 输出结果指针。
/// @param n 元素数量或迭代次数。
/// @param nEC 参数 nEC，用于控制当前方法的处理逻辑。
/// @param syndromes 参数 syndromes，用于控制当前方法的处理逻辑。
/// @param gamma 参数 gamma，用于控制当前方法的处理逻辑。
/// @param modSyn 参数 modSyn，用于控制当前方法的处理逻辑。
/// @param erased 参数 erased，用于控制当前方法的处理逻辑。
/// @param erasures 参数 erasures，用于控制当前方法的处理逻辑。
/// @param e 参数 e（几何点、图形或标量输入）。
/// @param outNumErrors 输出参数 outNumErrors，用于接收处理结果。
/// @return 返回计算结果结构体。
static inline QCRSError QCDecodeRSWithSyndromes(uint8_t *out, int n, int nEC,
                                         const uint8_t *syndromes, const uint8_t *gamma,
                                         const uint8_t *modSyn, const bool *erased,
                                         const int *erasures, int e,
                                         int *outNumErrors) {
    int M = nEC - e;
    const uint8_t *U = modSyn + e;

    uint8_t cBuf[256];
    uint8_t bBuf[256];
    uint8_t tBuf[256];
    memset(cBuf, 0, sizeof(cBuf));
    memset(bBuf, 0, sizeof(bBuf));
    memset(tBuf, 0, sizeof(tBuf));
    cBuf[0] = 1;
    bBuf[0] = 1;
    int cLen = 1;
    int bLen = 1;
    int L = 0;
    int m = 1;
    uint8_t b = 1;

    for (int k = 0; k < M; k++) {
        uint8_t d = U[k];
        int limit = L;
        if (cLen - 1 < limit) { limit = cLen - 1; }
        for (int i = 1; i <= limit; i++) {
            uint8_t ci = cBuf[i];
            uint8_t ui = U[k - i];
            if (ci != 0 && ui != 0) {
                d ^= QCGFExp[(int)QCGLog[ci] + (int)QCGLog[ui]];
            }
        }
        if (d == 0) {
            m++;
            continue;
        }

        memcpy(tBuf, cBuf, (size_t)cLen);
        int tLen = cLen;

        int scaleLog = (int)QCGLog[QCGFDiv(d, b)];
        int need = bLen + m;
        if (need > cLen) {
            for (int i = cLen; i < need; i++) { cBuf[i] = 0; }
            cLen = need;
        }
        for (int i = 0; i < bLen; i++) {
            uint8_t bv = bBuf[i];
            if (bv != 0) {
                cBuf[i + m] ^= QCGFExp[(int)QCGLog[bv] + scaleLog];
            }
        }

        if (2 * L <= k) {
            L = k + 1 - L;
            memcpy(bBuf, tBuf, (size_t)tLen);
            bLen = tLen;
            b = d;
            m = 1;
        } else {
            m++;
        }
    }

    const uint8_t *C = cBuf;
    int degErr = QCPolyDegree(C, cLen);
    if (degErr != L || 2 * L > M || C[0] == 0) {
        return QCRSErrorUncorrectable;
    }

    // 找出 L 个未知错误位置（C(x) 在 [0, n) 内且不在擦除集合中的根）。
    int posBuf[256];
    int posCount = 0;
    for (int i = 0; i < e; i++) { posBuf[i] = erasures[i]; }
    posCount = e;

    if (L == 1) {
        // C[0] + C[1]*xInv == 0 => X = C[1]/C[0]
        uint8_t X = QCGFDiv(C[1], C[0]);
        int pow = (int)QCGLog[X];
        int idx = n - 1 - pow;
        if (idx < 0 || idx >= n || erased[idx]) {
            return QCRSErrorUncorrectable;
        }
        posBuf[posCount] = idx;
        posCount++;
    } else if (L > 1) {
        // 从 idx = n-1（pow = 0，xInv = 1）向下到 idx = 0 的增量 Chien 搜索。
        uint8_t terms[256];
        memcpy(terms, C, (size_t)(L + 1));
        int unknownFound = 0;
        for (int idx = n - 1; idx >= 0; idx--) {
            if (!erased[idx]) {
                uint8_t sum = 0;
                for (int i = 0; i <= L; i++) { sum ^= terms[i]; }
                if (sum == 0) {
                    posBuf[posCount] = idx;
                    posCount++;
                    unknownFound++;
                    if (unknownFound == L) { break; }
                }
            }
            if (idx > 0) {
                for (int i = 1; i <= L; i++) {
                    uint8_t ti = terms[i];
                    if (ti != 0) {
                        terms[i] = QCGFExp[(int)QCGLog[ti] + (255 - i)];
                    }
                }
            }
        }
        if (unknownFound != L) {
            return QCRSErrorUncorrectable;
        }
    }

    int degLambda = e + L;
    if (degLambda == 0) {
        if (outNumErrors) { *outNumErrors = 0; }
        return QCRSErrorNone;
    }

    // 合并定位多项式 Lambda(x) = Gamma(x) * C(x)
    uint8_t lamBuf[256];
    memset(lamBuf, 0, sizeof(lamBuf));
    for (int i = 0; i <= e; i++) {
        uint8_t gi = gamma[i];
        if (gi == 0) { continue; }
        int gLog = (int)QCGLog[gi];
        for (int j = 0; j <= L; j++) {
            uint8_t cj = C[j];
            if (cj != 0) {
                lamBuf[i + j] ^= QCGFExp[gLog + (int)QCGLog[cj]];
            }
        }
    }

    // 误差求值多项式 Omega(x) = S(x) * Lambda(x) mod x^nEC
    uint8_t omegaBuf[256];
    memset(omegaBuf, 0, sizeof(omegaBuf));
    for (int i = 0; i < nEC; i++) {
        uint8_t si = syndromes[i];
        if (si == 0) { continue; }
        int sLog = (int)QCGLog[si];
        int maxJ = nEC - 1 - i;
        if (degLambda < maxJ) { maxJ = degLambda; }
        for (int j = 0; j <= maxJ; j++) {
            uint8_t lj = lamBuf[j];
            if (lj != 0) {
                omegaBuf[i + j] ^= QCGFExp[sLog + (int)QCGLog[lj]];
            }
        }
    }
    int degOmega = QCPolyDegree(omegaBuf, nEC);

    // Lambda(x) 的形式导数（GF(2^8) 中仅奇数次项）
    uint8_t lpBuf[256];
    memset(lpBuf, 0, sizeof(lpBuf));
    for (int i = 1; i <= degLambda; i += 2) {
        lpBuf[i - 1] = lamBuf[i];
    }
    int degLP = QCPolyDegree(lpBuf, degLambda);

    // Forney 公式：e_k = X_k * Omega(X_k^{-1}) / Lambda'(X_k^{-1})
    int numErrors = 0;
    for (int k = 0; k < posCount; k++) {
        int idx = posBuf[k];
        int pow = n - 1 - idx;
        uint8_t X = QCGFExp[pow];
        int logXInv = (255 - pow) % 255;

        uint8_t denom = QCEvalPolyLog(lpBuf, degLP, logXInv);
        if (denom == 0) {
            return QCRSErrorUncorrectable;
        }
        uint8_t num = QCEvalPolyLog(omegaBuf, degOmega, logXInv);
        if (num != 0) {
            uint8_t errMag = QCGFMul(X, QCGFDiv(num, denom));
            if (errMag != 0) {
                out[idx] ^= errMag;
                numErrors++;
            }
        }
    }

    // 修正后验证全部校验子为零，保证零误报。
    uint8_t postBuf[256];
    if (QCComputeSyndromesInto(out, n, nEC, postBuf)) {
        return QCRSErrorSyndromeCheckFail;
    }

    if (outNumErrors) { *outNumErrors = numErrors; }
    return QCRSErrorNone;
}

/// QCDecodeRS：二维码解码相关计算。
/// @param codewords 参数 codewords，用于控制当前方法的处理逻辑。
/// @param count 数量。
/// @param numECCodewords 数量参数 numECCodewords。
/// @param erasures 参数 erasures，用于控制当前方法的处理逻辑。
/// @param erasureCount 数量参数 erasureCount。
/// @param outCorrected 输出参数 outCorrected，用于接收处理结果。
/// @param outErrors 输出参数 outErrors，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCDecodeRS(const uint8_t *codewords, int count, int numECCodewords,
                const int *erasures, int erasureCount,
                uint8_t *outCorrected, int *outErrors) {
    int n = count;
    if (n == 0 || n > 255 || numECCodewords <= 0 || numECCodewords >= n) {
        return NO;
    }

    bool erasedBuf[256];
    memset(erasedBuf, 0, sizeof(erasedBuf));
    int uniqueBuf[256];
    int e = 0;
    for (int k = 0; k < erasureCount; k++) {
        int idx = erasures[k];
        if (idx < 0 || idx >= n) {
            return NO;
        }
        if (!erasedBuf[idx]) {
            erasedBuf[idx] = true;
            uniqueBuf[e] = idx;
            e++;
        }
    }

    if (e > numECCodewords) {
        return NO;
    }

    uint8_t outBuf[256];
    memcpy(outBuf, codewords, (size_t)n);

    uint8_t synBuf[256];
    if (!QCComputeSyndromesInto(outBuf, n, numECCodewords, synBuf)) {
        if (outCorrected) { memcpy(outCorrected, outBuf, (size_t)n); }
        if (outErrors) { *outErrors = 0; }
        return YES;
    }

    uint8_t gammaBuf[256];
    uint8_t modSynBuf[256];
    memset(gammaBuf, 0, sizeof(gammaBuf));
    gammaBuf[0] = 1;
    int gammaLen = 1;
    memcpy(modSynBuf, synBuf, (size_t)numECCodewords);

    for (int i = 0; i < e; i++) {
        uint8_t X = QCGFExp[n - 1 - uniqueBuf[i]];
        gammaLen = QCMulLinearInPlace(gammaBuf, gammaLen, X, 0);
        QCMulLinearInPlace(modSynBuf, numECCodewords, X, numECCodewords);
    }

    int nErr = 0;
    QCRSError err = QCDecodeRSWithSyndromes(outBuf, n, numECCodewords, synBuf, gammaBuf, modSynBuf,
                                            erasedBuf, uniqueBuf, e, &nErr);
    if (err != QCRSErrorNone) {
        return NO;
    }
    if (outCorrected) { memcpy(outCorrected, outBuf, (size_t)n); }
    if (outErrors) { *outErrors = nErr; }
    return YES;
}

/// 返回状态：-1 失败，0 无需纠错，1 成功（含纠错）。
/// @param codewords 参数 codewords，用于控制当前方法的处理逻辑。
/// @param n 元素数量或迭代次数。
/// @param confidences 参数 confidences，用于控制当前方法的处理逻辑。
/// @param numECCodewords 数量参数 numECCodewords。
/// @param dstOut 参数 dstOut，用于控制当前方法的处理逻辑。
/// @param outNumErrors 输出参数 outNumErrors，用于接收处理结果。
/// @return 返回计算结果。
int QCDecodeRSSoftBuf(const uint8_t *codewords, int n, const uint8_t *confidences, int numECCodewords,
                      uint8_t *dstOut, int *outNumErrors) {
    if (n == 0 || n > 255 || numECCodewords <= 0 || numECCodewords >= n) {
        return -1;
    }

    uint8_t synBuf[256];
    if (!QCComputeSyndromesInto(codewords, n, numECCodewords, synBuf)) {
        memcpy(dstOut, codewords, (size_t)n);
        if (outNumErrors) { *outNumErrors = 0; }
        return 0;
    }

    uint8_t gammaBuf[256];
    uint8_t modSynBuf[256];
    bool erasedBuf[256];
    memset(gammaBuf, 0, sizeof(gammaBuf));
    memset(modSynBuf, 0, sizeof(modSynBuf));
    memset(erasedBuf, 0, sizeof(erasedBuf));

    gammaBuf[0] = 1;
    memcpy(modSynBuf, synBuf, (size_t)numECCodewords);
    memcpy(dstOut, codewords, (size_t)n);

    int nErr = 0;
    QCRSError err = QCDecodeRSWithSyndromes(dstOut, n, numECCodewords, synBuf, gammaBuf, modSynBuf,
                                            erasedBuf, NULL, 0, &nErr);
    if (err == QCRSErrorNone) {
        if (outNumErrors) { *outNumErrors = nErr; }
        return 0;
    }

    if (confidences == NULL) {
        return -1;
    }

    uint8_t minConf = confidences[0];
    uint8_t maxConf = confidences[0];
    for (int i = 1; i < n; i++) {
        uint8_t c = confidences[i];
        if (c < minConf) { minConf = c; }
        if (c > maxConf) { maxConf = c; }
    }
    if (minConf == maxConf) {
        return -1;
    }

    // 按置信度升序插入排序索引 [0..n-1]（零堆分配）。
    int idxBuf[256];
    for (int i = 0; i < n; i++) { idxBuf[i] = i; }
    for (int i = 1; i < n; i++) {
        int key = idxBuf[i];
        uint8_t kc = confidences[key];
        int j = i - 1;
        while (j >= 0) {
            uint8_t jc = confidences[idxBuf[j]];
            if (jc < kc || (jc == kc && idxBuf[j] < key)) { break; }
            idxBuf[j + 1] = idxBuf[j];
            j--;
        }
        idxBuf[j + 1] = key;
    }

    // 软擦除是启发式置信度而非精确已知擦除位置；擦除数接近校验子数量时，
    // 剩余未知错误位置搜索空间大，噪声块可能被“纠”成另一个合法 RS 码字而输出乱码。
    // - 中等及以上冗余（EC >= 12）：上限放宽到校验子的 3/4，至少保留 1/4 校验子约束未知错误；
    //   遮挡测试（Version 4 / EC H，每块 EC=16）需要擦除 10 个低置信字节才能恢复。
    // - 小冗余码块（EC < 12）：校验子数量少，3/4 上限会让噪声中的伪网格被误纠成合法码字
    //   （3600 轮噪声+模糊扰动 fuzz 中出现过 v1-L / EC=7 擦除 5 字节后输出错误单字节），
    //   因此回退为不超过 1/2 校验子。
    // 逐个递增擦除数量（包含奇数数量），覆盖“1 个错误 + 1 个已知擦除”等组合。
    int maxSoftErasures = (numECCodewords >= 12) ? ((numECCodewords * 3) / 4) : (numECCodewords / 2);
    if (maxSoftErasures < 1) { maxSoftErasures = 1; }
    if (maxSoftErasures > n - 1) { maxSoftErasures = n - 1; }
    int gammaLen = 1;
    for (int e = 1; e <= maxSoftErasures; e++) {
        int idxA = idxBuf[e - 1];
        erasedBuf[idxA] = true;

        uint8_t XA = QCGFExp[n - 1 - idxA];
        gammaLen = QCMulLinearInPlace(gammaBuf, gammaLen, XA, 0);
        QCMulLinearInPlace(modSynBuf, numECCodewords, XA, numECCodewords);

        memcpy(dstOut, codewords, (size_t)n);
        nErr = 0;
        err = QCDecodeRSWithSyndromes(dstOut, n, numECCodewords, synBuf, gammaBuf, modSynBuf,
                                      erasedBuf, idxBuf, e, &nErr);
        if (err == QCRSErrorNone) {
            if (outNumErrors) { *outNumErrors = nErr; }
            return 1;
        }
    }

    return -1;
}

/// QCDecodeRSWithSoftConfidence：二维码解码相关计算。
/// @param codewords 参数 codewords，用于控制当前方法的处理逻辑。
/// @param confidences 参数 confidences，用于控制当前方法的处理逻辑。
/// @param count 数量。
/// @param numECCodewords 数量参数 numECCodewords。
/// @param outCorrected 输出参数 outCorrected，用于接收处理结果。
/// @param outErrors 输出参数 outErrors，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCDecodeRSWithSoftConfidence(const uint8_t *codewords, const uint8_t *confidences,
                                  int count, int numECCodewords,
                                  uint8_t *outCorrected, int *outErrors) {
    uint8_t outBuf[256];
    int nErr = 0;
    int st = QCDecodeRSSoftBuf(codewords, count, confidences, numECCodewords, outBuf, &nErr);
    if (st < 0) {
        return NO;
    }
    if (outCorrected) { memcpy(outCorrected, outBuf, (size_t)count); }
    if (outErrors) { *outErrors = nErr; }
    return YES;
}

#pragma clang diagnostic pop
