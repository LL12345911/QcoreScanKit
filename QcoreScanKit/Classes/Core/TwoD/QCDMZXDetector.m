//
//  QCDMZXDetector.m
//  QcoreScanKit
//
//  Data Matrix 检测算法移植自 ZXing（Apache-2.0）：
//  1. 灰度图通过 8x8 分块局部阈值二值化（HybridBinarizer 思路）；
//  2. WhiteRectangleDetector 寻找码区外接白色矩形；
//  3. DataMatrix Detector 判定两条实边、修正右上角并估算模块行列数；
//  4. 保留 ZXing 的角点结果并构造透视变换，供 Vision 二次识别。
//

#import "QCDMZXDetector.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>

#pragma mark - BitMatrix（1 字节/模块）

/// 简单位矩阵：1 表示黑模块，0 表示白模块。
typedef struct {
    int width;
    int height;
    uint8_t *bits;
} QCDMZXBitMatrix;

/// 创建一个全白位矩阵。
/// @param width 宽度。
/// @param height 高度。
/// @return 新矩阵；内存不足时 bits 为 NULL。
static QCDMZXBitMatrix QCDMZXBitMatrixCreate(int width, int height) {
    QCDMZXBitMatrix bm = { width, height, NULL };
    size_t count = (size_t)width * (size_t)height;
    bm.bits = (uint8_t *)calloc(count > 0 ? count : 1, sizeof(uint8_t));
    return bm;
}

/// 读取位矩阵像素，越界返回 0。
/// @param bm 位矩阵。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return 1 表示黑模块。
static inline uint8_t QCDMZXBitMatrixGet(const QCDMZXBitMatrix *bm, int x, int y) {
    if (!bm->bits || x < 0 || y < 0 || x >= bm->width || y >= bm->height) {
        return 0;
    }
    return bm->bits[y * bm->width + x] & 1u;
}

/// 释放位矩阵缓冲区。
/// @param bm 位矩阵。
static inline void QCDMZXBitMatrixFree(QCDMZXBitMatrix *bm) {
    if (bm->bits) {
        free(bm->bits);
        bm->bits = NULL;
    }
    bm->width = 0;
    bm->height = 0;
}

#pragma mark - Hybrid 风格局部二值化

/// 将 CGImage 转为 8 位灰度缓冲（原点左上）。
/// @param image 输入图像。
/// @param outWidth 输出宽度。
/// @param outHeight 输出高度。
/// @return 新分配的灰度缓冲；失败返回 NULL。
static uint8_t *QCDMZXCreateGrayBuffer(CGImageRef image, int *outWidth, int *outHeight) {
    if (!image) {
        return NULL;
    }
    int width = (int)CGImageGetWidth(image);
    int height = (int)CGImageGetHeight(image);
    if (width <= 0 || height <= 0) {
        return NULL;
    }
    size_t count = (size_t)width * (size_t)height;
    if (width > 12000 || height > 12000 || count > 120000000u) {
        return NULL;
    }
    uint8_t *gray = (uint8_t *)calloc(count, sizeof(uint8_t));
    if (!gray) {
        return NULL;
    }
    CGColorSpaceRef space = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(gray, (size_t)width, (size_t)height, 8, (size_t)width,
                                             space, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(space);
    if (!ctx) {
        free(gray);
        return NULL;
    }
    CGContextSetShouldAntialias(ctx, false);
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), image);
    CGContextRelease(ctx);
    *outWidth = width;
    *outHeight = height;
    return gray;
}

