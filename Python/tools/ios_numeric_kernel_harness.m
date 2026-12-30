// 数值内核差分验证驱动：单编译单元包含 QCBlindWatermark.m，直接调用其静态 DCT/SVD 内核函数，
// 与 Python qcore_watermark._numeric 对应函数做逐位对比。仅供 scripts/verify_numeric_kernel_parity.py 使用。
#include "QCBlindWatermark.m"

#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc < 4) {
        return 2;
    }
    const char *mode = argv[1];
    FILE *fi = fopen(argv[2], "rb");
    FILE *fo = fopen(argv[3], "wb");
    if (!fi || !fo) {
        if (fi) fclose(fi);
        if (fo) fclose(fo);
        return 3;
    }
    QCBlindInitDCT();
    double input[4][4];
    if (strcmp(mode, "dct") == 0 || strcmp(mode, "idct") == 0) {
        double out[4][4];
        while (fread(input, sizeof(double), 16, fi) == 16) {
            if (strcmp(mode, "dct") == 0) {
                QCBlindDCTForward(input, out);
            } else {
                QCBlindDCTInverse(input, out);
            }
            fwrite(out, sizeof(double), 16, fo);
        }
    } else if (strcmp(mode, "singular") == 0) {
        double sigma[4];
        while (fread(input, sizeof(double), 16, fi) == 16) {
            QCBlindSingularValues4x4(input, sigma);
            fwrite(sigma, sizeof(double), 4, fo);
        }
    } else if (strcmp(mode, "svd") == 0) {
        double u[4][4];
        double sigma[4];
        double v[4][4];
        while (fread(input, sizeof(double), 16, fi) == 16) {
            QCBlindSVD(input, u, sigma, v);
            fwrite(u, sizeof(double), 16, fo);
            fwrite(sigma, sizeof(double), 4, fo);
            fwrite(v, sizeof(double), 16, fo);
        }
    } else {
        fclose(fi);
        fclose(fo);
        return 4;
    }
    fclose(fi);
    fclose(fo);
    return 0;
}