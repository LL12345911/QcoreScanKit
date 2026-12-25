//
//  QCWatermarkReedSolomon.h
//  QcoreScanKit
//
//  内部使用的 Reed-Solomon 字节纠错编码（GF(256)，本原多项式 0x11D）。
//  仅用于扩展自由水印帧在 HEIC/JPEG 等有损重编码后的比特纠错，对宿主不可见。
//  纯 C 头文件实现，不依赖 Objective-C 运行时，无全局可变状态，可并发调用。
//

#ifndef QCWatermarkReedSolomon_h
#define QCWatermarkReedSolomon_h

#include <stdint.h>
#include <stddef.h>
#include <string.h>

/// GF(256) 有限域的最大阶数（α^255 = 1）。
enum {
    QCReedSolomonGFOrder = 255,
    /// 支持的最大校验字节数（需为偶数，校验字节数为 2t 时可纠正 t 个字节错误）。
    QCReedSolomonMaxParityBytes = 32
};

/// GF(256) 乘法（本原多项式 0x11D，即 x^8 + x^4 + x^3 + x^2 + 1）。
/// @param a 被乘数（0..255）。
/// @param b 乘数（0..255）。
/// @return 返回 a × b 在 GF(256) 中的结果（0..255）。
static uint8_t QCReedSolomonGFMul(uint8_t a, uint8_t b) {
    uint8_t product = 0;
    for (int i = 0; i < 8; i++) {
        if (b & 1u) {
            product ^= a;
        }
        uint8_t high = (uint8_t)(a & 0x80u);
        a = (uint8_t)(a << 1);
        if (high) {
            a ^= 0x1Du;
        }
        b = (uint8_t)(b >> 1);
    }
    return product;
}

/// 计算 GF(256) 中 α^exponent，其中 α = 2。
/// @param exponent 指数（任意非负整数，内部按 255 取模）。
/// @return 返回 α^exponent 在 GF(256) 中的结果（0..255）。
static uint8_t QCReedSolomonGFPow2(int exponent) {
    int e = exponent % (int)QCReedSolomonGFOrder;
    if (e < 0) {
        e += (int)QCReedSolomonGFOrder;
    }
    uint8_t result = 1;
    uint8_t base = 2;
    while (e > 0) {
        if (e & 1) {
            result = QCReedSolomonGFMul(result, base);
        }
        base = QCReedSolomonGFMul(base, base);
        e >>= 1;
    }
    return result;
}

/// 计算 GF(256) 乘法逆元（a^254）。
/// @param a 非零元素（0..255）；传入 0 时由调用方保证不会被使用，返回 0。
/// @return 返回 a 的乘法逆元；a 为 0 时返回 0。
static uint8_t QCReedSolomonGFInv(uint8_t a) {
    if (a == 0) {
        return 0;
    }
    uint8_t result = 1;
    uint8_t base = a;
    int exponent = 254;
    while (exponent > 0) {
        if (exponent & 1) {
            result = QCReedSolomonGFMul(result, base);
        }
        base = QCReedSolomonGFMul(base, base);
        exponent >>= 1;
    }
    return result;
}

/// 构造校验字节数为 parityLength 的生成多项式 ∏(x + α^i)，系数按高次到低次存放。
/// @param parityLength 校验字节数（2..QCReedSolomonMaxParityBytes，且为偶数）。
/// @param outGenerator 输出生成多项式系数数组，长度至少 parityLength + 1。
static void QCReedSolomonBuildGenerator(size_t parityLength, uint8_t *outGenerator) {
    memset(outGenerator, 0, parityLength + 1);
    outGenerator[0] = 1;
    size_t degree = 0;
    for (size_t i = 0; i < parityLength; i++) {
        uint8_t root = QCReedSolomonGFPow2((int)i);
        uint8_t next[QCReedSolomonMaxParityBytes + 1];
        memset(next, 0, sizeof(next));
        for (size_t j = 0; j <= degree; j++) {
            next[j] ^= outGenerator[j];
            next[j + 1] ^= QCReedSolomonGFMul(outGenerator[j], root);
        }
        degree++;
        memcpy(outGenerator, next, degree + 1);
    }
}

