//
//  QCDecoder.m
//  QCore
//
//  QR 模块矩阵解码入口：读取格式/版本信息、枚举候选格式、按块 RS 纠错并解析位流。
//  先尝试正常方向，失败后回退镜像（转置）方向。
//  各子模块拆分为独立 header-only 头文件（QCBitstream.h、QCFormat.h、QCVersion.h、
//  QCReedSolomon.h、QCGF256.h、QCDecodeResult.h、QCVersionTables.h），由本文件唯一包含一次。
//

#import "QCDecoderInternal.h"
#import "QCGF256.h"
#import "QCBitstream.h"
#import "QCFormat.h"
#import "QCVersionTables.h"
#import "QCVersion.h"
#import "QCReedSolomon.h"
#import "QCDecodeResult.h"

NSErrorDomain const QCDecoderErrorDomain = @"QCoreDecoderErrorDomain";

/// QCDecoderMakeError：二维码解码相关计算。
/// @param message 提示文本。
/// @return 返回错误对象；无错误时返回 nil。
static NSError *QCDecoderMakeError(NSString *message) {
    return [NSError errorWithDomain:QCDecoderErrorDomain
                               code:1
                           userInfo:@{ NSLocalizedDescriptionKey: message }];
}

/// QCBitCount8：二维码解码相关计算。
/// @param v 待统计置位数的 8 位字节。
/// @return 返回计算结果。
static int QCBitCount8(uint8_t v) { return (int)__builtin_popcount((unsigned)v); }

/// 读取两份 15 位格式信息副本；mirrored 时按转置取像素。
/// @param matrix 二维码模块矩阵数据。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param mirrored 是否按镜像方向读取格式信息。
/// @param outF1 第一份格式信息比特输出指针。
/// @param outF2 第二份格式信息比特输出指针。
static void QCReadFormatBitsOriented(const bool *matrix, int dim, BOOL mirrored, uint16_t *outF1, uint16_t *outF2) {
    #define QCGET(r, c) (mirrored ? matrix[(c) * dim + (r)] : matrix[(r) * dim + (c)])
    uint16_t f1 = 0;
    for (int c = 0; c <= 5; c++) {
        f1 = (uint16_t)(f1 << 1);
        if (QCGET(8, c)) { f1 |= 1; }
    }
    f1 = (uint16_t)(f1 << 1);
    if (QCGET(8, 7)) { f1 |= 1; }
    f1 = (uint16_t)(f1 << 1);
    if (QCGET(8, 8)) { f1 |= 1; }
    f1 = (uint16_t)(f1 << 1);
    if (QCGET(7, 8)) { f1 |= 1; }
    for (int r = 5; r >= 0; r--) {
        f1 = (uint16_t)(f1 << 1);
        if (QCGET(r, 8)) { f1 |= 1; }
    }

    uint16_t f2 = 0;
    for (int r = dim - 1; r >= dim - 7; r--) {
        f2 = (uint16_t)(f2 << 1);
        if (QCGET(r, 8)) { f2 |= 1; }
    }
    for (int c = dim - 8; c < dim; c++) {
        f2 = (uint16_t)(f2 << 1);
        if (QCGET(8, c)) { f2 |= 1; }
    }
    #undef QCGET
    *outF1 = f1;
    *outF2 = f2;
}

/// QCReadVersionBitsOriented：二维码解码相关计算。
/// @param matrix 二维码模块矩阵数据。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param mirrored 是否按镜像方向读取版本信息。
/// @param outV1 第一份版本信息比特输出指针。
/// @param outV2 第二份版本信息比特输出指针。
static void QCReadVersionBitsOriented(const bool *matrix, int dim, BOOL mirrored, uint32_t *outV1, uint32_t *outV2) {
    uint32_t v1 = 0, v2 = 0;
    if (!mirrored) {
        for (int k = 0; k < 18; k++) {
            int i = k / 3;
            int j = k % 3;
            if (matrix[i * dim + (dim - 11 + j)]) { v1 |= 1u << k; }
            if (matrix[(dim - 11 + j) * dim + i]) { v2 |= 1u << k; }
        }
        *outV1 = v1;
        *outV2 = v2;
        return;
    }
    for (int k = 0; k < 18; k++) {
        int i = k / 3;
        int j = k % 3;
        if (matrix[(dim - 11 + j) * dim + i]) { v1 |= 1u << k; }
        if (matrix[i * dim + (dim - 11 + j)]) { v2 |= 1u << k; }
    }
    *outV1 = v1;
    *outV2 = v2;
}

