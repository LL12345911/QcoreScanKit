//
//  QCBitstream.h
//  QCore
//
//  QR 数据位流解析实现入口：字符集、模式段、ECI、FNC1 与结构化追加。
//  公开接口 QCDecodeBitstream 声明于 QCDecoder.h，实现位于 QCBitstream.m。
//

#import "QCDecoderInternal.h"
#import "QCShiftJISTable.h"

// ---------------------------------------------------------------------------
// 以下为 header-only 实现（仅由对应入口 .m 文件包含一次，避免重复符号）
// ---------------------------------------------------------------------------

static const int QCModeTerminator = 0x0;
static const int QCModeNumeric = 0x1;
static const int QCModeAlphanumeric = 0x2;
static const int QCModeStructuredAppend = 0x3;
static const int QCModeByte = 0x4;
static const int QCModeFNC1First = 0x5;
static const int QCModeECI = 0x7;
static const int QCModeKanji = 0x8;
static const int QCModeFNC1Second = 0x9;

static const char * const kAlnumAlphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:";

/// QCBitError：二维码解码相关计算。
/// @param message 提示文本。
/// @return 返回错误对象；无错误时返回 nil。
static inline NSError *QCBitError(NSString *message) {
    return [NSError errorWithDomain:@"QCoreDecoderErrorDomain"
                               code:2
                           userInfo:@{ NSLocalizedDescriptionKey: message }];
}

typedef struct {
    const uint8_t *data;
    int len;
    int bitPos;
} QCBitReader;

/// QCBitReaderAvailable：二维码解码相关计算。
/// @param br 右下角点。
/// @return 返回计算结果。
static inline int QCBitReaderAvailable(const QCBitReader *br) {
    return br->len * 8 - br->bitPos;
}

/// QCBitReaderReadBits：二维码解码相关计算。
/// @param br 右下角点。
/// @param n 元素数量或迭代次数。
/// @param out 输出结果指针。
/// @param outError 错误输出指针；失败时写入错误对象。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCBitReaderReadBits(QCBitReader *br, int n, uint32_t *out, NSError **outError) {
    if (n < 0 || n > 32) {
        if (outError) {
            *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid bit count %d", n]);
        }
        return NO;
    }
    if (n == 0) {
        *out = 0;
        return YES;
    }
    if (QCBitReaderAvailable(br) < n) {
        if (outError) { *outError = QCBitError(@"bitstream: unexpected end of data"); }
        return NO;
    }
    uint32_t result = 0;
    while (n > 0) {
        int byteIdx = br->bitPos >> 3;
        int bitOff = br->bitPos & 7;
        int remInByte = 8 - bitOff;
        int take = n;
        if (take > remInByte) { take = remInByte; }
        int shift = remInByte - take;
        uint8_t mask = (uint8_t)((1u << take) - 1u);
        uint8_t chunk = (uint8_t)((br->data[byteIdx] >> shift) & mask);
        result = (result << take) | (uint32_t)chunk;
        br->bitPos += take;
        n -= take;
    }
    *out = result;
    return YES;
}

/// QCVersionTier：二维码解码相关计算。
/// @param version 二维码版本号（1..40）。
/// @return 返回计算结果。
static inline int QCVersionTier(int version) {
    if (version <= 9) { return 0; }
    if (version <= 26) { return 1; }
    return 2;
}

/// QCCharCountBits：二维码解码相关计算。
/// @param mode 模式值。
/// @param version 二维码版本号（1..40）。
/// @return 返回计算结果。
static inline int QCCharCountBits(int mode, int version) {
    int t = QCVersionTier(version);
    switch (mode) {
        case QCModeNumeric:      return (int[]){10, 12, 14}[t];
        case QCModeAlphanumeric: return (int[]){9, 11, 13}[t];
        case QCModeByte:         return (int[]){8, 16, 16}[t];
        case QCModeKanji:        return (int[]){8, 10, 12}[t];
        default:                 return 0;
    }
}

