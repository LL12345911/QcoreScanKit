#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* 单一来源：Objective-C 端 QCBlindWatermark.m 与 Python 扩展共用同一份 C 内核实现。 */
#include "QCBlindNumericCore.h"

static double gQCNumericBasis[4][4];
static int gQCNumericBasisReady = 0;

static void qc_ensure_basis(void) {
    if (!gQCNumericBasisReady) {
        QCBlindCoreInitDCTBasis(gQCNumericBasis);
        gQCNumericBasisReady = 1;
    }
}

static int qc_get_contiguous(PyObject *obj, Py_buffer *view, Py_ssize_t min_size, Py_ssize_t *count) {
    if (PyObject_GetBuffer(obj, view, PyBUF_CONTIG_RO) != 0) {
        return 0;
    }
    if (view->itemsize != 1) {
        PyBuffer_Release(view);
        PyErr_SetString(PyExc_ValueError, "buffer itemsize must be 1 (use contiguous float64/uint8 bytes)");
        return 0;
    }
    if (view->len < min_size || (view->len % (min_size ? min_size : 1)) != 0) {
        PyBuffer_Release(view);
        PyErr_SetString(PyExc_ValueError, "buffer length must be a positive multiple of the matrix element size");
        return 0;
    }
    if (count) {
        *count = min_size > 0 ? view->len / min_size : view->len;
    }
    return 1;
}

static PyObject *qc_dct4_forward(PyObject *self, PyObject *arg) {
    (void)self;
    Py_buffer view;
    Py_ssize_t n = 0;
    if (!qc_get_contiguous(arg, &view, 16 * (Py_ssize_t)sizeof(double), &n)) {
        return NULL;
    }
    PyObject *out = PyBytes_FromStringAndSize(NULL, n * 16 * (Py_ssize_t)sizeof(double));
    if (!out) {
        PyBuffer_Release(&view);
        return NULL;
    }
    const double *src = (const double *)view.buf;
    double *dst = (double *)PyBytes_AS_STRING(out);
    qc_ensure_basis();
    for (Py_ssize_t i = 0; i < n; i++) {
        double block[4][4], coef[4][4];
        memcpy(block, src + i * 16, sizeof(block));
        QCBlindCoreDCTForward(gQCNumericBasis, block, coef);
        memcpy(dst + i * 16, coef, sizeof(coef));
    }
    PyBuffer_Release(&view);
    return out;
}

static PyObject *qc_dct4_inverse(PyObject *self, PyObject *arg) {
    (void)self;
    Py_buffer view;
    Py_ssize_t n = 0;
    if (!qc_get_contiguous(arg, &view, 16 * (Py_ssize_t)sizeof(double), &n)) {
        return NULL;
    }
    PyObject *out = PyBytes_FromStringAndSize(NULL, n * 16 * (Py_ssize_t)sizeof(double));
    if (!out) {
        PyBuffer_Release(&view);
        return NULL;
    }
    const double *src = (const double *)view.buf;
    double *dst = (double *)PyBytes_AS_STRING(out);
    qc_ensure_basis();
    for (Py_ssize_t i = 0; i < n; i++) {
        double coef[4][4], block[4][4];
        memcpy(coef, src + i * 16, sizeof(coef));
        QCBlindCoreDCTInverse(gQCNumericBasis, coef, block);
        memcpy(dst + i * 16, block, sizeof(block));
    }
    PyBuffer_Release(&view);
    return out;
}

static PyObject *qc_singular_values4(PyObject *self, PyObject *arg) {
    (void)self;
    Py_buffer view;
    Py_ssize_t n = 0;
    if (!qc_get_contiguous(arg, &view, 16 * (Py_ssize_t)sizeof(double), &n)) {
        return NULL;
    }
    PyObject *out = PyBytes_FromStringAndSize(NULL, n * 4 * (Py_ssize_t)sizeof(double));
    if (!out) {
        PyBuffer_Release(&view);
        return NULL;
    }
    const double *src = (const double *)view.buf;
    double *dst = (double *)PyBytes_AS_STRING(out);
    for (Py_ssize_t i = 0; i < n; i++) {
        double input[4][4], sigma[4];
        memcpy(input, src + i * 16, sizeof(input));
        QCBlindCoreSingularValues4x4(input, sigma);
        memcpy(dst + i * 4, sigma, sizeof(sigma));
    }
    PyBuffer_Release(&view);
    return out;
}

