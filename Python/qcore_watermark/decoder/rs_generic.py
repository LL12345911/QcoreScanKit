"""通用有限域 Reed-Solomon 解码器（供 Data Matrix / PDF417 / Aztec / MaxiCode 复用）。

相比 `rs.py` 的 QR 专用实现，这里把有限域表（GF(256) 不同本原多项式、GF(64)、
GF(929)、GF(2^wordsize)）参数化，并用“定位多项式 + Vandermonde 解幅度”的方式
同时支持指定擦除与未知错误。
"""

from __future__ import annotations

from typing import Optional, Sequence


class RSField:
    """一个有限域上的 RS 解码器。"""

    def __init__(self, exp: Sequence[int], log: Sequence[int], order: int):
        self.exp = list(exp)
        self.log = list(log)
        self.order = order  # q - 1，除 GF(929) 外通常为 255/63/1023/4095
        self.size = order + 1
        # 保证 exp 足够长以便免取模查表
        if len(self.exp) < order * 2 + 2:
            base = list(self.exp[:order])
            self.exp = base * 3

    def add(self, a: int, b: int) -> int:
        return a ^ b

    def sub(self, a: int, b: int) -> int:
        return a ^ b

    def mul(self, a: int, b: int) -> int:
        if a == 0 or b == 0:
            return 0
        return self.exp[(self.log[a] + self.log[b]) % self.order]

    def div(self, a: int, b: int) -> int:
        if b == 0:
            raise ZeroDivisionError("GF division by zero")
        if a == 0:
            return 0
        return self.exp[(self.log[a] - self.log[b]) % self.order]

    def inv(self, a: int) -> int:
        return self.div(1, a)

    def pow(self, a: int, e: int) -> int:
        if e == 0:
            return 1
        if a == 0:
            return 0
        return self.exp[(self.log[a] * e) % self.order]

    def poly_eval(self, coeffs: Sequence[int], x: int) -> int:
        """coeffs 按降幂排列：coeffs[0] * x^(n-1) + ..."""
        acc = 0
        for c in coeffs:
            acc = self.add(self.mul(acc, x), c)
        return acc

    def _syndromes(self, cw: Sequence[int], n_ec: int, first_root: int = 0) -> list[int]:
        # 生成多项式根为 alpha^(first_root + j)
        return [self.poly_eval(cw, self.exp[(first_root + j) % self.order]) for j in range(n_ec)]

    def _poly_mul(self, a: Sequence[int], b: Sequence[int], limit: Optional[int] = None) -> list[int]:
        out = [0] * (len(a) + len(b) - 1)
        for i, av in enumerate(a):
            if av == 0:
                continue
            for j, bv in enumerate(b):
                if bv:
                    out[i + j] = self.add(out[i + j], self.mul(av, bv))
        if limit is not None:
            out = out[:limit]
        return out

    def _berlekamp_massey(self, seq: Sequence[int]) -> list[int]:
        """返回错误定位多项式 C(x), C[0]=1, 低次在前。"""
        c = [1]
        b = [1]
        L = 0
        m = 1
        b_coef = 1
        for n in range(len(seq)):
            d = seq[n]
            for i in range(1, L + 1):
                if i < len(c) and c[i] and seq[n - i]:
                    d = self.add(d, self.mul(c[i], seq[n - i]))
            if d == 0:
                m += 1
                continue
            coef = self.div(d, b_coef)
            t = list(c)
            need = len(b) + m
            if len(c) < need:
                c += [0] * (need - len(c))
            for i, bv in enumerate(b):
                if bv:
                    c[i + m] = self.sub(c[i + m], self.mul(coef, bv))
            if 2 * L <= n:
                L = n + 1 - L
                b = t
                b_coef = d
                m = 1
            else:
                m += 1
        return c[:L + 1]

    def _solve_linear(self, mat: list[list[int]], rhs: list[int]) -> Optional[list[int]]:
        n = len(rhs)
        a = [row[:] + [rhs[i]] for i, row in enumerate(mat)]
        for col in range(n):
            pivot = -1
            for r in range(col, n):
                if a[r][col] != 0:
                    pivot = r
                    break
            if pivot < 0:
                return None
            a[col], a[pivot] = a[pivot], a[col]
            inv_p = self.inv(a[col][col])
            for c in range(col, n + 1):
                a[col][c] = self.mul(a[col][c], inv_p)
            for r in range(n):
                if r == col or a[r][col] == 0:
                    continue
                factor = a[r][col]
                for c in range(col, n + 1):
                    a[r][c] = self.sub(a[r][c], self.mul(factor, a[col][c]))
        return [a[i][n] for i in range(n)]

    def decode(self, codewords: Sequence[int], n_ec: int, erasures: Sequence[int] = (),
               first_root: int = 0) -> tuple[list[int], int]:
        """纠错并返回 (修正后的完整码字, 被修正的符号数)；失败抛出 ValueError。"""
        out = list(codewords)
        n = len(out)
        if n <= 0 or n_ec <= 0 or n_ec >= n:
            raise ValueError("invalid RS parameters")
        if n > self.order:
            raise ValueError("codeword too long for field")
        for v in out:
            if v < 0 or v >= self.size:
                raise ValueError("symbol out of field range")
        syn = self._syndromes(out, n_ec, first_root)
        if not any(syn):
            return out, 0
        erased: set[int] = set()
        for e in erasures:
            if e < 0 or e >= n:
                raise ValueError("erasure index out of range")
            erased.add(int(e))
        if len(erased) > n_ec:
            raise ValueError("too many erasures")
        # 擦除定位多项式 Γ(x)=∏(1 - X_e x)，X_e = α^(n-1-e)
        gamma = [1]
        for pos in sorted(erased):
            x = self.exp[(n - 1 - pos) % self.order]
            gamma = self._poly_mul(gamma, [1, x], n_ec + 1)
        t_poly = self._poly_mul(syn, gamma, n_ec)
        e_cnt = len(erased)
        forney = [t_poly[e_cnt + i] if e_cnt + i < len(t_poly) else 0
                  for i in range(n_ec - e_cnt)]
        c_poly = self._berlekamp_massey(forney) if any(forney) else [1]
        lam = self._poly_mul(gamma, c_poly, n_ec + 1)
        deg = len(lam) - 1
        if 2 * (deg - e_cnt) + e_cnt > n_ec:
            raise ValueError("uncorrectable RS error")
        # 在全部非擦除位置中搜索 Λ(X^-1)=0
        positions: list[int] = list(sorted(erased))
        unknown: list[int] = []
        for pos in range(n):
            if pos in erased:
                continue
            x_inv = self.exp[(-(n - 1 - pos)) % self.order]
            acc = 0
            xp = 1
            for coef in lam:
                if coef:
                    acc = self.add(acc, self.mul(coef, xp))
                xp = self.mul(xp, x_inv)
            if acc == 0:
                unknown.append(pos)
        positions.extend(unknown)
        if len(unknown) != deg - e_cnt and deg > e_cnt:
            # 可能包含重根/伪根
            if len(unknown) < deg - e_cnt:
                raise ValueError("cannot locate all RS errors")
        if len(positions) > n_ec:
            raise ValueError("too many located errors")
        m = len(positions)
        # 只用前 m 个 syndrome 解幅度
        mat = []
        rhs = []
        xs = [self.exp[(n - 1 - pos) % self.order] for pos in positions]
        for j in range(m):
            row = [self.pow(xs[k], (first_root + j) % self.order) for k in range(m)]
            mat.append(row)
            rhs.append(syn[j])
        mags = self._solve_linear(mat, rhs)
        if mags is None:
            raise ValueError("singular RS error magnitude system")
        changed = 0
        for pos, mag in zip(positions, mags):
            if mag:
                out[pos] = self.sub(out[pos], mag)
                changed += 1
        if any(self._syndromes(out, n_ec, first_root)):
            raise ValueError("RS post-correction syndrome check failed")
        return out, changed


