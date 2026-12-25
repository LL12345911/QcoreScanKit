//
//  QCDemoSmartImageDecoder.m
//  QcoreScanKitDemo
//
//  智能识别引擎实现：按候选顺序执行解码并汇总命中结果。
//

#import "QCDemoSmartImageDecoder.h"
#import "QCDemoResultFactory.h"
#import <QcoreScanKit/QcoreScanKit.h>

/// 返回智能识别第 step 步对应的引擎名称，用于结果展示。
/// @param step 引擎序号。
/// @return 引擎名称；序号越界返回“未知”。
static NSString *QCDemoSmartEngineName(QCDemoSmartEngineStep step) {
    switch (step) {
        case QCDemoSmartEngineStepQR: return @"QR Code";
        case QCDemoSmartEngineStepOneD: return @"一维码";
        case QCDemoSmartEngineStepTwoD: return @"PDF417 / Data Matrix / Aztec";
        case QCDemoSmartEngineStepMaxiCode: return @"MaxiCode";
        default: return @"未知";
    }
}

/// 智能识别单步：只对指定引擎解码，命中的结果以卡片条目写入 items。
/// 不依赖页面状态，方便在后台线程直接调用。
/// 解码文本为空的候选不计入：一维码引擎在 PDF417、MaxiCode 等二维图上会给出空文本候选，
/// 若不过滤会在第一步误判码类并提前结束。
/// @param image 已整理方向的图片。
/// @param step 引擎序号。
/// @param multiCodeEnabled 是否启用多码识别；NO 时每个引擎只返回首个有效结果。
/// @param items 输出：该引擎命中的结果条目，来源标注为「智能识别」。
/// @param error 输出：该引擎未命中时的错误信息。
static void QCDemoSmartDecodeStep(CGImageRef image,
                                  QCDemoSmartEngineStep step,
                                  BOOL multiCodeEnabled,
                                  NSMutableArray<QCDemoResultItem *> *items,
                                  NSError **error) {
    int maxResults = multiCodeEnabled ? 8 : 1;
    switch (step) {
        case QCDemoSmartEngineStepQR: {
            QCQROptions options = QCQROptionsDefault();
            options.multi = multiCodeEnabled;
            options.maxResults = maxResults;
            NSArray<QCQRResult *> *results = QCQRDecodeAll(image, &options, error);
            for (QCQRResult *item in results) {
                if (item.text.length == 0) {
                    continue;
                }
                [items addObject:QCDemoResultItemFromQR(item, @"智能识别")];
            }
            break;
        }
        case QCDemoSmartEngineStepOneD: {
            QC1DOptions options = QC1DOptionsDefault();
            options.multi = multiCodeEnabled;
            options.maxResults = maxResults;
            NSArray<QC1DResult *> *results = QC1DDecodeAll(image, &options, error);
            for (QC1DResult *item in results) {
                if (item.text.length == 0) {
                    continue;
                }
                [items addObject:QCDemoResultItemFromOneD(item, @"智能识别")];
            }
            break;
        }
        case QCDemoSmartEngineStepTwoD: {
            QC2DOptions options = QC2DOptionsDefault();
            options.multi = multiCodeEnabled;
            options.maxResults = maxResults;
            NSArray<QC2DResult *> *results = QC2DDecodeAll(image, &options, error);
            for (QC2DResult *item in results) {
                if (item.text.length == 0) {
                    continue;
                }
                [items addObject:QCDemoResultItemFromTwoD(item, @"智能识别")];
            }
            break;
        }
        case QCDemoSmartEngineStepMaxiCode: {
            QCMaxiCodeResult *result = QCMaxiCodeDecode(image, error);
            if (result.text.length > 0) {
                [items addObject:QCDemoResultItemFromMaxiCode(result, @"智能识别")];
            }
            break;
        }
        default:
            break;
    }
}

/// 同步执行智能识别：依次尝试各候选引擎并汇总命中的结果与引擎名称。
/// @param image 已整理方向的图片。
/// @param multiCodeEnabled 是否启用多码识别；NO 时每个引擎只返回首个有效结果。
/// @param outEngineName 输出：命中引擎名称，可为 NULL。
/// @param outError 输出：最后一次未命中时的错误信息，可为 NULL。
/// @return 命中的结果卡片条目；未命中时返回空数组。
NSArray<QCDemoResultItem *> *QCDemoSmartDecodeImage(CGImageRef image,
                                                   BOOL multiCodeEnabled,
                                                   NSString * _Nullable * _Nullable outEngineName,
                                                   NSError * _Nullable * _Nullable outError) {
    NSMutableArray<QCDemoResultItem *> *stepItems[QCDemoSmartEngineStepCount];
    for (NSInteger step = 0; step < QCDemoSmartEngineStepCount; step++) {
        stepItems[step] = [NSMutableArray array];
    }
    NSError *lastError = nil;
    for (NSInteger step = 0; step < QCDemoSmartEngineStepCount; step++) {
        NSError *stepError = nil;
        QCDemoSmartDecodeStep(image, (QCDemoSmartEngineStep)step, multiCodeEnabled, stepItems[step], &stepError);
        if (stepError) {
            lastError = stepError;
        }
        if (step == QCDemoSmartEngineStepQR && stepItems[QCDemoSmartEngineStepQR].count > 0) {
            break;
        }
    }
    NSArray<NSNumber *> *adoptedSteps = nil;
    if (stepItems[QCDemoSmartEngineStepQR].count > 0) {
        adoptedSteps = @[@(QCDemoSmartEngineStepQR)];
    } else if (stepItems[QCDemoSmartEngineStepTwoD].count > 0 ||
               stepItems[QCDemoSmartEngineStepMaxiCode].count > 0) {
        adoptedSteps = @[@(QCDemoSmartEngineStepTwoD), @(QCDemoSmartEngineStepMaxiCode)];
    } else {
        adoptedSteps = @[@(QCDemoSmartEngineStepOneD)];
    }
    NSMutableArray<QCDemoResultItem *> *items = [NSMutableArray array];
    NSMutableArray<NSString *> *engineNames = [NSMutableArray array];
    for (NSNumber *stepNumber in adoptedSteps) {
        NSInteger step = stepNumber.integerValue;
        if (stepItems[step].count == 0) {
            continue;
        }
        [items addObjectsFromArray:stepItems[step]];
        [engineNames addObject:QCDemoSmartEngineName((QCDemoSmartEngineStep)step)];
    }
    if (outEngineName != NULL) {
        *outEngineName = [engineNames componentsJoinedByString:@"、"];
    }
    if (outError != NULL) {
        *outError = lastError;
    }
    return [items copy];
}
