//
//  QCDetectorResult.h
//  QCore
//
//  QR 检测结果模型（QCDetectorResult 与 NSValue 结构体包装）实现入口。
//  公开属性与初始化方法见 QCDetector.h，本头仅用于实现文件导入。
//

#import "QCDetector.h"

// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

NS_ASSUME_NONNULL_BEGIN
@interface QCDetectorResult ()
@property (nonatomic, readwrite, copy) NSString *text;
@property (nonatomic, readwrite, copy, nullable) NSData *rawBytes;
@property (nonatomic, readwrite) QCQuad quad;
@property (nonatomic, readwrite) int version;
@property (nonatomic, readwrite, copy) NSString *ecLevel;
@property (nonatomic, readwrite) double orientation;
@property (nonatomic, readwrite) BOOL decoded;
@end
NS_ASSUME_NONNULL_END

NS_ASSUME_NONNULL_BEGIN
@implementation QCDetectorResult
/// 使用指定参数初始化对象实例。
/// @param text 输入文本。
/// @param rawBytes 原始字节数据。
/// @param quad 二维码四角坐标。
/// @param version 二维码版本号（1..40）。
/// @param ecLevel 纠错等级。
/// @param orientation 方向角（度）。
/// @param decoded 是否已成功解码。
/// @return 返回初始化后的对象实例；失败时返回 nil。
- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *_Nullable)rawBytes
                        quad:(QCQuad)quad
                     version:(int)version
                     ecLevel:(NSString *)ecLevel
                 orientation:(double)orientation
                     decoded:(BOOL)decoded {
    self = [super init];
    if (self) {
        _text = [text copy];
        _rawBytes = [rawBytes copy];
        _quad = quad;
        _version = version;
        _ecLevel = [ecLevel copy];
        _orientation = orientation;
        _decoded = decoded;
    }
    return self;
}
@end
NS_ASSUME_NONNULL_END

NS_ASSUME_NONNULL_BEGIN
@implementation NSValue (QCDetector)
/// 执行 qc_valueWithConcentricPattern: 对应的业务逻辑。
/// @param pattern 同心图案数据。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (NSValue *)qc_valueWithConcentricPattern:(QCConcentricPattern)pattern {
    return [NSValue valueWithBytes:&pattern objCType:@encode(QCConcentricPattern)];
}
/// 执行 qc_concentricPatternValue 对应的业务逻辑。
/// @return 返回计算结果结构体。
- (QCConcentricPattern)qc_concentricPatternValue {
    QCConcentricPattern p;
    [self getValue:&p size:sizeof(p)];
    return p;
}
/// 执行 qc_valueWithFinderPatternSet: 对应的业务逻辑。
/// @param set 查找器图案集合体。
/// @return 返回处理结果对象或指针；失败或不存在时返回 nil / NULL。
+ (NSValue *)qc_valueWithFinderPatternSet:(QCFinderPatternSet)set {
    return [NSValue valueWithBytes:&set objCType:@encode(QCFinderPatternSet)];
}
/// 执行 qc_finderPatternSetValue 对应的业务逻辑。
/// @return 返回计算结果结构体。
- (QCFinderPatternSet)qc_finderPatternSetValue {
    QCFinderPatternSet s;
    [self getValue:&s size:sizeof(s)];
    return s;
}
@end
NS_ASSUME_NONNULL_END
