//
//  QCMaxiCode.m
//  QcoreScanKit
//
//  MaxiCode（ISO/IEC 16023）编解码实现。
//  位序表、六边形网格与 Reed-Solomon 流程参考 MIT 许可的 Sythos Barcode Suite 实现，
//  并针对 Objective-C / CoreGraphics 改写；本文件不依赖 QR / OneD / TwoD 模块。
//

#import "QCMaxiCode.h"
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

NSErrorDomain const QCMaxiCodeErrorDomain = @"com.qcore.maxicode.error";

enum {
    QCMaxiCodeWidth = 30,
    QCMaxiCodeHeight = 33,
    QCMaxiCodeCodewords = 144,
    QCMaxiCodeMaxPayloadCodewords = 93,
};

/// 30×33 逻辑模块位序表：0 表示定位/定向/留空结构模块，1..864 为数据模块序号。
static const uint16_t QCMaxiCodeGrid[QCMaxiCodeHeight][QCMaxiCodeWidth] = {
    { 122,  121,  128,  127,  134,  133,  140,  139,  146,  145,  152,  151,  158,  157,  164,  163,  170,  169,  176,  175,  182,  181,  188,  187,  194,  193,  200,  199,    0,    0},
    { 124,  123,  130,  129,  136,  135,  142,  141,  148,  147,  154,  153,  160,  159,  166,  165,  172,  171,  178,  177,  184,  183,  190,  189,  196,  195,  202,  201,  817,    0},
    { 126,  125,  132,  131,  138,  137,  144,  143,  150,  149,  156,  155,  162,  161,  168,  167,  174,  173,  180,  179,  186,  185,  192,  191,  198,  197,  204,  203,  819,  818},
    { 284,  283,  278,  277,  272,  271,  266,  265,  260,  259,  254,  253,  248,  247,  242,  241,  236,  235,  230,  229,  224,  223,  218,  217,  212,  211,  206,  205,  820,    0},
    { 286,  285,  280,  279,  274,  273,  268,  267,  262,  261,  256,  255,  250,  249,  244,  243,  238,  237,  232,  231,  226,  225,  220,  219,  214,  213,  208,  207,  822,  821},
    { 288,  287,  282,  281,  276,  275,  270,  269,  264,  263,  258,  257,  252,  251,  246,  245,  240,  239,  234,  233,  228,  227,  222,  221,  216,  215,  210,  209,  823,    0},
    { 290,  289,  296,  295,  302,  301,  308,  307,  314,  313,  320,  319,  326,  325,  332,  331,  338,  337,  344,  343,  350,  349,  356,  355,  362,  361,  368,  367,  825,  824},
    { 292,  291,  298,  297,  304,  303,  310,  309,  316,  315,  322,  321,  328,  327,  334,  333,  340,  339,  346,  345,  352,  351,  358,  357,  364,  363,  370,  369,  826,    0},
    { 294,  293,  300,  299,  306,  305,  312,  311,  318,  317,  324,  323,  330,  329,  336,  335,  342,  341,  348,  347,  354,  353,  360,  359,  366,  365,  372,  371,  828,  827},
    { 410,  409,  404,  403,  398,  397,  392,  391,   80,   79,    0,    0,   14,   13,   38,   37,    3,    0,   45,   44,  110,  109,  386,  385,  380,  379,  374,  373,  829,    0},
    { 412,  411,  406,  405,  400,  399,  394,  393,   82,   81,   41,    0,   16,   15,   40,   39,    4,    0,    0,   46,  112,  111,  388,  387,  382,  381,  376,  375,  831,  830},
    { 414,  413,  408,  407,  402,  401,  396,  395,   84,   83,   42,    0,    0,    0,    0,    0,    6,    5,   48,   47,  114,  113,  390,  389,  384,  383,  378,  377,  832,    0},
    { 416,  415,  422,  421,  428,  427,  104,  103,   56,   55,   17,    0,    0,    0,    0,    0,    0,    0,   21,   20,   86,   85,  434,  433,  440,  439,  446,  445,  834,  833},
    { 418,  417,  424,  423,  430,  429,  106,  105,   58,   57,    0,    0,    0,    0,    0,    0,    0,    0,   23,   22,   88,   87,  436,  435,  442,  441,  448,  447,  835,    0},
    { 420,  419,  426,  425,  432,  431,  108,  107,   60,   59,    0,    0,    0,    0,    0,    0,    0,    0,    0,   24,   90,   89,  438,  437,  444,  443,  450,  449,  837,  836},
    { 482,  481,  476,  475,  470,  469,   49,    0,   31,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    1,   54,   53,  464,  463,  458,  457,  452,  451,  838,    0},
    { 484,  483,  478,  477,  472,  471,   50,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,  466,  465,  460,  459,  454,  453,  840,  839},
    { 486,  485,  480,  479,  474,  473,   52,   51,   32,    0,    0,    0,    0,    0,    0,    0,    0,    0,    0,    2,    0,   43,  468,  467,  462,  461,  456,  455,  841,    0},
    { 488,  487,  494,  493,  500,  499,   98,   97,   62,   61,    0,    0,    0,    0,    0,    0,    0,    0,    0,   27,   92,   91,  506,  505,  512,  511,  518,  517,  843,  842},
    { 490,  489,  496,  495,  502,  501,  100,   99,   64,   63,    0,    0,    0,    0,    0,    0,    0,    0,   29,   28,   94,   93,  508,  507,  514,  513,  520,  519,  844,    0},
    { 492,  491,  498,  497,  504,  503,  102,  101,   66,   65,   18,    0,    0,    0,    0,    0,    0,    0,   19,   30,   96,   95,  510,  509,  516,  515,  522,  521,  846,  845},
    { 560,  559,  554,  553,  548,  547,  542,  541,   74,   73,   33,    0,    0,    0,    0,    0,    0,   11,   68,   67,  116,  115,  536,  535,  530,  529,  524,  523,  847,    0},
    { 562,  561,  556,  555,  550,  549,  544,  543,   76,   75,    0,    0,    8,    7,   36,   35,   12,    0,   70,   69,  118,  117,  538,  537,  532,  531,  526,  525,  849,  848},
    { 564,  563,  558,  557,  552,  551,  546,  545,   78,   77,    0,   34,   10,    9,   26,   25,    0,    0,   72,   71,  120,  119,  540,  539,  534,  533,  528,  527,  850,    0},
    { 566,  565,  572,  571,  578,  577,  584,  583,  590,  589,  596,  595,  602,  601,  608,  607,  614,  613,  620,  619,  626,  625,  632,  631,  638,  637,  644,  643,  852,  851},
    { 568,  567,  574,  573,  580,  579,  586,  585,  592,  591,  598,  597,  604,  603,  610,  609,  616,  615,  622,  621,  628,  627,  634,  633,  640,  639,  646,  645,  853,    0},
    { 570,  569,  576,  575,  582,  581,  588,  587,  594,  593,  600,  599,  606,  605,  612,  611,  618,  617,  624,  623,  630,  629,  636,  635,  642,  641,  648,  647,  855,  854},
    { 728,  727,  722,  721,  716,  715,  710,  709,  704,  703,  698,  697,  692,  691,  686,  685,  680,  679,  674,  673,  668,  667,  662,  661,  656,  655,  650,  649,  856,    0},
    { 730,  729,  724,  723,  718,  717,  712,  711,  706,  705,  700,  699,  694,  693,  688,  687,  682,  681,  676,  675,  670,  669,  664,  663,  658,  657,  652,  651,  858,  857},
    { 732,  731,  726,  725,  720,  719,  714,  713,  708,  707,  702,  701,  696,  695,  690,  689,  684,  683,  678,  677,  672,  671,  666,  665,  660,  659,  654,  653,  859,    0},
    { 734,  733,  740,  739,  746,  745,  752,  751,  758,  757,  764,  763,  770,  769,  776,  775,  782,  781,  788,  787,  794,  793,  800,  799,  806,  805,  812,  811,  861,  860},
    { 736,  735,  742,  741,  748,  747,  754,  753,  760,  759,  766,  765,  772,  771,  778,  777,  784,  783,  790,  789,  796,  795,  802,  801,  808,  807,  814,  813,  862,    0},
    { 738,  737,  744,  743,  750,  749,  756,  755,  762,  761,  768,  767,  774,  773,  780,  779,  786,  785,  792,  791,  798,  797,  804,  803,  810,  809,  816,  815,  864,  863},
};

/// 固定定向暗模块坐标 [x, y]。
static const int QCMaxiCodeOrientationDark[][2] = {
    {28, 0}, {29, 0},
    {10, 9}, {11, 9}, {11, 10},
    {7, 15}, {8, 16},
    {20, 16}, {20, 17},
    {10, 22}, {10, 23},
    {17, 22}, {17, 23},
};
static const int QCMaxiCodeOrientationDarkCount =
    (int)(sizeof(QCMaxiCodeOrientationDark) / sizeof(QCMaxiCodeOrientationDark[0]));

/// 六边形几何常量：模块水平节距为 1，垂直行距为 sqrt(3)/2。
static const double QCMaxiCodeRowStepRatio = 0.86602540378443864676;
static const double QCMaxiCodeHexHeightRatio = 1.15470053837925152902;
static const double QCMaxiCodeSymbolWidthModules = 30.5;
static const double QCMaxiCodeBoundingWidthModules = 30.0;
static const double QCMaxiCodeSymbolHeightModules = 28.867513459481287477;

#pragma mark - 错误与基础工具

/// 构造 MaxiCode 错误。
/// @param code 错误码。
/// @param message 错误描述。
/// @return 返回 NSError 对象。
static NSError *QCMaxiMakeError(QCMaxiCodeErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QCMaxiCodeErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

/// 归一化角度到 (-180, 180]。
/// @param degrees 原始角度。
/// @return 返回归一化后的角度。
static double QCMaxiNormalizeDegrees(double degrees) {
    double value = fmod(degrees, 360.0);
    if (value > 180.0) {
        value -= 360.0;
    } else if (value <= -180.0) {
        value += 360.0;
    }
    return value;
}

#pragma mark - GF(64) 与 Reed-Solomon

static int gQCMaxiExp[126];
static int gQCMaxiLog[64];

/// 初始化 GF(64) 指数/对数表，本原多项式 x^6 + x + 1（0x43）。
static void QCMaxiInitGF(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        memset(gQCMaxiLog, 0, sizeof(gQCMaxiLog));
        int value = 1;
        for (int i = 0; i < 63; i++) {
            gQCMaxiExp[i] = value;
            gQCMaxiLog[value] = i;
            value <<= 1;
            if (value >= 64) {
                value ^= 0x43;
            }
        }
        for (int i = 63; i < 126; i++) {
            gQCMaxiExp[i] = gQCMaxiExp[i - 63];
        }
    });
}

/// GF(64) 乘法。
/// @param a 乘数。
/// @param b 乘数。
/// @return 返回乘积。
static inline int QCMaxiGFMul(int a, int b) {
    if (a == 0 || b == 0) {
        return 0;
    }
    return gQCMaxiExp[gQCMaxiLog[a] + gQCMaxiLog[b]];
}

/// GF(64) 除法。
/// @param a 被除数。
/// @param b 除数；为 0 时返回 0（调用方应先保证非零）。
/// @return 返回商。
static inline int QCMaxiGFDiv(int a, int b) {
    if (a == 0 || b == 0) {
        return 0;
    }
    return gQCMaxiExp[gQCMaxiLog[a] - gQCMaxiLog[b] + 63];
}

/// GF(64) 幂，支持负指数。
/// @param power 指数。
/// @return 返回 generator^power。
static inline int QCMaxiGFExp(int power) {
    int index = power % 63;
    if (index < 0) {
        index += 63;
    }
    return gQCMaxiExp[index];
}

/// 计算 Reed-Solomon 校验码字。
/// @param data 数据码字。
/// @param dataLength 数据码字数量。
/// @param eccLength 校验码字数量。
/// @param parity 输出校验码字缓冲区，长度至少 eccLength。
static void QCMaxiRSEncode(const int *data, int dataLength, int eccLength, int *parity) {
    QCMaxiInitGF();
    if (!data || !parity || dataLength <= 0 || eccLength <= 0 || eccLength >= 120) {
        return;
    }
    int gen[128];
    int next[128];
    memset(gen, 0, sizeof(gen));
    gen[0] = 1;
    int genLength = 1;
    for (int k = 0; k < eccLength; k++) {
        int root = QCMaxiGFExp(1 + k);
        memset(next, 0, sizeof(next));
        for (int i = 0; i < genLength; i++) {
            next[i] ^= gen[i];
            next[i + 1] ^= QCMaxiGFMul(gen[i], root);
        }
        memcpy(gen, next, (size_t)(genLength + 1) * sizeof(int));
        genLength++;
    }

    int work[256];
    if (dataLength + eccLength > 256) {
        return;
    }
    memset(work, 0, sizeof(work));
    for (int i = 0; i < dataLength; i++) {
        work[i] = data[i];
    }
    for (int i = 0; i < dataLength; i++) {
        int coefficient = work[i];
        if (coefficient == 0) {
            continue;
        }
        for (int j = 1; j <= eccLength; j++) {
            work[i + j] ^= QCMaxiGFMul(gen[j], coefficient);
        }
    }
    for (int i = 0; i < eccLength; i++) {
        parity[i] = work[dataLength + i];
    }
}

