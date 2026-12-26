//
//  QCCarrierRender.h
//  QcoreScanKit
//
//  跨平台确定性水印载体渲染器（header-only，内部使用）。
//  与 Python 端 `qcore_watermark/_carrier.py` 逐公式对应：
//  1. 形状坐标统一使用 1/200 像素固定单位（S = 200），避免浮点坐标差异；
//  2. 每个像素采用 4×4 子采样（1/8、3/8、5/8、7/8 像素位置）计算覆盖率；
//  3. 渐变、圆角矩形、直线等全部使用整数运算与半上取整；
//  4. 椭圆使用相同的双精度归一化表达式进行内外判定。
//
//  这样 iOS 与 Python 对同一尺寸、同一载体类型会生成逐字节一致的 RGBA 像素，
//  仅用于生成水印载体底图，不改变任何嵌入/提取算法。
//

#ifndef QCCarrierRender_h
#define QCCarrierRender_h

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/// 载体渲染固定细分单位：1 像素 = 200 个坐标单位，百分比与 1/8 采样均为整数。
enum { QCCarrierScale = 200 };

/// 载体类型枚举，与 Python `_carrier.render_carrier_pixels` 的 kind 参数一致。
typedef enum {
    /// 默认浅色载体（盲水印固定帧 / 核心帧）。
    QCCarrierKindDefault = 0,
    /// 中性灰载体（扩展帧 / 空白载体）。
    QCCarrierKindNeutral = 1,
    /// 标准 DCT 水印浅色载体。
    QCCarrierKindDCT = 2,
} QCCarrierKind;

/// 向零截断整数除法，与 Python `_cdiv` 保持一致。
/// @param a 被除数（可为负）。
/// @param b 除数（必须为正）。
/// @return 向零截断后的商。
static inline int64_t QCCarrierCDiv(int64_t a, int64_t b) {
    return a / b;
}

/// 计算形状包围盒裁剪后的像素范围。
/// @param x0 形状左边界（S 单位）。
/// @param y0 形状上边界（S 单位）。
/// @param x1 形状右边界（S 单位）。
/// @param y1 形状下边界（S 单位）。
/// @param width 图片宽度（像素）。
/// @param height 图片高度（像素）。
/// @param outPx0 接收裁剪后起始 x。
/// @param outPy0 接收裁剪后起始 y。
/// @param outPx1 接收裁剪后结束 x（不含）。
/// @param outPy1 接收裁剪后结束 y（不含）。
/// @return 裁剪区域有效返回 1；完全在画布外返回 0。
static inline int QCCarrierBBoxPixels(int64_t x0, int64_t y0, int64_t x1, int64_t y1,
                                      int width, int height,
                                      int *outPx0, int *outPy0, int *outPx1, int *outPy1) {
    int64_t px0 = QCCarrierCDiv(x0, QCCarrierScale) - 1;
    int64_t py0 = QCCarrierCDiv(y0, QCCarrierScale) - 1;
    int64_t px1 = QCCarrierCDiv(x1, QCCarrierScale) + 2;
    int64_t py1 = QCCarrierCDiv(y1, QCCarrierScale) + 2;
    if (px0 < 0) px0 = 0;
    if (py0 < 0) py0 = 0;
    if (px1 > width) px1 = width;
    if (py1 > height) py1 = height;
    if (px1 <= px0 || py1 <= py0) {
        *outPx0 = *outPy0 = *outPx1 = *outPy1 = 0;
        return 0;
    }
    *outPx0 = (int)px0;
    *outPy0 = (int)py0;
    *outPx1 = (int)px1;
    *outPy1 = (int)py1;
    return 1;
}

/// 矩形内部判定（左上原点，S 单位）。
/// @param X 采样点 x 坐标（S 单位）。
/// @param Y 采样点 y 坐标（S 单位）。
/// @param x0 左边界。
/// @param y0 上边界。
/// @param x1 右边界（不含）。
/// @param y1 下边界（不含）。
/// @return 位于矩形内部返回 1，否则返回 0。
static inline int QCCarrierRectMask(int64_t X, int64_t Y,
                                     int64_t x0, int64_t y0, int64_t x1, int64_t y1) {
    return (X >= x0 && X < x1 && Y >= y0 && Y < y1) ? 1 : 0;
}