/// 构建最多 4 个距离不超过 maxDist 的格式候选，主解码结果（若有效）置首。
/// @param f1 第一份格式信息比特值。
/// @param f2 第二份格式信息比特值。
/// @param maxDist 允许的最大距离阈值。
/// @param dst 输出缓冲区或目标数组。
/// @return 返回计算结果。
static int QCBuildFormatCandidatesInto(uint16_t f1, uint16_t f2, int maxDist, QCFormatInfo *dst) {
    uint16_t b1 = (uint16_t)(f1 & 0x7FFF);
    uint16_t b2 = (uint16_t)(f2 & 0x7FFF);

    QCFormatInfo primary;
    BOOL hasPrimary = QCDecodeFormatInformation(b1, b2, &primary);
    int count = 0;
    if (hasPrimary) {
        dst[0] = primary;
        count = 1;
        if (primary.hammingDist == 0 && b1 == b2) {
            return 1;
        }
    }

    QCFormatInfo top[4];
    int topLen = 0;
    for (int ei = 0; ei < 32; ei++) {
        const QCFormatEntry *entry = &QCFormatTable[ei];
        if (hasPrimary && entry->ecLevel == primary.ecLevel && entry->mask == primary.mask) {
            continue;
        }
        int d = QCOnesCount16((uint16_t)(b1 ^ entry->masked));
        int d2 = QCOnesCount16((uint16_t)(b2 ^ entry->masked));
        if (d2 < d) { d = d2; }
        int du = QCOnesCount16((uint16_t)(b1 ^ entry->unmasked));
        int d2u = QCOnesCount16((uint16_t)(b2 ^ entry->unmasked));
        if (d2u < du) { du = d2u; }
        if (du <= 3 && du < d) { d = du; }
        if (d > maxDist) { continue; }

        QCFormatInfo cand;
        cand.ecLevel = entry->ecLevel;
        cand.mask = entry->mask;
        cand.hammingDist = d;

        int pos = topLen;
        while (pos > 0) {
            QCFormatInfo prev = top[pos - 1];
            if (prev.hammingDist < cand.hammingDist ||
                (prev.hammingDist == cand.hammingDist &&
                 (prev.ecLevel < cand.ecLevel || (prev.ecLevel == cand.ecLevel && prev.mask <= cand.mask)))) {
                break;
            }
            if (pos < 4) {
                top[pos] = prev;
            }
            pos--;
        }
        if (pos < 4) {
            top[pos] = cand;
            if (topLen < 4) { topLen++; }
        }
    }

    for (int i = 0; i < topLen && count < 4; i++) {
        dst[count++] = top[i];
    }
    return count;
}

/// QCExtractCodewordAt：二维码解码相关计算。
/// @param matrix 二维码模块矩阵数据。
/// @param conf 模块置信度数组。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param coords 每个模块在二维码矩阵中的坐标数组。
/// @param maskByte 当前数据掩码字节。
/// @param mirrored 是否按镜像方向提取码字。
/// @param outByte 输出码字字节指针。
/// @param outConf 模块置信度输出指针。
static void QCExtractCodewordAt(const bool *matrix, const uint8_t *conf, int dim,
                                const uint8_t coords[8][2], uint8_t maskByte, BOOL mirrored,
                                uint8_t *outByte, uint8_t *outConf) {
    uint8_t b = 0;
    uint8_t minC = 255;
    if (!mirrored) {
        if (conf == NULL) {
            for (int i = 0; i < 8; i++) {
                b = (uint8_t)(b << 1);
                if (matrix[coords[i][0] * dim + coords[i][1]]) { b |= 1; }
            }
            *outByte = b ^ maskByte;
            *outConf = 255;
            return;
        }
        for (int i = 0; i < 8; i++) {
            int r = coords[i][0];
            int c = coords[i][1];
            b = (uint8_t)(b << 1);
            if (matrix[r * dim + c]) { b |= 1; }
            uint8_t cv = conf[r * dim + c];
            if (cv < minC) { minC = cv; }
        }
        *outByte = b ^ maskByte;
        *outConf = minC;
        return;
    }
    if (conf == NULL) {
        for (int i = 0; i < 8; i++) {
            b = (uint8_t)(b << 1);
            if (matrix[coords[i][1] * dim + coords[i][0]]) { b |= 1; }
        }
        *outByte = b ^ maskByte;
        *outConf = 255;
        return;
    }
    for (int i = 0; i < 8; i++) {
        int r = coords[i][1];
        int c = coords[i][0];
        b = (uint8_t)(b << 1);
        if (matrix[r * dim + c]) { b |= 1; }
        uint8_t cv = conf[r * dim + c];
        if (cv < minC) { minC = cv; }
    }
    *outByte = b ^ maskByte;
    *outConf = minC;
}

