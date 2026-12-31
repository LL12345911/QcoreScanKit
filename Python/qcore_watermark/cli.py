"""命令行工具：qcore-toolkit（别名 qcore-watermark）/ python -m qcore_watermark。"""

from __future__ import annotations

import argparse
import json
import sys
import time
from typing import Optional

from . import attack, blind, recovery, watermark
from ._image import create_gray_image
from .errors import (
    BlindWatermarkOptions,
    QCWatermarkError,
    WatermarkOptions,
)


def _print_result(result, as_json: bool) -> int:
    if result is None:
        if as_json:
            print(json.dumps({"success": False, "error": "未检测到水印"}, ensure_ascii=False))
        else:
            print("未检测到水印")
        return 1
    data = result.json_dict()
    if as_json:
        print(json.dumps({"success": True, "result": data}, ensure_ascii=False, indent=2))
    else:
        print(f"文本: {result.text}")
        algorithm = getattr(result, "algorithm", None)
        if algorithm is None:
            print(f"置信度: {result.confidence:.4f}  分块: {result.block_count}  帧位: {result.frame_bits}")
        else:
            print(f"置信度: {result.confidence:.4f}  分块: {result.block_count}  算法: {algorithm}  帧位: {result.frame_bits}")
    return 0


def _parse_int_pair(text: str):
    parts = text.lower().replace("x", ",").split(",")
    return int(parts[0]), int(parts[1])


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="qcore-watermark", description="Qcore 工具集命令行（QcoreScanKit Python 版，与 iOS 端双向兼容）")
    sub = parser.add_subparsers(dest="command", required=True)

    # 高层生成/提取
    gen = sub.add_parser("generate", help="生成带隐藏水印的图片")
    gen.add_argument("payload", help="要嵌入的文本")
    gen.add_argument("-o", "--output", required=True)
    gen.add_argument("--size", default="0x0", help="载体尺寸，如 600x600；0x0 使用默认")
    gen.add_argument("--algorithm", choices=["dct", "blind"], default="dct")
    gen.add_argument("--strength", type=float, default=24.0)
    gen.add_argument("--luma-only", action="store_true")
    gen.add_argument("--jpeg", action="store_true", help="另外保存同名 .jpg（用于测试有损压缩）")

    ext = sub.add_parser("extract", help="从图片提取隐藏水印")
    ext.add_argument("image")
    ext.add_argument("--json", action="store_true")
    ext.add_argument("--geometry-search", action="store_true",
                     help="常规回退链失败后追加小角度旋转±5°/裁剪/留白自动恢复（默认关闭）")
    ext.add_argument("--geometry-timeout", type=float, default=3.0, help="几何恢复阶段时间预算（秒）")

    lgen = sub.add_parser("layers-generate", help="同图叠加标准 DCT 水印层 + 抗攻击盲水印层（两层可同时提取）")
    lgen.add_argument("--dct-payload", required=True, help="标准 DCT 层载荷（≤58 字节）")
    lgen.add_argument("--blind-payload", required=True, help="抗攻击盲水印层载荷（≤58 字节）")
    lgen.add_argument("--size", default="600x600", help="载体尺寸，如 600x600")
    lgen.add_argument("-o", "--output", required=True)

    lext = sub.add_parser("layers-extract", help="提取同图中的全部水印层（标准 DCT + 抗攻击盲水印）")
    lext.add_argument("image")
    lext.add_argument("--json", action="store_true")

    cap = sub.add_parser("capacity", help="查询容量")
    cap.add_argument("--size", default="600x600")

    # GIF 动图水印（逐帧盲水印）
    ggen = sub.add_parser("gif-generate", help="给 GIF 动图逐帧嵌入盲水印并重新编码输出")
    ggen.add_argument("image", help="输入 GIF 动图路径")
    ggen.add_argument("payload", help="要嵌入的文本（开启 --ecc 时 ≤44 字节，否则 ≤58 字节）")
    ggen.add_argument("-o", "--output", required=True)
    ggen.add_argument("--ecc", action="store_true", help="开启帧级 Reed-Solomon 纠错（v3 帧），建议用于 GIF 重编码")
    ggen.add_argument("--headroom", action="store_true", help="开启饱和块余量压缩")

    gext = sub.add_parser("gif-extract", help="从 GIF 动图逐帧提取盲水印（帧间投票）")
    gext.add_argument("image", help="GIF 动图路径")
    gext.add_argument("--ecc", action="store_true")
    gext.add_argument("--headroom", action="store_true")
    gext.add_argument("--json", action="store_true")

    # 视频水印（逐帧盲水印，依赖本机 ffmpeg/ffprobe）
    vgen = sub.add_parser("video-generate", help="给视频逐帧嵌入盲水印并重新编码输出（需 ffmpeg）")
    vgen.add_argument("image", help="输入视频路径（mp4/mov 等）")
    vgen.add_argument("payload", help="要嵌入的文本")
    vgen.add_argument("-o", "--output", required=True)
    vgen.add_argument("--ecc", action="store_true", help="开启帧级 Reed-Solomon 纠错（v3 帧）")
    vgen.add_argument("--headroom", action="store_true", help="开启饱和块余量压缩")
    vgen.add_argument("--crf", type=int, default=18)

    vext = sub.add_parser("video-extract", help="从视频逐帧提取盲水印（帧间投票，需 ffmpeg）")
    vext.add_argument("image", help="视频路径")
    vext.add_argument("--ecc", action="store_true")
    vext.add_argument("--headroom", action="store_true")
    vext.add_argument("--max-frames", type=int, default=0, help="最多采样帧数，0 表示全部帧")
    vext.add_argument("--json", action="store_true")

    # 底层盲水印
    bgen = sub.add_parser("blind-generate", help="生成抗攻击盲水印载体图")
    bgen.add_argument("payload")
    bgen.add_argument("-o", "--output", required=True)
    bgen.add_argument("--size", default="0x0")
    bgen.add_argument("--d1", type=float, default=36.0)
    bgen.add_argument("--d2", type=float, default=20.0)
    bgen.add_argument("--password-image", type=int, default=1)
    bgen.add_argument("--password-watermark", type=int, default=1)
    bgen.add_argument("--fast", action="store_true")
    bgen.add_argument("--luma-only", action="store_true")
    bgen.add_argument("--adaptive", action="store_true")

    bext = sub.add_parser("blind-extract", help="提取抗攻击盲水印固定帧")
    bext.add_argument("image")
    bext.add_argument("--d1", type=float, default=36.0)
    bext.add_argument("--d2", type=float, default=20.0)
    bext.add_argument("--password-image", type=int, default=1)
    bext.add_argument("--password-watermark", type=int, default=1)
    bext.add_argument("--fast", action="store_true")
    bext.add_argument("--luma-only", action="store_true")
    bext.add_argument("--adaptive", action="store_true")
    bext.add_argument("--json", action="store_true")

    conf = sub.add_parser("blind-confidence", help="提取盲水印并输出逐瓦片解码一致度图与低置信（疑似篡改/遮挡）区域")
    conf.add_argument("image")
    conf.add_argument("--d1", type=float, default=36.0)
    conf.add_argument("--d2", type=float, default=20.0)
    conf.add_argument("--password-image", type=int, default=1)
    conf.add_argument("--password-watermark", type=int, default=1)
    conf.add_argument("--fast", action="store_true")
    conf.add_argument("--luma-only", action="store_true")
    conf.add_argument("--adaptive", action="store_true")
    conf.add_argument("--threshold", type=float, default=blind.BLIND_CONFIDENCE_DEFAULT_LOW_THRESHOLD)
    conf.add_argument("--min-cells", type=int, default=4)
    conf.add_argument("--json", action="store_true")

    raw = sub.add_parser("blind-embed-raw", help="嵌入自由水印文本或水印图片")
    raw.add_argument("image")
    raw.add_argument("-o", "--output", required=True)
    raw.add_argument("--text")
    raw.add_argument("--watermark-image")
    raw.add_argument("--fast", action="store_true")
    raw.add_argument("--adaptive", action="store_true")

    rext = sub.add_parser("blind-extract-raw", help="提取自由水印")
    rext.add_argument("image")
    rext.add_argument("--bits", type=int, required=True)
    rext.add_argument("--output-image")
    rext.add_argument("--size", help="提取水印图片时的宽x高")
    rext.add_argument("--json", action="store_true")

    # 攻击模拟
    atk = sub.add_parser("attack", help="盲水印攻击模拟")
    atk.add_argument("image")
    atk.add_argument("-o", "--output", required=True)
    atk.add_argument("--kind", required=True, choices=[
        "crop", "crop-pixels", "resize", "bright", "shelter", "salt-pepper",
        "rotate", "cut-height", "cut-width", "cut-screenshot", "pad", "tile"])
    atk.add_argument("--rect", help="crop/cut-screenshot 归一化 x,y,w,h；crop-pixels 像素 x,y,w,h")
    atk.add_argument("--scale", type=float, default=1.0)
    atk.add_argument("--size", help="resize/pad/tile 的宽x高")
    atk.add_argument("--ratio", type=float, default=0.5)
    atk.add_argument("--count", type=int, default=1)
    atk.add_argument("--seed", type=int, default=0)
    atk.add_argument("--angle", type=float, default=45.0)
    atk.add_argument("--resize-ratio", type=float, default=0.6)

    # 恢复
    rec = sub.add_parser("recover", help="盲水印几何恢复")
    rec.add_argument("kind", choices=[
        "estimate-crop", "recover-crop", "extract-crop", "perspective",
        "rotation", "rotation-auto", "perspective-auto", "crop-auto"])
    rec.add_argument("image")
    rec.add_argument("--template", help="estimate-crop/recover-crop/extract-crop 的模板图")
    rec.add_argument("--rect", help="裁剪像素矩形 x1,y1,x2,y2")
    rec.add_argument("--original-size", help="原图尺寸 WxH")
    rec.add_argument("--output", help="恢复图输出路径")
    rec.add_argument("--corners", help="透视四角 x1,y1,x2,y2,x3,y3,x4,y4（左上/右上/左下/右下）")
    rec.add_argument("--output-size", help="输出尺寸 WxH")
    rec.add_argument("--angle", type=float)
    rec.add_argument("--timeout", type=float, default=0.0)
    rec.add_argument("--rotation-aware", action="store_true")
    rec.add_argument("--json", action="store_true")

    # 纯文本盲水印（零宽字符）
    temb = sub.add_parser("text-embed", help="把水印嵌入纯文本文件（不可见零宽字符）")
    temb.add_argument("input", help="原始文本文件（UTF-8）")
    temb.add_argument("payload", help="水印载荷文本")
    temb.add_argument("-o", "--output", help="输出文本文件路径；缺省输出到标准输出")
    temb.add_argument("--password", default="", help="可选密码，提取时需一致")
    temb.add_argument("--position", default="end",
                      help="end/start/auto 或插入字符位置（整数）")
    temb.add_argument("--repeat", type=int, default=1, help="冗余副本数（1-9）")
    temb.add_argument("--keep-existing", action="store_true",
                      help="嵌入前不清理原有零宽标记")

    tex = sub.add_parser("text-extract", help="从纯文本文件提取零宽盲水印")
    tex.add_argument("input", help="含水印文本文件（UTF-8）")
    tex.add_argument("--password", default="", help="可选密码，需与嵌入时一致")
    tex.add_argument("--json", action="store_true")
    tex.add_argument("-o", "--output", help="可选：把提取载荷写入文件")

    trm = sub.add_parser("text-remove", help="移除纯文本中的零宽水印标记")
    trm.add_argument("input", help="输入文本文件（UTF-8）")
    trm.add_argument("-o", "--output", help="输出文本文件路径；缺省输出到标准输出")

    # 硬字幕 / 局部遮挡移除（ROI 掩码修复）
    for cmd_name, video_mode in (("subtitle-remove-image", False),
                                 ("subtitle-remove-video", True)):
        p = sub.add_parser(cmd_name, help="区域掩码修复移除硬字幕/局部遮挡文字" if video_mode
                           else "区域掩码修复移除图片中的字幕/局部文字")
        p.add_argument("input", help="输入视频/图片文件")
        p.add_argument("-o", "--output", required=True, help="输出文件（不可与输入相同）")
        p.add_argument("-r", "--region", action="append", default=[],
                       metavar="X,Y,W,H", help="修复区域，可重复指定")
        p.add_argument("--dilate", type=int, default=4, help="掩码外扩像素（默认 4）")
        p.add_argument("--backend", default="classical",
                       help="修复后端：classical（默认）/ opencv / external")
        p.add_argument("--radius", type=int, default=3, help="opencv 修复半径")
        p.add_argument("--inpaint-command", dest="inpaint_command", nargs="+",
                       default=[], help="external 后端命令，后接 frame.png mask.png output.png")
        p.add_argument("--detect-backend", default="none",
                       help="视频检测后端：none（默认，手填区域）/ external")
        p.add_argument("--detect-command", dest="detect_command", nargs="+",
                       default=[], help="external 检测命令，后接 frame.png regions.json")
        p.add_argument("--sample-step", default="auto",
                       help="检测采样步长：auto 或 >=1 的整数")
        p.add_argument("--scene-threshold", type=float, default=0.35,
                       help="场景切换阈值（0..1，默认 0.35）")
        p.add_argument("--timeout", type=float, default=0.0, help="超时秒数，0 表示不限")
        if video_mode:
            p.add_argument("--crf", type=int, default=18, help="libx264 CRF（默认 18）")
            p.add_argument("--preset", default="medium", help="libx264 preset")
            p.add_argument("--no-audio", action="store_true", help="不保留原音轨")
    # 条码解码
    dec = sub.add_parser("decode", help="识别图片中的二维码、一维码、二维矩阵码与 MaxiCode")
    dec.add_argument("image")
    dec.add_argument("--effort", choices=["fast", "balanced", "deep"], default="balanced",
                     help="识别强度，默认 balanced；复杂图片可使用 deep")
    dec.add_argument("--types", default="",
                     help="码制范围，逗号分隔：qr,1d,2d,datamatrix,aztec,pdf417,maxicode（默认全部）")
    dec.add_argument("--single", action="store_true", help="仅返回一条最可靠结果（默认多码）")
    dec.add_argument("--max-results", type=int, default=0, help="最多返回结果数，0 不限制")
    dec.add_argument("--json", action="store_true")
    return parser