/// 用 8x8 分块平均阈值将灰度图二值化（ZXing HybridBinarizer 简化实现）。
/// 低动态范围背景块用相邻有效块均值兜底，避免纯白/纯黑留白污染局部阈值。
/// @param gray 灰度图。
/// @param width 宽度。
/// @param height 高度。
/// @return 位矩阵；失败时 bits 为 NULL。
static QCDMZXBitMatrix QCDMZXBinarizeHybrid(const uint8_t *gray, int width, int height) {
    QCDMZXBitMatrix out = QCDMZXBitMatrixCreate(width, height);
    if (!out.bits) {
        return out;
    }
    int subW = (width + 7) >> 3;
    int subH = (height + 7) >> 3;
    int32_t *blackPoints = (int32_t *)calloc((size_t)subW * (size_t)subH, sizeof(int32_t));
    uint8_t *valid = (uint8_t *)calloc((size_t)subW * (size_t)subH, sizeof(uint8_t));
    if (!blackPoints || !valid) {
        free(blackPoints);
        free(valid);
        QCDMZXBitMatrixFree(&out);
        return out;
    }
    for (int by = 0; by < subH; by++) {
        int y0 = by << 3;
        int y1 = y0 + 8 < height ? y0 + 8 : height;
        for (int bx = 0; bx < subW; bx++) {
            int x0 = bx << 3;
            int x1 = x0 + 8 < width ? x0 + 8 : width;
            int sum = 0;
            int minVal = 255;
            int maxVal = 0;
            int count = 0;
            for (int y = y0; y < y1; y++) {
                const uint8_t *row = gray + (size_t)y * width;
                for (int x = x0; x < x1; x++) {
                    int p = row[x];
                    sum += p;
                    if (p < minVal) { minVal = p; }
                    if (p > maxVal) { maxVal = p; }
                    count++;
                }
            }
            int idx = by * subW + bx;
            if (count <= 0 || minVal >= 240 || maxVal <= 64) {
                continue;
            }
            if (maxVal - minVal <= 24) {
                int32_t neighborSum = 0;
                int32_t neighborCount = 0;
                if (by > 0 && valid[(by - 1) * subW + bx]) {
                    neighborSum += blackPoints[(by - 1) * subW + bx];
                    neighborCount++;
                }
                if (bx > 0 && valid[by * subW + bx - 1]) {
                    neighborSum += blackPoints[by * subW + bx - 1];
                    neighborCount++;
                }
                if (by > 0 && bx > 0 && valid[(by - 1) * subW + bx - 1]) {
                    neighborSum += blackPoints[(by - 1) * subW + bx - 1];
                    neighborCount++;
                }
                int32_t t = neighborCount > 0 ? neighborSum / neighborCount : (minVal >> 1);
                blackPoints[idx] = t;
                valid[idx] = 1;
            } else {
                blackPoints[idx] = (int32_t)(sum / count);
                valid[idx] = 1;
            }
        }
    }
    for (int by = 0; by < subH; by++) {
        int y0 = by << 3;
        int y1 = y0 + 8 < height ? y0 + 8 : height;
        for (int bx = 0; bx < subW; bx++) {
            int x0 = bx << 3;
            int x1 = x0 + 8 < width ? x0 + 8 : width;
            int cx = bx < 2 ? 2 : (bx > subW - 3 ? subW - 3 : bx);
            int cy = by < 2 ? 2 : (by > subH - 3 ? subH - 3 : by);
            int32_t sum = 0;
            int32_t cnt = 0;
            for (int yy = cy - 2; yy <= cy + 2; yy++) {
                if (yy < 0 || yy >= subH) { continue; }
                for (int xx = cx - 2; xx <= cx + 2; xx++) {
                    if (xx < 0 || xx >= subW) { continue; }
                    int idx = yy * subW + xx;
                    if (valid[idx]) {
                        sum += blackPoints[idx];
                        cnt++;
                    }
                }
            }
            int32_t threshold = cnt > 0 ? sum / cnt : 128;
            if (subW < 5 || subH < 5) {
                int idx = by * subW + bx;
                if (valid[idx]) { threshold = blackPoints[idx]; }
            }
            for (int y = y0; y < y1; y++) {
                const uint8_t *src = gray + (size_t)y * width;
                uint8_t *dst = out.bits + (size_t)y * width;
                for (int x = x0; x < x1; x++) {
                    dst[x] = src[x] < threshold ? 1u : 0u;
                }
            }
        }
    }
    free(blackPoints);
    free(valid);
    return out;
}

#pragma mark - 角点与几何工具

/// 移动点：向远离 from 的方向偏移 1 像素（ZXing moveAway）。
/// @param point 原点。
/// @param fromX 参考点 X。
/// @param fromY 参考点 Y。
/// @return 偏移后的点。
static QCDMZXPoint QCDMZXMoveAway(QCDMZXPoint point, double fromX, double fromY) {
    double x = point.x;
    double y = point.y;
    x += (x < fromX) ? -1.0 : 1.0;
    y += (y < fromY) ? -1.0 : 1.0;
    return (QCDMZXPoint){ x, y };
}

/// 将点朝 to 方向移动 1/(div+1) 距离（ZXing shiftPoint）。
/// @param point 起点。
/// @param to 终点。
/// @param div 分割数。
/// @return 移动后的点。
static QCDMZXPoint QCDMZXShiftPoint(QCDMZXPoint point, QCDMZXPoint to, int div) {
    double x = (to.x - point.x) / (double)(div + 1);
    double y = (to.y - point.y) / (double)(div + 1);
    return (QCDMZXPoint){ point.x + x, point.y + y };
}