/// 向 NSMutableData 追加一个 Unicode 标量的 UTF-8 编码。
/// @param dst 输出缓冲区或目标数组。
/// @param r 半径或行索引。
static inline void QCAppendRuneUTF8(NSMutableData *dst, uint32_t r) {
    uint8_t buf[4];
    int n = 0;
    if (r <= 0x7F) {
        buf[0] = (uint8_t)r;
        n = 1;
    } else if (r <= 0x7FF) {
        buf[0] = (uint8_t)(0xC0 | (r >> 6));
        buf[1] = (uint8_t)(0x80 | (r & 0x3F));
        n = 2;
    } else if (r <= 0xFFFF) {
        buf[0] = (uint8_t)(0xE0 | (r >> 12));
        buf[1] = (uint8_t)(0x80 | ((r >> 6) & 0x3F));
        buf[2] = (uint8_t)(0x80 | (r & 0x3F));
        n = 3;
    } else {
        buf[0] = (uint8_t)(0xF0 | (r >> 18));
        buf[1] = (uint8_t)(0x80 | ((r >> 12) & 0x3F));
        buf[2] = (uint8_t)(0x80 | ((r >> 6) & 0x3F));
        buf[3] = (uint8_t)(0x80 | (r & 0x3F));
        n = 4;
    }
    [dst appendBytes:buf length:(NSUInteger)n];
}

/// QCLookupShiftJIS：二维码解码相关计算。
/// @param b1 第二条边起点。
/// @param b2 第二条边终点。
/// @return 返回计算结果。
static inline uint32_t QCLookupShiftJIS(uint8_t b1, uint8_t b2) {
    int row;
    if (b1 >= 0x81 && b1 <= 0x9F) {
        row = (int)(b1 - 0x81);
    } else if (b1 >= 0xE0 && b1 <= 0xFC) {
        row = (int)(b1 - 0xE0) + 31;
    } else {
        return 0;
    }
    if (b2 < 0x40 || b2 > 0xFC || b2 == 0x7F) {
        return 0;
    }
    int col = (int)(b2 - 0x40);
    if (b2 > 0x7F) { col--; }
    if (row < 0 || row >= 60 || col < 0 || col >= 188) { return 0; }
    return (uint32_t)QCShiftJISTable[row][col];
}

/// QCIsValidUTF8：二维码解码相关计算。
/// @param bytes 字节数组。
/// @param len 数据长度。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCIsValidUTF8(const uint8_t *bytes, int len) {
    if (len == 0) { return YES; }
    NSData *d = [NSData dataWithBytesNoCopy:(void *)bytes length:(NSUInteger)len freeWhenDone:NO];
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] != nil;
}

/// 尝试按 Shift-JIS 解码；成功时把 UTF-8 文本追加到 out，返回 YES。
/// @param seg 待解码字节段指针。
/// @param len 数据长度。
/// @param out 输出结果指针。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCTryDecodeShiftJIS(const uint8_t *seg, int len, NSMutableData *out) {
    NSMutableData *sb = [NSMutableData dataWithCapacity:(NSUInteger)len];
    for (int i = 0; i < len; i++) {
        uint8_t b1 = seg[i];
        if (b1 < 0x80) {
            [sb appendBytes:&b1 length:1];
        } else if (b1 >= 0xA1 && b1 <= 0xDF) {
            QCAppendRuneUTF8(sb, (uint32_t)(0xFF61 + (int)(b1 - 0xA1)));
        } else if ((b1 >= 0x81 && b1 <= 0x9F) || (b1 >= 0xE0 && b1 <= 0xFC)) {
            if (i + 1 >= len) { return NO; }
            uint8_t b2 = seg[i + 1];
            uint32_t r = QCLookupShiftJIS(b1, b2);
            if (r == 0) { return NO; }
            QCAppendRuneUTF8(sb, r);
            i++;
        } else {
            return NO;
        }
    }
    [out appendData:sb];
    return YES;
}