/// 计算多项式在 x 处的值（系数高次在前）。
/// @param poly 多项式系数。
/// @param length 系数数量。
/// @param x 自变量。
/// @return 返回求值结果。
static int QCMaxiEvalPoly(const int *poly, int length, int x) {
    int acc = 0;
    for (int i = 0; i < length; i++) {
        acc = QCMaxiGFMul(acc, x) ^ poly[i];
    }
    return acc;
}

/// 对 Reed-Solomon 码字原地纠错。
/// @param received 数据 + 校验码字（长度 n），纠错结果原地写回。
/// @param n 码字总长度。
/// @param eccLength 校验码字数量。
/// @param correctedOut 成功时输出纠正数量。
/// @return 纠错成功返回 YES；超过纠错能力或校验失败返回 NO。
static BOOL QCMaxiRSDecode(int *received, int n, int eccLength, int *correctedOut) {
    QCMaxiInitGF();
    if (!received || n <= 0 || eccLength <= 0 || eccLength >= 128 || n > 256) {
        return NO;
    }
    int syndromes[128];
    int damaged = 0;
    for (int i = 0; i < eccLength; i++) {
        syndromes[i] = QCMaxiEvalPoly(received, n, QCMaxiGFExp(1 + i));
        if (syndromes[i] != 0) {
            damaged = 1;
        }
    }
    if (!damaged) {
        if (correctedOut) {
            *correctedOut = 0;
        }
        return YES;
    }

    // Berlekamp-Massey 求错误定位多项式（无已知擦除）。
    int lambda[129];
    int previous[129];
    int temporary[129];
    memset(lambda, 0, sizeof(lambda));
    memset(previous, 0, sizeof(previous));
    lambda[0] = 1;
    previous[0] = 1;
    int errorCount = 0;
    int shift = 1;
    int lastDiscrepancy = 1;
    for (int step = 0; step < eccLength; step++) {
        int discrepancy = syndromes[step];
        for (int i = 1; i <= errorCount; i++) {
            discrepancy ^= QCMaxiGFMul(lambda[i], syndromes[step - i]);
        }
        if (discrepancy == 0) {
            shift++;
            continue;
        }
        int scale = QCMaxiGFDiv(discrepancy, lastDiscrepancy);
        for (int i = 0; i <= eccLength; i++) {
            temporary[i] = lambda[i];
        }
        for (int i = 0; i + shift <= eccLength; i++) {
            if (previous[i] != 0) {
                lambda[i + shift] ^= QCMaxiGFMul(scale, previous[i]);
            }
        }
        if (2 * errorCount <= step) {
            errorCount = step + 1 - errorCount;
            for (int i = 0; i <= eccLength; i++) {
                previous[i] = temporary[i];
            }
            lastDiscrepancy = discrepancy;
            shift = 1;
        } else {
            shift++;
        }
    }
    if (2 * errorCount > eccLength) {
        return NO;
    }

    // Chien 搜索错误位置。
    int positions[128];
    int positionCount = 0;
    for (int p = 0; p < n; p++) {
        int xInverse = QCMaxiGFExp(-p);
        int acc = 0;
        int term = 1;
        for (int i = 0; i <= errorCount; i++) {
            acc ^= QCMaxiGFMul(lambda[i], term);
            term = QCMaxiGFMul(term, xInverse);
        }
        if (acc == 0) {
            if (positionCount >= 128) {
                return NO;
            }
            positions[positionCount++] = p;
        }
    }
    if (positionCount != errorCount) {
        return NO;
    }

    // Forney 计算错误幅值。
    int omega[128];
    for (int i = 0; i < eccLength; i++) {
        int acc = 0;
        for (int j = 0; j <= i && j <= errorCount; j++) {
            acc ^= QCMaxiGFMul(lambda[j], syndromes[i - j]);
        }
        omega[i] = acc;
    }
    for (int k = 0; k < positionCount; k++) {
        int p = positions[k];
        int xInverse = QCMaxiGFExp(-p);
        int numerator = 0;
        int term = 1;
        for (int i = 0; i < eccLength; i++) {
            numerator ^= QCMaxiGFMul(omega[i], term);
            term = QCMaxiGFMul(term, xInverse);
        }
        int denominator = 0;
        term = 1;
        for (int i = 1; i <= errorCount; i++) {
            if (i % 2 == 1) {
                denominator ^= QCMaxiGFMul(lambda[i], term);
            }
            term = QCMaxiGFMul(term, xInverse);
        }
        if (denominator == 0) {
            return NO;
        }
        int magnitude = QCMaxiGFDiv(numerator, denominator);
        int index = n - 1 - p;
        if (index < 0 || index >= n) {
            return NO;
        }
        received[index] ^= magnitude;
    }

    // 纠错后重新校验伴随式，防止超能力损坏被误判为合法码字。
    for (int i = 0; i < eccLength; i++) {
        if (QCMaxiEvalPoly(received, n, QCMaxiGFExp(1 + i)) != 0) {
            return NO;
        }
    }
    if (correctedOut) {
        *correctedOut = errorCount;
    }
    return YES;
}

#pragma mark - MaxiCode 字符集与消息编码

/// Code Set A 值映射；不支持的字符返回 -1。
/// @param cp ISO-8859-1 码点。
/// @return 返回 0..63 符号值或 -1。
static int QCMaxiCodeSetAValue(int cp) {
    if (cp == 28 || cp == 29 || cp == 30) return cp;
    if (cp == 32) return 32;
    if (cp >= 34 && cp <= 58) return cp;
    if (cp >= 48 && cp <= 57) return cp;
    if (cp >= 65 && cp <= 90) return cp - 64;
    return -1;
}

/// Code Set B 值映射；不支持的字符返回 -1。
/// @param cp ISO-8859-1 码点。
/// @return 返回 0..63 符号值或 -1。
static int QCMaxiCodeSetBValue(int cp) {
    if (cp == 96) return 0;
    if (cp >= 97 && cp <= 122) return cp - 96;
    if (cp == 28 || cp == 29 || cp == 30) return cp;
    switch (cp) {
        case 32: return 47;
        case 33: return 53;
        case 44: return 48;
        case 46: return 49;
        case 47: return 50;
        case 58: return 51;
        case 59: return 37;
        case 60: return 38;
        case 61: return 39;
        case 62: return 40;
        case 63: return 41;
        case 64: return 52;
        case 91: return 42;
        case 92: return 43;
        case 93: return 44;
        case 94: return 45;
        case 95: return 46;
        case 123: return 32;
        case 124: return 54;
        case 125: return 34;
        case 126: return 35;
        case 127: return 36;
        default: return -1;
    }
}

/// Code Set C 值映射；不支持的字符返回 -1。
/// @param cp ISO-8859-1 码点。
/// @return 返回 0..63 符号值或 -1。
static int QCMaxiCodeSetCValue(int cp) {
    if (cp >= 192 && cp <= 218) return cp - 192;
    if (cp >= 219 && cp <= 223) return cp - 187;
    if (cp >= 128 && cp <= 137) return cp - 80;
    switch (cp) {
        case 170: return 37;
        case 172: return 38;
        case 177: return 39;
        case 178: return 40;
        case 179: return 41;
        case 181: return 42;
        case 185: return 43;
        case 186: return 44;
        case 188: return 45;
        case 189: return 46;
        case 190: return 47;
        default: return -1;
    }
}

/// Code Set D 值映射；不支持的字符返回 -1。
/// @param cp ISO-8859-1 码点。
/// @return 返回 0..63 符号值或 -1。
static int QCMaxiCodeSetDValue(int cp) {
    if (cp >= 224 && cp <= 250) return cp - 224;
    if (cp >= 251 && cp <= 255) return cp - 219;
    if (cp >= 138 && cp <= 148) return cp - 91;
    switch (cp) {
        case 161: return 37;
        case 168: return 38;
        case 171: return 39;
        case 175: return 40;
        case 176: return 41;
        case 180: return 42;
        case 183: return 43;
        case 184: return 44;
        case 187: return 45;
        case 191: return 46;
        default: return -1;
    }
}

/// Code Set E 值映射；不支持的字符返回 -1。
/// @param cp ISO-8859-1 码点。
/// @return 返回 0..63 符号值或 -1。
static int QCMaxiCodeSetEValue(int cp) {
    if (cp >= 0 && cp <= 26) return cp;
    if (cp == 27) return 30;
    if (cp >= 28 && cp <= 30) return cp + 4;
    if (cp == 31) return 35;
    if (cp == 32) return 59;
    if (cp >= 149 && cp <= 158) return cp - 101;
    switch (cp) {
        case 159: return 36;
        case 160: return 37;
        case 162: return 38;
        case 163: return 39;
        case 164: return 40;
        case 165: return 41;
        case 166: return 42;
        case 167: return 43;
        case 169: return 44;
        case 173: return 45;
        case 174: return 46;
        case 182: return 47;
        default: return -1;
    }
}

/// Code Set A 符号值转字符；无效返回 -1。
/// @param value 符号值。
/// @return 返回 Unicode 码点或 -1。
static int QCMaxiCodeSetACharacter(int value) {
    if (value >= 1 && value <= 26) return value + 64;
    if (value == 28 || value == 29 || value == 30) return value;
    if (value == 32) return 32;
    if (value >= 34 && value <= 58) return value;
    return -1;
}

/// Code Set B 符号值转字符；无效返回 -1。
/// @param value 符号值。
/// @return 返回 Unicode 码点或 -1。
static int QCMaxiCodeSetBCharacter(int value) {
    if (value == 0) return 96;
    if (value >= 1 && value <= 26) return value + 96;
    switch (value) {
        case 32: return 123;
        case 34: return 125;
        case 35: return 126;
        case 36: return 127;
        case 37: return 59;
        case 38: return 60;
        case 39: return 61;
        case 40: return 62;
        case 41: return 63;
        case 42: return 91;
        case 43: return 92;
        case 44: return 93;
        case 45: return 94;
        case 46: return 95;
        case 47: return 32;
        case 48: return 44;
        case 49: return 46;
        case 50: return 47;
        case 51: return 58;
        case 52: return 64;
        case 53: return 33;
        case 54: return 124;
        default: return -1;
    }
}

/// Code Set C 符号值转字符；无效返回 -1。
/// @param value 符号值。
/// @return 返回 Unicode 码点或 -1。
static int QCMaxiCodeSetCCharacter(int value) {
    if (value >= 0 && value <= 26) return value + 192;
    if (value >= 32 && value <= 36) return value + 187;
    if (value >= 48 && value <= 57) return value + 80;
    switch (value) {
        case 37: return 170;
        case 38: return 172;
        case 39: return 177;
        case 40: return 178;
        case 41: return 179;
        case 42: return 181;
        case 43: return 185;
        case 44: return 186;
        case 45: return 188;
        case 46: return 189;
        case 47: return 190;
        default: return -1;
    }
}

/// Code Set D 符号值转字符；无效返回 -1。
/// @param value 符号值。
/// @return 返回 Unicode 码点或 -1。
static int QCMaxiCodeSetDCharacter(int value) {
    if (value >= 0 && value <= 26) return value + 224;
    if (value >= 32 && value <= 36) return value + 219;
    if (value >= 47 && value <= 57) return value + 91;
    switch (value) {
        case 37: return 161;
        case 38: return 168;
        case 39: return 171;
        case 40: return 175;
        case 41: return 176;
        case 42: return 180;
        case 43: return 183;
        case 44: return 184;
        case 45: return 187;
        case 46: return 191;
        default: return -1;
    }
}

/// Code Set E 符号值转字符；无效返回 -1。
/// @param value 符号值。
/// @return 返回 Unicode 码点或 -1。
static int QCMaxiCodeSetECharacter(int value) {
    if (value >= 0 && value <= 26) return value;
    if (value == 30) return 27;
    if (value >= 32 && value <= 34) return value - 4;
    if (value == 35) return 31;
    if (value == 36) return 159;
    if (value == 37) return 160;
    if (value >= 38 && value <= 43) return value + 124;
    if (value == 44) return 169;
    if (value == 45) return 173;
    if (value == 46) return 174;
    if (value == 47) return 182;
    if (value >= 48 && value <= 57) return value + 101;
    if (value == 59) return 32;
    return -1;
}

/// 将扩展 Latin-1 字符映射到 C/D/E 字符集与符号值。
/// @param cp ISO-8859-1 码点。
/// @param outSet 输出字符集编号（60=C、61=D、62=E）。
/// @param outValue 输出符号值。
/// @return 可编码返回 YES。
static BOOL QCMaxiExtendedValue(int cp, int *outSet, int *outValue) {
    int value = QCMaxiCodeSetCValue(cp);
    if (value >= 0) {
        *outSet = 60;
        *outValue = value;
        return YES;
    }
    value = QCMaxiCodeSetDValue(cp);
    if (value >= 0) {
        *outSet = 61;
        *outValue = value;
        return YES;
    }
    value = QCMaxiCodeSetEValue(cp);
    if (value >= 0) {
        *outSet = 62;
        *outValue = value;
        return YES;
    }
    return NO;
}

/// 向码字数组追加一个符号值，越界返回 NO。
/// @param out 输出数组。
/// @param count 当前数量。
/// @param capacity 容量。
/// @param value 符号值。
/// @return 成功返回 YES。
static BOOL QCMaxiAppendWord(int *out, int *count, int capacity, int value) {
    if (*count >= capacity) {
        return NO;
    }
    out[(*count)++] = value & 0x3f;
    return YES;
}