/// 统计两点连线（Bresenham 近似）上的黑白跳变次数，对应 ZXing transitionsBetween。
/// @param bm 二值位矩阵。
/// @param from 起点。
/// @param to 终点。
/// @return 黑白跳变次数。
static int QCDMZXTransitionsBetween(const QCDMZXBitMatrix *bm, QCDMZXPoint from, QCDMZXPoint to) {
    int fromX = (int)from.x;
    int fromY = (int)from.y;
    int toX = (int)to.x;
    int toY = (int)to.y;
    if (toY >= bm->height) { toY = bm->height - 1; }
    if (toY < 0) { toY = 0; }
    BOOL steep = abs(toY - fromY) > abs(toX - fromX);
    if (steep) {
        int tmp = fromX; fromX = fromY; fromY = tmp;
        tmp = toX; toX = toY; toY = tmp;
    }
    int dx = abs(toX - fromX);
    int dy = abs(toY - fromY);
    int error = -dx / 2;
    int ystep = fromY < toY ? 1 : -1;
    int xstep = fromX < toX ? 1 : -1;
    int transitions = 0;
    uint8_t inBlack = QCDMZXBitMatrixGet(bm, steep ? fromY : fromX, steep ? fromX : fromY);
    int maxSteps = dx + abs(toY - fromY) + 8;
    int steps = 0;
    for (int x = fromX, y = fromY; x != toX && steps <= maxSteps; x += xstep, steps++) {
        uint8_t isBlack = QCDMZXBitMatrixGet(bm, steep ? y : x, steep ? x : y);
        if (isBlack != inBlack) {
            transitions++;
            inBlack = isBlack;
        }
        error += dy;
        if (error > 0) {
            if (y == toY) {
                break;
            }
            y += ystep;
            error -= dx;
        }
    }
    return transitions;
}

#pragma mark - WhiteRectangleDetector（ZXing 移植）

/// 判断水平/垂直扫描线区间内是否存在黑点。
/// @param bm 位矩阵。
/// @param a 起点坐标。
/// @param b 终点坐标。
/// @param fixed 固定坐标。
/// @param horizontal YES 表示水平扫描。
/// @return 存在黑点返回 YES。
static BOOL QCDMZXContainsBlackPoint(const QCDMZXBitMatrix *bm, int a, int b, int fixed, BOOL horizontal) {
    if (b < a) {
        return NO;
    }
    if (horizontal) {
        for (int x = a; x <= b; x++) {
            if (QCDMZXBitMatrixGet(bm, x, fixed)) {
                return YES;
            }
        }
    } else {
        for (int y = a; y <= b; y++) {
            if (QCDMZXBitMatrixGet(bm, fixed, y)) {
                return YES;
            }
        }
    }
    return NO;
}

/// 在两点线段上寻找第一个黑点。
/// @param bm 位矩阵。
/// @param ax 起点 X。
/// @param ay 起点 Y。
/// @param bx 终点 X。
/// @param by 终点 Y。
/// @param outPoint 输出黑点坐标。
/// @return 找到返回 YES。
static BOOL QCDMZXBlackPointOnSegment(const QCDMZXBitMatrix *bm, double ax, double ay,
                                      double bx, double by, QCDMZXPoint *outPoint) {
    double dx = bx - ax;
    double dy = by - ay;
    int dist = (int)floor(sqrt(dx * dx + dy * dy) + 0.5);
    if (dist <= 0) {
        return NO;
    }
    double xStep = dx / dist;
    double yStep = dy / dist;
    for (int i = 0; i < dist; i++) {
        int x = (int)floor(ax + i * xStep + 0.5);
        int y = (int)floor(ay + i * yStep + 0.5);
        if (QCDMZXBitMatrixGet(bm, x, y)) {
            outPoint->x = x;
            outPoint->y = y;
            return YES;
        }
    }
    return NO;
}

/// 将角点向中心微调 1 像素（ZXing centerEdges）。
/// @param width 图像宽度。
/// @param y 最下点。
/// @param z 最左点。
/// @param x 最右点。
/// @param t 最上点。
/// @param outPoints 输出四点。
static void QCDMZXCenterEdges(int width, QCDMZXPoint y, QCDMZXPoint z,
                              QCDMZXPoint x, QCDMZXPoint t, QCDMZXPoint outPoints[4]) {
    const double corr = 1.0;
    if (y.x < width / 2.0) {
        outPoints[0] = (QCDMZXPoint){ t.x - corr, t.y + corr };
        outPoints[1] = (QCDMZXPoint){ z.x + corr, z.y + corr };
        outPoints[2] = (QCDMZXPoint){ x.x - corr, x.y - corr };
        outPoints[3] = (QCDMZXPoint){ y.x + corr, y.y - corr };
    } else {
        outPoints[0] = (QCDMZXPoint){ t.x + corr, t.y + corr };
        outPoints[1] = (QCDMZXPoint){ z.x + corr, z.y - corr };
        outPoints[2] = (QCDMZXPoint){ x.x - corr, x.y + corr };
        outPoints[3] = (QCDMZXPoint){ y.x - corr, y.y - corr };
    }
}