# ---------------------------------------------------------------------------
# 常用域构造
# ---------------------------------------------------------------------------


def gf256_0x12d() -> RSField:
    """Data Matrix ECC200 使用的 GF(256)，本原多项式 0x12D。"""
    exp = [0] * 510
    log = [0] * 256
    p = 1
    for i in range(255):
        exp[i] = p
        log[p] = i
        p <<= 1
        if p & 0x100:
            p ^= 0x12D
    for i in range(255, 510):
        exp[i] = exp[i - 255]
    return RSField(exp, log, 255)


def gf64_0x43() -> RSField:
    """MaxiCode 使用的 GF(64)，生成多项式 x^6+x+1 (0x43)。"""
    exp = [0] * 130
    log = [0] * 64
    p = 1
    for i in range(63):
        exp[i] = p
        log[p] = i
        p <<= 1
        if p & 0x40:
            p ^= 0x43
    for i in range(63, 130):
        exp[i] = exp[i - 63]
    return RSField(exp, log, 63)


def gf929() -> RSField:
    """PDF417 使用的素数域 GF(929)，code length 不超过 928。"""
    exp = [1]
    for _ in range(928 * 2):
        exp.append((exp[-1] * 3) % 929)
    log = [0] * 929
    for i in range(928):
        log[exp[i]] = i
    # RSField 使用异或作为加法；GF(929) 需要模加，故用子类覆盖。
    return GF929(exp, log, 928)


class GF929(RSField):
    """GF(929) 为素数域，加法/减法为模 929 加减。"""

    def __init__(self, exp, log, order):
        super().__init__(exp, log, order)
        self.size = 929

    def add(self, a: int, b: int) -> int:
        return (a + b) % 929

    def sub(self, a: int, b: int) -> int:
        return (a - b) % 929


def gf2_power(wordsize: int, primitive: int) -> RSField:
    """Aztec 使用的 GF(2^wordsize)。"""
    order = (1 << wordsize) - 1
    exp = [0] * (order * 3)
    log = [0] * (order + 1)
    p = 1
    for i in range(order):
        exp[i] = p
        log[p] = i
        p <<= 1
        if p & (1 << wordsize):
            p ^= primitive
    for i in range(order, len(exp)):
        exp[i] = exp[i - order]
    return RSField(exp, log, order)


__all__ = ["RSField", "gf256_0x12d", "gf64_0x43", "gf929", "gf2_power"]