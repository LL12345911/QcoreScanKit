"""一维码 / 二维码矩阵 / 堆叠码生成算法（Python 移植版）。

- EAN-13、UPC-A、Code128、Code39、ITF、Codabar：移植自 iOS `QC1DEncode.m`。
- Data Matrix(ECC200)：移植自 iOS `QC2DEncode.h`（ASCII / 数字对 / ECI 26）。
- MaxiCode：移植自 iOS `QCMaxiCode.m`（Mode 2/3/4/5、字符集 A-E、GF(64) RS、六边形渲染）。
- PDF417 / Aztec：iOS 端由系统 CoreImage 提供，Python 端内置纯 Python 实现
  （vendor/pdf417gen、vendor/aztec_code_generator，均为 MIT 许可，见各自 LICENSE）。
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from typing import List, Optional, Sequence, Tuple

from PIL import Image, ImageDraw

from .maxicode_tables import (
    MAXICODE_CODEWORDS,
    MAXICODE_GRID,
    MAXICODE_HEIGHT,
    MAXICODE_MAX_PAYLOAD,
    MAXICODE_ORIENTATION_DARK,
    MAXICODE_WIDTH,
)

# ---------------------------------------------------------------------------
# 通用选项
# ---------------------------------------------------------------------------

@dataclass
class LinearBarcodeOptions:
    """一维码渲染选项，对应 iOS QC1DGenerateOptions。"""

    module_width: int = 3
    height: int = 100
    quiet_zone: int = 10
    pixel_size: int = 0  # >0 时限制最长边


@dataclass
class MatrixBarcodeOptions:
    """二维码 / 堆叠码渲染选项，对应 iOS QC2DGenerateOptions。"""

    pixel_size: int = 480
    quiet_zone: int = 4
    columns: int = 6       # PDF417 数据列数（1..30）
    rows: int = 0          # PDF417 行数（0 自动）
    security_level: int = 2
    compact: bool = False  # Aztec 是否使用 compact 模式
    ec_percent: int = 23   # Aztec 纠错百分比
    maxicode_mode: int = 4
    maxicode_scale: int = 8
    maxicode_quiet_zone: int = 2
    postal_code: str = ""
    country_code: int = 0
    service_class: int = 0


# ---------------------------------------------------------------------------
# 一维码
# ---------------------------------------------------------------------------

_EAN_L = [
    "0001101", "0011001", "0010011", "0111101", "0100011",
    "0110001", "0101111", "0111011", "0110111", "0001011",
]
_EAN_G = [
    "0100111", "0110011", "0011011", "0100001", "0011101",
    "0111001", "0000101", "0010001", "0001001", "0010111",
]
_EAN_R = [
    "1110010", "1100110", "1101100", "1000010", "1011100",
    "1001110", "1010000", "1000100", "1001000", "1110100",
]
_EAN_FIRST = ["LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG",
              "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL"]


def _ean13_segments(text: str) -> List[int]:
    if len(text) == 12:
        total = sum(int(ch) * (1 if i % 2 == 0 else 3) for i, ch in enumerate(text))
        text += str((10 - total % 10) % 10)
    if len(text) != 13 or not text.isdigit():
        raise ValueError("EAN-13 需要 12 位数字（自动补校验位）或 13 位数字")
    expected = (10 - sum(int(ch) * (1 if i % 2 == 0 else 3) for i, ch in enumerate(text[:12])) % 10) % 10
    if int(text[12]) != expected:
        raise ValueError("EAN-13 校验位错误")
    bits = "101"
    for i, digit in enumerate(text[1:7]):
        bits += (_EAN_L if _EAN_FIRST[int(text[0])][i] == "L" else _EAN_G)[int(digit)]
    bits += "01010"
    for digit in text[7:]:
        bits += _EAN_R[int(digit)]
    bits += "101"
    return [1 if c == "1" else 0 for c in bits]


def _upca_segments(text: str) -> List[int]:
    if len(text) == 11:
        total = sum(int(ch) * (3 if i % 2 == 0 else 1) for i, ch in enumerate(text))
        text += str((10 - total % 10) % 10)
    if len(text) != 12 or not text.isdigit():
        raise ValueError("UPC-A 需要 11 位数字（自动补校验位）或 12 位数字")
    expected = (10 - sum(int(ch) * (3 if i % 2 == 0 else 1) for i, ch in enumerate(text[:11])) % 10) % 10
    if int(text[11]) != expected:
        raise ValueError("UPC-A 校验位错误")
    bits = "101"
    for digit in text[:6]:
        bits += _EAN_L[int(digit)]
    bits += "01010"
    for digit in text[6:]:
        bits += _EAN_R[int(digit)]
    bits += "101"
    return [1 if c == "1" else 0 for c in bits]


_CODE39_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%"
_CODE39_PATTERNS = [
    "101001101101", "110100101011", "101100101011", "110110010101", "101001101011",
    "110100110101", "101100110101", "101001011011", "110100101101", "101100101101",
    "110101001011", "101101001011", "110110100101", "101011001011", "110101100101",
    "101101100101", "101010011011", "110101001101", "101101001101", "101011001101",
    "110101010011", "101101010011", "110110101001", "101011010011", "110101101001",
    "101101101001", "101010110011", "110101011001", "101101011001", "101011011001",
    "110010101011", "100110101011", "110011010101", "100101101011", "110010110101",
    "100110110101", "100101011011", "110010101101", "100110101101", "100100100101",
    "100100101001", "100101001001", "101001001001", "100101101101",
]


def _code39_segments(text: str) -> List[int]:
    value = text.upper()
    if any(ch not in _CODE39_ALPHABET for ch in value):
        raise ValueError("Code39 仅支持数字、大写字母和 - . 空格 $ / + %")
    bits = "1001011011010"  # 起始符 * + 窄空白
    for ch in value:
        bits += _CODE39_PATTERNS[_CODE39_ALPHABET.index(ch)] + "0"
    bits += _CODE39_PATTERNS[43]  # 终止符 *
    return [1 if c == "1" else 0 for c in bits]


_ITF_PATTERNS = [0x06, 0x11, 0x09, 0x18, 0x05, 0x14, 0x0C, 0x03, 0x12, 0x0A]

_CODABAR_CHARS = "0123456789-$:/.+ABCD"
_CODABAR_ENCODINGS = [0x03, 0x06, 0x09, 0x60, 0x12, 0x42, 0x21, 0x24, 0x30, 0x48,
                      0x0C, 0x18, 0x45, 0x51, 0x54, 0x15, 0x1A, 0x29, 0x0B, 0x0E]

_CODE128_PATTERNS = [
    "212222", "222122", "222221", "121223", "121322", "131222", "122213", "122312", "132212", "221213",
    "221312", "231212", "112232", "122132", "122231", "113222", "123122", "123221", "223211", "221132",
    "221231", "213212", "223112", "312131", "311222", "321122", "321221", "312212", "322112", "322211",
    "212123", "212321", "232121", "111323", "131123", "131321", "112313", "132113", "132311", "211313",
    "231113", "231311", "112133", "112331", "132131", "113123", "113321", "133121", "313121", "211331",
    "231131", "213113", "213311", "213131", "311123", "311321", "331121", "312113", "312311", "332111",
    "314111", "221411", "431111", "111224", "111422", "121124", "121421", "141122", "141221", "112214",
    "112412", "122114", "122411", "142112", "142211", "241211", "221114", "413111", "241112", "134111",
    "111242", "121142", "121241", "114212", "124112", "124211", "411212", "421112", "421211", "212141",
    "214121", "412121", "111143", "111341", "131141", "114113", "114311", "411113", "411311", "113141",
    "114131", "311141", "411131", "211412", "211214", "211232", "2331112",
]


def _append_runs(out: List[int], widths: Sequence[int], black: bool) -> bool:
    """按宽窄序列追加条空位，返回下一个起始颜色（black 取反）。"""
    for w in widths:
        out.extend([1 if black else 0] * int(w))
        black = not black
    return black


def _itf_segments(text: str) -> List[int]:
    if not text.isdigit() or not (4 <= len(text) <= 120):
        raise ValueError("ITF 生成失败：文本必须为 4 到 120 位数字。")
    if len(text) == 13:
        total = sum(int(ch) * (3 if i % 2 == 0 else 1) for i, ch in enumerate(text))
        text += str((10 - total % 10) % 10)
    elif len(text) == 14:
        expected = (10 - sum(int(ch) * (3 if i % 2 == 0 else 1) for i, ch in enumerate(text[:13])) % 10) % 10
        if int(text[13]) != expected:
            raise ValueError("ITF 生成失败：14 位 ITF-14 校验位不正确。")
    elif len(text) % 2 != 0:
        raise ValueError("ITF 生成失败：通用 ITF 文本必须为偶数位数字。")
    out: List[int] = []
    black = True
    black = _append_runs(out, [1, 1, 1, 1], black)
    for i in range(0, len(text), 2):
        first = _ITF_PATTERNS[int(text[i])]
        second = _ITF_PATTERNS[int(text[i + 1])]
        for j in range(5):
            bar = 3 if ((first >> (4 - j)) & 1) else 1
            space = 3 if ((second >> (4 - j)) & 1) else 1
            black = _append_runs(out, [bar, space], black)
    _append_runs(out, [3, 1, 1], black)
    return out


def _codabar_segments(text: str) -> List[int]:
    if not text:
        raise ValueError("Codabar 生成失败：文本不能为空。")
    value = text.upper()
    start = stop = "A"
    work = value
    if len(value) >= 2:
        first = value[0]
        last = value[-1]
        first_guard = first in "ABCD"
        last_guard = last in "ABCD"
        if first_guard or last_guard:
            if not (first_guard and last_guard) or len(value) < 3:
                raise ValueError("Codabar 生成失败：起止符必须成对出现且中间包含数据。")
            start, stop = first, last
            work = value[1:-1]
    if not (1 <= len(work) <= 120):
        raise ValueError("Codabar 生成失败：数据长度必须为 1 到 120 个字符。")
    full = start + work + stop
    if len(full) > 3 and any(ch in "ABCD" for ch in full[1:-1]):
        raise ValueError("Codabar 生成失败：数据中间不能包含 A-D 起止符。")
    out: List[int] = []
    black = True
    total = len(full)
    for n, ch in enumerate(full):
        idx = _CODABAR_CHARS.find(ch)
        if idx < 0:
            raise ValueError("Codabar 生成失败：仅支持 0-9-$:/.+ 数据字符与 A-D 起止符。")
        mask = _CODABAR_ENCODINGS[idx]
        widths = [3 if ((mask >> (6 - i)) & 1) else 1 for i in range(7)]
        black = _append_runs(out, widths, black)
        if n + 1 < total:
            black = _append_runs(out, [1], False)
    return out


def _code128_segments(text: str) -> List[int]:
    """与 iOS QC1DEncodeCode128 一致：Start B + 数据 + 校验 + Stop。"""
    if not text or len(text) > 160:
        raise ValueError("Code 128 生成失败：文本长度需为 1..160。")
    if any(ord(ch) < 0x20 or ord(ch) > 0x7E for ch in text):
        raise ValueError("Code 128 生成失败：仅支持 ASCII 0x20..0x7E 可打印字符。")
    out: List[int] = []
    black = True
    black = _append_runs(out, [int(c) for c in _CODE128_PATTERNS[104]], black)
    checksum = 104
    for i, ch in enumerate(text):
        value = ord(ch) - 32
        checksum = (checksum + value * (i + 1)) % 103
        black = _append_runs(out, [int(c) for c in _CODE128_PATTERNS[value]], black)
    black = _append_runs(out, [int(c) for c in _CODE128_PATTERNS[checksum]], black)
    _append_runs(out, [int(c) for c in _CODE128_PATTERNS[106]], black)
    return out


def encode_linear(kind: str, text: str) -> List[int]:
    """返回 0/1 条空序列（1=黑）。"""
    key = kind.lower()
    if key == "ean13":
        return _ean13_segments(text)
    if key == "upca":
        return _upca_segments(text)
    if key == "code39":
        return _code39_segments(text)
    if key == "itf":
        return _itf_segments(text)
    if key == "codabar":
        return _codabar_segments(text)
    if key == "code128":
        return _code128_segments(text)
    raise ValueError(f"不支持的一维码类型：{kind}")


def render_linear_barcode(bits: Sequence[int], opts: Optional[LinearBarcodeOptions] = None) -> Image.Image:
    opts = opts or LinearBarcodeOptions()
    mw = max(1, opts.module_width)
    quiet = max(0, opts.quiet_zone)
    height = max(20, opts.height)
    full_bits = [0] * quiet + list(bits) + [0] * quiet
    width = max(mw * 2 + 1, len(full_bits) * mw)
    img = Image.new("L", (width, height), 255)
    draw = ImageDraw.Draw(img)
    for i, bit in enumerate(full_bits):
        if bit:
            x0 = i * mw
            draw.rectangle([x0, 0, x0 + mw - 1, height - 1], fill=0)
    if opts.pixel_size and max(img.size) > opts.pixel_size:
        ratio = opts.pixel_size / max(img.size)
        img = img.resize((max(1, int(img.width * ratio)), max(1, int(img.height * ratio))), Image.Resampling.NEAREST)
    return img.convert("RGB")


# ---------------------------------------------------------------------------
# Data Matrix (ECC200)
# ---------------------------------------------------------------------------

_DM_SYMBOLS = [
    # size, region, regH, regV, dataCW, eccCW, blocks
    (10, 8, 1, 1, 3, 5, 1), (12, 10, 1, 1, 5, 7, 1), (14, 12, 1, 1, 8, 10, 1),
    (16, 14, 1, 1, 12, 12, 1), (18, 16, 1, 1, 18, 14, 1), (20, 18, 1, 1, 22, 18, 1),
    (22, 20, 1, 1, 30, 20, 1), (24, 22, 1, 1, 36, 24, 1), (26, 24, 1, 1, 44, 28, 1),
    (32, 14, 2, 2, 62, 36, 1), (36, 16, 2, 2, 86, 42, 1), (40, 18, 2, 2, 114, 48, 1),
    (44, 20, 2, 2, 144, 56, 1), (48, 22, 2, 2, 174, 68, 1), (52, 24, 2, 2, 204, 84, 2),
    (64, 14, 4, 4, 280, 112, 2), (72, 16, 4, 4, 368, 144, 4), (80, 18, 4, 4, 456, 192, 4),
    (88, 20, 4, 4, 576, 224, 4), (96, 22, 4, 4, 696, 272, 4), (104, 24, 4, 4, 816, 336, 6),
    (120, 18, 6, 6, 1050, 408, 6), (132, 20, 6, 6, 1304, 496, 8), (144, 22, 6, 6, 1558, 620, 10),
]

_DM_GF_EXP = [0] * 512
_DM_GF_LOG = [0] * 256
_p = 1
for _i in range(255):
    _DM_GF_EXP[_i] = _p
    _DM_GF_LOG[_p] = _i
    _p <<= 1
    if _p & 0x100:
        _p ^= 0x12D
for _i in range(255, 512):
    _DM_GF_EXP[_i] = _DM_GF_EXP[_i - 255]


def _dm_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _DM_GF_EXP[_DM_GF_LOG[a] + _DM_GF_LOG[b]]


def _dm_rs(data: Sequence[int], n_ec: int) -> List[int]:
    gen = [1]
    for k in range(1, n_ec + 1):
        root = _DM_GF_EXP[k]
        nxt = [0] * (len(gen) + 1)
        for j, g in enumerate(gen):
            nxt[j] ^= g
            nxt[j + 1] ^= _dm_mul(g, root)
        gen = nxt
    rem = [0] * n_ec
    for value in data:
        factor = value ^ rem[0]
        if n_ec > 1:
            rem = rem[1:] + [0]
        if factor:
            for j in range(n_ec):
                rem[j] ^= _dm_mul(gen[j + 1], factor)
    return rem


def _dm_encode_raw_codewords(text: str) -> List[int]:
    """移植 iOS QC2DDMEncodeDataCodewords：ASCII / 数字对 / ECI 26 + UTF-8 字节。"""
    data = text.encode("utf-8")
    if not data:
        raise ValueError("Data Matrix 内容不能为空")
    out: List[int] = []
    has_non_ascii = any(b > 127 for b in data)
    if has_non_ascii:
        out += [241, 27]
    i = 0
    while i < len(data):
        value = data[i]
        if 48 <= value <= 57 and i + 1 < len(data) and 48 <= data[i + 1] <= 57:
            out.append(130 + (value - 48) * 10 + (data[i + 1] - 48))
            i += 2
        elif value <= 127:
            out.append(value + 1)
            i += 1
        else:
            out += [235, value - 127]
            i += 1
    return out


def _dm_pad_data_codewords(out: List[int], capacity: int) -> List[int]:
    """移植 iOS 填充规则：首个填充固定 129，后续按 253-state 伪随机。"""
    words = list(out)
    if len(words) > capacity:
        raise ValueError("Data Matrix 内容过长")
    if len(words) < capacity:
        words.append(129)
        while len(words) < capacity:
            pseudo = ((149 * (len(words) + 1)) % 253) + 1
            value = 129 + pseudo
            if value > 254:
                value -= 254
            words.append(value)
    return words


def _dm_place_bits(nrow: int, ncol: int, codewords: Sequence[int]) -> List[List[int]]:
    """严格移植 iOS QC2DDMPlace：返回 0/1 数据区矩阵。"""
    bits = [[-1] * ncol for _ in range(nrow)]
    total = len(codewords)

    def has_bit(col: int, row: int) -> bool:
        if col < 0 or row < 0 or col >= ncol or row >= nrow:
            return True
        return bits[row][col] >= 0

    def module(row: int, col: int, pos: int, bit: int) -> None:
        if pos < 0 or pos >= total:
            return
        if row < 0:
            row += nrow
            col += 4 - ((nrow + 4) % 8)
        if col < 0:
            col += ncol
            row += 4 - ((ncol + 4) % 8)
        if row < 0 or row >= nrow or col < 0 or col >= ncol:
            return
        bits[row][col] = 1 if (codewords[pos] & (1 << (8 - bit))) != 0 else 0

    def utah(row: int, col: int, pos: int) -> None:
        module(row - 2, col - 2, pos, 1)
        module(row - 2, col - 1, pos, 2)
        module(row - 1, col - 2, pos, 3)
        module(row - 1, col - 1, pos, 4)
        module(row - 1, col, pos, 5)
        module(row, col - 2, pos, 6)
        module(row, col - 1, pos, 7)
        module(row, col, pos, 8)

    def corner1(pos):
        module(nrow - 1, 0, pos, 1); module(nrow - 1, 1, pos, 2); module(nrow - 1, 2, pos, 3)
        module(0, ncol - 2, pos, 4); module(0, ncol - 1, pos, 5)
        module(1, ncol - 1, pos, 6); module(2, ncol - 1, pos, 7); module(3, ncol - 1, pos, 8)

    def corner2(pos):
        module(nrow - 3, 0, pos, 1); module(nrow - 2, 0, pos, 2); module(nrow - 1, 0, pos, 3)
        module(0, ncol - 4, pos, 4); module(0, ncol - 3, pos, 5); module(0, ncol - 2, pos, 6)
        module(0, ncol - 1, pos, 7); module(1, ncol - 1, pos, 8)

    def corner3(pos):
        module(nrow - 3, 0, pos, 1); module(nrow - 2, 0, pos, 2); module(nrow - 1, 0, pos, 3)
        module(0, ncol - 2, pos, 4); module(0, ncol - 1, pos, 5)
        module(1, ncol - 1, pos, 6); module(2, ncol - 1, pos, 7); module(3, ncol - 1, pos, 8)

    def corner4(pos):
        module(nrow - 1, 0, pos, 1); module(nrow - 1, ncol - 1, pos, 2)
        module(0, ncol - 3, pos, 3); module(0, ncol - 2, pos, 4); module(0, ncol - 1, pos, 5)
        module(1, ncol - 3, pos, 6); module(1, ncol - 2, pos, 7); module(1, ncol - 1, pos, 8)

    pos = 0
    row, col = 4, 0
    while True:
        if row == nrow and col == 0:
            corner1(pos); pos += 1
        if row == nrow - 2 and col == 0 and (ncol % 4) != 0:
            corner2(pos); pos += 1
        if row == nrow - 2 and col == 0 and (ncol % 8) == 4:
            corner3(pos); pos += 1
        if row == nrow + 4 and col == 2 and (ncol % 8) == 0:
            corner4(pos); pos += 1
        while True:
            if row < nrow and col >= 0 and not has_bit(col, row):
                utah(row, col, pos); pos += 1
            row -= 2
            col += 2
            if not (row >= 0 and col < ncol):
                break
        row += 1
        col += 3
        while True:
            if row >= 0 and col < ncol and not has_bit(col, row):
                utah(row, col, pos); pos += 1
            row += 2
            col -= 2
            if not (row < nrow and col >= 0):
                break
        row += 3
        col += 1
        if not (row < nrow or col < ncol):
            break
    if not has_bit(ncol - 1, nrow - 1):
        bits[nrow - 1][ncol - 1] = 1
        bits[nrow - 2][ncol - 2] = 1
    return [[1 if v == 1 else 0 for v in r] for r in bits]


def _dm_symbol_for(data_count: int):
    for sym in _DM_SYMBOLS:
        if sym[4] >= data_count:
            return sym
    raise ValueError("Data Matrix 内容过长")


def encode_datamatrix_matrix(text: str) -> List[List[int]]:
    if not text:
        raise ValueError("Data Matrix 内容不能为空")
    raw_len = len(text.encode("utf-8"))
    if raw_len > 408:
        raise ValueError("Data Matrix 内容过长")
    raw_words = _dm_encode_raw_codewords(text)
    symbol = _dm_symbol_for(len(raw_words))
    size, region, reg_h, reg_v, data_cap, ecc_cap, blocks = symbol
    data_words = _dm_pad_data_codewords(raw_words, data_cap)
    if blocks == 1:
        all_cw = data_words + _dm_rs(data_words, ecc_cap)
    else:
        # ECC200 多块符号：数据码字在放置流中已按块交错，计算每块纠错时需按 blocks 步长取块；
        # 数据区保持原顺序，纠错码字再按块交错追加（移植自 iOS QC2DDMCreateImage）。
        per_ecc = ecc_cap // blocks
        ecc_blocks = [_dm_rs(data_words[b::blocks], per_ecc) for b in range(blocks)]
        all_cw = list(data_words)
        for i in range(per_ecc):
            for b in range(blocks):
                all_cw.append(ecc_blocks[b][i])
    data_rows = reg_h * region
    data_cols = reg_v * region
    placement = _dm_place_bits(data_rows, data_cols, all_cw)
    matrix = [[0] * size for _ in range(size)]
    my = 0
    for y in range(data_rows):
        if y % region == 0:
            for x in range(size):
                matrix[my][x] = 1 if x % 2 == 0 else 0
            my += 1
        mx = 0
        for x in range(data_cols):
            if x % region == 0:
                matrix[my][mx] = 1
                mx += 1
            matrix[my][mx] = placement[y][x]
            mx += 1
            if (x + 1) % region == 0:
                matrix[my][mx] = 1 if y % 2 == 0 else 0
                mx += 1
        my += 1
        if (y + 1) % region == 0:
            for x in range(size):
                matrix[my][x] = 1
            my += 1
    return matrix


# ---------------------------------------------------------------------------
# MaxiCode（严格移植 iOS QCMaxiCode.m）
# ---------------------------------------------------------------------------

_MC_GF_EXP = [0] * 126
_MC_GF_LOG = [0] * 64
_v = 1
for _i in range(63):
    _MC_GF_EXP[_i] = _v
    _MC_GF_LOG[_v] = _i
    _v <<= 1
    if _v >= 64:
        _v ^= 0x43
for _i in range(63, 126):
    _MC_GF_EXP[_i] = _MC_GF_EXP[_i - 63]


def _mc_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _MC_GF_EXP[_MC_GF_LOG[a] + _MC_GF_LOG[b]]


def _mc_exp(power: int) -> int:
    return _MC_GF_EXP[power % 63]


def _mc_rs(data: Sequence[int], ecc_len: int) -> List[int]:
    gen = [0] * (ecc_len + 1)
    gen[0] = 1
    gen_len = 1
    for k in range(ecc_len):
        root = _mc_exp(1 + k)
        nxt = [0] * (ecc_len + 1)
        for i in range(gen_len):
            nxt[i] ^= gen[i]
            nxt[i + 1] ^= _mc_mul(gen[i], root)
        gen = nxt
        gen_len += 1
    work = list(data) + [0] * ecc_len
    for i in range(len(data)):
        coefficient = work[i]
        if coefficient == 0:
            continue
        for j in range(1, ecc_len + 1):
            work[i + j] ^= _mc_mul(gen[j], coefficient)
    return [x & 0x3F for x in work[len(data):len(data) + ecc_len]]


def _mc_set_a(cp: int) -> int:
    if cp in (28, 29, 30):
        return cp
    if cp == 32:
        return 32
    if 34 <= cp <= 58:
        return cp
    if 48 <= cp <= 57:
        return cp
    if 65 <= cp <= 90:
        return cp - 64
    return -1


_MC_SET_B_SPECIAL = {
    32: 47, 33: 53, 44: 48, 46: 49, 47: 50, 58: 51, 59: 37, 60: 38, 61: 39,
    62: 40, 63: 41, 64: 52, 91: 42, 92: 43, 93: 44, 94: 45, 95: 46, 123: 32,
    124: 54, 125: 34, 126: 35, 127: 36,
}


def _mc_set_b(cp: int) -> int:
    if cp == 96:
        return 0
    if 97 <= cp <= 122:
        return cp - 96
    if cp in (28, 29, 30):
        return cp
    return _MC_SET_B_SPECIAL.get(cp, -1)


def _mc_set_c(cp: int) -> int:
    if 192 <= cp <= 218:
        return cp - 192
    if 219 <= cp <= 223:
        return cp - 187
    if 128 <= cp <= 137:
        return cp - 80
    return {170: 37, 172: 38, 177: 39, 178: 40, 179: 41, 181: 42, 185: 43,
            186: 44, 188: 45, 189: 46, 190: 47}.get(cp, -1)


def _mc_set_d(cp: int) -> int:
    if 224 <= cp <= 250:
        return cp - 224
    if 251 <= cp <= 255:
        return cp - 219
    if 138 <= cp <= 148:
        return cp - 91
    return {161: 37, 168: 38, 171: 39, 175: 40, 176: 41, 180: 42, 183: 43,
            184: 44, 187: 45, 191: 46}.get(cp, -1)


def _mc_set_e(cp: int) -> int:
    if 0 <= cp <= 26:
        return cp
    if cp == 27:
        return 30
    if 28 <= cp <= 30:
        return cp + 4
    if cp == 31:
        return 35
    if cp == 32:
        return 59
    if 149 <= cp <= 158:
        return cp - 101
    return {159: 36, 160: 37, 162: 38, 163: 39, 164: 40, 165: 41, 166: 42,
            167: 43, 169: 44, 173: 45, 174: 46, 182: 47}.get(cp, -1)


def _mc_extended(cp: int) -> Tuple[int, int]:
    for set_id, fn in ((60, _mc_set_c), (61, _mc_set_d), (62, _mc_set_e)):
        v = fn(cp)
        if v >= 0:
            return set_id, v
    raise ValueError(f"MaxiCode 生成失败：字符 U+{cp:04X} 不可编码。")


def _mc_encode_text(text: str, capacity: int) -> List[int]:
    raw = text.encode("latin-1")  # 不可 latin-1 时抛 UnicodeEncodeError
    words: List[int] = []

    def append(v: int) -> None:
        if len(words) >= capacity:
            raise ValueError("MaxiCode 生成失败：文本超出容量。")
        words.append(v & 0x3F)

    current = 0  # 0=A, 1=B
    for cp in raw:
        a = _mc_set_a(cp)
        b = _mc_set_b(cp)
        if current == 0:
            if a >= 0:
                append(a)
            elif b >= 0:
                append(63); append(b)
                current = 1
            else:
                s, v = _mc_extended(cp)
                append(s); append(v)
        else:
            if b >= 0:
                append(b)
            elif a >= 0:
                append(63); append(a)
                current = 0
            else:
                s, v = _mc_extended(cp)
                append(s); append(v)
    return words


def _mc_mode2_primary(postal: str, country: int, service: int) -> List[int]:
    if not postal or len(postal) > 9 or not postal.isdigit():
        raise ValueError("MaxiCode Mode 2：postalCode 需为 1..9 位数字。")
    numeric = int(postal)
    p = len(postal)
    out = [0] * 10
    out[0] = ((numeric & 0x03) << 4) | 2
    out[1] = (numeric & 0xFC) >> 2
    out[2] = (numeric & 0x3F00) >> 8
    out[3] = (numeric & 0xFC000) >> 14
    out[4] = (numeric & 0x3F00000) >> 20
    out[5] = ((numeric & 0x3C000000) >> 26) | ((p & 0x03) << 4)
    out[6] = ((p & 0x3C) >> 2) | ((country & 0x03) << 4)
    out[7] = (country & 0xFC) >> 2
    out[8] = ((country & 0x300) >> 8) | ((service & 0x0F) << 2)
    out[9] = (service & 0x3F0) >> 4
    return [v & 0x3F for v in out]


def _mc_mode3_primary(postal: str, country: int, service: int) -> List[int]:
    if not postal or len(postal) > 6:
        raise ValueError("MaxiCode Mode 3：postalCode 需为 1..6 个 Code Set A 字符。")
    values = []
    for i in range(6):
        cp = 32
        if i < len(postal):
            cp = ord(postal[i])
            if 97 <= cp <= 122:
                cp -= 32
        v = _mc_set_a(cp)
        if v < 0:
            raise ValueError("MaxiCode Mode 3：postalCode 包含不支持的字符。")
        values.append(v)
    out = [0] * 10
    out[0] = ((values[5] & 0x03) << 4) | 3
    out[1] = ((values[4] & 0x03) << 4) | ((values[5] & 0x3C) >> 2)
    out[2] = ((values[3] & 0x03) << 4) | ((values[4] & 0x3C) >> 2)
    out[3] = ((values[2] & 0x03) << 4) | ((values[3] & 0x3C) >> 2)
    out[4] = ((values[1] & 0x03) << 4) | ((values[2] & 0x3C) >> 2)
    out[5] = ((values[0] & 0x03) << 4) | ((values[1] & 0x3C) >> 2)
    out[6] = ((values[0] & 0x3C) >> 2) | ((country & 0x03) << 4)
    out[7] = (country & 0xFC) >> 2
    out[8] = ((country & 0x300) >> 8) | ((service & 0x0F) << 2)
    out[9] = (service & 0x3F0) >> 4
    return [v & 0x3F for v in out]


def _mc_secondary_ecc(data: Sequence[int], ecc_len: int) -> List[int]:
    half_data = len(data) // 2
    half_ecc = ecc_len // 2
    even = [data[i * 2] for i in range(half_data)]
    odd = [data[i * 2 + 1] for i in range(half_data)]
    ep = _mc_rs(even, half_ecc)
    op = _mc_rs(odd, half_ecc)
    parity = [0] * ecc_len
    for i in range(half_ecc):
        parity[i * 2] = ep[i]
        parity[i * 2 + 1] = op[i]
    return parity


def _mc_place_codewords(codewords: Sequence[int]) -> List[List[int]]:
    matrix = [[0] * MAXICODE_WIDTH for _ in range(MAXICODE_HEIGHT)]
    for y in range(MAXICODE_HEIGHT):
        for x in range(MAXICODE_WIDTH):
            seq = MAXICODE_GRID[y][x]
            if seq > 0:
                wire = seq + 5
                cw = wire // 6 - 1
                bit = 5 - (wire % 6)
                if 0 <= cw < MAXICODE_CODEWORDS:
                    matrix[y][x] = (codewords[cw] >> bit) & 1
    for y in range(MAXICODE_HEIGHT):
        for x in range(MAXICODE_WIDTH):
            if MAXICODE_GRID[y][x] != 0:
                continue
            cell_x = (x + 34.5 / 35.0) if (y & 1) else (x + 16.5 / 35.0)
            cell_y = y + 20.0 / 30.0
            dx = (cell_x - 507.0 / 35.0) * 35.0
            dy = (cell_y - 506.0 / 30.0) * 30.0
            dist = math.hypot(dx, dy)
            dark = (20.0 <= dist < 46.0) or (73.0 <= dist < 100.0) or (126.0 <= dist < 153.0)
            matrix[y][x] = 1 if dark else 0
    for x, y in MAXICODE_ORIENTATION_DARK:
        matrix[y][x] = 1
    return matrix


def encode_maxicode_matrix(text: str, mode: int = 4, postal_code: str = "",
                           country_code: int = 0, service_class: int = 0) -> List[List[int]]:
    """移植 iOS QCMaxiEncodeMatrix，返回 33×30 模块矩阵（1=黑）。"""
    if not text:
        raise ValueError("MaxiCode 生成失败：待编码文本不能为空。")
    if mode not in (2, 3, 4, 5):
        raise ValueError("MaxiCode 生成失败：mode 需为 2..5。")
    if mode in (2, 3) and not (0 <= country_code <= 999 and 0 <= service_class <= 999):
        raise ValueError("MaxiCode 生成失败：countryCode 与 serviceClass 需在 0..999。")
    try:
        encoded = _mc_encode_text(text, 192)
    except UnicodeEncodeError:
        raise ValueError("MaxiCode 生成失败：文本必须可表示为 ISO-8859-1。") from None
    primary_data_len = 9 if mode in (4, 5) else 0
    secondary_len = 68 if mode == 5 else 84
    secondary_ecc_len = 56 if mode == 5 else 40
    if len(encoded) > primary_data_len + secondary_len or len(encoded) > MAXICODE_MAX_PAYLOAD:
        raise ValueError(f"MaxiCode 生成失败：文本需要 {len(encoded)} 个码字，超过模式 {mode} 的容量。")
    if mode in (4, 5):
        primary = [mode] + [encoded[i] if i < len(encoded) else 33 for i in range(9)]
    elif mode == 2:
        primary = _mc_mode2_primary(postal_code, country_code, service_class)
    else:
        primary = _mc_mode3_primary(postal_code, country_code, service_class)
    secondary = [encoded[primary_data_len + i] if primary_data_len + i < len(encoded) else 33
                 for i in range(secondary_len)]
    primary_parity = _mc_rs(primary, 10)
    secondary_parity = _mc_secondary_ecc(secondary, secondary_ecc_len)
    codewords = [0] * MAXICODE_CODEWORDS
    for i in range(10):
        codewords[i] = primary[i]
        codewords[10 + i] = primary_parity[i]
    for i in range(secondary_len):
        codewords[20 + i] = secondary[i]
    for i in range(secondary_ecc_len):
        codewords[20 + secondary_len + i] = secondary_parity[i]
    return _mc_place_codewords(codewords)


def render_maxicode_matrix(matrix: Sequence[Sequence[int]], scale: int = 8, quiet_zone: int = 2,
                           fg=(0, 0, 0), bg=(255, 255, 255)) -> Image.Image:
    """移植 iOS QCMaxiRenderMatrix 的六边形渲染（逐像素判定，与 iOS 输出一致）。"""
    scale = max(1, min(32, int(scale)))
    quiet = max(0, min(16, int(quiet_zone)))
    module_w = float(scale)
    row_step = module_w * 0.86602540378443864676
    hex_h = module_w * 1.15470053837925152902
    margin = float(quiet) * module_w
    out_w = int(math.ceil(30.5 * module_w + margin * 2.0))
    out_h = int(math.ceil(28.867513459481287477 * module_w + margin * 2.0))
    pixels = Image.new("L", (out_w, out_h), 255)
    px = pixels.load()
    radius = hex_h * 0.5
    half_w = module_w * 0.5
    inv_sqrt3 = 1.0 / math.sqrt(3.0)
    for y in range(len(matrix)):
        for x in range(len(matrix[y])):
            if not matrix[y][x]:
                continue
            cx = margin + (0.5 + x + (0.5 if (y & 1) else 0.0)) * module_w
            cy = margin + hex_h * 0.5 + y * row_step
            min_px = max(0, int(math.floor(cx - half_w)) - 1)
            max_px = min(out_w - 1, int(math.ceil(cx + half_w)) + 1)
            min_py = max(0, int(math.floor(cy - radius)) - 1)
            max_py = min(out_h - 1, int(math.ceil(cy + radius)) + 1)
            for py in range(min_py, max_py + 1):
                dy = abs(py + 0.5 - cy)
                if dy > radius:
                    continue
                for pxi in range(min_px, max_px + 1):
                    dx = abs(pxi + 0.5 - cx)
                    if dx <= half_w and dy <= radius - dx * inv_sqrt3:
                        px[pxi, py] = 0
    if fg != (0, 0, 0) or bg != (255, 255, 255):
        fg_img = Image.new("RGB", pixels.size, fg)
        bg_img = Image.new("RGB", pixels.size, bg)
        mask = pixels.point(lambda v: 255 if v < 128 else 0)
        return Image.composite(fg_img, bg_img, mask)
    return pixels.convert("RGB")


# ---------------------------------------------------------------------------
# PDF417 / Aztec（纯 Python 内置实现）
# ---------------------------------------------------------------------------

def encode_pdf417_matrix(text: str, columns: int = 6, security_level: int = 2) -> List[List[int]]:
    from .vendor.pdf417gen import encode
    codes = encode(text, columns=max(1, min(30, columns)), security_level=max(0, min(8, security_level)))
    matrix = []
    for row in codes:
        bits: List[int] = []
        for value in row:
            width = 18 if value == 0x3FA29 else 17
            s = format(value, "0%db" % width)
            bits.extend(1 if ch == "1" else 0 for ch in s)
        matrix.append(bits)
    return matrix


def encode_aztec_matrix(text: str, compact: bool = False, ec_percent: int = 23) -> List[List[int]]:
    """按 compact 与纠错比例选择对应规格的 Aztec 符号。

    vendor 的 AztecCode 在 size/compact 任一为空时会忽略 compact 自动选尺寸，
    因此这里显式按目标紧凑性筛选最小可容纳规格后再指定 size/compact 生成。
    非 Latin-1 文本使用 UTF-8 并写入 ECI 26，避免 UnicodeEncodeError。
    """
    from .vendor.aztec_code_generator import (
        AztecCode, configs, find_optimal_sequence, get_data_codewords,
        optimal_sequence_to_bits,
    )
    if not isinstance(ec_percent, (int, float)) or not 0 <= ec_percent < 100:
        raise ValueError("Aztec 纠错比例需在 0..99 之间")
    encoding = None
    try:
        text.encode("iso-8859-1")
    except UnicodeEncodeError:
        encoding = "utf-8"
    sequence = find_optimal_sequence(text, encoding)
    out_bits = optimal_sequence_to_bits(sequence)
    for (size, is_compact), cfg in configs.items():
        if bool(is_compact) != bool(compact):
            continue
        data_codewords = get_data_codewords(out_bits, cfg.cw_bits)
        required = (len(data_codewords) + 3) * 100.0 / (100.0 - ec_percent)
        if required < cfg.codewords:
            code = AztecCode(text, size=size, compact=bool(is_compact),
                             ec_percent=ec_percent, encoding=encoding)
            return [[1 if v else 0 for v in row] for row in code.matrix]
    mode = "compact" if compact else "标准"
    raise ValueError(f"Aztec 生成失败：内容过长或纠错比例过高，无法放入{mode}符号。")


def render_matrix_barcode(matrix: Sequence[Sequence[int]], opts: Optional[MatrixBarcodeOptions] = None,
                          fg=(0, 0, 0), bg=(255, 255, 255), row_ratio: int = 1) -> Image.Image:
    opts = opts or MatrixBarcodeOptions()
    rows = len(matrix)
    cols = max((len(r) for r in matrix), default=0)
    quiet = max(0, opts.quiet_zone)
    total_cols = cols + quiet * 2
    total_rows = rows + quiet * 2
    ratio = max(1, int(row_ratio))
    scale_x = max(1, int(opts.pixel_size) // max(total_cols, total_rows * ratio)) if opts.pixel_size else 4
    scale_y = scale_x * ratio
    img = Image.new("RGB", (total_cols * scale_x, total_rows * scale_y), bg)
    draw = ImageDraw.Draw(img)
    for r, row in enumerate(matrix):
        for c, value in enumerate(row):
            if not value:
                continue
            x0 = (c + quiet) * scale_x
            y0 = (r + quiet) * scale_y
            draw.rectangle([x0, y0, x0 + scale_x - 1, y0 + scale_y - 1], fill=fg)
    return img


# ---------------------------------------------------------------------------
# 统一生成入口
# ---------------------------------------------------------------------------

CODE_KINDS = [
    ("qrcode", "二维码"),
    ("ean13", "EAN-13"),
    ("upca", "UPC-A"),
    ("code128", "Code 128"),
    ("code39", "Code 39"),
    ("itf", "ITF"),
    ("codabar", "Codabar"),
    ("pdf417", "PDF417"),
    ("datamatrix", "Data Matrix"),
    ("aztec", "Aztec"),
    ("maxicode", "MaxiCode"),
    ("watermark", "水印码"),
]


def generate_code_image(kind: str, text: str, linear_opts: Optional[LinearBarcodeOptions] = None,
                        matrix_opts: Optional[MatrixBarcodeOptions] = None,
                        qr_opts=None, qr_style=None, qr_logo=None) -> Image.Image:
    """生成指定类型的码图；QR 复用 qrcode_gen 完整编码与花式样式渲染。"""
    key = (kind or "").lower()
    if key in ("qrcode", "qr"):
        from .qrcode_gen import QRGenerateOptions, QRCodeStyle, render_qr_image
        return render_qr_image(text, qr_opts or QRGenerateOptions(), qr_style or QRCodeStyle(), qr_logo)
    if key in ("ean13", "upca", "code128", "code39", "itf", "codabar"):
        return render_linear_barcode(encode_linear(key, text), linear_opts)
    mo = matrix_opts or MatrixBarcodeOptions()
    if key == "datamatrix":
        return render_matrix_barcode(encode_datamatrix_matrix(text), mo)
    if key == "pdf417":
        return render_matrix_barcode(encode_pdf417_matrix(text, mo.columns, mo.security_level), mo, row_ratio=3)
    if key == "aztec":
        return render_matrix_barcode(encode_aztec_matrix(text, mo.compact, mo.ec_percent), mo)
    if key == "maxicode":
        mat = encode_maxicode_matrix(text, mo.maxicode_mode, mo.postal_code, mo.country_code, mo.service_class)
        return render_maxicode_matrix(mat, mo.maxicode_scale, mo.maxicode_quiet_zone)
    if key == "watermark":
        from .blind import create_carrier_image
        size = max(64, min(4096, int(mo.pixel_size)))
        return create_carrier_image(text, size, size).convert("RGB")
    raise ValueError(f"不支持的码类型：{kind}")