/// 构造中心遮挡区域的码字擦除下标列表。
/// @param bitCoords 码字各位模块坐标表。
/// @param totalData 数据码字数量。
/// @param numBlocks 纠错分块数量。
/// @param g1Count 第一组块数量。
/// @param g1Data 第一组每块数据码字数量。
/// @param g2Count 第二组块数量。
/// @param block 当前块下标。
/// @param dLen 当前块数据码字数量。
/// @param ecPerBlock 每块纠错码字数量。
/// @param dim 模块矩阵边长。
/// @param radius 中心遮挡半径（占半边模块边长的比例）。
/// @param outIdx 输出擦除下标缓冲区（长度至少 dLen + ecPerBlock）。
/// @return 返回擦除数量；超过 ecPerBlock 或无效时返回 -1。
static int QCBuildCenterEraseIndices(const uint8_t (*bitCoords)[8][2], int totalData, int numBlocks,
                                     int g1Count, int g1Data, int g2Count, int block, int dLen,
                                     int ecPerBlock, int dim, double radius, int *outIdx) {
    int bLen = dLen + ecPerBlock;
    double center = (double)(dim - 1) * 0.5;
    double halfExtent = center * radius;
    int count = 0;
    for (int i = 0; i < bLen; i++) {
        int rawIdx = 0;
        if (i < g1Data) {
            rawIdx = i * numBlocks + block;
        } else if (i < dLen) {
            rawIdx = g1Data * numBlocks + (i - g1Data) * g2Count + (block - g1Count);
        } else {
            rawIdx = totalData + (i - dLen) * numBlocks + block;
        }
        BOOL inside = NO;
        for (int bit = 0; bit < 8; bit++) {
            double r = (double)bitCoords[rawIdx][bit][0];
            double c = (double)bitCoords[rawIdx][bit][1];
            if (fabs(r - center) <= halfExtent && fabs(c - center) <= halfExtent) {
                inside = YES;
                break;
            }
        }
        if (inside) {
            if (count >= ecPerBlock) { return -1; }
            outIdx[count++] = i;
        }
    }
    return count;
}