/// 圆角矩形内部判定（左上原点，S 单位）。
/// @param X 采样点 x 坐标（S 单位）。
/// @param Y 采样点 y 坐标（S 单位）。
/// @param x0 左边界。
/// @param y0 上边界。
/// @param x1 右边界（不含）。
/// @param y1 下边界（不含）。
/// @param radius 圆角半径（S 单位）。
/// @return 位于圆角矩形内部返回 1，否则返回 0。
static inline int QCCarrierRoundedMask(int64_t X, int64_t Y,
                                       int64_t x0, int64_t y0, int64_t x1, int64_t y1,
                                       int64_t radius) {
    if (x1 <= x0 || y1 <= y0) {
        return 0;
    }
    int64_t r = radius;
    int64_t maxR = (x1 - x0) < (y1 - y0) ? (x1 - x0) : (y1 - y0);
    maxR /= 2;
    if (r < 0) r = 0;
    if (r > maxR) r = maxR;
    if (X < x0 || X >= x1 || Y < y0 || Y >= y1) {
        return 0;
    }
    int64_t dx = 0;
    if (X < x0 + r) {
        dx = x0 + r - X;
    } else if (X > x1 - r) {
        dx = X - (x1 - r);
    }
    int64_t dy = 0;
    if (Y < y0 + r) {
        dy = y0 + r - Y;
    } else if (Y > y1 - r) {
        dy = Y - (y1 - r);
    }
    return (dx * dx + dy * dy <= r * r) ? 1 : 0;
}

/// 椭圆内部判定（左上原点，S 单位）。
/// @param X 采样点 x 坐标（S 单位）。
/// @param Y 采样点 y 坐标（S 单位）。
/// @param x0 外接矩形左边界。
/// @param y0 外接矩形上边界。
/// @param x1 外接矩形右边界。
/// @param y1 外接矩形下边界。
/// @return 位于椭圆内部返回 1，否则返回 0。
static inline int QCCarrierEllipseMask(int64_t X, int64_t Y,
                                       int64_t x0, int64_t y0, int64_t x1, int64_t y1) {
    if (x1 <= x0 || y1 <= y0) {
        return 0;
    }
    double cx = (double)(x0 + x1) * 0.5;
    double cy = (double)(y0 + y1) * 0.5;
    double rx = (double)(x1 - x0) * 0.5;
    double ry = (double)(y1 - y0) * 0.5;
    double u = ((double)X - cx) / rx;
    double v = ((double)Y - cy) / ry;
    double uu = u * u;
    double vv = v * v;
    return (uu + vv <= 1.0) ? 1 : 0;
}

/// 使用覆盖率对单像素进行整数 source-over 混合。
/// @param pixel 指向目标像素 RGBA 四个字节。
/// @param r 源颜色红通道（0..255）。
/// @param g 源颜色绿通道（0..255）。
/// @param b 源颜色蓝通道（0..255）。
/// @param a 源颜色 alpha（0..255）。
/// @param coverage 4×4 子采样覆盖数（0..16）。
static inline void QCCarrierBlendPixel(uint8_t *pixel, int r, int g, int b, int a, int coverage) {
    if (coverage <= 0 || a <= 0) {
        return;
    }
    const int64_t denom = 16 * 255;
    int64_t weight = (int64_t)a * (int64_t)coverage;
    int64_t inv = denom - weight;
    int64_t half = denom / 2;
    int64_t nr = ((int64_t)pixel[0] * inv + (int64_t)r * weight + half) / denom;
    int64_t ng = ((int64_t)pixel[1] * inv + (int64_t)g * weight + half) / denom;
    int64_t nb = ((int64_t)pixel[2] * inv + (int64_t)b * weight + half) / denom;
    pixel[0] = (uint8_t)nr;
    pixel[1] = (uint8_t)ng;
    pixel[2] = (uint8_t)nb;
    pixel[3] = 255;
}

