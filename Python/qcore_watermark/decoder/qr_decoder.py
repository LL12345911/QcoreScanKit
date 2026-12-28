"""QR 模块矩阵解码，对齐 iOS QCDecoder.m 及 QCFormat/QCVersion/QCBitstream。

输入为二值模块矩阵（True/1 表示黑模块），支持格式/版本信息纠错、多候选格式、
中心遮挡擦除、RS 分块纠错、镜像方向回退以及数值/字母数字/字节/Kanji/ECI/FNC1 位流解析。
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Optional, Sequence

from ..qrcode_gen import _alnum_index, _apply_mask  # noqa: F401  (保持生成/解码掩码一致)
from ..qr_tables import QR_ALIGNMENT_CENTERS, QR_EC_BLOCKS
from itertools import combinations

from .rs import RSError, decode_rs, decode_rs_soft

MODE_TERMINATOR = 0x0
MODE_NUMERIC = 0x1
MODE_ALNUM = 0x2
MODE_STRUCTURED_APPEND = 0x3
MODE_BYTE = 0x4
MODE_FNC1_FIRST = 0x5
MODE_ECI = 0x7
MODE_KANJI = 0x8
MODE_FNC1_SECOND = 0x9

_ALNUM = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:"
_EC_NAME = {0: "M", 1: "L", 2: "H", 3: "Q"}
_EC_INDEX_BY_CODE = {0: "M", 1: "L", 2: "H", 3: "Q"}
_FORMAT_MASK = 0x5412
_FORMAT_POLY = 0x537
_VERSION_POLY = 0x1F25

_FORMAT_TABLE: list[tuple[int, int, int, int]] = []
for _ec in range(4):
    for _mask in range(8):
        _data = (_ec << 3) | _mask
        _v = _data << 10
        for _i in range(4, -1, -1):
            if _v & (1 << (_i + 10)):
                _v ^= _FORMAT_POLY << _i
        _unmasked = (_data << 10) | _v
        _FORMAT_TABLE.append((_ec, _mask, _unmasked, _unmasked ^ _FORMAT_MASK))


def _popcount16(v: int) -> int:
    return int(v & 0xFFFF).bit_count()


def _popcount32(v: int) -> int:
    return int(v & 0xFFFFFFFF).bit_count()


def _version_golay(version: int) -> int:
    v = version << 12
    rem = v
    for i in range(5, -1, -1):
        if rem & (1 << (i + 12)):
            rem ^= _VERSION_POLY << i
    return v | rem


_VERSION_GOLAY = {v: _version_golay(v) for v in range(7, 41)}


@dataclass
class FormatInfo:
    ec_level: int
    mask: int
    hamming_dist: int


@dataclass
class QRDecodeResult:
    text: str
    raw_bytes: bytes
    version: int
    ec_level: str
    mask: int
    mirrored: bool
    bit_errors: int


def decode_format_information(bits1: int, bits2: int) -> Optional[FormatInfo]:
    b1 = bits1 & 0x7FFF
    b2 = bits2 & 0x7FFF
    best_dist = 16
    best: Optional[FormatInfo] = None
    for ec, mask, unmasked, masked in _FORMAT_TABLE:
        if b1 in (masked, unmasked) or b2 in (masked, unmasked):
            return FormatInfo(ec, mask, 0)
        d = min(_popcount16(b1 ^ masked), _popcount16(b2 ^ masked),
                _popcount16(b1 ^ unmasked), _popcount16(b2 ^ unmasked))
        if d < best_dist:
            best_dist = d
            best = FormatInfo(ec, mask, d)
    if best is not None and best_dist <= 3:
        return best
    return None


def candidate_formats(bits1: int, bits2: int, limit: int = 0) -> list[FormatInfo]:
    b1 = bits1 & 0x7FFF
    b2 = bits2 & 0x7FFF
    cands: list[FormatInfo] = []
    for ec, mask, unmasked, masked in _FORMAT_TABLE:
        d = min(_popcount16(b1 ^ masked), _popcount16(b2 ^ masked))
        du = min(_popcount16(b1 ^ unmasked), _popcount16(b2 ^ unmasked))
        if du <= 3 and du < d:
            d = du
        cands.append(FormatInfo(ec, mask, d))
    cands.sort(key=lambda c: (c.hamming_dist, c.ec_level, c.mask))
    n = 32 if limit <= 0 else min(limit, 32)
    return cands[:n]


def decode_version_information(bits1: int, bits2: int) -> Optional[int]:
    b1 = bits1 & 0x3FFFF
    b2 = bits2 & 0x3FFFF
    best_dist = 19
    best_ver = 0
    for v, code in _VERSION_GOLAY.items():
        if b1 == code or b2 == code:
            return v
        d = min(_popcount32(b1 ^ code), _popcount32(b2 ^ code))
        if d < best_dist:
            best_dist = d
            best_ver = v
    if best_dist <= 3:
        return best_ver
    return None


def dimension_for_version(version: int) -> int:
    return 17 + 4 * version if 1 <= version <= 40 else 0


def alignment_centers(version: int) -> tuple[int, ...]:
    if version < 1 or version > 40:
        return ()
    c = QR_ALIGNMENT_CENTERS[version - 1]
    return () if c == (0,) else tuple(c)


def build_function_mask(version: int) -> tuple[list[list[bool]], int]:
    dim = dimension_for_version(version)
    if dim == 0:
        raise ValueError("invalid QR version")
    mask = [[False] * dim for _ in range(dim)]
    for r in range(9):
        for c in range(9):
            mask[r][c] = True
    for r in range(9):
        for c in range(dim - 8, dim):
            mask[r][c] = True
    for r in range(dim - 8, dim):
        for c in range(9):
            mask[r][c] = True
    for i in range(8, dim - 8):
        mask[6][i] = True
        mask[i][6] = True
    centers = alignment_centers(version)
    k = len(centers)
    for i in range(k):
        for j in range(k):
            if (i == 0 and j == 0) or (i == 0 and j == k - 1) or (i == k - 1 and j == 0):
                continue
            cy, cx = centers[i], centers[j]
            for r in range(cy - 2, cy + 3):
                for c in range(cx - 2, cx + 3):
                    mask[r][c] = True
    if version >= 7:
        for r in range(6):
            for c in range(dim - 11, dim - 8):
                mask[r][c] = True
        for r in range(dim - 11, dim - 8):
            for c in range(6):
                mask[r][c] = True
    return mask, dim


_LAYOUT_CACHE: dict[int, tuple[list[list[tuple[int, int]]], list[int]]] = {}


def get_version_layout(version: int) -> tuple[list[list[tuple[int, int]]], list[int]]:
    """返回 (totalCodewords 个 8 位坐标组, 8 个 mask 对应的字节级异或表)。

    与 QCGetVersionLayout 对齐：先按标准之字形遍历数据模块，每 8 位组成一个码字；
    mask 异或表按位应用 QCApplyDataMask 后形成整字节掩码。
    """
    if version in _LAYOUT_CACHE:
        return _LAYOUT_CACHE[version]
    fn_mask, dim = build_function_mask(version)
    total_codewords = QR_EC_BLOCKS[version - 1][1][0]  # EC_L 的 totalCodewords
    bit_groups: list[list[tuple[int, int]]] = []
    cur: list[tuple[int, int]] = []
    reading_up = True
    col = dim - 1
    done = False
    while col > 0 and not done:
        if col == 6:
            col -= 1
        for i in range(dim):
            r = dim - 1 - i if reading_up else i
            for c_off in range(2):
                c = col - c_off
                if fn_mask[r][c]:
                    continue
                cur.append((r, c))
                if len(cur) == 8:
                    bit_groups.append(cur)
                    cur = []
                    if len(bit_groups) == total_codewords:
                        done = True
                        break
            if done:
                break
        reading_up = not reading_up
        col -= 2

    mask_xor = [0] * (8 * total_codewords)
    for m in range(8):
        offset = m * total_codewords
        for cw, coords in enumerate(bit_groups):
            x = 0
            for r, c in coords:
                x = (x << 1) | (1 if _apply_mask(m, r, c) else 0)
            mask_xor[offset + cw] = x
    layout = (bit_groups, mask_xor)
    _LAYOUT_CACHE[version] = layout
    return layout


def _get(matrix: Sequence[Sequence[bool | int]], r: int, c: int, mirrored: bool) -> bool:
    if mirrored:
        return bool(matrix[c][r])
    return bool(matrix[r][c])


def _read_format_bits(matrix, dim: int, mirrored: bool) -> tuple[int, int]:
    f1 = 0
    for c in range(0, 6):
        f1 = (f1 << 1) | int(_get(matrix, 8, c, mirrored))
    f1 = (f1 << 1) | int(_get(matrix, 8, 7, mirrored))
    f1 = (f1 << 1) | int(_get(matrix, 8, 8, mirrored))
    f1 = (f1 << 1) | int(_get(matrix, 7, 8, mirrored))
    for r in range(5, -1, -1):
        f1 = (f1 << 1) | int(_get(matrix, r, 8, mirrored))
    f2 = 0
    for r in range(dim - 1, dim - 7, -1):
        f2 = (f2 << 1) | int(_get(matrix, r, 8, mirrored))
    for c in range(dim - 8, dim):
        f2 = (f2 << 1) | int(_get(matrix, 8, c, mirrored))
    return f1, f2


def _read_version_bits(matrix, dim: int, mirrored: bool) -> tuple[int, int]:
    v1 = v2 = 0
    for k in range(18):
        i, j = k // 3, k % 3
        if not mirrored:
            if _get(matrix, i, dim - 11 + j, False):
                v1 |= 1 << k
            if _get(matrix, dim - 11 + j, i, False):
                v2 |= 1 << k
        else:
            if _get(matrix, dim - 11 + j, i, False):
                v1 |= 1 << k
            if _get(matrix, i, dim - 11 + j, False):
                v2 |= 1 << k
    return v1, v2


def _build_format_candidates(f1: int, f2: int, max_dist: int, max_count: int = 4) -> list[FormatInfo]:
    b1, b2 = f1 & 0x7FFF, f2 & 0x7FFF
    primary = decode_format_information(b1, b2)
    out: list[FormatInfo] = []
    if primary is not None:
        out.append(primary)
        if primary.hamming_dist == 0 and b1 == b2:
            return out
    for ec, mask, unmasked, masked in _FORMAT_TABLE:
        if primary is not None and ec == primary.ec_level and mask == primary.mask:
            continue
        d = min(_popcount16(b1 ^ masked), _popcount16(b2 ^ masked))
        du = min(_popcount16(b1 ^ unmasked), _popcount16(b2 ^ unmasked))
        if du <= 3 and du < d:
            d = du
        if d <= max_dist:
            out.append(FormatInfo(ec, mask, d))
    out.sort(key=lambda c: (c.hamming_dist, c.ec_level, c.mask))
    return out[:max_count]


def _extract_codeword(matrix, conf, bit_coords, mask_byte: int, mirrored: bool) -> tuple[int, int]:
    b = 0
    min_conf = 255
    if mirrored:
        for r, c in bit_coords:
            rr, cc = c, r
            b = (b << 1) | int(_get(matrix, rr, cc, False))
            if conf is not None:
                min_conf = min(min_conf, int(conf[rr][cc]))
    else:
        for r, c in bit_coords:
            b = (b << 1) | int(_get(matrix, r, c, False))
            if conf is not None:
                min_conf = min(min_conf, int(conf[r][c]))
    return b ^ mask_byte, (255 if conf is None else min_conf)


def _center_erase_indices(bit_groups, total_data: int, num_blocks: int, g1_count: int, g1_data: int,
                          g2_count: int, block: int, d_len: int, ec_per_block: int,
                          dim: int, radius: float) -> Optional[list[int]]:
    b_len = d_len + ec_per_block
    center = (dim - 1) * 0.5
    half_extent = center * radius
    indices: list[int] = []
    for i in range(b_len):
        if i < g1_data:
            raw_idx = i * num_blocks + block
        elif i < d_len:
            raw_idx = g1_data * num_blocks + (i - g1_data) * g2_count + (block - g1_count)
        else:
            raw_idx = total_data + (i - d_len) * num_blocks + block
        inside = False
        for r, c in bit_groups[raw_idx]:
            if abs(r - center) <= half_extent and abs(c - center) <= half_extent:
                inside = True
                break
        if inside:
            # 擦除数一旦等于纠错容量，任意未擦除符号都能补成某个合法码字，
            # 会把严重损坏的负样本误判为可解码；必须至少保留 1 字节纠错余量。
            if len(indices) + 1 >= ec_per_block:
                return None
            indices.append(i)
    return indices


def _decode_rs_blocks(matrix, conf, dim: int, version: int, ec_level: int, mask: int,
                      mirrored: bool, center_radius: float) -> tuple[list[int], int]:
    spec = QR_EC_BLOCKS[version - 1][ec_level]
    total_cw, ec_per_block, g1_count, g1_data, g2_count, g2_data = spec
    num_blocks = g1_count + g2_count
    total_data = g1_count * g1_data + g2_count * g2_data
    bit_groups, mask_xor = get_version_layout(version)
    mask_base = mask * total_cw

    def decode_block(block: int, d_len: int) -> tuple[list[int], int]:
        b_len = d_len + ec_per_block
        buf = [0] * b_len
        confs = [0] * b_len
        damage = [0] * b_len
        raw_indices: list[int] = []
        for i in range(g1_data):
            raw_idx = i * num_blocks + block
            raw_indices.append(raw_idx)
        for i in range(g1_data, d_len):
            raw_idx = g1_data * num_blocks + (i - g1_data) * g2_count + (block - g1_count)
            raw_indices.append(raw_idx)
        for j in range(ec_per_block):
            raw_idx = total_data + j * num_blocks + block
            raw_indices.append(raw_idx)
        for i, raw_idx in enumerate(raw_indices):
            buf[i], confs[i] = _extract_codeword(
                matrix, conf, bit_groups[raw_idx], mask_xor[mask_base + raw_idx], mirrored)
            if conf is not None and confs[i] < 0:
                cnt = 0
                for rr, cc in bit_groups[raw_idx]:
                    if mirrored:
                        rr, cc = cc, rr
                    if int(conf[rr][cc]) < 0:
                        cnt += 1
                damage[i] = cnt

        erase_idx: Optional[list[int]] = None
        if center_radius > 0.0:
            erase_idx = _center_erase_indices(
                bit_groups, total_data, num_blocks, g1_count, g1_data, g2_count,
                block, d_len, ec_per_block, dim, center_radius)
        original = buf[:]
        try:
            if erase_idx:
                corrected, n_err = decode_rs(buf, ec_per_block, erase_idx)
            else:
                corrected, n_err = decode_rs_soft(buf, confs if conf is not None else None, ec_per_block)
        except RSError as exc:
            # 反光区域可能损坏接近甚至超过一半容量的码字；利用高光标记做分组擦除，
            # 若疑似码字数超过纠错容量，从疑似度最低者开始少量剔除并逐组尝试。
            susp = [i for i, dmg in enumerate(damage) if dmg > 0]
            if not susp:
                raise RSError(f"block {block}: {exc}") from exc
            susp.sort(key=lambda i: (-damage[i], i))
            groups: list[list[int]] = []
            if len(susp) <= ec_per_block:
                groups.append(susp)
            else:
                drop = len(susp) - ec_per_block
                low_first = susp[::-1]
                # 先尝试忽略疑似度最低的若干个码字
                for comb in combinations(range(len(low_first)), drop):
                    omit = set(comb)
                    groups.append([p for idx, p in enumerate(low_first) if idx not in omit])
                    if len(groups) >= 512:
                        break
            ok = False
            last_exc: Optional[Exception] = None
            for grp in groups:
                try:
                    corrected, n_err = decode_rs(buf, ec_per_block, grp)
                    ok = True
                    break
                except RSError as e2:
                    last_exc = e2
                    continue
            if not ok:
                raise RSError(f"block {block}: {last_exc or exc}") from exc
        return corrected, original, n_err

    data_words: list[int] = []
    bit_errors = 0
    for b in range(num_blocks):
        d_len = g1_data if b < g1_count else g2_data
        corrected, original, _ = decode_block(b, d_len)
        data_words.extend(corrected[:d_len])
        bit_errors += sum(bin(a ^ c).count("1") for a, c in zip(original, corrected))
    return data_words, bit_errors


class _BitReader:
    def __init__(self, data: Sequence[int]):
        self.data = list(data)
        self.bit_pos = 0

    def available(self) -> int:
        return len(self.data) * 8 - self.bit_pos

    def read(self, n: int) -> int:
        if n < 0 or n > 32:
            raise ValueError(f"invalid bit count {n}")
        if n == 0:
            return 0
        if self.available() < n:
            raise ValueError("bitstream: unexpected end of data")
        result = 0
        while n > 0:
            byte_idx = self.bit_pos >> 3
            bit_off = self.bit_pos & 7
            rem = 8 - bit_off
            take = min(n, rem)
            shift = rem - take
            mask = (1 << take) - 1
            chunk = (self.data[byte_idx] >> shift) & mask
            result = (result << take) | chunk
            self.bit_pos += take
            n -= take
        return result


def _version_tier(version: int) -> int:
    return 0 if version <= 9 else (1 if version <= 26 else 2)


def _char_count_bits(mode: int, version: int) -> int:
    tier = _version_tier(version)
    if mode == MODE_NUMERIC:
        return (10, 12, 14)[tier]
    if mode == MODE_ALNUM:
        return (9, 11, 13)[tier]
    if mode == MODE_BYTE:
        return (8, 16, 16)[tier]
    if mode == MODE_KANJI:
        return (8, 10, 12)[tier]
    return 0


_ECI_CODEC = {
    0: "cp437", 2: "cp437",
    1: "latin-1", 3: "latin-1",
    4: "iso8859_2", 5: "iso8859_3", 6: "iso8859_4", 7: "iso8859_5",
    8: "iso8859_6", 9: "iso8859_7", 10: "iso8859_8", 11: "iso8859_9",
    12: "iso8859_10", 13: "iso8859_11", 15: "iso8859_13", 16: "iso8859_14",
    17: "iso8859_15", 18: "iso8859_16", 20: "shift_jis",
    21: "cp1250", 22: "cp1251", 23: "cp1252", 24: "cp1256",
    25: "utf-16-be", 26: "utf-8", 27: "ascii", 170: "ascii",
    28: "big5", 29: "gb18030", 30: "euc_kr",
}


def _try_shift_jis(seg: bytes) -> Optional[str]:
    try:
        return seg.decode("shift_jis")
    except UnicodeDecodeError:
        return None


def _guess_byte_encoding(seg: bytes) -> int:
    can_iso = True
    can_sjis = True
    can_utf8 = True
    utf8_left = 0
    utf2 = utf3 = utf4 = 0
    sjis_left = 0
    sjis_katakana = 0
    sjis_cur_kata = 0
    sjis_cur_double = 0
    sjis_max_kata = 0
    sjis_max_double = 0
    iso_high_other = 0
    utf8_bom = len(seg) > 3 and seg[:3] == b"\xef\xbb\xbf"
    for value in seg:
        if can_utf8:
            if utf8_left > 0:
                if (value & 0xC0) != 0x80:
                    can_utf8 = False
                else:
                    utf8_left -= 1
            elif value & 0x80:
                if not (value & 0x40):
                    can_utf8 = False
                else:
                    utf8_left += 1
                    if not (value & 0x20):
                        utf2 += 1
                    else:
                        utf8_left += 1
                        if not (value & 0x10):
                            utf3 += 1
                        else:
                            utf8_left += 1
                            if not (value & 0x08):
                                utf4 += 1
                            else:
                                can_utf8 = False
        if can_iso:
            if 0x7F < value < 0xA0:
                can_iso = False
            elif value > 0x9F and (value < 0xC0 or value in (0xD7, 0xF7)):
                iso_high_other += 1
        if can_sjis:
            if sjis_left > 0:
                if value < 0x40 or value == 0x7F or value > 0xFC:
                    can_sjis = False
                else:
                    sjis_left -= 1
            elif value in (0x80, 0xA0) or value > 0xEF:
                can_sjis = False
            elif 0xA0 < value < 0xE0:
                sjis_katakana += 1
                sjis_cur_double = 0
                sjis_cur_kata += 1
                sjis_max_kata = max(sjis_max_kata, sjis_cur_kata)
            elif value > 0x7F:
                sjis_left += 1
                sjis_cur_kata = 0
                sjis_cur_double += 1
                sjis_max_double = max(sjis_max_double, sjis_cur_double)
            else:
                sjis_cur_kata = 0
                sjis_cur_double = 0
    if can_utf8 and utf8_left > 0:
        can_utf8 = False
    if can_sjis and sjis_left > 0:
        can_sjis = False
    if can_utf8 and (utf8_bom or utf2 + utf3 + utf4 > 0):
        return 0
    if can_sjis and (sjis_max_kata >= 3 or sjis_max_double >= 3):
        return 1
    if can_iso and can_sjis:
        return 1 if ((sjis_max_kata == 2 and sjis_katakana == 2) or iso_high_other * 10 >= len(seg)) else 2
    if can_iso:
        return 2
    if can_sjis:
        return 1
    if can_utf8:
        return 0
    return 2


def _decode_byte_segment(seg: bytes, eci: int) -> bytes:
    """返回解码后的 UTF-8 字节；失败抛出 ValueError。"""
    if eci == 26:
        try:
            seg.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise ValueError("invalid UTF-8 in ECI 26 segment") from exc
        return seg
    if eci == 20:
        text = _try_shift_jis(seg)
        if text is None:
            raise ValueError("invalid Shift-JIS in ECI 20 segment")
        return text.encode("utf-8")
    if eci == -1:
        try:
            seg.decode("utf-8")
            return seg
        except UnicodeDecodeError:
            pass
        if len(seg) >= 2 and seg[:2] in (b"\xfe\xff", b"\xff\xfe"):
            codec = "utf-16-be" if seg[:2] == b"\xfe\xff" else "utf-16-le"
            try:
                return seg.decode(codec).encode("utf-8")
            except UnicodeDecodeError:
                pass
        guessed = _guess_byte_encoding(seg)
        if guessed == 1:
            text = _try_shift_jis(seg)
            if text is not None:
                return text.encode("utf-8")
        return seg.decode("latin-1").encode("utf-8")
    codec = _ECI_CODEC.get(eci)
    if codec:
        try:
            return seg.decode(codec).encode("utf-8")
        except (UnicodeDecodeError, LookupError):
            try:
                seg.decode("utf-8")
                return seg
            except UnicodeDecodeError:
                return seg.decode("latin-1").encode("utf-8")
    try:
        seg.decode("utf-8")
        return seg
    except UnicodeDecodeError:
        return seg.decode("latin-1").encode("utf-8")


def decode_bitstream(data: Sequence[int], version: int) -> tuple[str, bytes]:
    if version < 1 or version > 40:
        raise ValueError(f"bitstream: invalid version {version}")
    if not data:
        raise ValueError("bitstream: unexpected end of data")
    br = _BitReader(data)
    out_text = bytearray()
    out_raw = bytearray()
    eci = -1
    has_fnc1 = False

    while True:
        if br.available() < 4:
            rem = br.available()
            v = br.read(rem)
            if not out_text and not out_raw and v != 0:
                raise ValueError("bitstream: invalid trailing padding")
            break
        mode = br.read(4)
        if mode == MODE_TERMINATOR:
            if not out_text and not out_raw:
                rem_bits = br.bit_pos & 7
                if rem_bits:
                    if br.read(8 - rem_bits) != 0:
                        raise ValueError("bitstream: invalid trailing padding")
                byte_idx = br.bit_pos >> 3
                expect_ec = True
                while byte_idx < len(data):
                    want = 0xEC if expect_ec else 0x11
                    if data[byte_idx] != want:
                        raise ValueError("bitstream: invalid trailing padding")
                    expect_ec = not expect_ec
                    byte_idx += 1
            break
        elif mode == MODE_NUMERIC:
            count = br.read(_char_count_bits(mode, version))
            while count >= 3:
                t = br.read(10)
                if t >= 1000:
                    raise ValueError(f"numeric triplet {t} >= 1000")
                b = f"{t:03d}".encode("ascii")
                out_text.extend(b)
                out_raw.extend(b)
                count -= 3
            if count == 2:
                t = br.read(7)
                if t >= 100:
                    raise ValueError(f"numeric pair {t} >= 100")
                b = f"{t:02d}".encode("ascii")
                out_text.extend(b)
                out_raw.extend(b)
            elif count == 1:
                t = br.read(4)
                if t >= 10:
                    raise ValueError(f"numeric digit {t} >= 10")
                b = bytes([ord("0") + t])
                out_text.extend(b)
                out_raw.extend(b)
        elif mode == MODE_ALNUM:
            count = br.read(_char_count_bits(mode, version))
            seg = bytearray()
            while count >= 2:
                t = br.read(11)
                if t >= 45 * 45:
                    raise ValueError(f"alnum pair {t} >= 2025")
                seg.extend(_ALNUM[t // 45].encode("ascii"))
                seg.extend(_ALNUM[t % 45].encode("ascii"))
                count -= 2
            if count == 1:
                t = br.read(6)
                if t >= 45:
                    raise ValueError(f"alnum char {t} >= 45")
                seg.extend(_ALNUM[t].encode("ascii"))
            if has_fnc1:
                i = 0
                while i < len(seg):
                    if seg[i] == ord("%"):
                        if i + 1 < len(seg) and seg[i + 1] == ord("%"):
                            out_text.append(ord("%"))
                            out_raw.append(ord("%"))
                            i += 1
                        else:
                            out_text.append(0x1D)
                            out_raw.append(0x1D)
                    else:
                        out_text.append(seg[i])
                        out_raw.append(seg[i])
                    i += 1
            else:
                out_text.extend(seg)
                out_raw.extend(seg)
        elif mode == MODE_BYTE:
            count = br.read(_char_count_bits(mode, version))
            seg = bytes(br.read(8) for _ in range(count))
            out_raw.extend(seg)
            out_text.extend(_decode_byte_segment(seg, eci))
        elif mode == MODE_KANJI:
            count = br.read(_char_count_bits(mode, version))
            for _ in range(count):
                t = br.read(13)
                low = t % 0xC0
                if low > 0xBC or low == 0x3F:
                    raise ValueError(f"invalid kanji code 0x{t:04x}")
                assembled = ((t // 0xC0) << 8) | low
                sjis = assembled + (0x8140 if assembled < 0x1F00 else 0xC140)
                try:
                    ch = bytes([(sjis >> 8) & 0xFF, sjis & 0xFF]).decode("shift_jis")
                except UnicodeDecodeError as exc:
                    raise ValueError(f"unmapped kanji shift-jis 0x{sjis:04x}") from exc
                out_text.extend(ch.encode("utf-8"))
                out_raw.extend(ch.encode("utf-8"))
        elif mode == MODE_ECI:
            b1 = br.read(8)
            if (b1 & 0x80) == 0:
                eci = b1 & 0x7F
            elif (b1 & 0xC0) == 0x80:
                eci = ((b1 & 0x3F) << 8) | br.read(8)
            elif (b1 & 0xE0) == 0xC0:
                eci = ((b1 & 0x1F) << 16) | br.read(16)
            else:
                raise ValueError(f"invalid ECI header 0x{b1:02x}")
            if eci > 999999:
                raise ValueError(f"ECI assignment {eci} > 999999")
        elif mode == MODE_STRUCTURED_APPEND:
            br.read(16)
        elif mode == MODE_FNC1_FIRST:
            has_fnc1 = True
        elif mode == MODE_FNC1_SECOND:
            br.read(8)
            has_fnc1 = True
        else:
            raise ValueError(f"invalid mode indicator: 0x{mode:x}")

    try:
        text = out_text.decode("utf-8")
    except UnicodeDecodeError:
        text = bytes(out_text).decode("latin-1")
    return text, bytes(out_raw)


def _decode_orientation(matrix, conf, dim: int, mirrored: bool,
                        max_format_dist: Optional[int] = None) -> QRDecodeResult:
    version = (dim - 17) // 4
    if version >= 7:
        v1, v2 = _read_version_bits(matrix, dim, mirrored)
        expected = _VERSION_GOLAY.get(version, 0)
        if _popcount32(v1 ^ expected) > 4 and _popcount32(v2 ^ expected) > 4:
            raise ValueError("version info mismatch")
        decoded_ver = decode_version_information(v1, v2)
        if decoded_ver is not None and decoded_ver != version:
            raise ValueError("version info mismatch")

    f1, f2 = _read_format_bits(matrix, dim, mirrored)
    limit_dist = 3 if mirrored else 4
    if max_format_dist is not None:
        limit_dist = min(limit_dist, max_format_dist)
    candidates = _build_format_candidates(f1, f2, limit_dist)
    if max_format_dist is not None:
        candidates = [c for c in candidates if c.hamming_dist <= max_format_dist]
    if not candidates:
        raise ValueError("unable to decode format information")

    first_err: Optional[Exception] = None
    plausible_limit = 24 if dim <= 24 else (48 if dim > 48 else dim)
    center_radii = (0.16, 0.20, 0.24, 0.28, 0.32, 0.36, 0.40, 0.44, 0.48)
    for idx, cand in enumerate(candidates):
        spec = QR_EC_BLOCKS[version - 1][cand.ec_level]
        total_data = spec[2] * spec[3] + spec[4] * spec[5]
        attempts = [0.0] + list(center_radii) if cand.hamming_dist <= 1 else [0.0]
        pending: Optional[QRDecodeResult] = None
        for attempt, radius in enumerate(attempts):
            try:
                data_words, bit_errors = _decode_rs_blocks(
                    matrix, conf, dim, version, cand.ec_level, cand.mask, mirrored, radius)
                text, raw = decode_bitstream(data_words[:total_data], version)
            except (RSError, ValueError) as exc:
                if idx == 0 and attempt == 0 and first_err is None:
                    first_err = exc
                continue
            result = QRDecodeResult(
                text=text, raw_bytes=raw, version=version,
                ec_level=_EC_NAME[cand.ec_level], mask=cand.mask,
                mirrored=mirrored, bit_errors=bit_errors)
            if bit_errors <= plausible_limit:
                return result
            if pending is None:
                pending = result
        if pending is not None:
            return pending
    if isinstance(first_err, ValueError):
        raise first_err
    raise ValueError(str(first_err or "decoder: decoding failed"))


def decode_qr_matrix(matrix: Sequence[Sequence[bool | int]],
                     confidences: Optional[Sequence[Sequence[int]]] = None,
                     max_format_dist: Optional[int] = None,
                     try_mirrored: bool = True) -> QRDecodeResult:
    """解码二值 QR 模块矩阵；先正常方向，失败后尝试镜像方向。

    max_format_dist 可用于检测阶段的快速拒绝（随机采样网格格式信息通常距离很大）。
    """
    dim = len(matrix)
    if dim < 21 or dim > 177 or (dim - 17) % 4 != 0:
        raise ValueError(f"decoder: invalid QR dimension {dim}")
    if any(len(row) != dim for row in matrix):
        raise ValueError("decoder: matrix is not square")
    try:
        return _decode_orientation(matrix, confidences, dim, False, max_format_dist)
    except Exception as norm_err:
        if not try_mirrored:
            raise
        try:
            return _decode_orientation(matrix, confidences, dim, True, max_format_dist)
        except Exception:
            raise norm_err from None