/// 将 ISO-8859-1 字节流编码为 MaxiCode 码字。
/// @param bytes 输入字节。
/// @param length 字节数量。
/// @param outWords 输出码字数组。
/// @param capacity 输出容量。
/// @param outCount 输出码字数量。
/// @param error 错误输出。
/// @return 编码成功返回 YES。
static BOOL QCMaxiEncodeText(const uint8_t *bytes, int length,
                             int *outWords, int capacity, int *outCount,
                             NSError **error) {
    int count = 0;
    int currentSet = 0; // 0 = A, 1 = B
    for (int index = 0; index < length; index++) {
        int cp = (int)bytes[index];
        int a = QCMaxiCodeSetAValue(cp);
        int b = QCMaxiCodeSetBValue(cp);
        if (currentSet == 0) {
            if (a >= 0) {
                if (!QCMaxiAppendWord(outWords, &count, capacity, a)) {
                    if (error) {
                        *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeTooLong, @"MaxiCode 生成失败：文本超出容量。");
                    }
                    return NO;
                }
            } else if (b >= 0) {
                if (!QCMaxiAppendWord(outWords, &count, capacity, 63) ||
                    !QCMaxiAppendWord(outWords, &count, capacity, b)) {
                    if (error) {
                        *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeTooLong, @"MaxiCode 生成失败：文本超出容量。");
                    }
                    return NO;
                }
                currentSet = 1;
            } else {
                int set = 0;
                int value = 0;
                if (!QCMaxiExtendedValue(cp, &set, &value)) {
                    if (error) {
                        *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeInvalidText,
                                                 [NSString stringWithFormat:@"MaxiCode 生成失败：字符 U+%04X 不可编码。", cp]);
                    }
                    return NO;
                }
                if (!QCMaxiAppendWord(outWords, &count, capacity, set) ||
                    !QCMaxiAppendWord(outWords, &count, capacity, value)) {
                    if (error) {
                        *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeTooLong, @"MaxiCode 生成失败：文本超出容量。");
                    }
                    return NO;
                }
            }
        } else {
            if (b >= 0) {
                if (!QCMaxiAppendWord(outWords, &count, capacity, b)) {
                    if (error) {
                        *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeTooLong, @"MaxiCode 生成失败：文本超出容量。");
                    }
                    return NO;
                }
            } else if (a >= 0) {
                if (!QCMaxiAppendWord(outWords, &count, capacity, 63) ||
                    !QCMaxiAppendWord(outWords, &count, capacity, a)) {
                    if (error) {
                        *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeTooLong, @"MaxiCode 生成失败：文本超出容量。");
                    }
                    return NO;
                }
                currentSet = 0;
            } else {
                int set = 0;
                int value = 0;
                if (!QCMaxiExtendedValue(cp, &set, &value)) {
                    if (error) {
                        *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeInvalidText,
                                                 [NSString stringWithFormat:@"MaxiCode 生成失败：字符 U+%04X 不可编码。", cp]);
                    }
                    return NO;
                }
                if (!QCMaxiAppendWord(outWords, &count, capacity, set) ||
                    !QCMaxiAppendWord(outWords, &count, capacity, value)) {
                    if (error) {
                        *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeTooLong, @"MaxiCode 生成失败：文本超出容量。");
                    }
                    return NO;
                }
            }
        }
    }
    *outCount = count;
    return YES;
}

/// 构造 Mode 2 主消息；邮编必须为 1..9 位数字。
/// @param postal 邮编字符串。
/// @param country 国家代码。
/// @param service 服务类别。
/// @param primary 输出 10 个码字。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QCMaxiMode2Primary(const char *postal, int country, int service,
                               int *primary, NSError **error) {
    size_t length = postal ? strlen(postal) : 0;
    if (length < 1 || length > 9) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument,
                                     @"MaxiCode Mode 2：postalCode 需为 1..9 位数字。");
        }
        return NO;
    }
    unsigned int numeric = 0;
    for (size_t i = 0; i < length; i++) {
        if (postal[i] < '0' || postal[i] > '9') {
            if (error) {
                *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument,
                                         @"MaxiCode Mode 2：postalCode 只能包含数字。");
            }
            return NO;
        }
        numeric = numeric * 10u + (unsigned int)(postal[i] - '0');
    }
    int p = (int)length;
    primary[0] = (((int)(numeric & 0x03u) << 4) | 2) & 0x3f;
    primary[1] = (int)((numeric & 0xfcu) >> 2) & 0x3f;
    primary[2] = (int)((numeric & 0x3f00u) >> 8) & 0x3f;
    primary[3] = (int)((numeric & 0xfc000u) >> 14) & 0x3f;
    primary[4] = (int)((numeric & 0x3f00000u) >> 20) & 0x3f;
    primary[5] = (((int)((numeric & 0x3c000000u) >> 26)) | ((p & 0x03) << 4)) & 0x3f;
    primary[6] = (((p & 0x3c) >> 2) | ((country & 0x03) << 4)) & 0x3f;
    primary[7] = ((country & 0xfc) >> 2) & 0x3f;
    primary[8] = (((country & 0x300) >> 8) | ((service & 0x0f) << 2)) & 0x3f;
    primary[9] = (service & 0x3f0) >> 4;
    return YES;
}

/// 构造 Mode 3 主消息；邮编必须为 1..6 位 Code Set A 字符。
/// @param postal 邮编字符串。
/// @param country 国家代码。
/// @param service 服务类别。
/// @param primary 输出 10 个码字。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QCMaxiMode3Primary(const char *postal, int country, int service,
                               int *primary, NSError **error) {
    size_t length = postal ? strlen(postal) : 0;
    if (length < 1 || length > 6) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument,
                                     @"MaxiCode Mode 3：postalCode 需为 1..6 个 Code Set A 字符。");
        }
        return NO;
    }
    int values[6];
    for (int i = 0; i < 6; i++) {
        int cp = 32;
        if ((size_t)i < length) {
            cp = (unsigned char)postal[i];
            if (cp >= 'a' && cp <= 'z') {
                cp -= 32;
            }
        }
        int value = QCMaxiCodeSetAValue(cp);
        if (value < 0) {
            if (error) {
                *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument,
                                         @"MaxiCode Mode 3：postalCode 包含不支持的字符。");
            }
            return NO;
        }
        values[i] = value;
    }
    primary[0] = (((values[5] & 0x03) << 4) | 3) & 0x3f;
    primary[1] = (((values[4] & 0x03) << 4) | ((values[5] & 0x3c) >> 2)) & 0x3f;
    primary[2] = (((values[3] & 0x03) << 4) | ((values[4] & 0x3c) >> 2)) & 0x3f;
    primary[3] = (((values[2] & 0x03) << 4) | ((values[3] & 0x3c) >> 2)) & 0x3f;
    primary[4] = (((values[1] & 0x03) << 4) | ((values[2] & 0x3c) >> 2)) & 0x3f;
    primary[5] = (((values[0] & 0x03) << 4) | ((values[1] & 0x3c) >> 2)) & 0x3f;
    primary[6] = (((values[0] & 0x3c) >> 2) | ((country & 0x03) << 4)) & 0x3f;
    primary[7] = ((country & 0xfc) >> 2) & 0x3f;
    primary[8] = (((country & 0x300) >> 8) | ((service & 0x0f) << 2)) & 0x3f;
    primary[9] = (service & 0x3f0) >> 4;
    return YES;
}

/// 计算二级消息纠错码字（偶/奇交织两路 RS）。
/// @param data 二级数据码字，长度必须为偶数。
/// @param dataLength 数据长度。
/// @param eccLength 纠错长度，必须为偶数。
/// @param parity 输出交错后的校验码字。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QCMaxiSecondaryECC(const int *data, int dataLength, int eccLength,
                               int *parity, NSError **error) {
    int halfData = dataLength / 2;
    int halfECC = eccLength / 2;
    int even[64];
    int odd[64];
    int evenParity[64];
    int oddParity[64];
    for (int i = 0; i < halfData; i++) {
        even[i] = data[i * 2];
        odd[i] = data[i * 2 + 1];
    }
    QCMaxiRSEncode(even, halfData, halfECC, evenParity);
    QCMaxiRSEncode(odd, halfData, halfECC, oddParity);
    for (int i = 0; i < halfECC; i++) {
        parity[i * 2] = evenParity[i];
        parity[i * 2 + 1] = oddParity[i];
    }
    (void)error;
    return YES;
}

/// 将 144 个码字放置到 30×33 模块矩阵，并叠加定位/定向图案。
/// @param codewords 144 个 6 位码字。
/// @param matrix 输出矩阵。
static void QCMaxiPlaceCodewords(const int *codewords, uint8_t matrix[QCMaxiCodeHeight][QCMaxiCodeWidth]) {
    memset(matrix, 0, sizeof(uint8_t) * QCMaxiCodeHeight * QCMaxiCodeWidth);
    for (int y = 0; y < QCMaxiCodeHeight; y++) {
        for (int x = 0; x < QCMaxiCodeWidth; x++) {
            int sequence = QCMaxiCodeGrid[y][x];
            if (sequence <= 0) {
                continue;
            }
            int wire = sequence + 5;
            int codeword = wire / 6 - 1;
            int bit = 5 - (wire % 6);
            if (codeword >= 0 && codeword < QCMaxiCodeCodewords) {
                matrix[y][x] = (uint8_t)((codewords[codeword] >> bit) & 1);
            }
        }
    }
    for (int y = 0; y < QCMaxiCodeHeight; y++) {
        for (int x = 0; x < QCMaxiCodeWidth; x++) {
            if (QCMaxiCodeGrid[y][x] != 0) {
                continue;
            }
            double cellX = (y & 1) ? (double)x + 34.5 / 35.0 : (double)x + 16.5 / 35.0;
            double cellY = (double)y + 20.0 / 30.0;
            double dx = (cellX - 507.0 / 35.0) * 35.0;
            double dy = (cellY - 506.0 / 30.0) * 30.0;
            double distance = sqrt(dx * dx + dy * dy);
            BOOL dark = (distance >= 20.0 && distance < 46.0) ||
                        (distance >= 73.0 && distance < 100.0) ||
                        (distance >= 126.0 && distance < 153.0);
            matrix[y][x] = dark ? 1 : 0;
        }
    }
    for (int i = 0; i < QCMaxiCodeOrientationDarkCount; i++) {
        int x = QCMaxiCodeOrientationDark[i][0];
        int y = QCMaxiCodeOrientationDark[i][1];
        matrix[y][x] = 1;
    }
}

/// 校验定位图案与定向模块是否符合 MaxiCode 结构。
/// @param matrix 30×33 模块矩阵。
/// @return 结构匹配返回 YES。
static BOOL QCMaxiStructureMatches(const uint8_t matrix[QCMaxiCodeHeight][QCMaxiCodeWidth]) {
    for (int y = 0; y < QCMaxiCodeHeight; y++) {
        for (int x = 0; x < QCMaxiCodeWidth; x++) {
            if (QCMaxiCodeGrid[y][x] != 0) {
                continue;
            }
            BOOL orientation = NO;
            for (int i = 0; i < QCMaxiCodeOrientationDarkCount; i++) {
                if (QCMaxiCodeOrientationDark[i][0] == x && QCMaxiCodeOrientationDark[i][1] == y) {
                    orientation = YES;
                    break;
                }
            }
            if (orientation) {
                continue;
            }
            double cellX = (y & 1) ? (double)x + 34.5 / 35.0 : (double)x + 16.5 / 35.0;
            double cellY = (double)y + 20.0 / 30.0;
            double dx = (cellX - 507.0 / 35.0) * 35.0;
            double dy = (cellY - 506.0 / 30.0) * 30.0;
            double distance = sqrt(dx * dx + dy * dy);
            BOOL dark = (distance >= 20.0 && distance < 46.0) ||
                        (distance >= 73.0 && distance < 100.0) ||
                        (distance >= 126.0 && distance < 153.0);
            if ((matrix[y][x] != 0) != dark) {
                return NO;
            }
        }
    }
    for (int i = 0; i < QCMaxiCodeOrientationDarkCount; i++) {
        int x = QCMaxiCodeOrientationDark[i][0];
        int y = QCMaxiCodeOrientationDark[i][1];
        if (matrix[y][x] == 0) {
            return NO;
        }
    }
    return matrix[0][28] != 0 && matrix[0][29] != 0;
}

/// 从模块矩阵读取 144 个 6 位码字。
/// @param matrix 30×33 模块矩阵。
/// @param codewords 输出 144 个码字。
static void QCMaxiReadCodewords(const uint8_t matrix[QCMaxiCodeHeight][QCMaxiCodeWidth], int *codewords) {
    memset(codewords, 0, sizeof(int) * QCMaxiCodeCodewords);
    for (int y = 0; y < QCMaxiCodeHeight; y++) {
        for (int x = 0; x < QCMaxiCodeWidth; x++) {
            int sequence = QCMaxiCodeGrid[y][x];
            if (sequence <= 0) {
                continue;
            }
            int wire = sequence + 5;
            int codeword = wire / 6 - 1;
            int bit = 5 - (wire % 6);
            if (matrix[y][x] && codeword >= 0 && codeword < QCMaxiCodeCodewords) {
                codewords[codeword] |= 1 << bit;
            }
        }
    }
}