/// 生成三色线性渐变背景（top-left → bottom-right）。
/// @param pixels 输出 RGBA8 缓冲区。
/// @param width 图片宽度。
/// @param height 图片高度。
/// @param c0 起始颜色 RGB。
/// @param c1 中间颜色 RGB。
/// @param c2 结束颜色 RGB。
/// @param midNum 分段位置分子（与 midDen 构成中间点比例）。
/// @param midDen 分段位置分母。
static inline void QCCarrierGradient(uint8_t *pixels, int width, int height,
                                     const int c0[3], const int c1[3], const int c2[3],
                                     int midNum, int midDen) {
    int64_t den = (int64_t)width + (int64_t)height;
    if (den <= 0) {
        return;
    }
    int64_t threshold = den * midNum;
    int64_t totalLeft = threshold > 0 ? threshold : 1;
    int64_t totalRight = (midDen > midNum) ? den * (midDen - midNum) : 1;
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            int64_t num = (int64_t)x + (int64_t)y;
            int64_t weight = num * midDen;
            int left = weight <= threshold;
            int64_t total = left ? totalLeft : totalRight;
            int64_t w = left ? weight : (weight - threshold);
            uint8_t *p = pixels + ((size_t)y * (size_t)width + (size_t)x) * 4;
            for (int c = 0; c < 3; c++) {
                int a = left ? c0[c] : c1[c];
                int b = left ? c1[c] : c2[c];
                int64_t value = ((int64_t)a * (total - w) + (int64_t)b * w + total / 2) / total;
                p[c] = (uint8_t)value;
            }
            p[3] = 255;
        }
    }
}

/// 绘制填充矩形。
/// @param pixels 输出 RGBA8 缓冲区。
/// @param width 图片宽度。
/// @param height 图片高度。
/// @param x0 左边界（S 单位）。
/// @param y0 上边界（S 单位）。
/// @param x1 右边界（S 单位）。
/// @param y1 下边界（S 单位）。
/// @param r 填充红色（0..255）。
/// @param g 填充绿色（0..255）。
/// @param b 填充蓝色（0..255）。
/// @param a 填充 alpha（0..255）。
static inline void QCCarrierApplyRect(uint8_t *pixels, int width, int height,
                                      int64_t x0, int64_t y0, int64_t x1, int64_t y1,
                                      int r, int g, int b, int a) {
    int px0, py0, px1, py1;
    if (!QCCarrierBBoxPixels(x0, y0, x1, y1, width, height, &px0, &py0, &px1, &py1)) {
        return;
    }
    const int64_t step = QCCarrierScale;
    const int64_t off0 = QCCarrierScale / 8;
    for (int py = py0; py < py1; py++) {
        for (int px = px0; px < px1; px++) {
            int cov = 0;
            for (int sy = 0; sy < 4; sy++) {
                int64_t Y = (int64_t)py * step + (int64_t)(2 * sy + 1) * off0;
                for (int sx = 0; sx < 4; sx++) {
                    int64_t X = (int64_t)px * step + (int64_t)(2 * sx + 1) * off0;
                    cov += QCCarrierRectMask(X, Y, x0, y0, x1, y1);
                }
            }
            if (cov > 0) {
                QCCarrierBlendPixel(pixels + ((size_t)py * (size_t)width + (size_t)px) * 4,
                                    r, g, b, a, cov);
            }
        }
    }
}

