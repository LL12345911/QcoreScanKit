//
//  QCVersionTables.h
//  QCore
//
//  QR 版本 / 纠错等级码字与 RS 分块表。
//

#import "QCDecoderInternal.h"

/// [version][ecLevel]，version 1..40，ecLevel 见 QCECLevel。
extern const QCECBlockSpec QCECBlocks[41][4];
