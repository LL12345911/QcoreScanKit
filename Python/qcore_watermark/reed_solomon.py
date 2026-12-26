"""Reed-Solomon 字节纠错（GF(256)，本原多项式 0x11D），与 QCWatermarkReedSolomon.h 完全一致。

支持校验字节数 2..128（偶数），每个码字总长度不超过 255 字节。
"""

from __future__ import annotations

from typing import Optional

GF_ORDER = 255
MAX_PARITY_BYTES = 128

# 构造 GF(256) 指数/对数表（生成元 α = 2，本原多项式 0x11D）
_EXP = [0] * 512
_LOG = [0] * 256
_x = 1
for _i in range(255):
    _EXP[_i] = _x
    _LOG[_x] = _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    _EXP[_i] = _EXP[_i - 255]


def gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _EXP[_LOG[a] + _LOG[b]]


def gf_pow2(exponent: int) -> int:
    e = exponent % GF_ORDER
    if e < 0:
        e += GF_ORDER
    return _EXP[e]


def gf_inv(a: int) -> int:
    if a == 0:
        return 0
    return _EXP[GF_ORDER - _LOG[a]]


def build_generator(parity_length: int) -> list[int]:
    """构造生成多项式 ∏(x + α^i)（0..parity_length-1 次项）。"""
    gen = [0] * (parity_length + 1)
    gen[0] = 1
    degree = 0
    for i in range(parity_length):
        root = gf_pow2(i)
        nxt = [0] * (parity_length + 1)
        for j in range(degree + 1):
            nxt[j] ^= gen[j]
            nxt[j + 1] ^= gf_mul(gen[j], root)
        degree += 1
        gen = nxt
    return gen


def encode_block(data: bytes | bytearray | list[int], parity_length: int) -> bytes:
    """计算系统码校验字节（数据在前，校验在后）。"""
    data_length = len(data)
    if (parity_length == 0 or parity_length > MAX_PARITY_BYTES or parity_length > 255
            or data_length + parity_length > 255):
        return bytes(parity_length)
    generator = build_generator(parity_length)
    remainder = [0] * parity_length
    for byte in data:
        factor = byte ^ remainder[0]
        for j in range(parity_length - 1):
            remainder[j] = remainder[j + 1]
        remainder[parity_length - 1] = 0
        for j in range(parity_length):
            remainder[j] ^= gf_mul(factor, generator[j + 1])
    return bytes(remainder)


def _evaluate(codeword: list[int], x: int) -> int:
    value = 0
    for byte in codeword:
        value = gf_mul(value, x) ^ byte
    return value


def compute_syndromes(codeword: list[int], parity_length: int) -> list[int]:
    return [_evaluate(codeword, gf_pow2(i)) for i in range(parity_length)]


def decode_block(data: bytes | bytearray | list[int], parity: bytes | bytearray | list[int],
                 parity_length: Optional[int] = None) -> Optional[bytes]:
    """对 RS 码字纠错，成功返回修正后的数据字节；错误数超限返回 None。"""
    if parity_length is None:
        parity_length = len(parity)
    data_length = len(data)
    if (parity_length == 0 or parity_length > MAX_PARITY_BYTES or parity_length >= 255
            or data_length + parity_length > 255 or len(parity) < parity_length):
        return None
    codeword = list(data[:data_length]) + list(parity[:parity_length])
    syndromes = compute_syndromes(codeword, parity_length)
    if all(s == 0 for s in syndromes):
        return bytes(codeword[:data_length])

    # Berlekamp-Massey
    C = [0] * (MAX_PARITY_BYTES + 1)
    B = [0] * (MAX_PARITY_BYTES + 1)
    C[0] = 1
    B[0] = 1
    L = 0
    m = 1
    b = 1
    for n in range(parity_length):
        discrepancy = syndromes[n]
        for i in range(1, L + 1):
            discrepancy ^= gf_mul(C[i], syndromes[n - i])
        if discrepancy == 0:
            m += 1
            continue
        T = C.copy()
        coefficient = gf_mul(discrepancy, gf_inv(b))
        for i in range(0, parity_length + 1 - m):
            C[i + m] ^= gf_mul(coefficient, B[i])
        if 2 * L <= n:
            L = n + 1 - L
            B = T
            b = discrepancy
            m = 1
        else:
            m += 1
    if L <= 0 or 2 * L > parity_length or L > len(codeword):
        return None

    # Chien 搜索
    error_positions: list[int] = []
    error_locators: list[int] = []
    for p in range(len(codeword)):
        exponent = len(codeword) - 1 - p
        root = gf_pow2((GF_ORDER - (exponent % GF_ORDER)) % GF_ORDER)
        value = 0
        power = 1
        for i in range(L + 1):
            value ^= gf_mul(C[i], power)
            power = gf_mul(power, root)
        if value == 0:
            if len(error_positions) >= L:
                return None
            error_positions.append(p)
            error_locators.append(gf_pow2(exponent))
    if len(error_positions) != L:
        return None

    # 解范德蒙德线性方程组求错误幅值
    matrix = [[0] * (L + 1) for _ in range(L)]
    for i in range(L):
        for j in range(L):
            base = error_locators[j]
            power = 1
            for _k in range(i):
                power = gf_mul(power, base)
            matrix[i][j] = power
        matrix[i][L] = syndromes[i]
    for col in range(L):
        pivot = -1
        for row in range(col, L):
            if matrix[row][col] != 0:
                pivot = row
                break
        if pivot < 0:
            return None
        if pivot != col:
            matrix[col], matrix[pivot] = matrix[pivot], matrix[col]
        inverse = gf_inv(matrix[col][col])
        for c in range(col, L + 1):
            matrix[col][c] = gf_mul(matrix[col][c], inverse)
        for row in range(L):
            if row == col or matrix[row][col] == 0:
                continue
            factor = matrix[row][col]
            for c in range(col, L + 1):
                matrix[row][c] ^= gf_mul(factor, matrix[col][c])
    for j in range(L):
        codeword[error_positions[j]] ^= matrix[j][L]
    syndromes = compute_syndromes(codeword, parity_length)
    if any(s != 0 for s in syndromes):
        return None
    return bytes(codeword[:data_length])