/// 将 MaxiCode 码字流解码为文本与原始字节。
/// @param words 数据码字（不含校验）。
/// @param length 数据码字数量。
/// @param outText 输出文本。
/// @param outBytes 输出 ISO-8859-1 字节。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QCMaxiDecodeTextWords(const int *words, int length,
                                  NSString **outText, NSData **outBytes,
                                  NSError **error) {
    unichar chars[256];
    uint8_t bytes[256];
    int count = 0;
    int currentSet = 0;
    int index = 0;
    while (index < length) {
        int value = words[index++];
        if (value < 0 || value > 63) {
            if (error) {
                *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：码字超出 6 位范围。");
            }
            return NO;
        }
        if (value == 33) {
            for (int j = index; j < length; j++) {
                if (words[j] != 33) {
                    if (error) {
                        *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：填充码字后仍有数据。");
                    }
                    return NO;
                }
            }
            break;
        }
        if (value == 63) {
            currentSet = currentSet == 0 ? 1 : 0;
            continue;
        }
        if (value == 59) {
            if (index >= length) {
                if (error) {
                    *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：移位序列不完整。");
                }
                return NO;
            }
            int shifted = words[index++];
            int character = currentSet == 0 ? QCMaxiCodeSetBCharacter(shifted) : QCMaxiCodeSetACharacter(shifted);
            if (character < 0 || count >= 256) {
                if (error) {
                    *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：移位目标无效。");
                }
                return NO;
            }
            chars[count] = (unichar)character;
            bytes[count] = (uint8_t)character;
            count++;
            continue;
        }
        if (value >= 60 && value <= 62) {
            if (index >= length) {
                if (error) {
                    *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：扩展字符集序列不完整。");
                }
                return NO;
            }
            int shifted = words[index++];
            int character = value == 60 ? QCMaxiCodeSetCCharacter(shifted) :
                            value == 61 ? QCMaxiCodeSetDCharacter(shifted) :
                                          QCMaxiCodeSetECharacter(shifted);
            if (character < 0 || count >= 256) {
                if (error) {
                    *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：扩展字符无效。");
                }
                return NO;
            }
            chars[count] = (unichar)character;
            bytes[count] = (uint8_t)character;
            count++;
            continue;
        }
        if (value == 31) {
            if (index + 5 > length) {
                if (error) {
                    *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：数字压缩序列不完整。");
                }
                return NO;
            }
            int compact = 0;
            for (int j = 0; j < 5; j++) {
                compact = compact * 64 + words[index++];
            }
            if (compact > 999999999) {
                if (error) {
                    *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：数字压缩值超过 9 位。");
                }
                return NO;
            }
            NSString *digits = [NSString stringWithFormat:@"%09d", compact];
            for (NSUInteger j = 0; j < digits.length && count < 256; j++) {
                unichar ch = [digits characterAtIndex:j];
                chars[count] = ch;
                bytes[count] = (uint8_t)ch;
                count++;
            }
            continue;
        }
        if (value == 27) {
            if (error) {
                *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：当前实现不支持 ECI 序列。");
            }
            return NO;
        }
        int character = currentSet == 0 ? QCMaxiCodeSetACharacter(value) : QCMaxiCodeSetBCharacter(value);
        if (character < 0 || count >= 256) {
            if (error) {
                *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed,
                                         [NSString stringWithFormat:@"MaxiCode 解码失败：Code Set %c 中码字 %d 未分配。",
                                          currentSet == 0 ? 'A' : 'B', value]);
            }
            return NO;
        }
        chars[count] = (unichar)character;
        bytes[count] = (uint8_t)character;
        count++;
    }
    *outText = [NSString stringWithCharacters:chars length:(NSUInteger)count];
    *outBytes = [NSData dataWithBytes:bytes length:(NSUInteger)count];
    return YES;
}

/// 解码 Mode 2/3 主消息字段。
/// @param primary 10 个主消息码字。
/// @param mode 模式（2 或 3）。
/// @param outPostal 输出邮编。
/// @param outCountry 输出国家代码。
/// @param outService 输出服务类别。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QCMaxiDecodePrimary(const int *primary, int mode,
                                NSString **outPostal, int *outCountry, int *outService,
                                NSError **error) {
    int country = ((primary[6] >> 4) & 0x03) | (primary[7] << 2) | ((primary[8] & 0x03) << 8);
    int service = ((primary[8] >> 2) & 0x0f) | (primary[9] << 4);
    if (mode == 2) {
        int length = ((primary[5] >> 4) & 0x03) | ((primary[6] & 0x0f) << 2);
        unsigned int postal = (unsigned int)((primary[0] >> 4) & 0x03) |
                              ((unsigned int)primary[1] << 2) |
                              ((unsigned int)primary[2] << 8) |
                              ((unsigned int)primary[3] << 14) |
                              ((unsigned int)primary[4] << 20) |
                              ((unsigned int)(primary[5] & 0x0f) << 26);
        NSString *format = length > 0 && length <= 10 ? [NSString stringWithFormat:@"%%0%dd", length] : @"%u";
        *outPostal = [NSString stringWithFormat:format, postal];
    } else {
        int values[6];
        values[0] = ((primary[5] >> 4) & 0x03) | ((primary[6] & 0x0f) << 2);
        values[1] = ((primary[4] >> 4) & 0x03) | ((primary[5] & 0x0f) << 2);
        values[2] = ((primary[3] >> 4) & 0x03) | ((primary[4] & 0x0f) << 2);
        values[3] = ((primary[2] >> 4) & 0x03) | ((primary[3] & 0x0f) << 2);
        values[4] = ((primary[1] >> 4) & 0x03) | ((primary[2] & 0x0f) << 2);
        values[5] = ((primary[0] >> 4) & 0x03) | ((primary[1] & 0x0f) << 2);
        unichar chars[6];
        int count = 0;
        for (int i = 0; i < 6; i++) {
            int cp = QCMaxiCodeSetACharacter(values[i]);
            if (cp < 0) {
                if (error) {
                    *error = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed,
                                             @"MaxiCode Mode 3 解码失败：邮编包含无效码字。");
                }
                return NO;
            }
            chars[count++] = (unichar)cp;
        }
        NSString *postal = [NSString stringWithCharacters:chars length:6];
        *outPostal = [postal stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    }
    *outCountry = country;
    *outService = service;
    return YES;
}

#pragma mark - 结果对象

@interface QCMaxiCodeResult ()

@property (nonatomic, readwrite, copy) NSString *text;
@property (nonatomic, readwrite, copy, nullable) NSData *rawBytes;
@property (nonatomic, readwrite) QCMaxiCodeMode mode;
@property (nonatomic, readwrite) QCMaxiCodeQuad quad;
@property (nonatomic, readwrite) double orientation;
@property (nonatomic, readwrite) NSUInteger corrections;
@property (nonatomic, readwrite, copy, nullable) NSString *postalCode;
@property (nonatomic, readwrite) NSInteger countryCode;
@property (nonatomic, readwrite) NSInteger serviceClass;
@property (nonatomic, readwrite) BOOL decoded;

@end

@implementation QCMaxiCodeResult

- (instancetype)initWithText:(NSString *)text
                    rawBytes:(NSData *)rawBytes
                        mode:(QCMaxiCodeMode)mode
                        quad:(QCMaxiCodeQuad)quad
                 orientation:(double)orientation
                 corrections:(NSUInteger)corrections
                  postalCode:(NSString *)postalCode
                 countryCode:(NSInteger)countryCode
                serviceClass:(NSInteger)serviceClass {
    self = [super init];
    if (self) {
        _text = [text copy] ?: @"";
        _rawBytes = [rawBytes copy];
        _mode = mode;
        _quad = quad;
        _orientation = orientation;
        _corrections = corrections;
        _postalCode = [postalCode copy];
        _countryCode = countryCode;
        _serviceClass = serviceClass;
        _decoded = YES;
    }
    return self;
}

- (QCMaxiCodePoint)pointAtIndex:(NSInteger)index {
    switch (index) {
        case 0: return self.quad.topLeft;
        case 1: return self.quad.topRight;
        case 2: return self.quad.bottomRight;
        case 3: return self.quad.bottomLeft;
        default: return (QCMaxiCodePoint){0.0, 0.0};
    }
}

- (NSDictionary<NSString *, id> *)jsonDictionary {
    NSArray<NSDictionary<NSString *, NSNumber *> *> *points = @[
        @{@"x": @(self.quad.topLeft.x), @"y": @(self.quad.topLeft.y)},
        @{@"x": @(self.quad.topRight.x), @"y": @(self.quad.topRight.y)},
        @{@"x": @(self.quad.bottomRight.x), @"y": @(self.quad.bottomRight.y)},
        @{@"x": @(self.quad.bottomLeft.x), @"y": @(self.quad.bottomLeft.y)},
    ];
    NSMutableDictionary<NSString *, id> *dict = [NSMutableDictionary dictionary];
    dict[@"text"] = self.text;
    dict[@"mode"] = @(self.mode);
    dict[@"points"] = points;
    dict[@"orientation"] = @(self.orientation);
    dict[@"corrections"] = @(self.corrections);
    dict[@"decoded"] = @(self.decoded);
    if (self.postalCode.length > 0) {
        dict[@"postal_code"] = self.postalCode;
        dict[@"country_code"] = @(self.countryCode);
        dict[@"service_class"] = @(self.serviceClass);
    }
    return dict;
}

@end

#pragma mark - 矩阵解码

/// 将矩阵旋转 180°。
/// @param source 输入矩阵。
/// @param out 输出矩阵。
static void QCMaxiRotate180(const uint8_t source[QCMaxiCodeHeight][QCMaxiCodeWidth],
                            uint8_t out[QCMaxiCodeHeight][QCMaxiCodeWidth]) {
    for (int y = 0; y < QCMaxiCodeHeight; y++) {
        for (int x = 0; x < QCMaxiCodeWidth; x++) {
            out[QCMaxiCodeHeight - 1 - y][QCMaxiCodeWidth - 1 - x] = source[y][x];
        }
    }
}

/// 判断矩阵在正向或倒置 180° 下是否满足定位结构。
/// @param matrix 模块矩阵。
/// @return 任一方向匹配返回 YES。
static BOOL QCMaxiMatrixOrientationMatches(const uint8_t matrix[QCMaxiCodeHeight][QCMaxiCodeWidth]) {
    if (QCMaxiStructureMatches(matrix)) {
        return YES;
    }
    uint8_t rotated[QCMaxiCodeHeight][QCMaxiCodeWidth];
    QCMaxiRotate180(matrix, rotated);
    return QCMaxiStructureMatches(rotated);
}

/// 翻转矩阵黑白。
/// @param source 输入矩阵。
/// @param out 输出矩阵。
static void QCMaxiInvertMatrix(const uint8_t source[QCMaxiCodeHeight][QCMaxiCodeWidth],
                               uint8_t out[QCMaxiCodeHeight][QCMaxiCodeWidth]) {
    for (int y = 0; y < QCMaxiCodeHeight; y++) {
        for (int x = 0; x < QCMaxiCodeWidth; x++) {
            out[y][x] = source[y][x] ? 0 : 1;
        }
    }
}