/// QCDecodeLatin1Append：二维码解码相关计算。
/// @param seg 待解码字节段指针。
/// @param len 数据长度。
/// @param out 输出结果指针。
static inline void QCDecodeLatin1Append(const uint8_t *seg, int len, NSMutableData *out) {
    for (int i = 0; i < len; i++) {
        QCAppendRuneUTF8(out, (uint32_t)seg[i]);
    }
}

/// 将 ZXing CharacterSetECI 的 ECI 编号映射为 Foundation 字符集名称。
/// 对应 ZXing `common/CharacterSetECI.java`（Apache-2.0）中的 ECI 值表。
/// @param eci ECI 编号。
/// @return 返回 IANA 字符集名称；未知 ECI 返回 nil。
static inline NSString *QCCharsetNameForECI(int eci) {
    switch (eci) {
        case 0: case 2: return @"IBM437";
        case 1: case 3: return @"ISO-8859-1";
        case 4: return @"ISO-8859-2";
        case 5: return @"ISO-8859-3";
        case 6: return @"ISO-8859-4";
        case 7: return @"ISO-8859-5";
        case 8: return @"ISO-8859-6";
        case 9: return @"ISO-8859-7";
        case 10: return @"ISO-8859-8";
        case 11: return @"ISO-8859-9";
        case 12: return @"ISO-8859-10";
        case 13: return @"ISO-8859-11";
        case 15: return @"ISO-8859-13";
        case 16: return @"ISO-8859-14";
        case 17: return @"ISO-8859-15";
        case 18: return @"ISO-8859-16";
        case 20: return @"Shift_JIS";
        case 21: return @"windows-1250";
        case 22: return @"windows-1251";
        case 23: return @"windows-1252";
        case 24: return @"windows-1256";
        case 25: return @"UTF-16BE";
        case 26: return @"UTF-8";
        case 27: case 170: return @"US-ASCII";
        case 28: return @"Big5";
        case 29: return @"GB18030";
        case 30: return @"EUC-KR";
        default: return nil;
    }
}

/// 使用指定 NSStringEncoding 严格解码字节并追加为 UTF-8 文本。
/// @param seg 原始字节。
/// @param len 字节长度。
/// @param encoding Foundation 字符串编码。
/// @param out 输出 UTF-8 缓冲。
/// @return YES 表示解码成功, NO 表示字节不符合该编码。
static inline BOOL QCAppendBytesWithEncoding(const uint8_t *seg, int len, NSStringEncoding encoding, NSMutableData *out) {
    if (len <= 0) { return YES; }
    if (encoding == 0) { return NO; }
    NSData *data = [NSData dataWithBytes:seg length:(NSUInteger)len];
    NSString *decoded = [[NSString alloc] initWithData:data encoding:encoding];
    if (!decoded) { return NO; }
    NSData *utf8 = [decoded dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) { return NO; }
    [out appendData:utf8];
    return YES;
}

/// 使用 IANA 字符集名称解码并追加 UTF-8 文本。
/// @param seg 原始字节。
/// @param len 字节长度。
/// @param name IANA 字符集名称。
/// @param out 输出 UTF-8 缓冲。
/// @return YES 表示解码成功。
static inline BOOL QCAppendBytesWithCharsetName(const uint8_t *seg, int len, NSString *name, NSMutableData *out) {
    if (!name || len <= 0) { return len <= 0; }
    CFStringEncoding cf = CFStringConvertIANACharSetNameToEncoding((__bridge CFStringRef)name);
    if (cf == kCFStringEncodingInvalidId) { return NO; }
    NSStringEncoding encoding = CFStringConvertEncodingToNSStringEncoding(cf);
    return QCAppendBytesWithEncoding(seg, len, encoding, out);
}

