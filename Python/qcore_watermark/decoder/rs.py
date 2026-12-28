"""GF(256) Reed-Solomon 纠错解码（本原多项式 0x11D），对齐 iOS QCReedSolomon.h。

支持硬判决、指定位置擦除以及按置信度递增的软擦除重试。所有函数都返回
修正后的完整码字（数据 + 纠错）以及修正符号数，调用方再按分块布局取数据部分。
"""

from __future__ import annotations

from typing import Optional, Sequence

# GF(256) 表：生成元 2，本原多项式 0x11D
_EXP = [0] * 600
_LOG = [0] * 256
_x = 1
for _i in range(255):
    _EXP[_i] = _x
    _LOG[_x] = _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 600):
    _EXP[_i] = _EXP[_i - 255]


class RSError(Exception):
    """Reed-Solomon 内部错误。"""


def _mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _EXP[_LOG[a] + _LOG[b]]


def _div(a: int, b: int) -> int:
    if a == 0:
        return 0
    if b == 0:
        raise RSError("division by zero")
    return _EXP[(_LOG[a] - _LOG[b]) % 255]


def compute_syndromes(codewords: Sequence[int], n_ec: int) -> list[int]:
    """计算 R(alpha^j), j=0..n_ec-1；全零表示无错误。"""
    syn = [0] * n_ec
    for j in range(n_ec):
        s = 0
        for cw in codewords:
            if s != 0:
                s = _EXP[_LOG[s] + j]
            s ^= cw
        syn[j] = s
    return syn


def _poly_degree(p: Sequence[int], length: int) -> int:
    for i in range(length - 1, -1, -1):
        if p[i] != 0:
            return i
    return -1


def _mul_linear_in_place(p: list[int], cur_len: int, x_coef: int, max_len: int = 0) -> int:
    new_len = cur_len + 1
    if max_len > 0 and new_len > max_len:
        new_len = max_len
    if new_len > cur_len:
        if len(p) <= new_len - 1:
            p.extend([0] * (new_len - len(p)))
        p[new_len - 1] = 0
    for i in range(new_len - 1, 0, -1):
        prev = p[i - 1]
        if prev != 0:
            p[i] ^= _mul(prev, x_coef)
    return new_len


def _eval_poly_log(p: Sequence[int], deg: int, log_x: int) -> int:
    if deg < 0:
        return 0
    acc = p[deg]
    for i in range(deg - 1, -1, -1):
        if acc != 0:
            acc = _EXP[_LOG[acc] + log_x]
        acc ^= p[i]
    return acc


def _decode_with_syndromes(out: list[int], n: int, n_ec: int,
                           syndromes: Sequence[int], gamma: Sequence[int],
                           mod_syn: Sequence[int], erased: Sequence[bool],
                           erasures: Sequence[int], e: int) -> int:
    """在 out 上纠错；返回修正符号数。失败抛出 RSError。"""
    m_ec = n_ec - e
    if m_ec < 0:
        raise RSError("too many erasures")
    u = list(mod_syn[e:e + m_ec])
    c = [0] * 256
    b = [0] * 256
    c[0] = 1
    b[0] = 1
    c_len = 1
    b_len = 1
    L = 0
    m = 1
    b_coef = 1
    for k in range(m_ec):
        d = u[k]
        limit = min(L, c_len - 1)
        for i in range(1, limit + 1):
            if c[i] != 0 and u[k - i] != 0:
                d ^= _EXP[_LOG[c[i]] + _LOG[u[k - i]]]
        if d == 0:
            m += 1
            continue
        t = c[:c_len]
        t_len = c_len
        scale_log = _LOG[_div(d, b_coef)]
        need = b_len + m
        if need > c_len:
            for i in range(c_len, need):
                c[i] = 0
            c_len = need
        for i in range(b_len):
            if b[i] != 0:
                c[i + m] ^= _EXP[_LOG[b[i]] + scale_log]
        if 2 * L <= k:
            L = k + 1 - L
            b = t + [0] * (256 - len(t))
            b_len = t_len
            b_coef = d
            m = 1
        else:
            m += 1

    deg_err = _poly_degree(c, c_len)
    if deg_err != L or 2 * L > m_ec or c[0] == 0:
        raise RSError("uncorrectable error locator")

    pos_buf = list(erasures[:e])
    if L == 1:
        x_val = _div(c[1], c[0])
        pow_val = _LOG[x_val]
        idx = n - 1 - pow_val
        if idx < 0 or idx >= n or erased[idx]:
            raise RSError("invalid single error location")
        pos_buf.append(idx)
    elif L > 1:
        terms = [c[i] for i in range(L + 1)]
        unknown_found = 0
        for idx in range(n - 1, -1, -1):
            if not erased[idx]:
                xor_sum = 0
                for ti in terms:
                    xor_sum ^= ti
                if xor_sum == 0:
                    pos_buf.append(idx)
                    unknown_found += 1
                    if unknown_found == L:
                        break
            if idx > 0:
                for i in range(1, L + 1):
                    ti = terms[i]
                    if ti != 0:
                        terms[i] = _EXP[_LOG[ti] + (255 - i)]
        if unknown_found != L:
            raise RSError("cannot locate errors")

    deg_lambda = e + L
    if deg_lambda == 0:
        return 0

    lam = [0] * 256
    for i in range(e + 1):
        gi = gamma[i]
        if gi == 0:
            continue
        g_log = _LOG[gi]
        for j in range(L + 1):
            cj = c[j]
            if cj != 0:
                lam[i + j] ^= _EXP[g_log + _LOG[cj]]

    omega = [0] * 256
    for i in range(n_ec):
        si = syndromes[i]
        if si == 0:
            continue
        s_log = _LOG[si]
        max_j = min(deg_lambda, n_ec - 1 - i)
        for j in range(max_j + 1):
            lj = lam[j]
            if lj != 0:
                omega[i + j] ^= _EXP[s_log + _LOG[lj]]
    deg_omega = _poly_degree(omega, n_ec)

    lam_deriv = [0] * 256
    for i in range(1, deg_lambda + 1, 2):
        lam_deriv[i - 1] = lam[i]
    deg_lam_deriv = _poly_degree(lam_deriv, deg_lambda)

    num_errors = 0
    for idx in pos_buf:
        pow_val = n - 1 - idx
        x_val = _EXP[pow_val]
        log_x_inv = (255 - pow_val) % 255
        denom = _eval_poly_log(lam_deriv, deg_lam_deriv, log_x_inv)
        if denom == 0:
            raise RSError("forney denominator zero")
        num = _eval_poly_log(omega, deg_omega, log_x_inv)
        if num != 0:
            err_mag = _mul(x_val, _div(num, denom))
            if err_mag != 0:
                out[idx] ^= err_mag
                num_errors += 1

    if any(compute_syndromes(out[:n], n_ec)):
        raise RSError("post-correction syndrome check failed")
    return num_errors