def _barcode_to_dict(item) -> dict:
    return {
        "text": item.text,
        "symbology": item.symbology,
        "raw_bytes_hex": bytes(item.raw_bytes or b"").hex(),
        "points": [[float(x), float(y)] for x, y in (item.points or ())],
        "orientation": float(item.orientation),
        "is_mirrored": bool(item.is_mirrored),
        "version": int(item.version),
        "ec_level": item.ec_level,
        "mask": int(item.mask),
        "addon_text": item.addon_text,
        "corrections": int(item.corrections),
    }


def _opts_from_args(args) -> BlindWatermarkOptions:
    return BlindWatermarkOptions(d1=args.d1, d2=args.d2, password_image=args.password_image,
                                 password_watermark=args.password_watermark,
                                 fast_mode=getattr(args, "fast", False),
                                 luma_only=getattr(args, "luma_only", False),
                                 adaptive_strength=getattr(args, "adaptive", False))


def main(argv: Optional[list[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        if args.command == "generate":
            w, h = _parse_int_pair(args.size)
            opts = WatermarkOptions(strength=args.strength,
                                    algorithm=1 if args.algorithm == "blind" else 0,
                                    luma_only=args.luma_only)
            img = watermark.create_carrier_image(args.payload, w, h, opts)
            blind.write_image_to_file(img, args.output)
            if args.jpeg:
                import os
                base = os.path.splitext(args.output)[0]
                blind.write_image_to_file(img, base + ".jpg", 0.88)
            print(f"已生成: {args.output}")
            return 0
        if args.command == "extract":
            with open(args.image, "rb") as f:
                data = f.read()
            result = watermark.extract(data, error_on_failure=True,
                                       geometry_search=bool(getattr(args, "geometry_search", False)),
                                       geometry_timeout=float(getattr(args, "geometry_timeout", 3.0)))
            return _print_result(result, args.json)
        if args.command == "decode":
            from .decoder import DecodeOptions, decode
            types = [t.strip() for t in str(args.types).split(",") if t.strip()] or None
            opts = DecodeOptions(effort=args.effort, multi=not args.single,
                                 max_results=max(0, int(args.max_results)))
            started = time.perf_counter()
            results = decode(args.image, opts, symbologies=types)
            elapsed_ms = (time.perf_counter() - started) * 1000.0
            if args.json:
                print(json.dumps({
                    "success": bool(results),
                    "elapsed_ms": round(elapsed_ms, 2),
                    "effort": args.effort,
                    "results": [_barcode_to_dict(item) for item in results],
                }, ensure_ascii=False, indent=2))
            elif results:
                for idx, item in enumerate(results, 1):
                    meta = []
                    if getattr(item, "version", 0):
                        meta.append(f"v{item.version}")
                    if getattr(item, "ec_level", ""):
                        meta.append(str(item.ec_level))
                    if getattr(item, "corrections", 0):
                        meta.append(f"corrections={item.corrections}")
                    suffix = f" ({', '.join(meta)})" if meta else ""
                    print(f"[{idx}] {item.symbology}{suffix}: {item.text}")
                print(f"共 {len(results)} 条，耗时 {elapsed_ms:.1f} ms")
            else:
                print(f"未识别到条码（耗时 {elapsed_ms:.1f} ms）")
            return 0 if results else 1
        if args.command == "layers-generate":
            from . import blind as _blind
            w, h = _parse_int_pair(args.size)
            base = _blind.create_blank_carrier_image(w, h)
            layers = [watermark.WatermarkLayer(args.dct_payload, 0),
                      watermark.WatermarkLayer(args.blind_payload, 1)]
            out = watermark.embed_layers(base, layers)
            blind.write_image_to_file(out, args.output)
            print(f"已生成: {args.output}（标准 DCT 层 + 盲水印层）")
            return 0
        if args.command == "layers-extract":
            with open(args.image, "rb") as f:
                data = f.read()
            results = watermark.extract_layers(data)
            if args.json:
                print(json.dumps({"success": bool(results),
                                  "layers": [r.json_dict() | {"algorithm": int(r.algorithm)} for r in results]},
                                 ensure_ascii=False, indent=2))
            elif results:
                for item in results:
                    name = "标准 DCT" if int(item.algorithm) == 0 else "抗攻击盲水印"
                    print(f"[{name}] {item.text}")
            else:
                print("未检测到水印")
            return 0 if results else 1
        if args.command == "capacity":
            w, h = _parse_int_pair(args.size)
            print(f"尺寸 {w}x{h}: 标准DCT最大58字节(27..58用512-bit帧)，盲水印核心重复帧最大120字节，"
                  f"扩展最大 {watermark.extended_max_payload_bytes(w, h)} 字节，"
                  f"推荐最大 {watermark.recommended_payload_capacity(w, h)} 字节")
            return 0
        if args.command == "gif-generate":
            from . import animated
            opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=args.ecc,
                                         saturation_headroom=args.headroom)
            with open(args.image, "rb") as f:
                src = f.read()
            img = animated.embed_animated(src, args.payload, opts)
            img.save(args.output, format="GIF", save_all=True)
            print(f"已生成: {args.output}（{getattr(img, 'n_frames', 1)} 帧）")
            return 0
        if args.command == "gif-extract":
            from . import animated
            opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=args.ecc,
                                         saturation_headroom=args.headroom)
            with open(args.image, "rb") as f:
                src = f.read()
            result = animated.extract_animated(src, opts)
            if result is None:
                if args.json:
                    print(json.dumps({"success": False}, ensure_ascii=False))
                else:
                    print("未检测到水印")
                return 1
            if args.json:
                print(json.dumps({
                    "success": True,
                    "text": result.text,
                    "frame_index": result.frame_index,
                    "votes": result.votes,
                    "total_frames": result.total_frames,
                    "matched_frames": list(result.matched_frames),
                    "frame_bits": result.frame_bits,
                }, ensure_ascii=False, indent=2))
            else:
                print(f"文本: {result.text}")
                print(f"匹配帧: {result.votes}/{result.total_frames}（帧位 {result.frame_bits}）")
            return 0
        if args.command == "video-generate":
            from . import video
            opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=args.ecc,
                                         saturation_headroom=args.headroom)
            info = video.embed_video(args.image, args.output, args.payload, opts, crf=args.crf)
            print(f"已生成: {args.output}（{info.width}x{info.height}，{info.n_frames} 帧，{float(info.fps):.3g} fps）")
            return 0
        if args.command == "video-extract":
            from . import video
            opts = BlindWatermarkOptions(visibility_optimized=True, frame_ecc=args.ecc,
                                         saturation_headroom=args.headroom)
            result = video.extract_video(args.image, opts, max_frames=args.max_frames)
            if result is None:
                if args.json:
                    print(json.dumps({"success": False}, ensure_ascii=False))
                else:
                    print("未检测到水印")
                return 1
            if args.json:
                print(json.dumps({
                    "success": True,
                    "text": result.text,
                    "frame_index": result.frame_index,
                    "votes": result.votes,
                    "total_frames": result.total_frames,
                    "matched_frames": list(result.matched_frames),
                    "frame_bits": result.frame_bits,
                }, ensure_ascii=False, indent=2))
            else:
                print(f"文本: {result.text}")
                print(f"匹配帧: {result.votes}/{result.total_frames}（帧位 {result.frame_bits}）")
            return 0
        if args.command == "blind-generate":
            w, h = _parse_int_pair(args.size)
            opts = _opts_from_args(args)
            img = blind.create_carrier_image(args.payload, w, h, opts)
            blind.write_image_to_file(img, args.output)
            print(f"已生成: {args.output}")
            return 0
        if args.command == "blind-extract":
            with open(args.image, "rb") as f:
                data = f.read()
            result = blind.extract(data, _opts_from_args(args))
            return _print_result(result, args.json)
        if args.command == "blind-confidence":
            opts = BlindWatermarkOptions(d1=args.d1, d2=args.d2,
                                         password_image=args.password_image,
                                         password_watermark=args.password_watermark,
                                         fast_mode=args.fast, luma_only=args.luma_only,
                                         adaptive_strength=args.adaptive)
            with open(args.image, "rb") as f:
                data = f.read()
            conf_map = blind.extract_confidence_map(data, opts, low_threshold=args.threshold)
            if conf_map is None:
                if args.json:
                    print(json.dumps({"success": False}, ensure_ascii=False))
                else:
                    print("未检测到水印")
                return 1
            regions = conf_map.tampered_regions(args.threshold, args.min_cells)
            if args.json:
                payload = conf_map.json_dict(args.threshold, args.min_cells)
                payload["success"] = True
                print(json.dumps(payload, ensure_ascii=False, indent=2))
            else:
                print(f"文本: {conf_map.text}")
                print(f"一致度均值: {conf_map.mean:.4f}  低置信占比: {conf_map.low_ratio:.4f} "
                      f"（阈值 {conf_map.low_threshold:.2f}，瓦片 {conf_map.block_rows}×{conf_map.block_cols}）")
                if regions:
                    print("疑似篡改/遮挡区域（像素框，x1,y1,x2,y2）：")
                    for r0, c0, r1, c1 in regions:
                        print(f"  ({c0 * 8}, {r0 * 8}, {c1 * 8}, {r1 * 8})")
                else:
                    print("未发现低置信区域")
            return 0
        if args.command == "blind-embed-raw":
            with open(args.image, "rb") as f:
                data = f.read()
            opts = _opts_from_args(args)
            if args.watermark_image:
                with open(args.watermark_image, "rb") as f:
                    wm_data = f.read()
                img = blind.embed_watermark_image(data, wm_data, opts)
            elif args.text is not None:
                img = blind.embed_raw_string(data, args.text, opts)
            else:
                print("必须指定 --text 或 --watermark-image", file=sys.stderr)
                return 2
            blind.write_image_to_file(img, args.output)
            print(f"已生成: {args.output}")
            return 0
        if args.command == "blind-extract-raw":
            with open(args.image, "rb") as f:
                data = f.read()
            opts = _opts_from_args(args)
            if args.output_image:
                w, h = _parse_int_pair(args.size or "0x0")
                img = blind.extract_watermark_image(data, w, h, opts)
                blind.write_image_to_file(img, args.output_image)
                print(f"水印图片已保存: {args.output_image}")
                return 0
            result = blind.extract_raw_result(data, args.bits, opts)
            if args.json:
                print(json.dumps(result.json_dict(), ensure_ascii=False, indent=2))
            else:
                print(f"文本: {result.text}")
                print(f"比特: {''.join('1' if (b & 1) else '0' for b in result.bits)}")
                print(f"置信度: {result.confidence:.4f}")
            return 0
        if args.command == "attack":
            with open(args.image, "rb") as f:
                src = f.read()
            if args.kind == "crop":
                rect = [float(v) for v in args.rect.replace("x", ",").split(",")]
                img = attack.crop(src, tuple(rect), args.scale)
            elif args.kind == "crop-pixels":
                rect = [float(v) for v in args.rect.replace("x", ",").split(",")]
                img = attack.crop_pixels(src, tuple(rect), args.scale)
            elif args.kind == "resize":
                w, h = _parse_int_pair(args.size)
                img = attack.resize(src, w, h)
            elif args.kind == "bright":
                img = attack.bright(src, args.ratio)
            elif args.kind == "shelter":
                img = attack.shelter(src, args.ratio, args.count, args.seed)
            elif args.kind == "salt-pepper":
                img = attack.salt_pepper(src, args.ratio, args.seed)
            elif args.kind == "rotate":
                img = attack.rotate(src, args.angle)
            elif args.kind == "cut-height":
                img = attack.cut_height(src, args.ratio)
            elif args.kind == "cut-width":
                img = attack.cut_width(src, args.ratio)
            elif args.kind == "cut-screenshot":
                rect = [float(v) for v in args.rect.replace("x", ",").split(",")]
                img = attack.cut_screenshot(src, tuple(rect), args.resize_ratio)
            elif args.kind == "pad":
                w, h = _parse_int_pair(args.size)
                img = attack.pad_to_size(src, w, h)
            else:
                w, h = _parse_int_pair(args.size)
                img = attack.tile_to_size(src, w, h)
            blind.write_image_to_file(img, args.output)
            print(f"已生成: {args.output}")
            return 0
        if args.command == "recover":
            with open(args.image, "rb") as f:
                src = f.read()
            if args.kind == "estimate-crop":
                with open(args.template, "rb") as f:
                    tpl = f.read()
                match = recovery.estimate_crop_parameters(src, tpl)
                print(json.dumps(match.json_dict(), ensure_ascii=False, indent=2))
                return 0
            if args.kind == "recover-crop":
                rect = [float(v) for v in args.rect.replace("x", ",").split(",")]
                ow, oh = _parse_int_pair(args.original_size)
                img = recovery.recover_crop(src, tuple(rect), (ow, oh))
                blind.write_image_to_file(img, args.output)
                print(f"已生成: {args.output}")
                return 0
            if args.kind == "extract-crop":
                rect = [float(v) for v in args.rect.replace("x", ",").split(",")]
                ow, oh = _parse_int_pair(args.original_size)
                result = recovery.extract_crop_template(src, tuple(rect), (ow, oh))
                return _print_result(result, args.json)
            if args.kind == "perspective":
                vals = [float(v) for v in args.corners.replace("x", ",").split(",")]
                quad = recovery.Quad(tuple(vals[0:2]), tuple(vals[2:4]), tuple(vals[4:6]), tuple(vals[6:8]))
                ow, oh = _parse_int_pair(args.output_size)
                img = recovery.recover_perspective(src, quad, (ow, oh))
                blind.write_image_to_file(img, args.output)
                print(f"已生成: {args.output}")
                return 0
            if args.kind == "rotation":
                ow, oh = _parse_int_pair(args.output_size)
                img = recovery.recover_rotation(src, args.angle, (ow, oh))
                blind.write_image_to_file(img, args.output)
                print(f"已生成: {args.output}")
                return 0
            if args.kind == "rotation-auto":
                ow, oh = _parse_int_pair(args.output_size)
                img, angle = recovery.recover_rotation_auto(src, (ow, oh))
                blind.write_image_to_file(img, args.output)
                print(f"已生成: {args.output}  角度: {angle}")
                return 0
            if args.kind == "perspective-auto":
                ow, oh = _parse_int_pair(args.output_size)
                img, quad = recovery.recover_perspective_auto(src, (ow, oh))
                blind.write_image_to_file(img, args.output)
                print(f"已生成: {args.output}  四角: {quad}")
                return 0
            if args.kind == "crop-auto":
                if args.rotation_aware:
                    if args.timeout > 0:
                        result = recovery.extract_crop_auto_rotation_aware_with_timeout(src, args.timeout)
                    else:
                        result = recovery.extract_crop_auto_rotation_aware(src)
                else:
                    if args.timeout > 0:
                        result = recovery.extract_crop_auto_with_timeout(src, args.timeout)
                    else:
                        result = recovery.extract_crop_auto(src)
                return _print_result(result, args.json)
        if args.command == "text-embed":
            from .text import TextWatermarkOptions, embed_text
            with open(args.input, "r", encoding="utf-8") as f:
                source = f.read()
            position = args.position
            if position not in ("end", "start", "auto"):
                try:
                    position = int(position)
                except ValueError:
                    print("错误: position 必须是 end/start/auto 或整数", file=sys.stderr)
                    return 2
            try:
                opts = TextWatermarkOptions(password=args.password, position=position,
                                            repeat=args.repeat,
                                            strip_existing=not args.keep_existing)
                embedded = embed_text(source, args.payload, opts)
            except (ValueError, TypeError) as exc:
                print(f"错误: {exc}", file=sys.stderr)
                return 2
            if args.output:
                with open(args.output, "w", encoding="utf-8", newline="") as f:
                    f.write(embedded)
                print(f"已生成: {args.output}")
            else:
                print(embedded)
            return 0
        if args.command == "text-extract":
            from .text import TextWatermarkOptions, extract_text
            with open(args.input, "r", encoding="utf-8") as f:
                content = f.read()
            result = extract_text(content, TextWatermarkOptions(password=args.password))
            if result is None:
                if args.json:
                    print(json.dumps({"success": False}, ensure_ascii=False))
                else:
                    print("未检测到有效文本水印")
                return 1
            payload = result.payload
            try:
                payload_text = payload.decode("utf-8")
            except UnicodeDecodeError:
                payload_text = None
            if args.output:
                with open(args.output, "wb") as f:
                    f.write(payload)
            if args.json:
                print(json.dumps({
                    "success": True,
                    "payload_text": payload_text,
                    "payload_hex": payload.hex(),
                    "frame_version": result.frame_version,
                    "confidence": result.confidence,
                }, ensure_ascii=False, indent=2))
            elif payload_text is not None:
                print(payload_text)
            else:
                print(f"载荷(hex): {payload.hex()}")
            return 0
        if args.command == "text-remove":
            from .text import remove_text_watermark
            with open(args.input, "r", encoding="utf-8") as f:
                content = f.read()
            cleaned = remove_text_watermark(content)
            if args.output:
                with open(args.output, "w", encoding="utf-8", newline="") as f:
                    f.write(cleaned)
                print(f"已生成: {args.output}")
            else:
                print(cleaned)
            return 0
        if args.command in ("subtitle-remove-image", "subtitle-remove-video"):
            from .subtitle_removal import (
                RegionMask,
                SubtitleRemovalOptions,
                remove_subtitle_image,
                remove_subtitle_video,
            )
            regions = []
            for raw in args.region:
                try:
                    parts = [int(v) for v in raw.replace(" ", "").split(",")]
                except ValueError:
                    print(f"错误: 区域格式应为 X,Y,W,H：{raw}", file=sys.stderr)
                    return 2
                if len(parts) != 4:
                    print(f"错误: 区域格式应为 X,Y,W,H：{raw}", file=sys.stderr)
                    return 2
                try:
                    regions.append(RegionMask(*parts))
                except ValueError as exc:
                    print(f"错误: {exc}", file=sys.stderr)
                    return 2
            try:
                sample_step: object = "auto"
                raw_step = str(args.sample_step).strip()
                if raw_step != "auto":
                    try:
                        sample_step = int(raw_step)
                    except ValueError:
                        print("错误: --sample-step 必须是 auto 或正整数", file=sys.stderr)
                        return 2
                opts = SubtitleRemovalOptions(
                    enabled=True,
                    regions=tuple(regions),
                    mask_dilate=args.dilate,
                    inpaint_backend=args.backend,
                    inpaint_command=tuple(args.inpaint_command or ()),
                    inpaint_radius=args.radius,
                    detect_backend=args.detect_backend,
                    detect_command=tuple(args.detect_command or ()),
                    sample_step=sample_step,
                    scene_cut_threshold=args.scene_threshold,
                    timeout_seconds=args.timeout,
                    ffmpeg=getattr(args, "ffmpeg", "ffmpeg"),
                    ffprobe=getattr(args, "ffprobe", "ffprobe"),
                )
                if args.command == "subtitle-remove-image":
                    result = remove_subtitle_image(args.input, args.output, opts)
                else:
                    opts = SubtitleRemovalOptions(
                        enabled=True,
                        regions=tuple(regions),
                        mask_dilate=args.dilate,
                        inpaint_backend=args.backend,
                        inpaint_command=tuple(args.inpaint_command or ()),
                        inpaint_radius=args.radius,
                        detect_backend=args.detect_backend,
                        detect_command=tuple(args.detect_command or ()),
                        sample_step=sample_step,
                        scene_cut_threshold=args.scene_threshold,
                        crf=args.crf,
                        preset=args.preset,
                        preserve_audio=not args.no_audio,
                        timeout_seconds=args.timeout,
                    )
                    result = remove_subtitle_video(args.input, args.output, opts)
            except (ValueError, TypeError, FileNotFoundError, QCWatermarkError) as exc:
                print(f"错误: {exc}", file=sys.stderr)
                return 2
            print(f"已生成: {result.output_path}（处理 {result.frames_processed} 帧）")
            return 0
        parser.print_help()
        return 2
    except ValueError as exc:
        if args.command != "decode":
            raise
        if getattr(args, "json", False):
            print(json.dumps({"success": False, "error": str(exc)}, ensure_ascii=False))
        else:
            print(f"错误: {exc}", file=sys.stderr)
        return 2
    except QCWatermarkError as exc:
        if getattr(args, "json", False):
            print(json.dumps({"success": False, "error": str(exc), "code": exc.code}, ensure_ascii=False))
        else:
            print(f"错误: {exc}", file=sys.stderr)
        return 1
    except FileNotFoundError as exc:
        print(f"错误: 文件不存在 {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())