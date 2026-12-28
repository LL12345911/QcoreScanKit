"""QcoreScanKit 图片水印 Python 版 — 与 iOS QCWatermark / QCBlindWatermark 位级兼容。

快速开始：
    from qcore_watermark import create_carrier_image, extract
    img = create_carrier_image("hello-qcore", 600, 600)
    img.save("watermarked.png")
    result = extract("watermarked.png")
    print(result.text)
"""

__version__ = "1.2.0"

from . import api_batch, attack, blind, recovery, watermark
from .errors import (
    ATTACK_ERROR_DOMAIN,
    BLIND_ERROR_DOMAIN,
    RECOVERY_ERROR_DOMAIN,
    WATERMARK_ERROR_DOMAIN,
    BlindWatermarkOptions,
    BlindWatermarkRawResult,
    BlindWatermarkResult,
    QCWatermarkError,
    WatermarkOptions,
    WatermarkResult,
)
from .attack import (
    bright,
    crop,
    crop_pixels,
    cut_height,
    cut_screenshot,
    cut_width,
    pad_to_size,
    resize,
    rotate,
    salt_pepper,
    shelter,
    tile_to_size,
)
from .blind import (
    BLIND_DEFAULT_CARRIER_SIZE,
    BLIND_LEGACY_MAX_PAYLOAD_BYTES,
    BLIND_MAX_PAYLOAD_BYTES,
    create_blank_carrier_image,
    create_carrier_image as create_blind_carrier_image,
    create_image_with_contents_of_file,
    create_image_with_data,
    default_options as default_blind_options,
    embed_bits,
    embed_image as blind_embed_image,
    embed_image_data,
    embed_raw_string,
    embed_watermark_image,
    encode_image_data,
    extract as blind_extract,
    extract_raw_bits,
    extract_raw_result,
    extract_raw_string,
    extract_watermark_image,
    generate_png_data as generate_blind_png_data,
    raw_bits_from_string,
    raw_string_bit_count,
    write_image_to_file,
    write_png_data_to_file as write_blind_png_data_to_file,
)
from .recovery import (
    CropMatch,
    CropSearchOptions,
    Quad,
    default_crop_search_options,
    estimate_crop_parameters,
    extract_crop_auto,
    extract_crop_auto_rotation_aware,
    extract_crop_auto_rotation_aware_with_timeout,
    extract_crop_auto_with_timeout,
    extract_crop_template,
    recover_crop,
    recover_perspective,
    recover_perspective_auto,
    recover_rotation,
    recover_rotation_auto,
    estimate_rotation_from_border,
    estimate_geometry_auto,
    apply_geometry,
    extract_geo_auto_with_timeout,
    GeometryEstimate,
    GEO_DEFAULT_TIMEOUT_SECONDS,
)
from .watermark import (
    CORE_ROBUST_MAX_PAYLOAD_BYTES,
    DEFAULT_CARRIER_SIZE,
    LEGACY_MAX_PAYLOAD_BYTES,
    MAX_PAYLOAD_BYTES,
    compact_json_data_fitting_capacity,
    compact_payload_data_fitting_capacity,
    create_carrier_image,
    default_options,
    embed_image,
    extract,
    extract_core_from_vote_averages,
    extended_max_payload_bytes,
    generate_png_data,
    recommended_payload_capacity,
    write_png_data_to_file,
)

__all__ = [
    "api_batch", "attack", "blind", "recovery", "watermark",
    "QCWatermarkError", "WatermarkOptions", "WatermarkResult",
    "BlindWatermarkOptions", "BlindWatermarkResult", "BlindWatermarkRawResult",
    "CropSearchOptions", "CropMatch", "Quad",
    "embed_image", "create_carrier_image", "generate_png_data", "write_png_data_to_file", "extract",
    "extended_max_payload_bytes", "recommended_payload_capacity",
    "compact_json_data_fitting_capacity", "compact_payload_data_fitting_capacity",
    "extract_core_from_vote_averages",
    "blind_embed_image", "embed_image_data", "embed_bits", "embed_raw_string",
    "embed_watermark_image", "blind_extract", "extract_raw_result", "extract_raw_string",
    "extract_raw_bits", "extract_watermark_image", "create_blind_carrier_image",
    "create_blank_carrier_image", "default_blind_options", "default_options",
    "raw_bits_from_string", "raw_string_bit_count", "create_image_with_data",
    "create_image_with_contents_of_file", "encode_image_data", "write_image_to_file",
    "estimate_crop_parameters", "recover_crop", "extract_crop_template",
    "recover_perspective", "recover_rotation", "recover_rotation_auto",
    "recover_perspective_auto", "extract_crop_auto", "extract_crop_auto_with_timeout",
    "extract_crop_auto_rotation_aware", "extract_crop_auto_rotation_aware_with_timeout",
    "default_crop_search_options",
    "crop", "crop_pixels", "resize", "bright", "shelter", "salt_pepper", "rotate",
    "cut_height", "cut_width", "cut_screenshot", "pad_to_size", "tile_to_size",
    "MAX_PAYLOAD_BYTES", "LEGACY_MAX_PAYLOAD_BYTES", "CORE_ROBUST_MAX_PAYLOAD_BYTES",
    "DEFAULT_CARRIER_SIZE", "BLIND_MAX_PAYLOAD_BYTES", "BLIND_LEGACY_MAX_PAYLOAD_BYTES",
    "BLIND_DEFAULT_CARRIER_SIZE",
    "WATERMARK_ERROR_DOMAIN", "BLIND_ERROR_DOMAIN", "ATTACK_ERROR_DOMAIN", "RECOVERY_ERROR_DOMAIN",
    "__version__",
]