/// 对一段数据计算 Reed-Solomon 校验字节（系统码：数据在前，校验在后）。
/// @param data 输入数据字节数组，长度 dataLength。
/// @param dataLength 输入数据长度（1..255 - parityLength）。
/// @param outParity 输出校验字节数组，长度 parityLength。
/// @param parityLength 校验字节数（偶数，2..QCReedSolomonMaxParityBytes）。
static void QCReedSolomonEncodeBlock(const uint8_t *data,
                                     size_t dataLength,
                                     uint8_t *outParity,
                                     size_t parityLength) {
    if (parityLength == 0 || parityLength > QCReedSolomonMaxParityBytes || parityLength > 255 || dataLength + parityLength > 255) {
        return;
    }
    uint8_t generator[QCReedSolomonMaxParityBytes + 1];
    QCReedSolomonBuildGenerator(parityLength, generator);
    uint8_t remainder[QCReedSolomonMaxParityBytes];
    memset(remainder, 0, parityLength);
    for (size_t i = 0; i < dataLength; i++) {
        uint8_t factor = (uint8_t)(data[i] ^ remainder[0]);
        for (size_t j = 0; j + 1 < parityLength; j++) {
            remainder[j] = remainder[j + 1];
        }
        remainder[parityLength - 1] = 0;
        for (size_t j = 0; j < parityLength; j++) {
            remainder[j] ^= QCReedSolomonGFMul(factor, generator[j + 1]);
        }
    }
    memcpy(outParity, remainder, parityLength);
}

/// 计算接收码字（数据 + 校验）在指定点的多项式值（用于计算伴随式）。
/// @param codeword 码字字节数组，dataLength + parityLength 个元素，高次在前。
/// @param codewordLength 码字总长度。
/// @param x GF(256) 中的求值点。
/// @return 返回多项式值。
static uint8_t QCReedSolomonEvaluate(const uint8_t *codeword, size_t codewordLength, uint8_t x) {
    uint8_t value = 0;
    for (size_t i = 0; i < codewordLength; i++) {
        value = (uint8_t)(QCReedSolomonGFMul(value, x) ^ codeword[i]);
    }
    return value;
}

/// 计算长度为 count 的伴随式数组 S[i] = R(α^i)。
/// @param codeword 接收码字（数据 + 校验）。
/// @param codewordLength 码字总长度。
/// @param outSyndromes 输出伴随式数组，长度至少 parityLength。
/// @param parityLength 校验字节数。
static void QCReedSolomonComputeSyndromes(const uint8_t *codeword,
                                          size_t codewordLength,
                                          uint8_t *outSyndromes,
                                          size_t parityLength) {
    for (size_t i = 0; i < parityLength; i++) {
        uint8_t x = QCReedSolomonGFPow2((int)i);
        outSyndromes[i] = QCReedSolomonEvaluate(codeword, codewordLength, x);
    }
}