/// 字节段无 ECI 时的字符集猜测，移植自 ZXing `common/StringUtils.java` 的 `guessCharset`（Apache-2.0）。
/// 保持原有优先级：合法 UTF-8 优先；否则按 ZXing 的统计启发式在 Shift_JIS 与 ISO-8859-1 之间选择，最后兜底 Latin-1。
/// @param bytes 输入字节。
/// @param len 字节长度。
/// @return 0 表示 UTF-8，1 表示 Shift_JIS，2 表示 ISO-8859-1。
static inline int QCGuessByteEncoding(const uint8_t *bytes, int len) {
    BOOL canBeISO88591 = YES;
    BOOL canBeShiftJIS = YES;
    BOOL canBeUTF8 = YES;
    int utf8BytesLeft = 0;
    int utf2BytesChars = 0;
    int utf3BytesChars = 0;
    int utf4BytesChars = 0;
    int sjisBytesLeft = 0;
    int sjisKatakanaChars = 0;
    int sjisCurKatakanaWordLength = 0;
    int sjisCurDoubleBytesWordLength = 0;
    int sjisMaxKatakanaWordLength = 0;
    int sjisMaxDoubleBytesWordLength = 0;
    int isoHighOther = 0;
    BOOL utf8bom = (len > 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF);
    for (int i = 0; i < len && (canBeISO88591 || canBeShiftJIS || canBeUTF8); i++) {
        int value = bytes[i] & 0xFF;
        if (canBeUTF8) {
            if (utf8BytesLeft > 0) {
                if ((value & 0xC0) != 0x80) { canBeUTF8 = NO; }
                else { utf8BytesLeft--; }
            } else if ((value & 0x80) != 0) {
                if ((value & 0x40) == 0) {
                    canBeUTF8 = NO;
                } else {
                    utf8BytesLeft++;
                    if ((value & 0x20) == 0) {
                        utf2BytesChars++;
                    } else {
                        utf8BytesLeft++;
                        if ((value & 0x10) == 0) {
                            utf3BytesChars++;
                        } else {
                            utf8BytesLeft++;
                            if ((value & 0x08) == 0) {
                                utf4BytesChars++;
                            } else {
                                canBeUTF8 = NO;
                            }
                        }
                    }
                }
            }
        }
        if (canBeISO88591) {
            if (value > 0x7F && value < 0xA0) {
                canBeISO88591 = NO;
            } else if (value > 0x9F && (value < 0xC0 || value == 0xD7 || value == 0xF7)) {
                isoHighOther++;
            }
        }
        if (canBeShiftJIS) {
            if (sjisBytesLeft > 0) {
                if (value < 0x40 || value == 0x7F || value > 0xFC) { canBeShiftJIS = NO; }
                else { sjisBytesLeft--; }
            } else if (value == 0x80 || value == 0xA0 || value > 0xEF) {
                canBeShiftJIS = NO;
            } else if (value > 0xA0 && value < 0xE0) {
                sjisKatakanaChars++;
                sjisCurDoubleBytesWordLength = 0;
                sjisCurKatakanaWordLength++;
                if (sjisCurKatakanaWordLength > sjisMaxKatakanaWordLength) {
                    sjisMaxKatakanaWordLength = sjisCurKatakanaWordLength;
                }
            } else if (value > 0x7F) {
                sjisBytesLeft++;
                sjisCurKatakanaWordLength = 0;
                sjisCurDoubleBytesWordLength++;
                if (sjisCurDoubleBytesWordLength > sjisMaxDoubleBytesWordLength) {
                    sjisMaxDoubleBytesWordLength = sjisCurDoubleBytesWordLength;
                }
            } else {
                sjisCurKatakanaWordLength = 0;
                sjisCurDoubleBytesWordLength = 0;
            }
        }
    }
    if (canBeUTF8 && utf8BytesLeft > 0) { canBeUTF8 = NO; }
    if (canBeShiftJIS && sjisBytesLeft > 0) { canBeShiftJIS = NO; }
    if (canBeUTF8 && (utf8bom || utf2BytesChars + utf3BytesChars + utf4BytesChars > 0)) {
        return 0;
    }
    if (canBeShiftJIS && (sjisMaxKatakanaWordLength >= 3 || sjisMaxDoubleBytesWordLength >= 3)) {
        return 1;
    }
    if (canBeISO88591 && canBeShiftJIS) {
        return ((sjisMaxKatakanaWordLength == 2 && sjisKatakanaChars == 2) || isoHighOther * 10 >= len) ? 1 : 2;
    }
    if (canBeISO88591) { return 2; }
    if (canBeShiftJIS) { return 1; }
    if (canBeUTF8) { return 0; }
    return 2;
}