def decode_rs(codewords: Sequence[int], num_ec: int,
              erasures: Optional[Sequence[int]] = None) -> tuple[list[int], int]:
    """硬判决/指定擦除解码，返回 (修正后的完整码字列表, 修正符号数)。

    失败抛出 RSError。
    """
    n = len(codewords)
    if n == 0 or n > 255 or num_ec <= 0 or num_ec >= n:
        raise RSError("invalid parameters")
    erased = [False] * n
    unique: list[int] = []
    for idx in erasures or []:
        if idx < 0 or idx >= n:
            raise RSError("erasure out of range")
        if not erased[idx]:
            erased[idx] = True
            unique.append(idx)
    e = len(unique)
    if e > num_ec:
        raise RSError("too many erasures")

    out = list(codewords[:n])
    syn = compute_syndromes(out, num_ec)
    if not any(syn):
        return out, 0

    gamma = [0] * 256
    gamma[0] = 1
    gamma_len = 1
    mod_syn = list(syn) + [0] * (256 - num_ec)
    for idx in unique:
        x_val = _EXP[n - 1 - idx]
        gamma_len = _mul_linear_in_place(gamma, gamma_len, x_val, 0)
        _mul_linear_in_place(mod_syn, num_ec, x_val, num_ec)
    n_err = _decode_with_syndromes(out, n, num_ec, syn, gamma, mod_syn, erased, unique, e)
    return out, n_err


def decode_rs_soft(codewords: Sequence[int], confidences: Optional[Sequence[int]],
                   num_ec: int, out_errors: bool = False) -> tuple[list[int], int]:
    """硬判决失败后按置信度由低到高递增擦除重试，对齐 QCDecodeRSSoftBuf。

    返回 (修正后的完整码字列表, 修正符号数)；失败抛出 RSError。
    """
    n = len(codewords)
    if n == 0 or n > 255 or num_ec <= 0 or num_ec >= n:
        raise RSError("invalid parameters")
    syn = compute_syndromes(codewords, num_ec)
    if not any(syn):
        return list(codewords[:n]), 0

    out = list(codewords[:n])
    gamma = [0] * 256
    gamma[0] = 1
    mod_syn = list(syn) + [0] * (256 - num_ec)
    erased = [False] * n
    try:
        n_err = _decode_with_syndromes(out, n, num_ec, syn, gamma, mod_syn, erased, [], 0)
        return out, n_err
    except RSError:
        pass

    if confidences is None:
        raise RSError("soft decode requires confidences")
    conf = [int(confidences[i]) for i in range(n)]
    if min(conf) == max(conf):
        raise RSError("all confidences equal")

    idx_buf = list(range(n))
    # 按置信度升序，置信度相同保持原始索引升序
    idx_buf.sort(key=lambda idx: (conf[idx], idx))
    max_soft = (num_ec * 3) // 4 if num_ec >= 12 else num_ec // 2
    max_soft = max(1, min(max_soft, n - 1))
    gamma_len = 1
    for e in range(1, max_soft + 1):
        idx_a = idx_buf[e - 1]
        erased[idx_a] = True
        x_a = _EXP[n - 1 - idx_a]
        gamma_len = _mul_linear_in_place(gamma, gamma_len, x_a, 0)
        _mul_linear_in_place(mod_syn, num_ec, x_a, num_ec)
        trial = list(codewords[:n])
        try:
            n_err = _decode_with_syndromes(trial, n, num_ec, syn, gamma, mod_syn,
                                           erased, idx_buf, e)
            return trial, n_err
        except RSError:
            continue
    raise RSError("soft decode failed")