/// 定位码区外接矩形角点。
/// 移植自 ZXing WhiteRectangleDetector.detect()：从中心 10x10 区域向外扩张扫描。
/// @param bm 位矩阵。
/// @param outPoints 输出四个角点：上、左、右、下。
/// @return 找到返回 YES。
static BOOL QCDMZXWhiteRectangleDetect(const QCDMZXBitMatrix *bm, QCDMZXPoint outPoints[4]) {
    int width = bm->width;
    int height = bm->height;
    int initSize = 10;
    int left = width / 2 - initSize / 2;
    int right = width / 2 + initSize / 2;
    int up = height / 2 - initSize / 2;
    int down = height / 2 + initSize / 2;
    if (up < 0 || left < 0 || down >= height || right >= width) {
        return NO;
    }
    BOOL sizeExceeded = NO;
    BOOL blackPointFoundOnBorder = YES;
    BOOL foundRight = NO, foundBottom = NO, foundLeft = NO, foundTop = NO;
    int guard = 0;
    while (blackPointFoundOnBorder && guard++ < (width + height) * 2) {
        blackPointFoundOnBorder = NO;
        BOOL rightBorderNotWhite = YES;
        while ((rightBorderNotWhite || !foundRight) && right < width) {
            rightBorderNotWhite = QCDMZXContainsBlackPoint(bm, up, down, right, NO);
            if (rightBorderNotWhite) {
                right++;
                blackPointFoundOnBorder = YES;
                foundRight = YES;
            } else if (!foundRight) {
                right++;
            }
        }
        if (right >= width) { sizeExceeded = YES; break; }

        BOOL bottomBorderNotWhite = YES;
        while ((bottomBorderNotWhite || !foundBottom) && down < height) {
            bottomBorderNotWhite = QCDMZXContainsBlackPoint(bm, left, right, down, YES);
            if (bottomBorderNotWhite) {
                down++;
                blackPointFoundOnBorder = YES;
                foundBottom = YES;
            } else if (!foundBottom) {
                down++;
            }
        }
        if (down >= height) { sizeExceeded = YES; break; }

        BOOL leftBorderNotWhite = YES;
        while ((leftBorderNotWhite || !foundLeft) && left >= 0) {
            leftBorderNotWhite = QCDMZXContainsBlackPoint(bm, up, down, left, NO);
            if (leftBorderNotWhite) {
                left--;
                blackPointFoundOnBorder = YES;
                foundLeft = YES;
            } else if (!foundLeft) {
                left--;
            }
        }
        if (left < 0) { sizeExceeded = YES; break; }

        BOOL topBorderNotWhite = YES;
        while ((topBorderNotWhite || !foundTop) && up >= 0) {
            topBorderNotWhite = QCDMZXContainsBlackPoint(bm, left, right, up, YES);
            if (topBorderNotWhite) {
                up--;
                blackPointFoundOnBorder = YES;
                foundTop = YES;
            } else if (!foundTop) {
                up--;
            }
        }
        if (up < 0) { sizeExceeded = YES; break; }
    }
    if (sizeExceeded || !foundRight || !foundBottom || !foundLeft || !foundTop) {
        return NO;
    }
    int maxSize = right - left;
    if (maxSize <= 1) {
        return NO;
    }
    QCDMZXPoint z = {0, 0}, t = {0, 0}, x = {0, 0}, y = {0, 0};
    BOOL found = NO;
    for (int i = 1; i < maxSize && !found; i++) {
        found = QCDMZXBlackPointOnSegment(bm, left, down - i, left + i, down, &z);
    }
    if (!found) { return NO; }
    found = NO;
    for (int i = 1; i < maxSize && !found; i++) {
        found = QCDMZXBlackPointOnSegment(bm, left, up + i, left + i, up, &t);
    }
    if (!found) { return NO; }
    found = NO;
    for (int i = 1; i < maxSize && !found; i++) {
        found = QCDMZXBlackPointOnSegment(bm, right, up + i, right - i, up, &x);
    }
    if (!found) { return NO; }
    found = NO;
    for (int i = 1; i < maxSize && !found; i++) {
        found = QCDMZXBlackPointOnSegment(bm, right, down - i, right - i, down, &y);
    }
    if (!found) { return NO; }
    QCDMZXCenterEdges(width, y, z, x, t, outPoints);
    return YES;
}

#pragma mark - Data Matrix Detector（ZXing 移植）