/// 绘制填充圆角矩形。
/// @param pixels 输出 RGBA8 缓冲区。
/// @param width 图片宽度。
/// @param height 图片高度。
/// @param x0 左边界（S 单位）。
/// @param y0 上边界（S 单位）。
/// @param x1 右边界（S 单位）。
/// @param y1 下边界（S 单位）。
/// @param radius 圆角半径（S 单位）。
/// @param r 填充红色（0..255）。
/// @param g 填充绿色（0..255）。
/// @param b 填充蓝色（0..255）。
/// @param a 填充 alpha（0..255）。
static inline void QCCarrierApplyRoundedRect(uint8_t *pixels, int width, int height,
                                             int64_t x0, int64_t y0, int64_t x1, int64_t y1,
                                             int64_t radius,
                                             int r, int g, int b, int a) {
    int px0, py0, px1, py1;
    if (!QCCarrierBBoxPixels(x0, y0, x1, y1, width, height, &px0, &py0, &px1, &py1)) {
        return;
    }
    const int64_t step = QCCarrierScale;
    const int64_t off0 = QCCarrierScale / 8;
    for (int py = py0; py < py1; py++) {
        for (int px = px0; px < px1; px++) {
            int cov = 0;
            for (int sy = 0; sy < 4; sy++) {
                int64_t Y = (int64_t)py * step + (int64_t)(2 * sy + 1) * off0;
                for (int sx = 0; sx < 4; sx++) {
                    int64_t X = (int64_t)px * step + (int64_t)(2 * sx + 1) * off0;
                    cov += QCCarrierRoundedMask(X, Y, x0, y0, x1, y1, radius);
                }
            }
            if (cov > 0) {
                QCCarrierBlendPixel(pixels + ((size_t)py * (size_t)width + (size_t)px) * 4,
                                    r, g, b, a, cov);
            }
        }
    }
}

/// 绘制圆角矩形描边（外框减内框）。
/// @param pixels 输出 RGBA8 缓冲区。
/// @param width 图片宽度。
/// @param height 图片高度。
/// @param ox0 外框左边界（S 单位）。
/// @param oy0 外框上边界（S 单位）。
/// @param ox1 外框右边界（S 单位）。
/// @param oy1 外框下边界（S 单位）。
/// @param outerRadius 外框圆角半径（S 单位）。
/// @param ix0 内框左边界（S 单位）。
/// @param iy0 内框上边界（S 单位）。
/// @param ix1 内框右边界（S 单位）。
/// @param iy1 内框下边界（S 单位）。
/// @param innerRadius 内框圆角半径（S 单位）。
/// @param r 描边红色（0..255）。
/// @param g 描边绿色（0..255）。
/// @param b 描边蓝色（0..255）。
/// @param a 描边 alpha（0..255）。
static inline void QCCarrierApplyRoundedRing(uint8_t *pixels, int width, int height,
                                             int64_t ox0, int64_t oy0, int64_t ox1, int64_t oy1,
                                             int64_t outerRadius,
                                             int64_t ix0, int64_t iy0, int64_t ix1, int64_t iy1,
                                             int64_t innerRadius,
                                             int r, int g, int b, int a) {
    int px0, py0, px1, py1;
    if (!QCCarrierBBoxPixels(ox0, oy0, ox1, oy1, width, height, &px0, &py0, &px1, &py1)) {
        return;
    }
    const int64_t step = QCCarrierScale;
    const int64_t off0 = QCCarrierScale / 8;
    for (int py = py0; py < py1; py++) {
        for (int px = px0; px < px1; px++) {
            int cov = 0;
            for (int sy = 0; sy < 4; sy++) {
                int64_t Y = (int64_t)py * step + (int64_t)(2 * sy + 1) * off0;
                for (int sx = 0; sx < 4; sx++) {
                    int64_t X = (int64_t)px * step + (int64_t)(2 * sx + 1) * off0;
                    int outer = QCCarrierRoundedMask(X, Y, ox0, oy0, ox1, oy1, outerRadius);
                    int inner = QCCarrierRoundedMask(X, Y, ix0, iy0, ix1, iy1, innerRadius);
                    cov += (outer && !inner) ? 1 : 0;
                }
            }
            if (cov > 0) {
                QCCarrierBlendPixel(pixels + ((size_t)py * (size_t)width + (size_t)px) * 4,
                                    r, g, b, a, cov);
            }
        }
    }
}

