//
//  QCGF256.h
//  QCore
//
//  GF(2^8) 有限域（本原多项式 0x11D）查表与多项式辅助函数。
//

#import "QCDecoderInternal.h"

extern uint8_t QCGFExp[512];
extern uint8_t QCGLog[256];

/// 多项式辅助（升幂表示：p[i] 为 x^i 系数）。返回新分配的缓冲区，调用方 free。
FOUNDATION_EXPORT uint8_t *QCGFPolyAdd(const uint8_t *a, int aLen, const uint8_t *b, int bLen, int *outLen);
FOUNDATION_EXPORT uint8_t *QCGFPolyScale(const uint8_t *p, int len, uint8_t s, int *outLen);
FOUNDATION_EXPORT uint8_t *QCGFPolyMul(const uint8_t *a, int aLen, const uint8_t *b, int bLen, int *outLen);
FOUNDATION_EXPORT uint8_t QCGFPolyEval(const uint8_t *p, int len, uint8_t x);
