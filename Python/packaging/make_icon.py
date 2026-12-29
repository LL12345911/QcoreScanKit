"""生成应用图标（PNG / ICO / macOS ICNS），不依赖外部素材。"""

from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
SIZE = 1024
# 对齐 macOS 应用图标网格：1024 画布中圆角方形主体占 824（四周留 100 透明边距），
# 避免 Dock 中图标顶满画布而显得比系统应用图标大一圈。
CONTENT_SIZE = 824
MARGIN = (SIZE - CONTENT_SIZE) // 2


def _render() -> Image.Image:
    content = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    # 纵向渐变背景
    grad = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 255))
    top, bottom = (37, 99, 235), (29, 78, 216)
    px = grad.load()
    for y in range(SIZE):
        t = y / (SIZE - 1)
        color = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)) + (255,)
        for x in range(SIZE):
            px[x, y] = color
    mask = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, SIZE, SIZE), radius=220, fill=255)
    content.paste(grad, (0, 0), mask)

    draw = ImageDraw.Draw(content)
    # 白色圆环 Q + 尾部
    draw.ellipse((282, 240, 742, 700), outline=(255, 255, 255, 255), width=92)
    draw.line((620, 590, 790, 770), fill=(255, 255, 255, 255), width=92)
    # 水印点
    draw.ellipse((452, 410, 572, 530), fill=(147, 197, 253, 255))

    img = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    scaled = content.resize((CONTENT_SIZE, CONTENT_SIZE), Image.Resampling.LANCZOS)
    img.paste(scaled, (MARGIN, MARGIN), scaled)
    return img


def _write_ico(img: Image.Image, path: Path) -> None:
    img.save(path, format="ICO", sizes=[(256, 256), (128, 128), (64, 64), (48, 48), (32, 32), (16, 16)])


def _write_icns(img: Image.Image, path: Path) -> None:
    if sys.platform != "darwin" or shutil.which("iconutil") is None:
        return
    iconset = HERE / "AppIcon.iconset"
    if iconset.exists():
        shutil.rmtree(iconset)
    iconset.mkdir(parents=True)
    specs = [
        (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
        (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
        (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
        (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
        (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
    ]
    for px, name in specs:
        img.resize((px, px), Image.Resampling.LANCZOS).save(iconset / name, format="PNG")
    try:
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(path)],
                       check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except Exception as exc:  # noqa: BLE001
        print(f"[warn] 生成 ICNS 失败：{exc}")
    finally:
        shutil.rmtree(iconset, ignore_errors=True)


def main() -> int:
    img = _render()
    png_path = HERE / "app_icon.png"
    ico_path = HERE / "app_icon.ico"
    icns_path = HERE / "app_icon.icns"
    img.save(png_path, format="PNG")
    _write_ico(img, ico_path)
    if sys.platform == "darwin":
        _write_icns(img, icns_path)
    print(f"图标已生成：{png_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())