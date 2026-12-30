"""错误类型与公共数据结构。"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Dict, Optional

WATERMARK_ERROR_DOMAIN = "com.qcore.watermark.error"
BLIND_ERROR_DOMAIN = "com.qcore.blindwatermark.error"
ATTACK_ERROR_DOMAIN = "com.qcore.blindwatermark.attack.error"
RECOVERY_ERROR_DOMAIN = "com.qcore.blindwatermark.recovery.error"


class QCWatermarkError(Exception):
    """对应 NSError（domain + code + localizedDescription）。"""

    def __init__(self, code: int, message: str, domain: str = WATERMARK_ERROR_DOMAIN):
        super().__init__(message)
        self.code = int(code)
        self.message = message
        self.domain = domain

    def __str__(self) -> str:
        return self.message


# 错误码（与 Objective-C 头文件完全一致）
ERR_INVALID_ARGUMENT = 1
ERR_INVALID_PAYLOAD = 2
ERR_NIL_IMAGE = 3
ERR_IMAGE_TOO_SMALL = 4
ERR_IMAGE_READ = 5
ERR_IMAGE_WRITE = 6
ERR_NOT_DETECTED = 7
# 恢复模块额外错误码
ERR_RECOVERY_NOT_MATCHED = 6
ERR_RECOVERY_TIMEOUT = 7


@dataclass
class WatermarkOptions:
    """QCWatermarkOptions。strength 默认 24（8..64），algorithm 0=标准 DCT，1=盲水印。"""

    strength: float = 24.0
    algorithm: int = 0
    luma_only: bool = False
    # P5 画质开关（默认关闭，关闭时位流与旧版逐字节一致）：
    # adaptive_strength：标准 DCT 路径按 8×8 亮度纹理自适应提升差分强度（纹理区最高 34/28 倍），
    # 与 iOS QCWatermarkOptions.adaptiveStrength 对齐；选择盲水印算法时同步映射到 BlindWatermarkOptions。
    adaptive_strength: bool = False
    # texture_visibility：盲水印可见性优化扩展到纹理块（detail>=4），使用更保守的 0.15 判决余量；
    # 与 iOS QCWatermarkOptions.textureVisibility 对齐，仅盲水印算法生效。
    texture_visibility: bool = False


@dataclass
class WatermarkResult:
    """QCWatermarkResult：text/valid/confidence/block_count/algorithm/frame_bits/extended。"""

    text: str
    valid: bool = True
    confidence: float = 0.0
    block_count: int = 0
    algorithm: int = 0
    frame_bits: int = 0
    extended: bool = False

    def json_dict(self) -> Dict[str, Any]:
        return {
            "text": self.text,
            "valid": self.valid,
            "confidence": self.confidence,
            "block_count": self.block_count,
            "algorithm": self.algorithm,
            "frame_bits": self.frame_bits,
            "extended": self.extended,
        }


@dataclass
class BlindWatermarkOptions:
    """QCBlindWatermarkOptions。字段名使用 Python 风格，语义与 iOS 完全一致。"""

    d1: float = 36.0
    d2: float = 20.0
    password_image: int = 1
    password_watermark: int = 1
    fast_mode: bool = False
    luma_only: bool = False
    adaptive_strength: bool = False
    # 可见性优化：仅对低细节平滑块，在保证判决结果正确的前提下把奇异值对齐到当前量化周期内
    # 0.5±margin 的安全边界（不跨周期 wrap），已落在正确安全区间的分块保持不动，从而减少平滑区域
    # 的块均值偏移与块边界接缝；纹理块仍用居中量化。
    # 不改变提取端量化规则，默认关闭以兼容旧的 raw blind 行为；上传水印链路默认开启。
    visibility_optimized: bool = False
    # P5 画质开关（默认关闭）：可见性优化扩展到纹理块（detail>=BLIND_VISIBILITY_SMOOTH_DETAIL_LIMIT），
    # 纹理块使用 BLIND_VISIBILITY_TEXTURE_DECISION_MARGIN 判决余量；需 visibility_optimized 同时开启。
    # 与 iOS QCBlindWatermarkOptions.textureVisibility 对齐。
    texture_visibility: bool = False


@dataclass
class BlindWatermarkResult:
    payload_data: bytes
    text: Optional[str]
    valid: bool = True
    confidence: float = 0.0
    block_count: int = 0
    frame_bits: int = 0

    def json_dict(self) -> Dict[str, Any]:
        return {
            "text": self.text or "",
            "payload_length": len(self.payload_data),
            "valid": self.valid,
            "confidence": self.confidence,
            "block_count": self.block_count,
            "frame_bits": self.frame_bits,
        }


@dataclass
class BlindWatermarkRawResult:
    """自由水印底层投票结果，对应 QCBlindWatermarkRawResult。"""

    averages: list[float]
    weighted_averages: Optional[list[float]]
    bits: bytes  # 每字节 0/1
    byte_data: bytes
    text: Optional[str]
    bit_count: int
    confidence: float
    block_count: int

    def json_dict(self) -> Dict[str, Any]:
        return {
            "text": self.text or "",
            "bit_count": self.bit_count,
            "confidence": self.confidence,
            "block_count": self.block_count,
            "bits": "".join("1" if (b & 1) else "0" for b in self.bits),
        }