/// 解码 30×33 模块矩阵，尝试 0°/180° 与正/反色。
/// @param matrix 模块矩阵。
/// @param quad 结果角点。
/// @param error 错误输出。
/// @return 成功返回结果对象。
static QCMaxiCodeResult *QCMaxiDecodeMatrix(const uint8_t matrix[QCMaxiCodeHeight][QCMaxiCodeWidth],
                                             QCMaxiCodeQuad quad,
                                             NSError **error) {
    uint8_t rotated[QCMaxiCodeHeight][QCMaxiCodeWidth];
    uint8_t oriented[QCMaxiCodeHeight][QCMaxiCodeWidth];
    uint8_t candidate[QCMaxiCodeHeight][QCMaxiCodeWidth];
    QCMaxiRotate180(matrix, rotated);

    NSError *lastError = nil;
    for (int rotationIndex = 0; rotationIndex < 2; rotationIndex++) {
        if (rotationIndex == 0) {
            memcpy(oriented, matrix, sizeof(oriented));
        } else {
            memcpy(oriented, rotated, sizeof(oriented));
        }
        for (int inverted = 0; inverted < 2; inverted++) {
            if (inverted) {
                QCMaxiInvertMatrix(oriented, candidate);
            } else {
                memcpy(candidate, oriented, sizeof(candidate));
            }
            if (!QCMaxiStructureMatches(candidate)) {
                continue;
            }
            int codewords[QCMaxiCodeCodewords];
            QCMaxiReadCodewords(candidate, codewords);

            int primaryReceived[20];
            for (int i = 0; i < 20; i++) {
                primaryReceived[i] = codewords[i];
            }
            int primaryCorrections = 0;
            if (!QCMaxiRSDecode(primaryReceived, 20, 10, &primaryCorrections)) {
                lastError = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：主消息纠错失败。");
                continue;
            }
            int primaryData[10];
            for (int i = 0; i < 10; i++) {
                primaryData[i] = primaryReceived[i];
            }
            int modeValue = primaryData[0] & 0x0f;
            if (modeValue < 2 || modeValue > 5) {
                lastError = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed,
                                            [NSString stringWithFormat:@"MaxiCode 解码失败：不支持的模式 %d。", modeValue]);
                continue;
            }
            int secondaryLength = modeValue == 5 ? 68 : 84;
            int secondaryECCLength = modeValue == 5 ? 56 : 40;
            int evenReceived[64];
            int oddReceived[64];
            int evenCount = secondaryLength / 2 + secondaryECCLength / 2;
            int oddCount = evenCount;
            for (int i = 0; i < secondaryLength / 2; i++) {
                evenReceived[i] = codewords[20 + i * 2];
                oddReceived[i] = codewords[20 + i * 2 + 1];
            }
            for (int i = 0; i < secondaryECCLength / 2; i++) {
                evenReceived[secondaryLength / 2 + i] = codewords[20 + secondaryLength + i * 2];
                oddReceived[secondaryLength / 2 + i] = codewords[20 + secondaryLength + i * 2 + 1];
            }
            int evenCorrections = 0;
            int oddCorrections = 0;
            if (!QCMaxiRSDecode(evenReceived, evenCount, secondaryECCLength / 2, &evenCorrections) ||
                !QCMaxiRSDecode(oddReceived, oddCount, secondaryECCLength / 2, &oddCorrections)) {
                lastError = QCMaxiMakeError(QCMaxiCodeErrorDecodeFailed, @"MaxiCode 解码失败：二级消息纠错失败。");
                continue;
            }
            int secondaryData[84];
            for (int i = 0; i < secondaryLength; i++) {
                secondaryData[i] = (i % 2 == 0) ? evenReceived[i / 2] : oddReceived[(i - 1) / 2];
            }

            int messageWords[96];
            int messageLength = 0;
            if (modeValue == 4 || modeValue == 5) {
                int prefix[9];
                int prefixLength = 9;
                for (int i = 0; i < 9; i++) {
                    prefix[i] = primaryData[1 + i];
                }
                while (prefixLength > 0 && prefix[prefixLength - 1] == 33) {
                    prefixLength--;
                }
                for (int i = 0; i < prefixLength; i++) {
                    messageWords[messageLength++] = prefix[i];
                }
                for (int i = 0; i < secondaryLength; i++) {
                    messageWords[messageLength++] = secondaryData[i];
                }
            } else {
                for (int i = 0; i < secondaryLength; i++) {
                    messageWords[messageLength++] = secondaryData[i];
                }
            }

            NSString *text = nil;
            NSData *rawBytes = nil;
            NSError *textError = nil;
            if (!QCMaxiDecodeTextWords(messageWords, messageLength, &text, &rawBytes, &textError)) {
                lastError = textError;
                continue;
            }
            NSString *postalCode = nil;
            int country = 0;
            int service = 0;
            if (modeValue == 2 || modeValue == 3) {
                NSError *primaryError = nil;
                if (!QCMaxiDecodePrimary(primaryData, modeValue, &postalCode, &country, &service, &primaryError)) {
                    lastError = primaryError;
                    continue;
                }
            }
            double angle = atan2(quad.topRight.y - quad.topLeft.y,
                                 quad.topRight.x - quad.topLeft.x) * 180.0 / M_PI;
            if (rotationIndex == 1) {
                angle += 180.0;
            }
            QCMaxiCodeResult *result = [[QCMaxiCodeResult alloc] initWithText:text
                                                                    rawBytes:rawBytes
                                                                        mode:(QCMaxiCodeMode)modeValue
                                                                        quad:quad
                                                                 orientation:QCMaxiNormalizeDegrees(angle)
                                                                 corrections:(NSUInteger)(primaryCorrections + evenCorrections + oddCorrections)
                                                                  postalCode:postalCode
                                                                 countryCode:country
                                                                serviceClass:service];
            return result;
        }
    }
    if (error) {
        *error = lastError ?: QCMaxiMakeError(QCMaxiCodeErrorNotFound, @"MaxiCode 识别失败：未找到可解码的符号。");
    }
    return nil;
}

#pragma mark - 图像检测

/// Otsu 全局阈值。
/// @param gray 8 位灰度像素。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param bytesPerRow 行跨度。
/// @return 返回阈值（0..255）。
static int QCMaxiOtsuThreshold(const uint8_t *gray, int width, int height, int bytesPerRow) {
    int histogram[256];
    memset(histogram, 0, sizeof(histogram));
    long long total = (long long)width * height;
    if (total <= 0) {
        return 128;
    }
    for (int y = 0; y < height; y++) {
        const uint8_t *row = gray + (size_t)y * (size_t)bytesPerRow;
        for (int x = 0; x < width; x++) {
            histogram[row[x]]++;
        }
    }
    long long sumAll = 0;
    for (int i = 0; i < 256; i++) {
        sumAll += (long long)i * histogram[i];
    }
    long long sumBackground = 0;
    long long weightBackground = 0;
    double bestVariance = -1.0;
    int threshold = 128;
    for (int i = 0; i < 256; i++) {
        weightBackground += histogram[i];
        if (weightBackground == 0) {
            continue;
        }
        long long weightForeground = total - weightBackground;
        if (weightForeground == 0) {
            break;
        }
        sumBackground += (long long)i * histogram[i];
        double meanBackground = (double)sumBackground / (double)weightBackground;
        double meanForeground = (double)(sumAll - sumBackground) / (double)weightForeground;
        double difference = meanBackground - meanForeground;
        double variance = (double)weightBackground * (double)weightForeground * difference * difference;
        if (variance > bestVariance) {
            bestVariance = variance;
            threshold = i + 1;
        }
    }
    return threshold;
}

/// 按全局阈值生成二值图（1 表示暗色前景）。
/// @param gray 灰度像素。
/// @param width 宽度。
/// @param height 高度。
/// @param bytesPerRow 行跨度。
/// @param threshold 阈值。
/// @param binary 输出二值图（width * height）。
static void QCMaxiFillBinary(const uint8_t *gray, int width, int height, int bytesPerRow,
                             int threshold, uint8_t *binary) {
    for (int y = 0; y < height; y++) {
        const uint8_t *row = gray + (size_t)y * (size_t)bytesPerRow;
        uint8_t *out = binary + (size_t)y * (size_t)width;
        for (int x = 0; x < width; x++) {
            out[x] = row[x] < threshold ? 1 : 0;
        }
    }
}

/// 按局部均值生成自适应二值图，用于反光、阴影和低对比度场景。
/// @param gray 灰度像素。
/// @param width 宽度。
/// @param height 高度。
/// @param bytesPerRow 行跨度。
/// @param binary 输出二值图（width * height）。
/// @return 成功返回 YES；内存不足或图像过大返回 NO。
static BOOL QCMaxiFillAdaptiveBinary(const uint8_t *gray, int width, int height, int bytesPerRow,
                                     uint8_t *binary) {
    if (width <= 0 || height <= 0) {
        return NO;
    }
    // 积分图使用 32 位前缀和；超大图跳过自适应兜底，避免内存暴涨与溢出。
    if ((uint64_t)width * (uint64_t)height * 255ULL > (uint64_t)UINT32_MAX) {
        return NO;
    }
    size_t stride = (size_t)width + 1;
    uint32_t *integral = (uint32_t *)calloc(((size_t)height + 1) * stride, sizeof(uint32_t));
    if (!integral) {
        return NO;
    }
    for (int y = 0; y < height; y++) {
        const uint8_t *row = gray + (size_t)y * (size_t)bytesPerRow;
        uint32_t rowSum = 0;
        uint32_t *prev = integral + (size_t)y * stride;
        uint32_t *curr = integral + (size_t)(y + 1) * stride;
        for (int x = 0; x < width; x++) {
            rowSum += row[x];
            curr[x + 1] = prev[x + 1] + rowSum;
        }
    }
    int window = MAX(15, MIN(65, MIN(width, height) / 10));
    if ((window & 1) == 0) {
        window++;
    }
    int radius = window / 2;
    for (int y = 0; y < height; y++) {
        const uint8_t *row = gray + (size_t)y * (size_t)bytesPerRow;
        uint8_t *out = binary + (size_t)y * (size_t)width;
        int y0 = MAX(0, y - radius);
        int y1 = MIN(height - 1, y + radius);
        const uint32_t *top = integral + (size_t)y0 * stride;
        const uint32_t *bottom = integral + (size_t)(y1 + 1) * stride;
        for (int x = 0; x < width; x++) {
            int x0 = MAX(0, x - radius);
            int x1 = MIN(width - 1, x + radius);
            uint32_t sum = bottom[x1 + 1] - bottom[x0] - top[x1 + 1] + top[x0];
            int area = (x1 - x0 + 1) * (y1 - y0 + 1);
            int mean = area > 0 ? (int)(sum / (uint32_t)area) : 128;
            // 局部均值乘以 0.88 作为阈值，兼顾亮屏反光与暗部阴影。
            int threshold = MAX(24, (int)floor(mean * 0.88));
            out[x] = row[x] < threshold ? 1 : 0;
        }
    }
    free(integral);
    return YES;
}

/// 读取二值图采样点，越界返回 0。
/// @param binary 二值图（1 表示前景/暗）。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return 返回 0 或 1。
static inline int QCMaxiBinaryAt(const uint8_t *binary, int width, int height, int x, int y) {
    if (x < 0 || y < 0 || x >= width || y >= height) {
        return 0;
    }
    return binary[(size_t)y * (size_t)width + (size_t)x] ? 1 : 0;
}

/// 按符号边界采样 30×33 模块矩阵。
/// @param binary 二值图。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param left 符号边界左边。
/// @param top 符号边界上边。
/// @param moduleWidth 单个模块宽度（像素）。
/// @param invert 是否取反。
/// @param inverted180 是否按倒置 180° 采样（奇数行 / 偶数行的横向错位方向相反）。
/// @param outMatrix 输出矩阵。
static void QCMaxiSampleMatrix(const uint8_t *binary, int width, int height,
                               double left, double top, double moduleWidth,
                               BOOL invert, BOOL inverted180,
                               uint8_t outMatrix[QCMaxiCodeHeight][QCMaxiCodeWidth]) {
    double rowStep = moduleWidth * QCMaxiCodeRowStepRatio;
    double hexHeight = moduleWidth * QCMaxiCodeHexHeightRatio;
    double sampleOffset = moduleWidth * 0.18;
    double offsets[5][2] = {
        {0.0, 0.0},
        {-sampleOffset, 0.0},
        {sampleOffset, 0.0},
        {0.0, -sampleOffset},
        {0.0, sampleOffset},
    };
    for (int y = 0; y < QCMaxiCodeHeight; y++) {
        for (int x = 0; x < QCMaxiCodeWidth; x++) {
            double rowShift = ((y & 1) ? 0.5 : 0.0);
            if (inverted180) {
                rowShift = ((y & 1) ? 0.0 : 0.5);
            }
            double centerX = left + (0.5 + (double)x + rowShift) * moduleWidth;
            double centerY = top + hexHeight * 0.5 + (double)y * rowStep;
            int votes = 0;
            for (int k = 0; k < 5; k++) {
                int px = (int)floor(centerX + offsets[k][0]);
                int py = (int)floor(centerY + offsets[k][1]);
                votes += QCMaxiBinaryAt(binary, width, height, px, py);
            }
            int dark = votes >= 3 ? 1 : 0;
            if (invert) {
                dark = dark ? 0 : 1;
            }
            outMatrix[y][x] = (uint8_t)dark;
        }
    }
}

/// 计算二值图前景包围盒。
/// @param binary 二值图。
/// @param width 宽度。
/// @param height 高度。
/// @param minX 输出最小 X。
/// @param minY 输出最小 Y。
/// @param maxX 输出最大 X。
/// @param maxY 输出最大 Y。
/// @return 存在前景返回 YES。
static BOOL QCMaxiBinaryBounds(const uint8_t *binary, int width, int height,
                               int *minX, int *minY, int *maxX, int *maxY) {
    int x0 = width;
    int y0 = height;
    int x1 = -1;
    int y1 = -1;
    for (int y = 0; y < height; y++) {
        const uint8_t *row = binary + (size_t)y * (size_t)width;
        for (int x = 0; x < width; x++) {
            if (!row[x]) {
                continue;
            }
            if (x < x0) x0 = x;
            if (x > x1) x1 = x;
            if (y < y0) y0 = y;
            if (y > y1) y1 = y;
        }
    }
    if (x1 < x0 || y1 < y0) {
        return NO;
    }
    *minX = x0;
    *minY = y0;
    *maxX = x1;
    *maxY = y1;
    return YES;
}