/// QCDecodeRSBlocksFast：二维码解码相关计算。
/// @param matrix 二维码模块矩阵数据。
/// @param conf 模块置信度数组。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param layout 当前版本的 RS 分块布局。
/// @param version 二维码版本号（1..40）。
/// @param ecLevel 纠错等级。
/// @param mask 掩码编号。
/// @param mirrored 是否按镜像方向解码。
/// @param outBitErrors 纠错修正的比特错误数输出指针。
/// @param outError 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static uint8_t *QCDecodeRSBlocksFast(const bool *matrix, const uint8_t *conf, int dim,
                                     const QCVersionLayout *layout, int version, int ecLevel, int mask,
                                     BOOL mirrored, double centerEraseRadius, int *outBitErrors,
                                     NSError **outError) {
    const QCECBlockSpec *spec = &QCECBlocks[version][ecLevel];
    int numBlocks = spec->group1.count + spec->group2.count;
    int ecPerBlock = spec->ecPerBlock;
    int totalData = spec->group1.count * spec->group1.dataCodewords +
                    spec->group2.count * spec->group2.dataCodewords;
    int g1Count = spec->group1.count;
    int g1Data = spec->group1.dataCodewords;
    int g2Count = spec->group2.count;
    int g2Data = spec->group2.dataCodewords;

    const uint8_t (*bitCoords)[8][2] = (const uint8_t (*)[8][2])layout->bitCoords;
    const uint8_t *maskXor = layout->maskXor + (size_t)mask * (size_t)layout->totalCodewords;

    uint8_t blkBuf[256] = {0};
    uint8_t blkConf[256] = {0};
    uint8_t corrBuf[256] = {0};

    // 先解 Block 0：坏网格立即失败，避免提取剩余块。
    int b0Len = g1Data + ecPerBlock;
    for (int i = 0; i < g1Data; i++) {
        int rawIdx = i * numBlocks;
        QCExtractCodewordAt(matrix, conf, dim, bitCoords[rawIdx], maskXor[rawIdx], mirrored, &blkBuf[i], &blkConf[i]);
    }
    for (int j = 0; j < ecPerBlock; j++) {
        int rawIdx = totalData + j * numBlocks;
        QCExtractCodewordAt(matrix, conf, dim, bitCoords[rawIdx], maskXor[rawIdx], mirrored,
                            &blkBuf[g1Data + j], &blkConf[g1Data + j]);
    }

    const uint8_t *conf0 = (conf != NULL) ? blkConf : NULL;
    int nErr = 0;
    int rsStatus = -1;
    int eraseIdx0[256];
    int eraseCount0 = 0;
    BOOL centerErased0 = NO;
    if (centerEraseRadius > 0.0) {
        eraseCount0 = QCBuildCenterEraseIndices(bitCoords, totalData, numBlocks, g1Count, g1Data, g2Count,
                                                0, g1Data, ecPerBlock, dim, centerEraseRadius, eraseIdx0);
        if (eraseCount0 > 0 && QCDecodeRS(blkBuf, b0Len, ecPerBlock, eraseIdx0, eraseCount0, corrBuf, &nErr)) {
            rsStatus = 0;
            centerErased0 = YES;
        }
    }
    if (rsStatus < 0) {
        rsStatus = QCDecodeRSSoftBuf(blkBuf, b0Len, conf0, ecPerBlock, corrBuf, &nErr);
    }
    if (rsStatus < 0) {
        if (outError) { *outError = QCDecoderMakeError(@"decoder: RS decode failed"); }
        return NULL;
    }

    uint8_t *dataBytes = (uint8_t *)calloc((size_t)(totalData > 0 ? totalData : 1), 1);
    if (!dataBytes) {
        if (outError) { *outError = QCDecoderMakeError(@"decoder: out of memory"); }
        return NULL;
    }
    memcpy(dataBytes, corrBuf, (size_t)g1Data);
    int totalBitErrors = 0;
    for (int i = 0; i < b0Len; i++) {
        if (centerErased0) {
            BOOL erased = NO;
            for (int e = 0; e < eraseCount0; e++) {
                if (eraseIdx0[e] == i) { erased = YES; break; }
            }
            if (erased) { continue; }
        }
        if (blkBuf[i] != corrBuf[i]) {
            totalBitErrors += QCBitCount8((uint8_t)(blkBuf[i] ^ corrBuf[i]));
        }
    }

    int dataOutOff = g1Data;
    for (int b = 1; b < numBlocks; b++) {
        int dLen = g1Data;
        if (b >= g1Count) { dLen = g2Data; }
        int bLen = dLen + ecPerBlock;

        for (int i = 0; i < g1Data; i++) {
            int rawIdx = i * numBlocks + b;
            QCExtractCodewordAt(matrix, conf, dim, bitCoords[rawIdx], maskXor[rawIdx], mirrored,
                                &blkBuf[i], &blkConf[i]);
        }
        for (int i = g1Data; i < dLen; i++) {
            int rawIdx = g1Data * numBlocks + (i - g1Data) * g2Count + (b - g1Count);
            QCExtractCodewordAt(matrix, conf, dim, bitCoords[rawIdx], maskXor[rawIdx], mirrored,
                                &blkBuf[i], &blkConf[i]);
        }
        for (int j = 0; j < ecPerBlock; j++) {
            int rawIdx = totalData + j * numBlocks + b;
            QCExtractCodewordAt(matrix, conf, dim, bitCoords[rawIdx], maskXor[rawIdx], mirrored,
                                &blkBuf[dLen + j], &blkConf[dLen + j]);
        }

        const uint8_t *confSlice = (conf != NULL) ? blkConf : NULL;
        nErr = 0;
        rsStatus = -1;
        int eraseIdx[256];
        int eraseCount = 0;
        BOOL centerErased = NO;
        if (centerEraseRadius > 0.0) {
            eraseCount = QCBuildCenterEraseIndices(bitCoords, totalData, numBlocks, g1Count, g1Data, g2Count,
                                                   b, dLen, ecPerBlock, dim, centerEraseRadius, eraseIdx);
            if (eraseCount > 0 && QCDecodeRS(blkBuf, bLen, ecPerBlock, eraseIdx, eraseCount, corrBuf, &nErr)) {
                rsStatus = 0;
                centerErased = YES;
            }
        }
        if (rsStatus < 0) {
            rsStatus = QCDecodeRSSoftBuf(blkBuf, bLen, confSlice, ecPerBlock, corrBuf, &nErr);
        }
        if (rsStatus < 0) {
            free(dataBytes);
            if (outError) { *outError = QCDecoderMakeError(@"decoder: RS decode failed"); }
            return NULL;
        }

        memcpy(dataBytes + dataOutOff, corrBuf, (size_t)dLen);
        dataOutOff += dLen;
        for (int i = 0; i < bLen; i++) {
            if (centerErased) {
                BOOL erased = NO;
                for (int e = 0; e < eraseCount; e++) {
                    if (eraseIdx[e] == i) { erased = YES; break; }
                }
                if (erased) { continue; }
            }
            if (blkBuf[i] != corrBuf[i]) {
                totalBitErrors += QCBitCount8((uint8_t)(blkBuf[i] ^ corrBuf[i]));
            }
        }
    }

    if (outBitErrors) { *outBitErrors = totalBitErrors; }
    return dataBytes;
}

