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
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param aLen 参数 aLen，用于控制当前方法的处理逻辑。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @param bLen 参数 bLen，用于控制当前方法的处理逻辑。
/// @param outLen 输出参数 outLen，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT uint8_t *QCGFPolyAdd(const uint8_t *a, int aLen, const uint8_t *b, int bLen, int *outLen);
/// QCGFPolyScale：二维码解码相关计算。
/// @param p 输入点。
/// @param len 数据长度。
/// @param s 标量系数。
/// @param outLen 输出参数 outLen，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT uint8_t *QCGFPolyScale(const uint8_t *p, int len, uint8_t s, int *outLen);
/// QCGFPolyMul：二维码解码相关计算。
/// @param a 参数 a（几何点、图形或标量输入）。
/// @param aLen 参数 aLen，用于控制当前方法的处理逻辑。
/// @param b 参数 b（几何点、图形或标量输入）。
/// @param bLen 参数 bLen，用于控制当前方法的处理逻辑。
/// @param outLen 输出参数 outLen，用于接收处理结果。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
FOUNDATION_EXPORT uint8_t *QCGFPolyMul(const uint8_t *a, int aLen, const uint8_t *b, int bLen, int *outLen);
/// QCGFPolyEval：二维码解码相关计算。
/// @param p 输入点。
/// @param len 数据长度。
/// @param x 横坐标。
/// @return 返回计算结果。
FOUNDATION_EXPORT uint8_t QCGFPolyEval(const uint8_t *p, int len, uint8_t x);