/// 检测第一条实边，按跳变最少排序角点。
/// @param bm 位矩阵。
/// @param corners 白矩形角点。
/// @param points 输出排序后的四点。
static void QCDMZXDetectSolid1(const QCDMZXBitMatrix *bm, const QCDMZXPoint corners[4], QCDMZXPoint points[4]) {
    QCDMZXPoint pointA = corners[0];
    QCDMZXPoint pointB = corners[1];
    QCDMZXPoint pointC = corners[3];
    QCDMZXPoint pointD = corners[2];
    int trAB = QCDMZXTransitionsBetween(bm, pointA, pointB);
    int trBC = QCDMZXTransitionsBetween(bm, pointB, pointC);
    int trCD = QCDMZXTransitionsBetween(bm, pointC, pointD);
    int trDA = QCDMZXTransitionsBetween(bm, pointD, pointA);
    int min = trAB;
    points[0] = pointD; points[1] = pointA; points[2] = pointB; points[3] = pointC;
    if (min > trBC) { min = trBC; points[0] = pointA; points[1] = pointB; points[2] = pointC; points[3] = pointD; }
    if (min > trCD) { min = trCD; points[0] = pointB; points[1] = pointC; points[2] = pointD; points[3] = pointA; }
    if (min > trDA) { points[0] = pointC; points[1] = pointD; points[2] = pointA; points[3] = pointB; }
}

/// 检测与第一条实边相邻的第二条实边。
/// @param bm 位矩阵。
/// @param points 已排序四点（原地更新）。
static void QCDMZXDetectSolid2(const QCDMZXBitMatrix *bm, QCDMZXPoint points[4]) {
    QCDMZXPoint pointA = points[0];
    QCDMZXPoint pointB = points[1];
    QCDMZXPoint pointC = points[2];
    QCDMZXPoint pointD = points[3];
    int tr = QCDMZXTransitionsBetween(bm, pointA, pointD);
    QCDMZXPoint pointBs = QCDMZXShiftPoint(pointB, pointC, (tr + 1) * 4);
    QCDMZXPoint pointCs = QCDMZXShiftPoint(pointC, pointB, (tr + 1) * 4);
    int trBA = QCDMZXTransitionsBetween(bm, pointBs, pointA);
    int trCD = QCDMZXTransitionsBetween(bm, pointCs, pointD);
    if (trBA < trCD) {
        points[0] = pointA; points[1] = pointB; points[2] = pointC; points[3] = pointD;
    } else {
        points[0] = pointB; points[1] = pointC; points[2] = pointD; points[3] = pointA;
    }
}

/// 判断点是否在图像范围内。
/// @param bm 位矩阵。
/// @param p 点。
/// @return 在范围内返回 YES。
static inline BOOL QCDMZXIsValidPoint(const QCDMZXBitMatrix *bm, QCDMZXPoint p) {
    return p.x >= 0 && p.x <= bm->width - 1 && p.y > 0 && p.y <= bm->height - 1;
}

/// 修正右上角点（ZXing correctTopRight）。
/// @param bm 位矩阵。
/// @param points 四点。
/// @param outPoint 输出修正后的右上角。
/// @return 有效返回 YES。
static BOOL QCDMZXCorrectTopRight(const QCDMZXBitMatrix *bm, const QCDMZXPoint points[4], QCDMZXPoint *outPoint) {
    QCDMZXPoint pointA = points[0];
    QCDMZXPoint pointB = points[1];
    QCDMZXPoint pointC = points[2];
    QCDMZXPoint pointD = points[3];
    int trTop = QCDMZXTransitionsBetween(bm, pointA, pointD);
    int trRight = QCDMZXTransitionsBetween(bm, pointB, pointD);
    QCDMZXPoint pointAs = QCDMZXShiftPoint(pointA, pointB, (trRight + 1) * 4);
    QCDMZXPoint pointCs = QCDMZXShiftPoint(pointC, pointB, (trTop + 1) * 4);
    trTop = QCDMZXTransitionsBetween(bm, pointAs, pointD);
    trRight = QCDMZXTransitionsBetween(bm, pointCs, pointD);
    QCDMZXPoint candidate1 = { pointD.x + (pointC.x - pointB.x) / (double)(trTop + 1),
                               pointD.y + (pointC.y - pointB.y) / (double)(trTop + 1) };
    QCDMZXPoint candidate2 = { pointD.x + (pointA.x - pointB.x) / (double)(trRight + 1),
                               pointD.y + (pointA.y - pointB.y) / (double)(trRight + 1) };
    BOOL valid1 = QCDMZXIsValidPoint(bm, candidate1);
    BOOL valid2 = QCDMZXIsValidPoint(bm, candidate2);
    if (!valid1) {
        if (!valid2) { return NO; }
        *outPoint = candidate2;
        return YES;
    }
    if (!valid2) {
        *outPoint = candidate1;
        return YES;
    }
    int sumc1 = QCDMZXTransitionsBetween(bm, pointAs, candidate1) + QCDMZXTransitionsBetween(bm, pointCs, candidate1);
    int sumc2 = QCDMZXTransitionsBetween(bm, pointAs, candidate2) + QCDMZXTransitionsBetween(bm, pointCs, candidate2);
    *outPoint = sumc1 > sumc2 ? candidate1 : candidate2;
    return YES;
}