/// QCDecodeOrientation：二维码解码相关计算。
/// @param matrix 二维码模块矩阵数据。
/// @param conf 模块置信度数组。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param mirrored 是否按镜像方向解码。
/// @param outError 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
static QCDecodeResult *QCDecodeOrientation(const bool *matrix, const uint8_t *conf, int dim, BOOL mirrored,
                                           NSError **outError) {
    int version = (dim - 17) / 4;

    if (version >= 7) {
        uint32_t v1 = 0, v2 = 0;
        QCReadVersionBitsOriented(matrix, dim, mirrored, &v1, &v2);
        uint32_t expected = QCVersionGolayCode(version);
        int d1 = QCOnesCount32(v1 ^ expected);
        int d2 = QCOnesCount32(v2 ^ expected);
        if (d1 > 4 && d2 > 4) {
            if (outError) { *outError = QCDecoderMakeError(@"decoder: version info mismatch"); }
            return nil;
        }
        int decodedVer = 0;
        if (QCDecodeVersionInformation(v1, v2, &decodedVer) && decodedVer != version) {
            if (outError) { *outError = QCDecoderMakeError(@"decoder: version info mismatch"); }
            return nil;
        }
    }

    uint16_t f1 = 0, f2 = 0;
    QCReadFormatBitsOriented(matrix, dim, mirrored, &f1, &f2);
    int maxFmtDist = mirrored ? 3 : 4;
    QCFormatInfo candBuf[4];
    int numCands = QCBuildFormatCandidatesInto(f1, f2, maxFmtDist, candBuf);
    if (numCands == 0) {
        if (outError) { *outError = QCDecoderMakeError(@"decoder: unable to decode format information"); }
        return nil;
    }

    const QCVersionLayout *layout = QCGetVersionLayout(version);
    if (layout == NULL) {
        if (outError) { *outError = QCDecoderMakeError(@"decoder: version layout unavailable"); }
        return nil;
    }
    NSError *firstErr = nil;

    for (int idx = 0; idx < numCands; idx++) {
        QCFormatInfo cand = candBuf[idx];
        int totalData = QCECBlocks[version][cand.ecLevel].group1.count * QCECBlocks[version][cand.ecLevel].group1.dataCodewords +
                        QCECBlocks[version][cand.ecLevel].group2.count * QCECBlocks[version][cand.ecLevel].group2.dataCodewords;
        // 正常软擦除失败时，对格式信息可信的候选追加“中心 Logo 遮挡”擦除重试；
        // 仅擦除中心方形区域内的码字，避免大 Logo 场景局部码字置信度偏高导致纠错失败。
        const double centerRadii[5] = { 0.16, 0.20, 0.24, 0.28, 0.32 };
        int attemptCount = (cand.hammingDist <= 1) ? 6 : 1;
        int plausibleLimit = (dim <= 21) ? 24 : (dim < 24 ? 24 : (dim > 48 ? 48 : dim));
        QCDecodeResult *pendingResult = nil;
        for (int attempt = 0; attempt < attemptCount; attempt++) {
            double eraseRadius = (attempt == 0) ? 0.0 : centerRadii[attempt - 1];
            NSError *rsErr = nil;
            int bitErrors = 0;
            uint8_t *dataBytes = QCDecodeRSBlocksFast(matrix, conf, dim, layout, version,
                                                      cand.ecLevel, cand.mask, mirrored, eraseRadius,
                                                      &bitErrors, &rsErr);
            if (dataBytes == NULL) {
                if (idx == 0 && attempt == 0) { firstErr = rsErr; }
                continue;
            }

            NSString *text = nil;
            NSData *rawBytes = nil;
            NSError *bsErr = nil;
            BOOL ok = QCDecodeBitstream(dataBytes, totalData, version, &text, &rawBytes, &bsErr);
            free(dataBytes);
            if (!ok) {
                if ((idx == 0 && attempt == 0) || firstErr == nil) { firstErr = bsErr; }
                continue;
            }

            NSString *ecName = [NSString stringWithUTF8String:QCECLevelName(cand.ecLevel)];
            QCDecodeResult *decoded = [[QCDecodeResult alloc] initWithText:text
                                                                  rawBytes:rawBytes
                                                                   version:version
                                                                  ecLevel:ecName
                                                                      mask:cand.mask
                                                                  mirrored:mirrored
                                                                 bitErrors:bitErrors];
            if (bitErrors <= plausibleLimit) {
                return decoded;
            }
            if (pendingResult == nil) {
                pendingResult = decoded;
            }
        }
        if (pendingResult != nil) {
            return pendingResult;
        }
    }

    if (outError) {
        *outError = firstErr ?: QCDecoderMakeError(@"decoder: decoding failed");
    }
    return nil;
}