static PyObject *qc_svd4(PyObject *self, PyObject *arg) {
    (void)self;
    Py_buffer view;
    Py_ssize_t n = 0;
    if (!qc_get_contiguous(arg, &view, 16 * (Py_ssize_t)sizeof(double), &n)) {
        return NULL;
    }
    PyObject *uOut = PyBytes_FromStringAndSize(NULL, n * 16 * (Py_ssize_t)sizeof(double));
    PyObject *sOut = PyBytes_FromStringAndSize(NULL, n * 4 * (Py_ssize_t)sizeof(double));
    PyObject *vOut = PyBytes_FromStringAndSize(NULL, n * 16 * (Py_ssize_t)sizeof(double));
    if (!uOut || !sOut || !vOut) {
        Py_XDECREF(uOut);
        Py_XDECREF(sOut);
        Py_XDECREF(vOut);
        PyBuffer_Release(&view);
        return NULL;
    }
    const double *src = (const double *)view.buf;
    double *uDst = (double *)PyBytes_AS_STRING(uOut);
    double *sDst = (double *)PyBytes_AS_STRING(sOut);
    double *vDst = (double *)PyBytes_AS_STRING(vOut);
    for (Py_ssize_t i = 0; i < n; i++) {
        double input[4][4], u[4][4], sigma[4], v[4][4];
        memcpy(input, src + i * 16, sizeof(input));
        QCBlindCoreSVD(input, u, sigma, v);
        memcpy(uDst + i * 16, u, sizeof(u));
        memcpy(sDst + i * 4, sigma, sizeof(sigma));
        memcpy(vDst + i * 16, v, sizeof(v));
    }
    PyBuffer_Release(&view);
    return Py_BuildValue("(NNN)", uOut, sOut, vOut);
}

static int qc_parse_u8_3d(PyObject *obj, Py_buffer *view, int width, int height) {
    Py_ssize_t expected = (Py_ssize_t)width * (Py_ssize_t)height * 4;
    if (PyObject_GetBuffer(obj, view, PyBUF_CONTIG_RO) != 0) {
        return 0;
    }
    if (view->len != expected) {
        PyBuffer_Release(view);
        PyErr_SetString(PyExc_ValueError, "RGBA buffer length does not match width*height*4");
        return 0;
    }
    return 1;
}

static PyObject *qc_prepare_downscale_base(PyObject *self, PyObject *args) {
    (void)self;
    PyObject *bufObj;
    int width, height;
    if (!PyArg_ParseTuple(args, "Oii", &bufObj, &width, &height)) {
        return NULL;
    }
    if (width <= 0 || height <= 0) {
        PyErr_SetString(PyExc_ValueError, "width and height must be positive");
        return NULL;
    }
    Py_buffer view;
    if (!qc_parse_u8_3d(bufObj, &view, width, height)) {
        return NULL;
    }
    PyObject *out = PyBytes_FromStringAndSize(NULL, view.len);
    if (!out) {
        PyBuffer_Release(&view);
        return NULL;
    }
    double extreme = 0.0;
    QCBlindCorePrepareDownscaleBaseRGB((const uint8_t *)view.buf,
                                       (uint8_t *)PyBytes_AS_STRING(out),
                                       width, height, &extreme);
    PyBuffer_Release(&view);
    return Py_BuildValue("(Nd)", out, extreme);
}