/// 在已裁剪且仅包含符号的二值图中尝试解码（支持正向、180° 与反色）。
/// @param binary 二值图（1 表示暗/前景）。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param error 错误输出。
/// @return 成功返回结果对象。
static QCMaxiCodeResult *QCMaxiDecodeBinaryExact(const uint8_t *binary, int width, int height, NSError **error) {
    int minX = 0, minY = 0, maxX = 0, maxY = 0;
    if (!QCMaxiBinaryBounds(binary, width, height, &minX, &minY, &maxX, &maxY)) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorNotFound, @"MaxiCode 识别失败：画面中没有暗色区域。");
        }
        return nil;
    }
    int boxWidth = maxX - minX + 1;
    int boxHeight = maxY - minY + 1;
    if (boxWidth < 24 || boxHeight < 24) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorNotFound, @"MaxiCode 识别失败：候选区域过小。");
        }
        return nil;
    }
    double moduleLow = fmax((double)boxWidth / 30.4, (double)boxHeight / 29.2);
    double moduleHigh = fmin((double)boxWidth / 29.6, (double)boxHeight / 28.5);
    if (moduleLow > moduleHigh) {
        double mid = (moduleLow + moduleHigh) * 0.5;
        moduleLow = mid * 0.94;
        moduleHigh = mid * 1.06;
    }

    uint8_t matrix[QCMaxiCodeHeight][QCMaxiCodeWidth];
    for (int step = 0; step < 18; step++) {
        double ratio = step / 17.0;
        double moduleWidth = moduleLow + (moduleHigh - moduleLow) * ratio;
        double symbolWidth = QCMaxiCodeBoundingWidthModules * moduleWidth;
        double symbolHeight = QCMaxiCodeSymbolHeightModules * moduleWidth;

        // 锚点上边/右边：覆盖正向（右上角定向暗模块贴边）的清晰符号。
        for (int offsetIndex = 0; offsetIndex < 2; offsetIndex++) {
            double right = (double)(maxX + 1) + (offsetIndex == 0 ? 0.0 : 0.5 * moduleWidth);
            double left = right - symbolWidth;
            double top = (double)minY;
            double bottom = top + symbolHeight;
            QCMaxiSampleMatrix(binary, width, height, left, top, moduleWidth, NO, NO, matrix);
            if (QCMaxiMatrixOrientationMatches(matrix)) {
                QCMaxiCodeQuad quad = {
                    .topLeft = {left, top},
                    .topRight = {right, top},
                    .bottomRight = {right, bottom},
                    .bottomLeft = {left, bottom},
                };
                NSError *decodeError = nil;
                QCMaxiCodeResult *result = QCMaxiDecodeMatrix(matrix, quad, &decodeError);
                if (result) {
                    return result;
                }
            }
        }

        // 锚点下边/左边：覆盖倒置 180° 的符号（倒置后定向模块位于左下）。
        for (int offsetIndex = 0; offsetIndex < 2; offsetIndex++) {
            double left = (double)minX - (offsetIndex == 0 ? 0.0 : 0.5 * moduleWidth);
            double right = left + symbolWidth;
            double bottom = (double)(maxY + 1);
            double top = bottom - symbolHeight;
            QCMaxiSampleMatrix(binary, width, height, left, top, moduleWidth, NO, YES, matrix);
            if (QCMaxiMatrixOrientationMatches(matrix)) {
                QCMaxiCodeQuad quad = {
                    .topLeft = {left, top},
                    .topRight = {right, top},
                    .bottomRight = {right, bottom},
                    .bottomLeft = {left, bottom},
                };
                NSError *decodeError = nil;
                QCMaxiCodeResult *result = QCMaxiDecodeMatrix(matrix, quad, &decodeError);
                if (result) {
                    return result;
                }
            }
        }
    }

    // 反色图兜底。
    uint8_t *inverted = (uint8_t *)malloc((size_t)width * (size_t)height);
    if (inverted) {
        for (int y = 0; y < height; y++) {
            for (int x = 0; x < width; x++) {
                inverted[(size_t)y * (size_t)width + (size_t)x] =
                    binary[(size_t)y * (size_t)width + (size_t)x] ? 0 : 1;
            }
        }
        int iminX = 0, iminY = 0, imaxX = 0, imaxY = 0;
        if (QCMaxiBinaryBounds(inverted, width, height, &iminX, &iminY, &imaxX, &imaxY)) {
            int iw = imaxX - iminX + 1;
            int ih = imaxY - iminY + 1;
            if (iw >= 24 && ih >= 24) {
                double low = fmax((double)iw / 30.4, (double)ih / 29.2);
                double high = fmin((double)iw / 29.6, (double)ih / 28.5);
                if (low > high) {
                    double mid = (low + high) * 0.5;
                    low = mid * 0.94;
                    high = mid * 1.06;
                }
                for (int step = 0; step < 10; step++) {
                    double moduleWidth = low + (high - low) * (double)step / 9.0;
                    double symbolWidth = QCMaxiCodeBoundingWidthModules * moduleWidth;
                    double symbolHeight = QCMaxiCodeSymbolHeightModules * moduleWidth;
                    double right = (double)(imaxX + 1);
                    double left = right - symbolWidth;
                    double top = (double)iminY;
                    double bottom = top + symbolHeight;
                    QCMaxiSampleMatrix(inverted, width, height, left, top, moduleWidth, YES, NO, matrix);
                    if (QCMaxiMatrixOrientationMatches(matrix)) {
                        QCMaxiCodeQuad quad = {
                            .topLeft = {left, top},
                            .topRight = {right, top},
                            .bottomRight = {right, bottom},
                            .bottomLeft = {left, bottom},
                        };
                        NSError *decodeError = nil;
                        QCMaxiCodeResult *result = QCMaxiDecodeMatrix(matrix, quad, &decodeError);
                        if (result) {
                            free(inverted);
                            return result;
                        }
                    }
                }
            }
        }
        free(inverted);
    }

    if (error) {
        *error = QCMaxiMakeError(QCMaxiCodeErrorNotFound, @"MaxiCode 识别失败：未找到可解码的符号。");
    }
    return nil;
}

/// 候选区域信息（像素坐标，闭区间）。
typedef struct {
    int minX;
    int minY;
    int maxX;
    int maxY;
    double score;
} QCMaxiRegion;

/// 候选区域评分降序比较。
/// @param lhs 左值。
/// @param rhs 右值。
/// @return 比较结果。
static int QCMaxiCompareRegions(const void *lhs, const void *rhs) {
    const QCMaxiRegion *a = (const QCMaxiRegion *)lhs;
    const QCMaxiRegion *b = (const QCMaxiRegion *)rhs;
    if (a->score < b->score) return 1;
    if (a->score > b->score) return -1;
    return 0;
}

/// 将二值图按任意角度顺时针旋转并扩展到完整画布，用于修正手持倾斜。
/// @param src 输入二值图。
/// @param width 输入宽度。
/// @param height 输入高度。
/// @param degrees 顺时针旋转角度。
/// @param outWidth 输出宽度。
/// @param outHeight 输出高度。
/// @return 返回待释放的二值图；失败返回 NULL。
static uint8_t *QCMaxiRotateBinaryArbitrary(const uint8_t *src, int width, int height,
                                            double degrees, int *outWidth, int *outHeight) {
    double rad = fabs(degrees) * M_PI / 180.0;
    double c = cos(rad);
    double s = sin(rad);
    int destWidth = (int)ceil((double)width * c + (double)height * s) + 2;
    int destHeight = (int)ceil((double)width * s + (double)height * c) + 2;
    if (destWidth < 1 || destHeight < 1 || destWidth > 4096 || destHeight > 4096) {
        return NULL;
    }
    uint8_t *dest = (uint8_t *)calloc((size_t)destWidth * (size_t)destHeight, 1);
    if (!dest) {
        return NULL;
    }
    double angle = degrees * M_PI / 180.0;
    double cosA = cos(angle);
    double sinA = sin(angle);
    double srcCx = ((double)width - 1.0) * 0.5;
    double srcCy = ((double)height - 1.0) * 0.5;
    double dstCx = ((double)destWidth - 1.0) * 0.5;
    double dstCy = ((double)destHeight - 1.0) * 0.5;
    for (int y = 0; y < destHeight; y++) {
        for (int x = 0; x < destWidth; x++) {
            double dx = (double)x - dstCx;
            double dy = (double)y - dstCy;
            // 逆变换：dst 旋转 +angle 对应 src 旋转 -angle。
            double sx = cosA * dx + sinA * dy + srcCx;
            double sy = -sinA * dx + cosA * dy + srcCy;
            int ix = (int)floor(sx + 0.5);
            int iy = (int)floor(sy + 0.5);
            if (ix < 0 || iy < 0 || ix >= width || iy >= height) {
                continue;
            }
            dest[(size_t)y * (size_t)destWidth + (size_t)x] =
                src[(size_t)iy * (size_t)width + (size_t)ix];
        }
    }
    *outWidth = destWidth;
    *outHeight = destHeight;
    return dest;
}

/// 对二值图执行小幅剪切与透视缩放逆变换，用于修正手持斜拍与轻微梯形畸变。
/// @param src 输入二值图。
/// @param width 输入宽度。
/// @param height 输入高度。
/// @param shearX 水平剪切系数。
/// @param shearY 垂直剪切系数。
/// @param perspective 透视缩放系数（顶部与底部宽度差比例）。
/// @return 返回待释放的新二值图；失败返回 NULL。
static uint8_t *QCMaxiWarpBinaryAffine(const uint8_t *src,
                                       int width,
                                       int height,
                                       double shearX,
                                       double shearY,
                                       double perspective) {
    if (!src || width <= 2 || height <= 2) {
        return NULL;
    }
    uint8_t *dest = (uint8_t *)calloc((size_t)width * (size_t)height, 1);
    if (!dest) {
        return NULL;
    }
    double cx = ((double)width - 1.0) * 0.5;
    double cy = ((double)height - 1.0) * 0.5;
    for (int y = 0; y < height; y++) {
        double ty = (double)y / (double)(height - 1);
        // 顶部放大、底部缩小，用于抵消上窄下宽的透视梯形。
        double scale = 1.0 + perspective * (0.5 - ty);
        if (scale < 0.4 || scale > 2.5) {
            continue;
        }
        double dy = (double)y - cy;
        for (int x = 0; x < width; x++) {
            double dx = ((double)x - cx) / scale;
            double sx = dx - shearX * dy;
            double sy = dy - shearY * dx;
            int ix = (int)floor(sx + cx + 0.5);
            int iy = (int)floor(sy + cy + 0.5);
            if (ix < 0 || iy < 0 || ix >= width || iy >= height) {
                continue;
            }
            dest[(size_t)y * (size_t)width + (size_t)x] =
                src[(size_t)iy * (size_t)width + (size_t)ix];
        }
    }
    return dest;
}

/// 尝试对裁剪图按 0° / 90° / 270° 旋转后解码（180° 由 Exact 内部覆盖）。
/// @param crop 裁剪二值图。
/// @param width 裁剪宽度。
/// @param height 裁剪高度。
/// @return 成功返回结果对象。
static QCMaxiCodeResult *QCMaxiDecodeBinaryCropRotations(const uint8_t *crop, int width, int height,
                                                          BOOL allowSmallAngles) {
    NSError *localError = nil;
    QCMaxiCodeResult *result = QCMaxiDecodeBinaryExact(crop, width, height, &localError);
    if (result) {
        return result;
    }
    uint8_t *rotated = (uint8_t *)malloc((size_t)width * (size_t)height);
    if (!rotated) {
        return nil;
    }
    int rotatedWidth = height;
    int rotatedHeight = width;
    // 顺时针 90°：dstX = height - 1 - y, dstY = x。
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            int dstX = height - 1 - y;
            int dstY = x;
            rotated[(size_t)dstY * (size_t)rotatedWidth + (size_t)dstX] =
                crop[(size_t)y * (size_t)width + (size_t)x];
        }
    }
    localError = nil;
    result = QCMaxiDecodeBinaryExact(rotated, rotatedWidth, rotatedHeight, &localError);
    if (result) {
        free(rotated);
        return result;
    }
    // 逆时针 90°：dstX = y, dstY = width - 1 - x。
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            int dstX = y;
            int dstY = width - 1 - x;
            rotated[(size_t)dstY * (size_t)rotatedWidth + (size_t)dstX] =
                crop[(size_t)y * (size_t)width + (size_t)x];
        }
    }
    localError = nil;
    result = QCMaxiDecodeBinaryExact(rotated, rotatedWidth, rotatedHeight, &localError);
    free(rotated);
    if (result || !allowSmallAngles) {
        return result;
    }
    // 小角度倾斜兜底：仅对排序靠前的候选执行，避免空白帧重复开销。
    static const double angles[] = {-15.0, -12.0, -9.0, -6.0, -3.0, 3.0, 6.0, 9.0, 12.0, 15.0};
    for (size_t i = 0; i < sizeof(angles) / sizeof(angles[0]); i++) {
        int rotatedW = 0;
        int rotatedH = 0;
        uint8_t *tilted = QCMaxiRotateBinaryArbitrary(crop, width, height, angles[i], &rotatedW, &rotatedH);
        if (!tilted) {
            continue;
        }
        localError = nil;
        result = QCMaxiDecodeBinaryExact(tilted, rotatedW, rotatedH, &localError);
        free(tilted);
        if (result) {
            return result;
        }
    }
    // 轻微剪切兜底：修正手持斜拍造成的仿射畸变。
    static const double shears[] = {-0.08, 0.08};
    for (size_t i = 0; i < sizeof(shears) / sizeof(shears[0]); i++) {
        for (int axis = 0; axis < 2; axis++) {
            double shearX = axis == 0 ? shears[i] : 0.0;
            double shearY = axis == 1 ? shears[i] : 0.0;
            uint8_t *warped = QCMaxiWarpBinaryAffine(crop, width, height, shearX, shearY, 0.0);
            if (!warped) {
                continue;
            }
            localError = nil;
            result = QCMaxiDecodeBinaryExact(warped, width, height, &localError);
            free(warped);
            if (result) {
                return result;
            }
        }
    }
    // 轻微梯形透视兜底：上下宽度差约 16% / 10% 以内可尝试矫正。
    static const double perspectives[] = {-0.16, -0.10, 0.10, 0.16};
    for (size_t i = 0; i < sizeof(perspectives) / sizeof(perspectives[0]); i++) {
        uint8_t *warped = QCMaxiWarpBinaryAffine(crop, width, height, 0.0, 0.0, perspectives[i]);
        if (!warped) {
            continue;
        }
        localError = nil;
        result = QCMaxiDecodeBinaryExact(warped, width, height, &localError);
        free(warped);
        if (result) {
            return result;
        }
    }
    return nil;
}