/// 将角点移动到各外角模块中心（ZXing shiftToModuleCenter）。
/// @param bm 位矩阵。
/// @param points 四点（原地更新）。
static void QCDMZXShiftToModuleCenter(const QCDMZXBitMatrix *bm, QCDMZXPoint points[4]) {
    QCDMZXPoint pointA = points[0];
    QCDMZXPoint pointB = points[1];
    QCDMZXPoint pointC = points[2];
    QCDMZXPoint pointD = points[3];
    int dimH = QCDMZXTransitionsBetween(bm, pointA, pointD) + 1;
    int dimV = QCDMZXTransitionsBetween(bm, pointC, pointD) + 1;
    QCDMZXPoint pointAs = QCDMZXShiftPoint(pointA, pointB, dimV * 4);
    QCDMZXPoint pointCs = QCDMZXShiftPoint(pointC, pointB, dimH * 4);
    dimH = QCDMZXTransitionsBetween(bm, pointAs, pointD) + 1;
    dimV = QCDMZXTransitionsBetween(bm, pointCs, pointD) + 1;
    if ((dimH & 1) == 1) { dimH += 1; }
    if ((dimV & 1) == 1) { dimV += 1; }
    double centerX = (pointA.x + pointB.x + pointC.x + pointD.x) / 4.0;
    double centerY = (pointA.y + pointB.y + pointC.y + pointD.y) / 4.0;
    pointA = QCDMZXMoveAway(pointA, centerX, centerY);
    pointB = QCDMZXMoveAway(pointB, centerX, centerY);
    pointC = QCDMZXMoveAway(pointC, centerX, centerY);
    pointD = QCDMZXMoveAway(pointD, centerX, centerY);
    pointAs = QCDMZXShiftPoint(pointA, pointB, dimV * 4);
    pointAs = QCDMZXShiftPoint(pointAs, pointD, dimH * 4);
    QCDMZXPoint pointBs = QCDMZXShiftPoint(pointB, pointA, dimV * 4);
    pointBs = QCDMZXShiftPoint(pointBs, pointC, dimH * 4);
    pointCs = QCDMZXShiftPoint(pointC, pointD, dimV * 4);
    pointCs = QCDMZXShiftPoint(pointCs, pointB, dimH * 4);
    QCDMZXPoint pointDs = QCDMZXShiftPoint(pointD, pointC, dimV * 4);
    pointDs = QCDMZXShiftPoint(pointDs, pointA, dimH * 4);
    points[0] = pointAs;
    points[1] = pointBs;
    points[2] = pointCs;
    points[3] = pointDs;
}

#pragma mark - 透视变换

/// 按四组对应点求解 3x3 透视变换矩阵（目的点 -> 源点）。
/// @param srcGrid 网格坐标四点：左上、右上、右下、左下。
/// @param dstImage 原图像素坐标四点。
/// @param outTransform 输出变换矩阵。
/// @return 求解成功返回 YES。
static BOOL QCDMZXSolveTransform(const QCDMZXPoint srcGrid[4], const QCDMZXPoint dstImage[4],
                                 QCDMZXTransform *outTransform) {
    double A[8][9];
    memset(A, 0, sizeof(A));
    for (int i = 0; i < 4; i++) {
        double x = srcGrid[i].x, y = srcGrid[i].y;
        double u = dstImage[i].x, v = dstImage[i].y;
        double *r1 = A[i * 2];
        double *r2 = A[i * 2 + 1];
        r1[0] = x; r1[1] = y; r1[2] = 1.0; r1[6] = -x * u; r1[7] = -y * u; r1[8] = u;
        r2[3] = x; r2[4] = y; r2[5] = 1.0; r2[6] = -x * v; r2[7] = -y * v; r2[8] = v;
    }
    for (int col = 0; col < 8; col++) {
        int pivot = col;
        double maxAbs = fabs(A[col][col]);
        for (int r = col + 1; r < 8; r++) {
            double v = fabs(A[r][col]);
            if (v > maxAbs) { maxAbs = v; pivot = r; }
        }
        if (maxAbs < 1e-12) {
            return NO;
        }
        if (pivot != col) {
            for (int c = col; c <= 8; c++) {
                double tmp = A[col][c];
                A[col][c] = A[pivot][c];
                A[pivot][c] = tmp;
            }
        }
        double div = A[col][col];
        for (int c = col; c <= 8; c++) {
            A[col][c] /= div;
        }
        for (int r = 0; r < 8; r++) {
            if (r == col) { continue; }
            double factor = A[r][col];
            if (fabs(factor) < 1e-15) { continue; }
            for (int c = col; c <= 8; c++) {
                A[r][c] -= factor * A[col][c];
            }
        }
    }
    double *m = outTransform->m;
    for (int i = 0; i < 8; i++) {
        m[i] = A[i][8];
    }
    m[8] = 1.0;
    return YES;
}