/// 计算已采样矩阵两份格式信息副本的最小汉明距离；用于判断遮挡恢复是否值得信任。
/// @param matrix 已采样模块矩阵（行优先，true 表示黑模块）。
/// @param dim 模块矩阵边长（21..177）。
/// @return 返回 0..15 的最小汉明距离；无有效格式候选或参数非法返回 99。
int QCFormatHammingDistanceForMatrix(const bool *matrix, int dim) {
    if (matrix == NULL || dim < 21 || dim > 177) { return 99; }
    int best = 99;
    for (int mirrored = 0; mirrored < 2; mirrored++) {
        uint16_t f1 = 0, f2 = 0;
        QCReadFormatBitsOriented(matrix, dim, mirrored == 1, &f1, &f2);
        QCFormatInfo fi;
        if (QCDecodeFormatInformation(f1, f2, &fi) && fi.hammingDist < best) {
            best = fi.hammingDist;
        }
    }
    return best;
}

/// QCDecodeMatrix：二维码解码相关计算。
/// @param bits 输入比特流或位数据。
/// @param conf 模块置信度数组。
/// @param dim 二维码模块矩阵边长（模块数）。
/// @param error 错误输出指针；失败时写入错误对象。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
QCDecodeResult *QCDecodeMatrix(const bool *bits, const uint8_t *conf, int dim, NSError **error) {
    if (dim < 21 || dim > 177 || (dim - 17) % 4 != 0) {
        if (error) {
            *error = QCDecoderMakeError([NSString stringWithFormat:@"decoder: invalid QR dimension %d", dim]);
        }
        return nil;
    }

    NSError *normErr = nil;
    QCDecodeResult *res = QCDecodeOrientation(bits, conf, dim, NO, &normErr);
    if (res != nil) {
        return res;
    }

    NSError *mirErr = nil;
    QCDecodeResult *resMirrored = QCDecodeOrientation(bits, conf, dim, YES, &mirErr);
    if (resMirrored != nil) {
        return resMirrored;
    }

    if (error) { *error = normErr; }
    return nil;
}