/// 对二值图中的指定矩形候选区域解码，支持 90° / 270° 旋转。
/// @param binary 完整二值图。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param region 候选区域。
/// @return 成功返回结果对象。
static QCMaxiCodeResult *QCMaxiDecodeBinaryRegion(const uint8_t *binary, int width, int height,
                                                   QCMaxiRegion region, BOOL allowSmallAngles) {
    int minX = MAX(0, region.minX);
    int minY = MAX(0, region.minY);
    int maxX = MIN(width - 1, region.maxX);
    int maxY = MIN(height - 1, region.maxY);
    int cropWidth = maxX - minX + 1;
    int cropHeight = maxY - minY + 1;
    if (cropWidth < 32 || cropHeight < 32 || cropWidth > 4096 || cropHeight > 4096) {
        return nil;
    }
    uint8_t *crop = (uint8_t *)malloc((size_t)cropWidth * (size_t)cropHeight);
    if (!crop) {
        return nil;
    }
    for (int y = 0; y < cropHeight; y++) {
        memcpy(crop + (size_t)y * (size_t)cropWidth,
               binary + (size_t)(minY + y) * (size_t)width + (size_t)minX,
               (size_t)cropWidth);
    }
    QCMaxiCodeResult *result = QCMaxiDecodeBinaryCropRotations(crop, cropWidth, cropHeight, allowSmallAngles);
    free(crop);
    return result;
}

/// 从复杂背景中提取近似方形的高密度暗模块团块，作为 MaxiCode 候选区域。
/// @param binary 二值图（1 表示暗）。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param cellSize 网格单元尺寸（用于多尺度检测）。
/// @param outCount 输出候选数量。
/// @return 返回候选数组（调用方 free），无候选返回 NULL。
static QCMaxiRegion *QCMaxiCollectRegions(const uint8_t *binary, int width, int height,
                                          int cellSize, int *outCount) {
    *outCount = 0;
    if (cellSize < 2) {
        cellSize = 2;
    }
    int cols = (width + cellSize - 1) / cellSize;
    int rows = (height + cellSize - 1) / cellSize;
    if (cols <= 0 || rows <= 0) {
        return NULL;
    }
    float *rawDensity = (float *)calloc((size_t)cols * (size_t)rows, sizeof(float));
    float *smoothDensity = (float *)calloc((size_t)cols * (size_t)rows, sizeof(float));
    uint8_t *active = (uint8_t *)calloc((size_t)cols * (size_t)rows, 1);
    uint8_t *visited = (uint8_t *)calloc((size_t)cols * (size_t)rows, 1);
    int *queue = (int *)malloc((size_t)cols * (size_t)rows * sizeof(int));
    if (!rawDensity || !smoothDensity || !active || !visited || !queue) {
        free(rawDensity);
        free(smoothDensity);
        free(active);
        free(visited);
        free(queue);
        return NULL;
    }
    for (int gy = 0; gy < rows; gy++) {
        int y0 = gy * cellSize;
        int y1 = MIN(height, y0 + cellSize);
        for (int gx = 0; gx < cols; gx++) {
            int x0 = gx * cellSize;
            int x1 = MIN(width, x0 + cellSize);
            int dark = 0;
            for (int y = y0; y < y1; y++) {
                const uint8_t *row = binary + (size_t)y * (size_t)width;
                for (int x = x0; x < x1; x++) {
                    dark += row[x] ? 1 : 0;
                }
            }
            int area = MAX(1, (x1 - x0) * (y1 - y0));
            rawDensity[(size_t)gy * (size_t)cols + (size_t)gx] = (float)dark / (float)area;
        }
    }
    for (int gy = 0; gy < rows; gy++) {
        for (int gx = 0; gx < cols; gx++) {
            float sum = 0.0f;
            int count = 0;
            for (int dy = -1; dy <= 1; dy++) {
                int ny = gy + dy;
                if (ny < 0 || ny >= rows) continue;
                for (int dx = -1; dx <= 1; dx++) {
                    int nx = gx + dx;
                    if (nx < 0 || nx >= cols) continue;
                    sum += rawDensity[(size_t)ny * (size_t)cols + (size_t)nx];
                    count++;
                }
            }
            float smoothed = count > 0 ? sum / (float)count : 0.0f;
            smoothDensity[(size_t)gy * (size_t)cols + (size_t)gx] = smoothed;
            // 码区是明暗混合纹理，平滑密度适中；纯白与纯黑背景分别落在上下限之外。
            active[(size_t)gy * (size_t)cols + (size_t)gx] =
                (smoothed >= 0.10f && smoothed <= 0.88f) ? 1 : 0;
        }
    }
    int capacity = 16;
    int count = 0;
    QCMaxiRegion *regions = (QCMaxiRegion *)malloc((size_t)capacity * sizeof(QCMaxiRegion));
    if (!regions) {
        free(rawDensity);
        free(smoothDensity);
        free(active);
        free(visited);
        free(queue);
        return NULL;
    }
    const int dx4[4] = {1, -1, 0, 0};
    const int dy4[4] = {0, 0, 1, -1};
    for (int gy = 0; gy < rows; gy++) {
        for (int gx = 0; gx < cols; gx++) {
            int start = gy * cols + gx;
            if (!active[start] || visited[start]) {
                continue;
            }
            int head = 0;
            int tail = 0;
            queue[tail++] = start;
            visited[start] = 1;
            int minCellX = gx, maxCellX = gx, minCellY = gy, maxCellY = gy;
            int cells = 0;
            while (head < tail) {
                int idx = queue[head++];
                int cy = idx / cols;
                int cx = idx - cy * cols;
                cells++;
                if (cx < minCellX) minCellX = cx;
                if (cx > maxCellX) maxCellX = cx;
                if (cy < minCellY) minCellY = cy;
                if (cy > maxCellY) maxCellY = cy;
                for (int k = 0; k < 4; k++) {
                    int nx = cx + dx4[k];
                    int ny = cy + dy4[k];
                    if (nx < 0 || ny < 0 || nx >= cols || ny >= rows) continue;
                    int nidx = ny * cols + nx;
                    if (!active[nidx] || visited[nidx]) continue;
                    visited[nidx] = 1;
                    queue[tail++] = nidx;
                }
            }
            int cellW = maxCellX - minCellX + 1;
            int cellH = maxCellY - minCellY + 1;
            if (cellW < 4 || cellH < 4) {
                continue;
            }
            int pixelX0 = minCellX * cellSize;
            int pixelY0 = minCellY * cellSize;
            int pixelX1 = MIN(width - 1, (maxCellX + 1) * cellSize - 1);
            int pixelY1 = MIN(height - 1, (maxCellY + 1) * cellSize - 1);
            int pixelW = pixelX1 - pixelX0 + 1;
            int pixelH = pixelY1 - pixelY0 + 1;
            if (pixelW < 48 || pixelH < 48) {
                continue;
            }
            double ratio = (double)cellW / (double)cellH;
            if (ratio < 0.45 || ratio > 2.2) {
                continue;
            }
            double fill = (double)cells / (double)(cellW * cellH);
            if (fill < 0.22) {
                continue;
            }
            double imageArea = (double)width * (double)height;
            double regionArea = (double)pixelW * (double)pixelH;
            if (regionArea > imageArea * 0.80 && fill < 0.65) {
                continue;
            }
            double aspectPenalty = 1.0 + fabs(log(ratio));
            double score = (double)cells * fill / aspectPenalty;
            if (count >= capacity) {
                capacity *= 2;
                QCMaxiRegion *grown = (QCMaxiRegion *)realloc(regions, (size_t)capacity * sizeof(QCMaxiRegion));
                if (!grown) {
                    break;
                }
                regions = grown;
            }
            regions[count].minX = pixelX0;
            regions[count].minY = pixelY0;
            regions[count].maxX = pixelX1;
            regions[count].maxY = pixelY1;
            regions[count].score = score;
            count++;
        }
    }
    free(rawDensity);
    free(smoothDensity);
    free(active);
    free(visited);
    free(queue);
    if (count == 0) {
        free(regions);
        return NULL;
    }
    qsort(regions, (size_t)count, sizeof(QCMaxiRegion), QCMaxiCompareRegions);
    *outCount = count;
    return regions;
}

/// 在复杂背景中定位并解码单个 MaxiCode：先尝试整图快速路径，再按候选纹理区域裁剪并尝试旋转解码。
/// @param binary 二值图（1 表示暗/前景）。
/// @param width 图像宽度。
/// @param height 图像高度。
/// @param error 错误输出。
/// @return 成功返回结果对象。
static QCMaxiCodeResult *QCMaxiDecodeBinary(const uint8_t *binary, int width, int height, NSError **error) {
    NSError *fastError = nil;
    QCMaxiCodeResult *result = QCMaxiDecodeBinaryExact(binary, width, height, &fastError);
    if (result) {
        return result;
    }
    int minDimension = MIN(width, height);
    int baseCellSize = MAX(2, minDimension / 180);
    // 多尺度候选检测：先标准网格，再尝试更细/更粗网格，覆盖远近不同尺寸的码。
    int cellSizes[3] = {
        baseCellSize,
        MAX(2, baseCellSize * 2),
        MAX(2, baseCellSize / 2)
    };
    for (int scaleIndex = 0; scaleIndex < 3; scaleIndex++) {
        int cellSize = cellSizes[scaleIndex];
        BOOL duplicated = NO;
        for (int previous = 0; previous < scaleIndex; previous++) {
            if (cellSizes[previous] == cellSize) {
                duplicated = YES;
                break;
            }
        }
        if (duplicated) {
            continue;
        }
        int regionCount = 0;
        QCMaxiRegion *regions = QCMaxiCollectRegions(binary, width, height, cellSize, &regionCount);
        if (!regions) {
            continue;
        }
        int maxAttempts = MIN(regionCount, 8);
        for (int i = 0; i < maxAttempts; i++) {
            QCMaxiRegion region = regions[i];
            BOOL allowSmallAngles = (i < 2);
            result = QCMaxiDecodeBinaryRegion(binary, width, height, region, allowSmallAngles);
            if (result) {
                free(regions);
                return result;
            }
            // 活跃单元可能遗漏符号最外侧一圈模块，向外扩两格再试一次。
            int padding = cellSize * 2;
            QCMaxiRegion expanded = {
                .minX = MAX(0, region.minX - padding),
                .minY = MAX(0, region.minY - padding),
                .maxX = MIN(width - 1, region.maxX + padding),
                .maxY = MIN(height - 1, region.maxY + padding),
                .score = region.score,
            };
            if (expanded.minX != region.minX || expanded.minY != region.minY ||
                expanded.maxX != region.maxX || expanded.maxY != region.maxY) {
                result = QCMaxiDecodeBinaryRegion(binary, width, height, expanded, NO);
                if (result) {
                    free(regions);
                    return result;
                }
            }
        }
        free(regions);
    }
    if (error) {
        *error = fastError ?: QCMaxiMakeError(QCMaxiCodeErrorNotFound, @"MaxiCode 识别失败：未找到可解码的符号。");
    }
    return nil;
}

#pragma mark - 生成与渲染