/// 应用透视变换。
/// @param t 变换矩阵。
/// @param p 输入点。
/// @return 变换后的点。
static inline QCDMZXPoint QCDMZXApplyTransform(const QCDMZXTransform *t, QCDMZXPoint p) {
    const double *m = t->m;
    double denominator = m[6] * p.x + m[7] * p.y + m[8];
    if (fabs(denominator) < 1e-12) {
        denominator = 1e-12;
    }
    double x = (m[0] * p.x + m[1] * p.y + m[2]) / denominator;
    double y = (m[3] * p.x + m[4] * p.y + m[5]) / denominator;
    return (QCDMZXPoint){ x, y };
}

/// 双线性采样灰度图。
/// @param gray 灰度图。
/// @param width 宽度。
/// @param height 高度。
/// @param x 横坐标。
/// @param y 纵坐标。
/// @return 采样灰度值（0..255）。
static uint8_t QCDMZXSampleGrayBilinear(const uint8_t *gray, int width, int height, double x, double y) {
    if (x < 0) { x = 0; }
    if (y < 0) { y = 0; }
    if (x > width - 1) { x = width - 1; }
    if (y > height - 1) { y = height - 1; }
    int x0 = (int)floor(x);
    int y0 = (int)floor(y);
    int x1 = x0 + 1 < width ? x0 + 1 : x0;
    int y1 = y0 + 1 < height ? y0 + 1 : y0;
    double fx = x - x0;
    double fy = y - y0;
    double v00 = gray[(size_t)y0 * width + x0];
    double v10 = gray[(size_t)y0 * width + x1];
    double v01 = gray[(size_t)y1 * width + x0];
    double v11 = gray[(size_t)y1 * width + x1];
    double top = v00 * (1.0 - fx) + v10 * fx;
    double bottom = v01 * (1.0 - fx) + v11 * fx;
    double v = top * (1.0 - fy) + bottom * fy;
    if (v < 0) { v = 0; }
    if (v > 255) { v = 255; }
    return (uint8_t)(v + 0.5);
}

#pragma mark - 公共接口

/// 在灰度缓冲上执行 ZXing Data Matrix 检测。
/// @param gray 灰度缓冲。
/// @param width 宽度。
/// @param height 高度。
/// @param outDetection 输出检测结果。
/// @return 成功返回 YES。
static BOOL QCDMZXDetectOnGray(const uint8_t *gray, int width, int height,
                               QCDMZXDataMatrixDetection *outDetection) {
    QCDMZXBitMatrix bm = QCDMZXBinarizeHybrid(gray, width, height);
    if (!bm.bits) {
        return NO;
    }
    QCDMZXPoint cornerPoints[4];
    BOOL ok = QCDMZXWhiteRectangleDetect(&bm, cornerPoints);
    if (!ok) {
        QCDMZXBitMatrixFree(&bm);
        return NO;
    }
    QCDMZXPoint points[4];
    QCDMZXDetectSolid1(&bm, cornerPoints, points);
    QCDMZXDetectSolid2(&bm, points);
    QCDMZXPoint correctedTopRight = {0, 0};
    if (!QCDMZXCorrectTopRight(&bm, points, &correctedTopRight)) {
        QCDMZXBitMatrixFree(&bm);
        return NO;
    }
    points[3] = correctedTopRight;
    QCDMZXShiftToModuleCenter(&bm, points);

    QCDMZXPoint topLeft = points[0];
    QCDMZXPoint bottomLeft = points[1];
    QCDMZXPoint bottomRight = points[2];
    QCDMZXPoint topRight = points[3];
    int dimensionTop = QCDMZXTransitionsBetween(&bm, topLeft, topRight) + 1;
    int dimensionRight = QCDMZXTransitionsBetween(&bm, bottomRight, topRight) + 1;
    if ((dimensionTop & 1) == 1) { dimensionTop += 1; }
    if ((dimensionRight & 1) == 1) { dimensionRight += 1; }
    if (dimensionTop == 0 || dimensionRight == 0) {
        QCDMZXBitMatrixFree(&bm);
        return NO;
    }
    if (4 * dimensionTop < 6 * dimensionRight && 4 * dimensionRight < 6 * dimensionTop) {
        int maxDim = dimensionTop > dimensionRight ? dimensionTop : dimensionRight;
        dimensionTop = dimensionRight = maxDim;
    }
    // Data Matrix 模块行列范围 8..144 且必须为偶数；不满足直接放弃，避免无效校正。
    if (dimensionTop < 8 || dimensionRight < 8 || dimensionTop > 144 || dimensionRight > 144 ||
        (dimensionTop & 1) != 0 || (dimensionRight & 1) != 0) {
        QCDMZXBitMatrixFree(&bm);
        return NO;
    }
    QCDMZXBitMatrixFree(&bm);
    if (!outDetection) {
        return YES;
    }
    outDetection->corners[0] = topLeft;
    outDetection->corners[1] = bottomLeft;
    outDetection->corners[2] = bottomRight;
    outDetection->corners[3] = topRight;
    outDetection->moduleColumns = dimensionTop;
    outDetection->moduleRows = dimensionRight;
    int maxDim = dimensionTop > dimensionRight ? dimensionTop : dimensionRight;
    int scale = 900 / maxDim;
    if (scale < 6) { scale = 6; }
    if (scale > 16) { scale = 16; }
    outDetection->modulePixelSize = scale;
    outDetection->quietZoneModules = 4;
    // ZXing 采样网格：格子坐标 (0.5,0.5) 对应左上模块中心，右下为 (dimX-0.5, dimY-0.5)。
    QCDMZXPoint grid[4] = {
        { 0.5, 0.5 },
        { (double)dimensionTop - 0.5, 0.5 },
        { (double)dimensionTop - 0.5, (double)dimensionRight - 0.5 },
        { 0.5, (double)dimensionRight - 0.5 },
    };
    QCDMZXPoint imagePoints[4] = { topLeft, topRight, bottomRight, bottomLeft };
    if (!QCDMZXSolveTransform(grid, imagePoints, &outDetection->rectifiedToSource)) {
        return NO;
    }
    return YES;
}