/// 判断伴随式是否全部为 0（即码字是否有效）。
/// @param syndromes 伴随式数组。
/// @param count 伴随式个数。
/// @return 全部为 0 返回 1；存在非零值返回 0。
static int QCReedSolomonSyndromesAreZero(const uint8_t *syndromes, size_t count) {
    for (size_t i = 0; i < count; i++) {
        if (syndromes[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/// 对 Reed-Solomon 码字进行就地纠错。
/// 采用伴随式 + Berlekamp-Massey + Chien 搜索 + 线性方程求解错误幅值，最多纠正 parityLength / 2 个字节错误。
/// @param data 输入/输出数据数组（长度 dataLength）；纠错成功时就地写回修正后的数据，失败时保持不变。
/// @param dataLength 数据字节数。
/// @param parity 校验字节数组（长度 parityLength）。
/// @param parityLength 校验字节数（偶数，2..QCReedSolomonMaxParityBytes）。
/// @return 纠错成功或无需纠错返回 1；错误数量超出纠错能力返回 0。
static int QCReedSolomonDecodeBlock(uint8_t *data,
                                    size_t dataLength,
                                    const uint8_t *parity,
                                    size_t parityLength) {
    if (!data || !parity || parityLength == 0 || parityLength > QCReedSolomonMaxParityBytes || parityLength >= 255 || dataLength + parityLength > 255) {
        return 0;
    }
    size_t codewordLength = dataLength + parityLength;
    uint8_t codeword[255];
    memcpy(codeword, data, dataLength);
    memcpy(codeword + dataLength, parity, parityLength);

    uint8_t syndromes[QCReedSolomonMaxParityBytes];
    QCReedSolomonComputeSyndromes(codeword, codewordLength, syndromes, parityLength);
    if (QCReedSolomonSyndromesAreZero(syndromes, parityLength)) {
        return 1;
    }

    // Berlekamp-Massey：求错误位置多项式 Λ(x) = 1 + C[1]x + ... + C[L]x^L。
    uint8_t C[QCReedSolomonMaxParityBytes + 1];
    uint8_t B[QCReedSolomonMaxParityBytes + 1];
    uint8_t T[QCReedSolomonMaxParityBytes + 1];
    memset(C, 0, sizeof(C));
    memset(B, 0, sizeof(B));
    C[0] = 1;
    B[0] = 1;
    int L = 0;
    int m = 1;
    uint8_t b = 1;
    for (int n = 0; n < (int)parityLength; n++) {
        uint8_t discrepancy = syndromes[n];
        for (int i = 1; i <= L; i++) {
            discrepancy ^= QCReedSolomonGFMul(C[i], syndromes[n - i]);
        }
        if (discrepancy == 0) {
            m++;
            continue;
        }
        memcpy(T, C, sizeof(C));
        uint8_t coefficient = QCReedSolomonGFMul(discrepancy, QCReedSolomonGFInv(b));
        for (int i = 0; i + m <= (int)parityLength; i++) {
            C[i + m] ^= QCReedSolomonGFMul(coefficient, B[i]);
        }
        if (2 * L <= n) {
            L = n + 1 - L;
            memcpy(B, T, sizeof(B));
            b = discrepancy;
            m = 1;
        } else {
            m++;
        }
    }
    if (L <= 0 || 2 * L > (int)parityLength || L > (int)codewordLength) {
        return 0;
    }

    // Chien 搜索：找出 Λ(x) 的全部根，得到错误位置及对应的位置因子 X = α^(指数)。
    size_t errorPositions[QCReedSolomonMaxParityBytes];
    uint8_t errorLocators[QCReedSolomonMaxParityBytes];
    int errorCount = 0;
    for (size_t p = 0; p < codewordLength; p++) {
        int exponent = (int)(codewordLength - 1 - p);
        uint8_t root = QCReedSolomonGFPow2((int)((QCReedSolomonGFOrder - (exponent % (int)QCReedSolomonGFOrder)) % (int)QCReedSolomonGFOrder));
        uint8_t value = 0;
        uint8_t power = 1;
        for (int i = 0; i <= L; i++) {
            value ^= QCReedSolomonGFMul(C[i], power);
            power = QCReedSolomonGFMul(power, root);
        }
        if (value == 0) {
            if (errorCount >= L) {
                return 0;
            }
            errorPositions[errorCount] = p;
            errorLocators[errorCount] = QCReedSolomonGFPow2(exponent);
            errorCount++;
        }
    }
    if (errorCount != L) {
        return 0;
    }

    // 解范德蒙德线性方程组：S[i] = Σ_j X_j^i × e_j（i = 0..L-1），求各错误位置的幅值 e_j。
    uint8_t matrix[QCReedSolomonMaxParityBytes][QCReedSolomonMaxParityBytes + 1];
    memset(matrix, 0, sizeof(matrix));
    for (int i = 0; i < L; i++) {
        for (int j = 0; j < L; j++) {
            uint8_t base = errorLocators[j];
            uint8_t power = 1;
            for (int k = 0; k < i; k++) {
                power = QCReedSolomonGFMul(power, base);
            }
            matrix[i][j] = power;
        }
        matrix[i][L] = syndromes[i];
    }
    for (int col = 0; col < L; col++) {
        int pivot = -1;
        for (int row = col; row < L; row++) {
            if (matrix[row][col] != 0) {
                pivot = row;
                break;
            }
        }
        if (pivot < 0) {
            return 0;
        }
        if (pivot != col) {
            for (int c = col; c <= L; c++) {
                uint8_t tmp = matrix[col][c];
                matrix[col][c] = matrix[pivot][c];
                matrix[pivot][c] = tmp;
            }
        }
        uint8_t inverse = QCReedSolomonGFInv(matrix[col][col]);
        for (int c = col; c <= L; c++) {
            matrix[col][c] = QCReedSolomonGFMul(matrix[col][c], inverse);
        }
        for (int row = 0; row < L; row++) {
            if (row == col || matrix[row][col] == 0) {
                continue;
            }
            uint8_t factor = matrix[row][col];
            for (int c = col; c <= L; c++) {
                matrix[row][c] ^= QCReedSolomonGFMul(factor, matrix[col][c]);
            }
        }
    }
    for (int j = 0; j < L; j++) {
        codeword[errorPositions[j]] ^= matrix[j][L];
    }

    // 校验修正后的码字是否满足全部伴随式为 0。
    QCReedSolomonComputeSyndromes(codeword, codewordLength, syndromes, parityLength);
    if (!QCReedSolomonSyndromesAreZero(syndromes, parityLength)) {
        return 0;
    }
    memcpy(data, codeword, dataLength);
    return 1;
}

#endif /* QCWatermarkReedSolomon_h */