/// 解码字节段并把 UTF-8 文本追加到 out。
/// 支持 ZXing CharacterSetECI 定义的常见 ECI 字符集，并在无 ECI 时使用 ZXing 字符集启发式。
/// @param seg 待解码字节段指针。
/// @param len 数据长度。
/// @param eci 扩展通道解释（ECI）字符集编号。
/// @param out 输出结果指针。
/// @param outError 错误输出指针；失败时写入错误对象。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
static inline BOOL QCDecodeByteSegment(const uint8_t *seg, int len, int eci, NSMutableData *out, NSError **outError) {
    switch (eci) {
        case 26: { // UTF-8
            if (!QCIsValidUTF8(seg, len)) {
                if (outError) { *outError = QCBitError(@"bitstream: invalid segment data: invalid UTF-8 in ECI 26 segment"); }
                return NO;
            }
            if (len > 0) { [out appendBytes:seg length:(NSUInteger)len]; }
            return YES;
        }
        case 20: { // Shift-JIS（使用内置映射表，保证与既有 Kanji 路径一致）
            if (!QCTryDecodeShiftJIS(seg, len, out)) {
                if (outError) { *outError = QCBitError(@"bitstream: invalid segment data: invalid Shift-JIS in ECI 20 segment"); }
                return NO;
            }
            return YES;
        }
        case -1: {
            // 无 ECI：保留原有 UTF-8 优先逻辑；非 UTF-8 时采用 ZXing StringUtils 的编码猜测启发式。
            if (QCIsValidUTF8(seg, len)) {
                if (len > 0) { [out appendBytes:seg length:(NSUInteger)len]; }
                return YES;
            }
            if (len >= 2 && ((seg[0] == 0xFE && seg[1] == 0xFF) || (seg[0] == 0xFF && seg[1] == 0xFE))) {
                BOOL be = (seg[0] == 0xFE);
                if (QCAppendBytesWithEncoding(seg, len, be ? NSUTF16BigEndianStringEncoding : NSUTF16LittleEndianStringEncoding, out)) {
                    return YES;
                }
            }
            int guessed = QCGuessByteEncoding(seg, len);
            if (guessed == 1 && QCTryDecodeShiftJIS(seg, len, out)) {
                return YES;
            }
            QCDecodeLatin1Append(seg, len, out);
            return YES;
        }
        default: {
            NSString *charsetName = QCCharsetNameForECI(eci);
            if (charsetName != nil) {
                if (QCAppendBytesWithCharsetName(seg, len, charsetName, out)) {
                    return YES;
                }
                // 兼容旧实现：字符集解码失败时回退到 UTF-8 优先 / Latin-1，确保不削弱历史可解码码值。
                if (QCIsValidUTF8(seg, len)) {
                    if (len > 0) { [out appendBytes:seg length:(NSUInteger)len]; }
                    return YES;
                }
                QCDecodeLatin1Append(seg, len, out);
                return YES;
            }
            // 未知 ECI：沿用原有兼容策略（合法 UTF-8 优先，其次 Latin-1）。
            if (QCIsValidUTF8(seg, len)) {
                if (len > 0) { [out appendBytes:seg length:(NSUInteger)len]; }
                return YES;
            }
            QCDecodeLatin1Append(seg, len, out);
            return YES;
        }
    }
}