BOOL QCDMZXDetectDataMatrix(CGImageRef image, QCDMZXDataMatrixDetection *outDetection) {
    int width = 0, height = 0;
    uint8_t *gray = QCDMZXCreateGrayBuffer(image, &width, &height);
    if (!gray) {
        return NO;
    }
    QCDMZXDataMatrixDetection detection;
    memset(&detection, 0, sizeof(detection));
    BOOL ok = QCDMZXDetectOnGray(gray, width, height, &detection);
    free(gray);
    if (ok && outDetection) {
        *outDetection = detection;
    }
    return ok;
}

CGImageRef QCDMZXCreateRectifiedDataMatrixImage(CGImageRef image,
                                                QCDMZXDataMatrixDetection *outDetection) {
    int width = 0, height = 0;
    uint8_t *gray = QCDMZXCreateGrayBuffer(image, &width, &height);
    if (!gray) {
        return NULL;
    }
    QCDMZXDataMatrixDetection detection;
    memset(&detection, 0, sizeof(detection));
    if (!QCDMZXDetectOnGray(gray, width, height, &detection)) {
        free(gray);
        return NULL;
    }
    int scale = detection.modulePixelSize;
    int quiet = detection.quietZoneModules;
    int outW = (detection.moduleColumns + quiet * 2) * scale;
    int outH = (detection.moduleRows + quiet * 2) * scale;
    if (outW <= 0 || outH <= 0 || outW > 4096 || outH > 4096) {
        free(gray);
        return NULL;
    }
    uint8_t *outGray = (uint8_t *)malloc((size_t)outW * (size_t)outH);
    if (!outGray) {
        free(gray);
        return NULL;
    }
    memset(outGray, 255, (size_t)outW * (size_t)outH);
    double margin = quiet * (double)scale;
    for (int y = 0; y < outH; y++) {
        double gy = ((double)y + 0.5 - margin) / (double)scale;
        if (gy < 0.0 || gy > (double)detection.moduleRows) {
            continue;
        }
        for (int x = 0; x < outW; x++) {
            double gx = ((double)x + 0.5 - margin) / (double)scale;
            if (gx < 0.0 || gx > (double)detection.moduleColumns) {
                continue;
            }
            QCDMZXPoint src = QCDMZXApplyTransform(&detection.rectifiedToSource, (QCDMZXPoint){ gx, gy });
            outGray[(size_t)y * outW + x] = QCDMZXSampleGrayBilinear(gray, width, height, src.x, src.y);
        }
    }
    free(gray);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(outGray, (size_t)outW, (size_t)outH, 8, (size_t)outW,
                                             space, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(space);
    if (!ctx) {
        free(outGray);
        return NULL;
    }
    CGImageRef result = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    free(outGray);
    if (!result) {
        return NULL;
    }
    if (outDetection) {
        *outDetection = detection;
    }
    return result;
}

QCDMZXPoint QCDMZXRectifiedPointToSource(CGPoint point, const QCDMZXDataMatrixDetection *detection) {
    if (!detection) {
        return (QCDMZXPoint){ point.x, point.y };
    }
    double scale = detection->modulePixelSize > 0 ? (double)detection->modulePixelSize : 1.0;
    double margin = detection->quietZoneModules * scale;
    double gx = ((double)point.x - margin) / scale;
    double gy = ((double)point.y - margin) / scale;
    return QCDMZXApplyTransform(&detection->rectifiedToSource, (QCDMZXPoint){ gx, gy });
}