/// 将 30×33 模块矩阵渲染为带静区的 8 位灰度 CGImage。
/// @param matrix 模块矩阵。
/// @param scale 模块宽度（像素）。
/// @param quietZone 静区宽度（模块数）。
/// @param error 错误输出。
/// @return 返回新创建的 CGImage；失败返回 NULL。
static CGImageRef QCMaxiRenderMatrix(const uint8_t matrix[QCMaxiCodeHeight][QCMaxiCodeWidth],
                                     int scale, int quietZone, NSError **error) CF_RETURNS_RETAINED {
    double moduleWidth = (double)scale;
    double rowStep = moduleWidth * QCMaxiCodeRowStepRatio;
    double hexHeight = moduleWidth * QCMaxiCodeHexHeightRatio;
    double margin = (double)quietZone * moduleWidth;
    int outWidth = (int)ceil(QCMaxiCodeSymbolWidthModules * moduleWidth + margin * 2.0);
    int outHeight = (int)ceil(QCMaxiCodeSymbolHeightModules * moduleWidth + margin * 2.0);
    if (outWidth <= 0 || outHeight <= 0 || outWidth > 4096 || outHeight > 4096) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument, @"MaxiCode 生成失败：输出尺寸非法。");
        }
        return NULL;
    }
    uint8_t *pixels = (uint8_t *)malloc((size_t)outWidth * (size_t)outHeight);
    if (!pixels) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorImageWrite, @"MaxiCode 生成失败：内存分配失败。");
        }
        return NULL;
    }
    memset(pixels, 255, (size_t)outWidth * (size_t)outHeight);
    double radius = hexHeight * 0.5;
    double halfWidth = moduleWidth * 0.5;
    for (int y = 0; y < QCMaxiCodeHeight; y++) {
        for (int x = 0; x < QCMaxiCodeWidth; x++) {
            if (!matrix[y][x]) {
                continue;
            }
            double centerX = margin + (0.5 + (double)x + ((y & 1) ? 0.5 : 0.0)) * moduleWidth;
            double centerY = margin + hexHeight * 0.5 + (double)y * rowStep;
            int minPX = (int)floor(centerX - halfWidth) - 1;
            int maxPX = (int)ceil(centerX + halfWidth) + 1;
            int minPY = (int)floor(centerY - radius) - 1;
            int maxPY = (int)ceil(centerY + radius) + 1;
            if (minPX < 0) minPX = 0;
            if (minPY < 0) minPY = 0;
            if (maxPX >= outWidth) maxPX = outWidth - 1;
            if (maxPY >= outHeight) maxPY = outHeight - 1;
            for (int py = minPY; py <= maxPY; py++) {
                double dy = fabs((double)py + 0.5 - centerY);
                for (int px = minPX; px <= maxPX; px++) {
                    double dx = fabs((double)px + 0.5 - centerX);
                    if (dx <= halfWidth && dy <= radius - dx / 1.7320508075688772) {
                        pixels[(size_t)py * (size_t)outWidth + (size_t)px] = 0;
                    }
                }
            }
        }
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                 (size_t)outWidth,
                                                 (size_t)outHeight,
                                                 8,
                                                 (size_t)outWidth,
                                                 colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorImageWrite, @"MaxiCode 生成失败：无法创建位图上下文。");
        }
        return NULL;
    }
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    free(pixels);
    if (!image && error) {
        *error = QCMaxiMakeError(QCMaxiCodeErrorImageWrite, @"MaxiCode 生成失败：无法创建 CGImage。");
    }
    return image;
}

/// 校验生成选项并返回有效值。
/// @param opts 输入选项；可为 NULL。
/// @param outMode 输出模式。
/// @param outScale 输出模块宽度。
/// @param outQuiet 输出静区宽度。
/// @param error 错误输出。
/// @return 合法返回 YES。
static BOOL QCMaxiResolveOptions(const QCMaxiCodeGenerateOptions *opts,
                                 QCMaxiCodeMode *outMode, int *outScale, int *outQuiet,
                                 QCMaxiCodeGenerateOptions *outFull,
                                 NSError **error) {
    QCMaxiCodeGenerateOptions resolved = opts ? *opts : QCMaxiCodeGenerateOptionsDefault();
    if (resolved.mode < QCMaxiCodeMode2 || resolved.mode > QCMaxiCodeMode5 ||
        resolved.scale < 1 || resolved.scale > 32 ||
        resolved.quietZone < 0 || resolved.quietZone > 16) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument,
                                     @"MaxiCode 生成失败：mode 需为 2..5，scale 需在 1..32，quietZone 需在 0..16。");
        }
        return NO;
    }
    if ((resolved.mode == QCMaxiCodeMode2 || resolved.mode == QCMaxiCodeMode3) &&
        (resolved.countryCode < 0 || resolved.countryCode > 999 ||
         resolved.serviceClass < 0 || resolved.serviceClass > 999)) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument,
                                     @"MaxiCode 生成失败：countryCode 与 serviceClass 需在 0..999。");
        }
        return NO;
    }
    *outMode = resolved.mode;
    *outScale = resolved.scale;
    *outQuiet = resolved.quietZone;
    *outFull = resolved;
    return YES;
}

/// 将文本编码为 144 个码字与模块矩阵。
/// @param text 待编码文本。
/// @param opts 生成选项。
/// @param outMatrix 输出模块矩阵。
/// @param error 错误输出。
/// @return 成功返回 YES。
static BOOL QCMaxiEncodeMatrix(NSString *text,
                               const QCMaxiCodeGenerateOptions *opts,
                               uint8_t outMatrix[QCMaxiCodeHeight][QCMaxiCodeWidth],
                               NSError **error) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeInvalidText, @"MaxiCode 生成失败：待编码文本不能为空。");
        }
        return NO;
    }
    QCMaxiCodeMode mode = QCMaxiCodeMode4;
    int scale = 8;
    int quietZone = 2;
    QCMaxiCodeGenerateOptions resolved;
    if (!QCMaxiResolveOptions(opts, &mode, &scale, &quietZone, &resolved, error)) {
        return NO;
    }
    (void)scale;
    (void)quietZone;

    NSData *latin1 = [text dataUsingEncoding:NSISOLatin1StringEncoding allowLossyConversion:NO];
    if (!latin1) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeInvalidText,
                                     @"MaxiCode 生成失败：文本必须可表示为 ISO-8859-1。");
        }
        return NO;
    }
    int encoded[192];
    int encodedCount = 0;
    if (!QCMaxiEncodeText((const uint8_t *)latin1.bytes, (int)latin1.length,
                          encoded, 192, &encodedCount, error)) {
        return NO;
    }

    int primaryDataLength = (mode == QCMaxiCodeMode4 || mode == QCMaxiCodeMode5) ? 9 : 0;
    int secondaryLength = (mode == QCMaxiCodeMode5) ? 68 : 84;
    int secondaryECCLength = (mode == QCMaxiCodeMode5) ? 56 : 40;
    if (encodedCount > primaryDataLength + secondaryLength ||
        encodedCount > QCMaxiCodeMaxPayloadCodewords) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorEncodeTooLong,
                                     [NSString stringWithFormat:@"MaxiCode 生成失败：文本需要 %d 个码字，超过模式 %ld 的容量。",
                                      encodedCount, (long)mode]);
        }
        return NO;
    }

    int primary[10];
    memset(primary, 0, sizeof(primary));
    if (mode == QCMaxiCodeMode4 || mode == QCMaxiCodeMode5) {
        primary[0] = (int)mode;
        for (int i = 0; i < 9; i++) {
            primary[1 + i] = i < encodedCount ? encoded[i] : 33;
        }
    } else {
        if (resolved.postalCode == NULL) {
            if (error) {
                *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument,
                                         @"MaxiCode 生成失败：Mode 2/3 需要提供 postalCode。");
            }
            return NO;
        }
        BOOL ok = mode == QCMaxiCodeMode2
            ? QCMaxiMode2Primary(resolved.postalCode, resolved.countryCode, resolved.serviceClass, primary, error)
            : QCMaxiMode3Primary(resolved.postalCode, resolved.countryCode, resolved.serviceClass, primary, error);
        if (!ok) {
            return NO;
        }
    }

    int secondary[84];
    for (int i = 0; i < secondaryLength; i++) {
        int sourceIndex = primaryDataLength + i;
        secondary[i] = sourceIndex < encodedCount ? encoded[sourceIndex] : 33;
    }
    int primaryParity[10];
    QCMaxiRSEncode(primary, 10, 10, primaryParity);
    int secondaryParity[56];
    QCMaxiSecondaryECC(secondary, secondaryLength, secondaryECCLength, secondaryParity, error);

    int codewords[QCMaxiCodeCodewords];
    memset(codewords, 0, sizeof(codewords));
    for (int i = 0; i < 10; i++) {
        codewords[i] = primary[i];
        codewords[10 + i] = primaryParity[i];
    }
    for (int i = 0; i < secondaryLength; i++) {
        codewords[20 + i] = secondary[i];
    }
    for (int i = 0; i < secondaryECCLength; i++) {
        codewords[20 + secondaryLength + i] = secondaryParity[i];
    }
    QCMaxiPlaceCodewords(codewords, outMatrix);
    return YES;
}

#pragma mark - 公开 API

QCMaxiCodeGenerateOptions QCMaxiCodeGenerateOptionsDefault(void) {
    QCMaxiCodeGenerateOptions options;
    options.mode = QCMaxiCodeMode4;
    options.scale = 8;
    options.quietZone = 2;
    options.postalCode = NULL;
    options.countryCode = 0;
    options.serviceClass = 0;
    return options;
}

CGImageRef QCMaxiCodeCreateImage(NSString *text,
                                 const QCMaxiCodeGenerateOptions *opts,
                                 NSError **error) {
    if (error) {
        *error = nil;
    }
    uint8_t matrix[QCMaxiCodeHeight][QCMaxiCodeWidth];
    if (!QCMaxiEncodeMatrix(text, opts, matrix, error)) {
        return NULL;
    }
    QCMaxiCodeMode mode = QCMaxiCodeMode4;
    int scale = 8;
    int quietZone = 2;
    QCMaxiCodeGenerateOptions resolved;
    if (!QCMaxiResolveOptions(opts, &mode, &scale, &quietZone, &resolved, error)) {
        return NULL;
    }
    (void)mode;
    (void)resolved;
    return QCMaxiRenderMatrix(matrix, scale, quietZone, error);
}

NSData *QCMaxiCodeGeneratePNGData(NSString *text,
                                  const QCMaxiCodeGenerateOptions *opts,
                                  NSError **error) {
    CGImageRef image = QCMaxiCodeCreateImage(text, opts, error);
    if (!image) {
        return nil;
    }
    NSMutableData *pngData = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)pngData,
                                                                         CFSTR("public.png"),
                                                                         1,
                                                                         NULL);
    if (!destination) {
        CGImageRelease(image);
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorImageWrite, @"MaxiCode PNG 写出失败：无法创建图像目标。");
        }
        return nil;
    }
    CGImageDestinationAddImage(destination, image, NULL);
    BOOL ok = CGImageDestinationFinalize(destination);
    CFRelease(destination);
    CGImageRelease(image);
    if (!ok || pngData.length == 0) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorImageWrite, @"MaxiCode PNG 写出失败。");
        }
        return nil;
    }
    return [pngData copy];
}

BOOL QCMaxiCodeWritePNGDataToFile(NSString *text,
                                  NSString *filePath,
                                  const QCMaxiCodeGenerateOptions *opts,
                                  NSError **error) {
    if (error) {
        *error = nil;
    }
    if (![filePath isKindOfClass:[NSString class]] || filePath.length == 0) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument, @"MaxiCode 写出失败：文件路径不能为空。");
        }
        return NO;
    }
    NSData *pngData = QCMaxiCodeGeneratePNGData(text, opts, error);
    if (!pngData) {
        return NO;
    }
    NSError *writeError = nil;
    if (![pngData writeToFile:filePath options:NSDataWritingAtomic error:&writeError]) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorImageWrite,
                                     [NSString stringWithFormat:@"MaxiCode 写出失败：%@",
                                      writeError.localizedDescription ?: @"未知错误"]);
        }
        return NO;
    }
    return YES;
}

QCMaxiCodeResult *QCMaxiCodeDecodeGray(const uint8_t *gray,
                                       int width,
                                       int height,
                                       int bytesPerRow,
                                       NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!gray) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorNilImage, @"MaxiCode 识别失败：灰度数据为空。");
        }
        return nil;
    }
    if (width <= 0 || height <= 0 || bytesPerRow < width) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument, @"MaxiCode 识别失败：图像尺寸或行跨度非法。");
        }
        return nil;
    }
    uint8_t *binary = (uint8_t *)malloc((size_t)width * (size_t)height);
    if (!binary) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorImageRead, @"MaxiCode 识别失败：内存分配失败。");
        }
        return nil;
    }
    int threshold = QCMaxiOtsuThreshold(gray, width, height, bytesPerRow);
    QCMaxiFillBinary(gray, width, height, bytesPerRow, threshold, binary);
    NSError *decodeError = nil;
    QCMaxiCodeResult *result = QCMaxiDecodeBinary(binary, width, height, &decodeError);
    if (!result && QCMaxiFillAdaptiveBinary(gray, width, height, bytesPerRow, binary)) {
        decodeError = nil;
        result = QCMaxiDecodeBinary(binary, width, height, &decodeError);
    }
    free(binary);
    if (!result && error) {
        *error = decodeError ?: QCMaxiMakeError(QCMaxiCodeErrorNotFound, @"MaxiCode 识别失败：未找到可解码的符号。");
    }
    return result;
}

QCMaxiCodeResult *QCMaxiCodeDecode(CGImageRef image, NSError **error) {
    if (error) {
        *error = nil;
    }
    if (!image) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorNilImage, @"MaxiCode 识别失败：输入图像为空。");
        }
        return nil;
    }
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (width == 0 || height == 0 || width > (size_t)INT_MAX || height > (size_t)INT_MAX) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorInvalidArgument, @"MaxiCode 识别失败：图像尺寸非法。");
        }
        return nil;
    }
    uint8_t *buffer = (uint8_t *)calloc(height, width);
    if (!buffer) {
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorImageRead, @"MaxiCode 识别失败：内存分配失败。");
        }
        return nil;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(buffer,
                                                 width,
                                                 height,
                                                 8,
                                                 width,
                                                 colorSpace,
                                                 (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(buffer);
        if (error) {
            *error = QCMaxiMakeError(QCMaxiCodeErrorImageRead, @"MaxiCode 识别失败：无法创建灰度位图上下文。");
        }
        return nil;
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextDrawImage(context, CGRectMake(0.0, 0.0, (CGFloat)width, (CGFloat)height), image);
    CGContextRelease(context);
    QCMaxiCodeResult *result = QCMaxiCodeDecodeGray(buffer, (int)width, (int)height, (int)width, error);
    free(buffer);
    return result;
}