static PyObject *qc_half_box(PyObject *self, PyObject *args) {
    (void)self;
    PyObject *bufObj;
    int width, height;
    if (!PyArg_ParseTuple(args, "Oii", &bufObj, &width, &height)) {
        return NULL;
    }
    if (width < 2 || height < 2) {
        PyErr_SetString(PyExc_ValueError, "width and height must be >= 2");
        return NULL;
    }
    Py_buffer view;
    if (!qc_parse_u8_3d(bufObj, &view, width, height)) {
        return NULL;
    }
    int hw = width / 2, hh = height / 2;
    PyObject *out = PyBytes_FromStringAndSize(NULL, (Py_ssize_t)hw * hh * 4);
    if (!out) {
        PyBuffer_Release(&view);
        return NULL;
    }
    QCBlindCoreHalfBoxRGBA((const uint8_t *)view.buf, width, height,
                           (uint8_t *)PyBytes_AS_STRING(out));
    PyBuffer_Release(&view);
    return out;
}

static PyObject *qc_compose_downscale_robust(PyObject *self, PyObject *args) {
    (void)self;
    PyObject *baseObj, *halfBaseObj, *halfEmbObj;
    int width, height;
    double amplitude;
    if (!PyArg_ParseTuple(args, "OOOiid", &baseObj, &halfBaseObj, &halfEmbObj,
                          &width, &height, &amplitude)) {
        return NULL;
    }
    if (width < 2 || height < 2) {
        PyErr_SetString(PyExc_ValueError, "width and height must be >= 2");
        return NULL;
    }
    Py_buffer baseView, halfBaseView, halfEmbView;
    if (!qc_parse_u8_3d(baseObj, &baseView, width, height)) {
        return NULL;
    }
    int hw = width / 2, hh = height / 2;
    if (!qc_parse_u8_3d(halfBaseObj, &halfBaseView, hw, hh)) {
        PyBuffer_Release(&baseView);
        return NULL;
    }
    if (!qc_parse_u8_3d(halfEmbObj, &halfEmbView, hw, hh)) {
        PyBuffer_Release(&baseView);
        PyBuffer_Release(&halfBaseView);
        return NULL;
    }
    PyObject *out = PyBytes_FromStringAndSize(NULL, baseView.len);
    if (!out) {
        PyBuffer_Release(&baseView);
        PyBuffer_Release(&halfBaseView);
        PyBuffer_Release(&halfEmbView);
        return NULL;
    }
    QCBlindCoreComposeDownscaleRobust((const uint8_t *)baseView.buf,
                                      (const uint8_t *)halfBaseView.buf,
                                      (const uint8_t *)halfEmbView.buf,
                                      width, height, amplitude,
                                      (uint8_t *)PyBytes_AS_STRING(out));
    PyBuffer_Release(&baseView);
    PyBuffer_Release(&halfBaseView);
    PyBuffer_Release(&halfEmbView);
    return out;
}

static PyMethodDef qc_numeric_methods[] = {
    {"dct4_forward", qc_dct4_forward, METH_O, "Batch 4x4 forward DCT (float64 bytes in/out)."},
    {"dct4_inverse", qc_dct4_inverse, METH_O, "Batch 4x4 inverse DCT (float64 bytes in/out)."},
    {"singular_values4", qc_singular_values4, METH_O, "Batch 4x4 singular values (float64)."},
    {"svd4", qc_svd4, METH_O, "Batch 4x4 SVD -> (U, sigma, V) float64 bytes."},
    {"prepare_downscale_base", qc_prepare_downscale_base, METH_VARARGS, "Compress contrast for downscaleRobust."},
    {"half_box", qc_half_box, METH_VARARGS, "2x2 box half-size RGBA."},
    {"compose_downscale_robust", qc_compose_downscale_robust, METH_VARARGS, "Compose downscaleRobust RGBA."},
    {NULL, NULL, 0, NULL}
};

static struct PyModuleDef qc_numeric_module = {
    PyModuleDef_HEAD_INIT,
    "_numeric_c",
    "QcoreScanKit shared C numeric kernels (single source with Objective-C QCBlindNumericCore.h).",
    -1,
    qc_numeric_methods,
    NULL, NULL, NULL, NULL
};

PyMODINIT_FUNC PyInit__numeric_c(void) {
    qc_ensure_basis();
    return PyModule_Create(&qc_numeric_module);
}