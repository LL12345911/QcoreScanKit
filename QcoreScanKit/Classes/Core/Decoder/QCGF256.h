//
//  QCGF256.h
//  QCore
//
//  GF(2^8) 有限域（本原多项式 0x11D）查表与多项式辅助函数。
//

#import "QCDecoderInternal.h"
#import <stdlib.h>
#import <string.h>

/// GF(2^8) 指数表（长度 512，含 255 周期重复），由 QCGF256.m 的加载构造函数初始化。
extern uint8_t QCGFExp[512];

/// GF(2^8) 对数表（长度 256，0 位置未使用），由 QCGF256.m 的加载构造函数初始化。
extern uint8_t QCGLog[256];

/// GF(2^8) 多项式加法（升幂系数表示：p[i] 为 x^i 系数），结果长度取两输入长度的较大值。
/// @param a 第一个多项式系数数组（可为 NULL，当 aLen 为 0 时）。
/// @param aLen 第一个多项式的系数个数（可为 0）。
/// @param b 第二个多项式系数数组（可为 NULL，当 bLen 为 0 时）。
/// @param bLen 第二个多项式的系数个数（可为 0）。
/// @param outLen 可选输出，成功时写入结果多项式的系数个数 max(aLen, bLen)；失败时写 0。
/// @return 返回新分配的升幂系数数组，调用方负责 free；内存分配失败时返回 NULL。
static inline uint8_t *QCGFPolyAdd(const uint8_t *a, int aLen, const uint8_t *b, int bLen, int *outLen) {
    int n = aLen > bLen ? aLen : bLen;
    uint8_t *out = (uint8_t *)calloc((size_t)(n > 0 ? n : 1), 1);
    if (!out) {
        if (outLen) { *outLen = 0; }
        return NULL;
    }
    if (aLen > 0) { memcpy(out, a, (size_t)aLen); }
    for (int i = 0; i < bLen; i++) {
        out[i] ^= b[i];
    }
    if (outLen) { *outLen = n; }
    return out;
}

/// GF(2^8) 多项式数乘：将多项式 p 的每个系数在域上乘以标量 s。
/// @param p 输入多项式系数数组（升幂表示）。
/// @param len 输入多项式的系数个数。
/// @param s 标量乘数，GF(256) 元素（0..255）；为 0 时输出全零系数。
/// @param outLen 可选输出，成功时写入结果长度 len；失败时写 0。
/// @return 返回新分配的升幂系数数组，调用方负责 free；内存分配失败时返回 NULL。
static inline uint8_t *QCGFPolyScale(const uint8_t *p, int len, uint8_t s, int *outLen) {
    uint8_t *out = (uint8_t *)calloc((size_t)(len > 0 ? len : 1), 1);
    if (!out) {
        if (outLen) { *outLen = 0; }
        return NULL;
    }
    if (s != 0) {
        for (int i = 0; i < len; i++) {
            out[i] = QCGFMul(p[i], s);
        }
    }
    if (outLen) { *outLen = len; }
    return out;
}

/// GF(2^8) 多项式乘法（升幂系数表示下的域卷积）。
/// @param a 第一个多项式系数数组（升幂表示）。
/// @param aLen 第一个多项式的系数个数。
/// @param b 第二个多项式系数数组（升幂表示）。
/// @param bLen 第二个多项式的系数个数。
/// @param outLen 可选输出，成功时写入结果长度 aLen + bLen - 1；任一输入为空或分配失败时写 0。
/// @return 返回新分配的升幂系数数组，调用方负责 free；输入为空或内存分配失败时返回 NULL。
static inline uint8_t *QCGFPolyMul(const uint8_t *a, int aLen, const uint8_t *b, int bLen, int *outLen) {
    if (aLen == 0 || bLen == 0) {
        if (outLen) { *outLen = 0; }
        return NULL;
    }
    int n = aLen + bLen - 1;
    uint8_t *out = (uint8_t *)calloc((size_t)n, 1);
    if (!out) {
        if (outLen) { *outLen = 0; }
        return NULL;
    }
    for (int i = 0; i < aLen; i++) {
        uint8_t av = a[i];
        if (av == 0) { continue; }
        for (int j = 0; j < bLen; j++) {
            uint8_t bv = b[j];
            if (bv != 0) {
                out[i + j] ^= QCGFMul(av, bv);
            }
        }
    }
    if (outLen) { *outLen = n; }
    return out;
}

/// GF(2^8) 多项式求值（Horner 法）。
/// @param p 多项式系数数组（升幂表示，p[i] 为 x^i 系数）。
/// @param len 多项式系数个数；为 0 时按零多项式处理。
/// @param x 代入点，GF(256) 元素（0..255）。
/// @return 返回多项式在 x 处的域值；len 为 0 时返回 0，x 为 0 时返回常数项 p[0]。
static inline uint8_t QCGFPolyEval(const uint8_t *p, int len, uint8_t x) {
    if (len == 0) { return 0; }
    if (x == 0) { return p[0]; }
    uint8_t res = 0;
    for (int i = len - 1; i >= 0; i--) {
        res = QCGFAdd(QCGFMul(res, x), p[i]);
    }
    return res;
}

// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

// GF(256) 查表保持单份共享状态；QCGF256.h 保留字段运算内联辅助函数。
static const int QCGFPrimitive = 0x11D; // x^8 + x^4 + x^3 + x^2 + 1

uint8_t QCGFExp[512] = {0};
uint8_t QCGLog[256] = {0};

__attribute__((constructor)) static void QCGF256InitTable(void) {
    int x = 1;
    for (int i = 0; i < 255; i++) {
        QCGFExp[i] = (uint8_t)x;
        QCGFExp[i + 255] = (uint8_t)x;
        QCGLog[x] = (uint8_t)i;
        x <<= 1;
        if ((x & 0x100) != 0) {
            x ^= QCGFPrimitive;
        }
    }
    QCGFExp[510] = QCGFExp[0];
    QCGFExp[511] = QCGFExp[1];
}