/// 绘制填充椭圆。
/// @param pixels 输出 RGBA8 缓冲区。
/// @param width 图片宽度。
/// @param height 图片高度。
/// @param x0 外接矩形左边界（S 单位）。
/// @param y0 外接矩形上边界（S 单位）。
/// @param x1 外接矩形右边界（S 单位）。
/// @param y1 外接矩形下边界（S 单位）。
/// @param r 填充红色（0..255）。
/// @param g 填充绿色（0..255）。
/// @param b 填充蓝色（0..255）。
/// @param a 填充 alpha（0..255）。
static inline void QCCarrierApplyEllipse(uint8_t *pixels, int width, int height,
                                         int64_t x0, int64_t y0, int64_t x1, int64_t y1,
                                         int r, int g, int b, int a) {
    int px0, py0, px1, py1;
    if (!QCCarrierBBoxPixels(x0, y0, x1, y1, width, height, &px0, &py0, &px1, &py1)) {
        return;
    }
    const int64_t step = QCCarrierScale;
    const int64_t off0 = QCCarrierScale / 8;
    for (int py = py0; py < py1; py++) {
        for (int px = px0; px < px1; px++) {
            int cov = 0;
            for (int sy = 0; sy < 4; sy++) {
                int64_t Y = (int64_t)py * step + (int64_t)(2 * sy + 1) * off0;
                for (int sx = 0; sx < 4; sx++) {
                    int64_t X = (int64_t)px * step + (int64_t)(2 * sx + 1) * off0;
                    cov += QCCarrierEllipseMask(X, Y, x0, y0, x1, y1);
                }
            }
            if (cov > 0) {
                QCCarrierBlendPixel(pixels + ((size_t)py * (size_t)width + (size_t)px) * 4,
                                    r, g, b, a, cov);
            }
        }
    }
}