/// QCDecodeBitstream：二维码解码相关计算。
/// @param data 输入数据。
/// @param length 数据长度。
/// @param version 二维码版本号（1..40）。
/// @param outText 解码文本输出指针。
/// @param outRawBytes 原始字节数据输出指针。
/// @param outError 错误输出指针；失败时写入错误对象。
/// @return YES 表示成功或条件成立，NO 表示失败或条件不成立。
BOOL QCDecodeBitstream(const uint8_t *data, int length, int version,
                       NSString **outText, NSData **outRawBytes, NSError **outError) {
    if (version < 1 || version > 40) {
        if (outError) {
            *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid version %d", version]);
        }
        return NO;
    }
    if (length == 0) {
        if (outError) { *outError = QCBitError(@"bitstream: unexpected end of data"); }
        return NO;
    }

    QCBitReader br;
    br.data = data;
    br.len = length;
    br.bitPos = 0;
    NSMutableData *sb = [NSMutableData data];
    NSMutableData *rawBytes = [NSMutableData data];
    int eci = -1;
    BOOL hasFNC1 = NO;
    NSError *err = nil;
    uint32_t v = 0;

    for (;;) {
        if (QCBitReaderAvailable(&br) < 4) {
            // 剩余不足 4 位：若尚未解出任何数据，剩余位必须全为 0。
            if (!QCBitReaderReadBits(&br, QCBitReaderAvailable(&br), &v, &err)) {
                if (outError) { *outError = err; }
                return NO;
            }
            if (sb.length == 0 && rawBytes.length == 0 && v != 0) {
                if (outError) { *outError = QCBitError(@"bitstream: invalid trailing padding"); }
                return NO;
            }
            break;
        }

        if (!QCBitReaderReadBits(&br, 4, &v, &err)) {
            if (outError) { *outError = err; }
            return NO;
        }
        int mode = (int)v;

        if (mode == QCModeTerminator) {
            if (sb.length == 0 && rawBytes.length == 0) {
                int remBits = br.bitPos & 7;
                if (remBits != 0) {
                    uint32_t pad = 0;
                    if (!QCBitReaderReadBits(&br, 8 - remBits, &pad, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    if (pad != 0) {
                        if (outError) { *outError = QCBitError(@"bitstream: invalid trailing padding"); }
                        return NO;
                    }
                }
                int byteIdx = br.bitPos >> 3;
                BOOL expectEC = YES;
                for (; byteIdx < length; byteIdx++) {
                    uint8_t want = 0x11;
                    if (expectEC) { want = 0xEC; }
                    if (data[byteIdx] != want) {
                        if (outError) { *outError = QCBitError(@"bitstream: invalid trailing padding"); }
                        return NO;
                    }
                    expectEC = !expectEC;
                }
            }
            break;
        }

        switch (mode) {
            case QCModeNumeric: {
                int cntBits = QCCharCountBits(mode, version);
                uint32_t cntVal = 0;
                if (!QCBitReaderReadBits(&br, cntBits, &cntVal, &err)) {
                    if (outError) { *outError = err; }
                    return NO;
                }
                int count = (int)cntVal;
                while (count >= 3) {
                    uint32_t t = 0;
                    if (!QCBitReaderReadBits(&br, 10, &t, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    if (t >= 1000) {
                        if (outError) {
                            *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid segment data: numeric triplet %u >= 1000", t]);
                        }
                        return NO;
                    }
                    uint8_t b[3] = { (uint8_t)('0' + t / 100), (uint8_t)('0' + (t / 10) % 10), (uint8_t)('0' + t % 10) };
                    [sb appendBytes:b length:3];
                    [rawBytes appendBytes:b length:3];
                    count -= 3;
                }
                if (count == 2) {
                    uint32_t t = 0;
                    if (!QCBitReaderReadBits(&br, 7, &t, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    if (t >= 100) {
                        if (outError) {
                            *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid segment data: numeric pair %u >= 100", t]);
                        }
                        return NO;
                    }
                    uint8_t b[2] = { (uint8_t)('0' + t / 10), (uint8_t)('0' + t % 10) };
                    [sb appendBytes:b length:2];
                    [rawBytes appendBytes:b length:2];
                } else if (count == 1) {
                    uint32_t t = 0;
                    if (!QCBitReaderReadBits(&br, 4, &t, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    if (t >= 10) {
                        if (outError) {
                            *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid segment data: numeric digit %u >= 10", t]);
                        }
                        return NO;
                    }
                    uint8_t ch = (uint8_t)('0' + t);
                    [sb appendBytes:&ch length:1];
                    [rawBytes appendBytes:&ch length:1];
                }
                break;
            }

            case QCModeAlphanumeric: {
                int cntBits = QCCharCountBits(mode, version);
                uint32_t cntVal = 0;
                if (!QCBitReaderReadBits(&br, cntBits, &cntVal, &err)) {
                    if (outError) { *outError = err; }
                    return NO;
                }
                int count = (int)cntVal;
                NSMutableData *seg = [NSMutableData dataWithCapacity:(NSUInteger)count];
                while (count >= 2) {
                    uint32_t t = 0;
                    if (!QCBitReaderReadBits(&br, 11, &t, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    if (t >= 45 * 45) {
                        if (outError) {
                            *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid segment data: alnum pair %u >= 2025", t]);
                        }
                        return NO;
                    }
                    uint8_t pair[2] = { (uint8_t)kAlnumAlphabet[t / 45], (uint8_t)kAlnumAlphabet[t % 45] };
                    [seg appendBytes:pair length:2];
                    count -= 2;
                }
                if (count == 1) {
                    uint32_t t = 0;
                    if (!QCBitReaderReadBits(&br, 6, &t, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    if (t >= 45) {
                        if (outError) {
                            *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid segment data: alnum char %u >= 45", t]);
                        }
                        return NO;
                    }
                    uint8_t ch = (uint8_t)kAlnumAlphabet[t];
                    [seg appendBytes:&ch length:1];
                }
                const uint8_t *segBytes = (const uint8_t *)seg.bytes;
                int segLen = (int)seg.length;
                if (hasFNC1) {
                    for (int i = 0; i < segLen; i++) {
                        if (segBytes[i] == '%') {
                            if (i + 1 < segLen && segBytes[i + 1] == '%') {
                                uint8_t pct = '%';
                                [sb appendBytes:&pct length:1];
                                [rawBytes appendBytes:&pct length:1];
                                i++;
                            } else {
                                uint8_t gs = 0x1D;
                                [sb appendBytes:&gs length:1];
                                [rawBytes appendBytes:&gs length:1];
                            }
                        } else {
                            uint8_t ch = segBytes[i];
                            [sb appendBytes:&ch length:1];
                            [rawBytes appendBytes:&ch length:1];
                        }
                    }
                } else {
                    if (segLen > 0) {
                        [sb appendBytes:segBytes length:(NSUInteger)segLen];
                        [rawBytes appendBytes:segBytes length:(NSUInteger)segLen];
                    }
                }
                break;
            }

            case QCModeByte: {
                int cntBits = QCCharCountBits(mode, version);
                uint32_t cntVal = 0;
                if (!QCBitReaderReadBits(&br, cntBits, &cntVal, &err)) {
                    if (outError) { *outError = err; }
                    return NO;
                }
                int count = (int)cntVal;
                NSMutableData *seg = [NSMutableData dataWithLength:(NSUInteger)count];
                uint8_t *segBytes = (uint8_t *)seg.mutableBytes;
                for (int i = 0; i < count; i++) {
                    uint32_t t = 0;
                    if (!QCBitReaderReadBits(&br, 8, &t, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    segBytes[i] = (uint8_t)t;
                }
                if (count > 0) {
                    [rawBytes appendBytes:segBytes length:(NSUInteger)count];
                }
                if (!QCDecodeByteSegment(segBytes, count, eci, sb, &err)) {
                    if (outError) { *outError = err; }
                    return NO;
                }
                break;
            }

            case QCModeKanji: {
                int cntBits = QCCharCountBits(mode, version);
                uint32_t cntVal = 0;
                if (!QCBitReaderReadBits(&br, cntBits, &cntVal, &err)) {
                    if (outError) { *outError = err; }
                    return NO;
                }
                int count = (int)cntVal;
                for (int i = 0; i < count; i++) {
                    uint32_t t = 0;
                    if (!QCBitReaderReadBits(&br, 13, &t, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    uint32_t low = t % 0xC0;
                    if (low > 0xBC || low == 0x3F) {
                        if (outError) {
                            *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid segment data: invalid kanji code 0x%04x", t]);
                        }
                        return NO;
                    }
                    uint32_t assembled = ((t / 0xC0) << 8) | low;
                    uint32_t sjis;
                    if (assembled < 0x1F00) {
                        sjis = assembled + 0x8140;
                    } else {
                        sjis = assembled + 0xC140;
                    }
                    uint32_t r = QCLookupShiftJIS((uint8_t)(sjis >> 8), (uint8_t)sjis);
                    if (r == 0) {
                        if (outError) {
                            *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid segment data: unmapped kanji shift-jis 0x%04x", sjis]);
                        }
                        return NO;
                    }
                    QCAppendRuneUTF8(sb, r);
                    QCAppendRuneUTF8(rawBytes, r);
                }
                break;
            }

            case QCModeECI: {
                uint32_t b1 = 0;
                if (!QCBitReaderReadBits(&br, 8, &b1, &err)) {
                    if (outError) { *outError = err; }
                    return NO;
                }
                if ((b1 & 0x80) == 0) {
                    eci = (int)(b1 & 0x7F);
                } else if ((b1 & 0xC0) == 0x80) {
                    uint32_t b2 = 0;
                    if (!QCBitReaderReadBits(&br, 8, &b2, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    eci = ((int)(b1 & 0x3F) << 8) | (int)b2;
                } else if ((b1 & 0xE0) == 0xC0) {
                    uint32_t b23 = 0;
                    if (!QCBitReaderReadBits(&br, 16, &b23, &err)) {
                        if (outError) { *outError = err; }
                        return NO;
                    }
                    eci = ((int)(b1 & 0x1F) << 16) | (int)b23;
                } else {
                    if (outError) {
                        *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid segment data: invalid ECI header 0x%02x", b1]);
                    }
                    return NO;
                }
                if (eci > 999999) {
                    if (outError) {
                        *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid segment data: ECI assignment %d > 999999", eci]);
                    }
                    return NO;
                }
                break;
            }

            case QCModeStructuredAppend: {
                uint32_t dummy = 0;
                if (!QCBitReaderReadBits(&br, 16, &dummy, &err)) {
                    if (outError) { *outError = err; }
                    return NO;
                }
                break;
            }

            case QCModeFNC1First:
                hasFNC1 = YES;
                break;

            case QCModeFNC1Second: {
                uint32_t dummy = 0;
                if (!QCBitReaderReadBits(&br, 8, &dummy, &err)) {
                    if (outError) { *outError = err; }
                    return NO;
                }
                hasFNC1 = YES;
                break;
            }

            default:
                if (outError) {
                    *outError = QCBitError([NSString stringWithFormat:@"bitstream: invalid mode indicator: 0x%x", mode]);
                }
                return NO;
        }
    }

    if (outText) {
        NSString *text = sb.length > 0 ? [[NSString alloc] initWithData:sb encoding:NSUTF8StringEncoding] : @"";
        if (text == nil) {
            text = [[NSString alloc] initWithData:sb encoding:NSISOLatin1StringEncoding] ?: @"";
        }
        *outText = text;
    }
    if (outRawBytes) {
        *outRawBytes = [rawBytes copy];
    }
    return YES;
}
