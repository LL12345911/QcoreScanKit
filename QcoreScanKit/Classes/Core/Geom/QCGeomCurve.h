//
//  QCGeomCurve.h
//  QCore
//
//  曲面 / 形变映射：分片单应网格、Coons 曲面片、径向畸变、柱面展开、正弦波位移。
//  由 Go 版 qcore/internal/geom/curve.go 等价迁移。
//

#import <Foundation/Foundation.h>
#import "QCGeom.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 分片单应网格

/// 对齐图案点阵上的分片单应 / 双线性插值网格。
/// ApM 为两轴共用的模块坐标数组，ApP[row*M+col] 为对应图像坐标，
/// valid[row*M+col] 标记该节点是否可信（NULL 表示全部可信）。
@interface QCBilinearTileGrid : NSObject

/// 使用指定参数初始化对象实例。
/// @param apM 升序模块坐标数组（长度 m）
/// @param m 坐标数（网格节点为 m x m）
/// @param apP 图像点数组，布局 apP[row*m+col]
/// @param valid 有效性数组，布局 valid[row*m+col]，可为 NULL
/// @param fallback 缺失节点或退化分片时的回退变换
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithModuleCoords:(const int *)apM
                               count:(int)m
                          imagePts:(const QCPoint *)apP
                             valid:(const BOOL *_Nullable)valid
                          fallback:(QCTransform)fallback NS_DESIGNATED_INITIALIZER;

/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

/// 将模块坐标 (u, v) 映射到图像坐标。
/// @param u 参数 u，用于控制当前方法的处理逻辑。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
- (QCPoint)projectU:(double)u v:(double)v;

@end

#pragma mark - Coons 曲面片

/// 将 [0,dim] x [0,dim] 模块坐标经 4 条边界折线的双线性 Coons 插值映射到曲面四边形。
@interface QCCoonsPatchGrid : NSObject

/// 使用指定参数初始化对象实例。
/// @param dim QR 模块边长（<= 0 时投影恒返回原点）
/// @param top TL->TR 边界折线（至少 1 个点，可为 NULL/0）
/// @param topCount 数量参数 topCount。
/// @param bottom BL->BR 边界折线
/// @param bottomCount 数量参数 bottomCount。
/// @param left TL->BL 边界折线
/// @param leftCount 数量参数 leftCount。
/// @param right TR->BR 边界折线
/// @param rightCount 数量参数 rightCount。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithDim:(int)dim
                        top:(const QCPoint *_Nullable)top topCount:(int)topCount
                     bottom:(const QCPoint *_Nullable)bottom bottomCount:(int)bottomCount
                       left:(const QCPoint *_Nullable)left leftCount:(int)leftCount
                      right:(const QCPoint *_Nullable)right rightCount:(int)rightCount NS_DESIGNATED_INITIALIZER;

/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

/// 投影模块坐标 (u, v)。
/// @param u 参数 u，用于控制当前方法的处理逻辑。
/// @param v 参数 v，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
- (QCPoint)projectU:(double)u v:(double)v;

@end

#pragma mark - 径向畸变

/// Brown-Conrady 两项径向畸变模型（k1、k2），正向映射与 Newton-Raphson 反演。
@interface QCRadialTransform : NSObject

/// 使用指定参数初始化对象实例。
/// @param cx 畸变中心 X
/// @param cy 畸变中心 Y
/// @param normW 水平归一化尺度（0 时正反向均为恒等映射）
/// @param normH 垂直归一化尺度（0 时正反向均为恒等映射）
/// @param k1 参数 k1，用于控制当前方法的处理逻辑。
/// @param k2 参数 k2，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithCx:(double)cx cy:(double)cy normW:(double)normW normH:(double)normH k1:(double)k1 k2:(double)k2 NS_DESIGNATED_INITIALIZER;
/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

/// 无畸变点 -> 畸变源坐标。
/// @param p 输入点。
/// @return 返回计算结果结构体。
- (QCPoint)forward:(QCPoint)p;

/// 畸变源坐标 -> 无畸变点（最多 8 次 Newton 迭代）。
/// @param src 参数 src，用于控制当前方法的处理逻辑。
/// @return 返回计算结果结构体。
- (QCPoint)inverse:(QCPoint)src;

@end

#pragma mark - 柱面变换

/// 柱面展开模型：中心 (cx, cy)、半径 radius、面内轴旋转 tiltX（弧度）、竖直俯仰 tiltY。
@interface QCCylindricalTransform : NSObject

/// 使用指定参数初始化对象实例。
/// @param cx 中心横坐标。
/// @param cy 中心纵坐标。
/// @param radius <= 0 时正向恒等、反向恒失败。
/// @param tiltX 参数 tiltX，用于控制当前方法的处理逻辑。
/// @param tiltY 参数 tiltY，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithCx:(double)cx cy:(double)cy radius:(double)radius tiltX:(double)tiltX tiltY:(double)tiltY NS_DESIGNATED_INITIALIZER;
/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

/// 平面/畸变目标坐标 -> 柱面源坐标。
/// @param p 输入点。
/// @return 返回计算结果结构体。
- (QCPoint)forward:(QCPoint)p;

/// 柱面坐标 -> 平面坐标；|arg| >= 0.999 或 radius <= 0 返回 NO。
/// @param p 输入点。
/// @param outPoint 输出参数 outPoint，用于接收处理结果。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
- (BOOL)inverse:(QCPoint)p result:(QCPoint *)outPoint;

@end

#pragma mark - 正弦波位移

/// 二维正弦波位移模型：
/// Forward(x, y) = (x + ampX*sin(freqX*y + phaseX), y + ampY*sin(freqY*x + phaseY))
@interface QCWaveTransform : NSObject

/// 使用指定参数初始化对象实例。
/// @param ampX 参数 ampX，用于控制当前方法的处理逻辑。
/// @param freqX 参数 freqX，用于控制当前方法的处理逻辑。
/// @param phaseX 参数 phaseX，用于控制当前方法的处理逻辑。
/// @param ampY 参数 ampY，用于控制当前方法的处理逻辑。
/// @param freqY 参数 freqY，用于控制当前方法的处理逻辑。
/// @param phaseY 参数 phaseY，用于控制当前方法的处理逻辑。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithAmpX:(double)ampX freqX:(double)freqX phaseX:(double)phaseX
                        ampY:(double)ampY freqY:(double)freqY phaseY:(double)phaseY NS_DESIGNATED_INITIALIZER;
/// 初始化对象实例。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)init NS_UNAVAILABLE;

/// 执行 forward: 对应的业务逻辑。
/// @param p 输入点。
/// @return 返回计算结果结构体。
- (QCPoint)forward:(QCPoint)p;

/// 固定点迭代反演（最多 32 次，阈值 1e-10）。
/// @param p 输入点。
/// @return 返回计算结果结构体。
- (QCPoint)inverse:(QCPoint)p;

@end

NS_ASSUME_NONNULL_END