//
//  QCGF256.m
//  QCore
//
//  GF(2^8) 有限域（本原多项式 0x11D）查表与多项式辅助函数。
//

#import "QCGF256.h"

static const int QCGFPrimitive = 0x11D; // x^8 + x^4 + x^3 + x^2 + 1

uint8_t QCGFExp[512];
uint8_t QCGLog[256];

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

/// 多项式辅助（升幂表示：p[i] 为 x^i 系数）。返回新分配的缓冲区，调用方 free。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param aLen 参数 aLen，用于控制当前方法的处理逻辑。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @param bLen 参数 bLen，用于控制当前方法的处理逻辑。
/// @param outLen 输出参数 outLen，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
uint8_t *QCGFPolyAdd(const uint8_t *a, int aLen, const uint8_t *b, int bLen, int *outLen) {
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

/// QCGFPolyScale：二维码解码相关计算。
/// @param p 输入点。
/// @param len 数据长度。
/// @param s 标量系数。
/// @param outLen 输出参数 outLen，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
uint8_t *QCGFPolyScale(const uint8_t *p, int len, uint8_t s, int *outLen) {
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

/// QCGFPolyMul：二维码解码相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param aLen 参数 aLen，用于控制当前方法的处理逻辑。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @param bLen 参数 bLen，用于控制当前方法的处理逻辑。
/// @param outLen 输出参数 outLen，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
uint8_t *QCGFPolyMul(const uint8_t *a, int aLen, const uint8_t *b, int bLen, int *outLen) {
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

/// QCGFPolyEval：二维码解码相关计算。
/// @param p 输入点。
/// @param len 数据长度。
/// @param x 横坐标。
/// @return 返回计算结果。
uint8_t QCGFPolyEval(const uint8_t *p, int len, uint8_t x) {
    if (len == 0) { return 0; }
    if (x == 0) { return p[0]; }
    uint8_t res = 0;
    for (int i = len - 1; i >= 0; i--) {
        res = QCGFAdd(QCGFMul(res, x), p[i]);
    }
    return res;
}