/// 生成确定性水印载体像素（调用方需提供 width*height*4 字节缓冲区）。
/// @param width 图片宽度（必须大于 0）。
/// @param height 图片高度（必须大于 0）。
/// @param kind 载体类型（QCCarrierKind）。
/// @param pixels 输出 RGBA8 像素缓冲区，按行优先、左上角为原点排列。
static inline void QCCarrierRenderPixels(int width, int height, int kind, uint8_t *pixels) {
    if (width <= 0 || height <= 0 || !pixels) {
        return;
    }
    const int S = QCCarrierScale;
    int w = width;
    int h = height;
    int minSide = w < h ? w : h;
    int c0[3], c1[3], c2[3];

    if (kind == QCCarrierKindNeutral) {
        c0[0] = 92; c0[1] = 107; c0[2] = 128;
        c1[0] = 120; c1[1] = 130; c1[2] = 145;
        c2[0] = 105; c2[1] = 117; c2[2] = 138;
        QCCarrierGradient(pixels, w, h, c0, c1, c2, 1, 2);

        int64_t ex0 = QCCarrierCDiv((int64_t)w * 10 * S, 100);
        int64_t ey0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 14 - (int64_t)w * 42) * S, 100);
        int64_t esz = QCCarrierCDiv((int64_t)w * 42 * S, 100);
        QCCarrierApplyEllipse(pixels, w, h, ex0, ey0, ex0 + esz, ey0 + esz, 158, 168, 184, 56);

        ex0 = QCCarrierCDiv((int64_t)w * 56 * S, 100);
        ey0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 55 - (int64_t)w * 36) * S, 100);
        esz = QCCarrierCDiv((int64_t)w * 36 * S, 100);
        QCCarrierApplyEllipse(pixels, w, h, ex0, ey0, ex0 + esz, ey0 + esz, 163, 153, 184, 51);

        int64_t x0 = QCCarrierCDiv((int64_t)w * 15 * S, 100);
        int64_t y0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 28 - (int64_t)h * 40) * S, 100);
        int64_t x1 = x0 + QCCarrierCDiv((int64_t)w * 70 * S, 100);
        int64_t y1 = y0 + QCCarrierCDiv((int64_t)h * 40 * S, 100);
        int64_t radius = QCCarrierCDiv((int64_t)minSide * 45 * S, 1000);
        QCCarrierApplyRoundedRect(pixels, w, h, x0, y0, x1, y1, radius, 153, 161, 173, 140);
        int64_t lw = QCCarrierCDiv(1500 * S, 1000);
        int64_t lw2 = QCCarrierCDiv((int64_t)minSide * 4 * S, 1000);
        if (lw2 > lw) lw = lw2;
        int64_t innerR = radius - lw;
        if (innerR < 0) innerR = 0;
        QCCarrierApplyRoundedRing(pixels, w, h,
                                  x0, y0, x1, y1, radius,
                                  x0 + lw, y0 + lw, x1 - lw, y1 - lw, innerR,
                                  179, 186, 199, 140);
        return;
    }

    if (kind == QCCarrierKindDCT) {
        c0[0] = 222; c0[1] = 235; c0[2] = 252;
        c1[0] = 245; c1[1] = 247; c1[2] = 252;
        c2[0] = 232; c2[1] = 227; c2[2] = 252;
        QCCarrierGradient(pixels, w, h, c0, c1, c2, 52, 100);

        int64_t ex0 = QCCarrierCDiv((int64_t)w * 58 * S, 100);
        int64_t ey0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 56 - (int64_t)w * 52) * S, 100);
        int64_t esz = QCCarrierCDiv((int64_t)w * 52 * S, 100);
        QCCarrierApplyEllipse(pixels, w, h, ex0, ey0, ex0 + esz, ey0 + esz, 194, 214, 252, 115);

        ex0 = QCCarrierCDiv(-(int64_t)w * 18 * S, 100);
        ey0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 6 - (int64_t)w * 55) * S, 100);
        esz = QCCarrierCDiv((int64_t)w * 55 * S, 100);
        QCCarrierApplyEllipse(pixels, w, h, ex0, ey0, ex0 + esz, ey0 + esz, 219, 204, 252, 102);

        ex0 = QCCarrierCDiv((int64_t)w * 36 * S, 100);
        ey0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 68 - (int64_t)w * 38) * S, 100);
        esz = QCCarrierCDiv((int64_t)w * 38 * S, 100);
        QCCarrierApplyEllipse(pixels, w, h, ex0, ey0, ex0 + esz, ey0 + esz, 255, 255, 255, 97);

        int64_t x0 = QCCarrierCDiv((int64_t)w * 20 * S, 100);
        int64_t y0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 24 - (int64_t)h * 52) * S, 100);
        int64_t x1 = x0 + QCCarrierCDiv((int64_t)w * 60 * S, 100);
        int64_t y1 = y0 + QCCarrierCDiv((int64_t)h * 52 * S, 100);
        int64_t radius = (int64_t)28 * S;
        QCCarrierApplyRoundedRect(pixels, w, h, x0, y0, x1, y1, radius, 255, 255, 255, 140);
        int64_t lw = (int64_t)2 * S;
        int64_t innerR = radius - lw;
        if (innerR < 0) innerR = 0;
        QCCarrierApplyRoundedRing(pixels, w, h,
                                  x0, y0, x1, y1, radius,
                                  x0 + lw, y0 + lw, x1 - lw, y1 - lw, innerR,
                                  184, 204, 245, 191);
        int64_t cardW = x1 - x0;
        int64_t cardH = y1 - y0;
        int64_t inset = QCCarrierCDiv(cardW * 14, 100);
        int64_t cardYcg = (int64_t)h * S - y1;
        for (int i = 0; i < 4; i++) {
            int64_t ycg = cardYcg + QCCarrierCDiv(cardH * (i + 1), 5);
            int64_t yCenter = (int64_t)h * S - ycg;
            QCCarrierApplyRect(pixels, w, h,
                               x0 + inset, yCenter - S, x1 - inset, yCenter + S,
                               179, 199, 242, 89);
        }
        return;
    }

    /* QCCarrierKindDefault：默认浅色载体 */
    c0[0] = 208; c0[1] = 221; c0[2] = 240;
    c1[0] = 231; c1[1] = 234; c1[2] = 242;
    c2[0] = 218; c2[1] = 213; c2[2] = 241;
    QCCarrierGradient(pixels, w, h, c0, c1, c2, 1, 2);

    int64_t ex0 = QCCarrierCDiv((int64_t)w * 10 * S, 100);
    int64_t ey0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 14 - (int64_t)w * 42) * S, 100);
    int64_t esz = QCCarrierCDiv((int64_t)w * 42 * S, 100);
    QCCarrierApplyEllipse(pixels, w, h, ex0, ey0, ex0 + esz, ey0 + esz, 255, 255, 255, 80);

    ex0 = QCCarrierCDiv((int64_t)w * 56 * S, 100);
    ey0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 55 - (int64_t)w * 36) * S, 100);
    esz = QCCarrierCDiv((int64_t)w * 36 * S, 100);
    QCCarrierApplyEllipse(pixels, w, h, ex0, ey0, ex0 + esz, ey0 + esz, 255, 255, 255, 80);

    int64_t x0 = QCCarrierCDiv((int64_t)w * 12 * S, 100);
    int64_t y0 = QCCarrierCDiv(((int64_t)h * 100 - (int64_t)h * 30 - (int64_t)h * 34) * S, 100);
    int64_t x1 = x0 + QCCarrierCDiv((int64_t)w * 76 * S, 100);
    int64_t y1 = y0 + QCCarrierCDiv((int64_t)h * 34 * S, 100);
    int64_t radius = QCCarrierCDiv((int64_t)minSide * 45 * S, 1000);
    QCCarrierApplyRoundedRect(pixels, w, h, x0, y0, x1, y1, radius, 255, 255, 255, 190);

    int64_t iconX0 = QCCarrierCDiv((int64_t)w * 50 * S, 100)
                     - QCCarrierCDiv((int64_t)minSide * 75 * S, 1000);
    int64_t iconSize = QCCarrierCDiv((int64_t)minSide * 150 * S, 1000);
    int64_t iconY0 = (int64_t)h * S
                     - QCCarrierCDiv((int64_t)h * 375 * S, 1000)
                     - QCCarrierCDiv((int64_t)minSide * 150 * S, 1000);
    QCCarrierApplyEllipse(pixels, w, h, iconX0, iconY0,
                          iconX0 + iconSize, iconY0 + iconSize, 41, 82, 143, 224);

    int64_t hline1 = QCCarrierCDiv((int64_t)h * 14 * S, 1000);
    if (hline1 < 2 * S) hline1 = 2 * S;
    int64_t y1Top = (int64_t)h * S - QCCarrierCDiv((int64_t)h * 49 * S, 100) - hline1;
    int64_t lx1 = QCCarrierCDiv((int64_t)w * 50 * S, 100)
                  - QCCarrierCDiv((int64_t)w * 18 * S, 100);
    QCCarrierApplyRect(pixels, w, h, lx1, y1Top,
                       lx1 + QCCarrierCDiv((int64_t)w * 36 * S, 100), y1Top + hline1,
                       46, 87, 148, 184);

    int64_t hline2 = QCCarrierCDiv((int64_t)h * 10 * S, 1000);
    if (hline2 < 2 * S) hline2 = 2 * S;
    int64_t y2Top = (int64_t)h * S - QCCarrierCDiv((int64_t)h * 53 * S, 100) - hline2;
    int64_t lx2 = QCCarrierCDiv((int64_t)w * 50 * S, 100)
                  - QCCarrierCDiv((int64_t)w * 12 * S, 100);
    QCCarrierApplyRect(pixels, w, h, lx2, y2Top,
                       lx2 + QCCarrierCDiv((int64_t)w * 24 * S, 100), y2Top + hline2,
                       46, 87, 148, 184);
}

#endif /* QCCarrierRender_h */