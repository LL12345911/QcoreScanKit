"""桌面打包脚本的架构识别与交叉产物静态校验测试。"""

import struct
import sys
import tempfile
import unittest
from pathlib import Path

PACKAGING_DIR = Path(__file__).resolve().parents[1] / "packaging"
if str(PACKAGING_DIR) not in sys.path:
    sys.path.insert(0, str(PACKAGING_DIR))

import package as pkg  # noqa: E402


def _macho(cpu: int, subtype: int = 0) -> bytes:
    return b"\xcf\xfa\xed\xfe" + struct.pack("<II", cpu, subtype) + b"\x00" * 56


def _pe(machine: int) -> bytes:
    data = bytearray(0x200)
    data[0:2] = b"MZ"
    struct.pack_into("<I", data, 0x3C, 0x80)
    data[0x80:0x84] = b"PE\x00\x00"
    struct.pack_into("<H", data, 0x84, machine)
    return bytes(data)


def _elf(machine: int) -> bytes:
    data = bytearray(64)
    data[0:4] = b"\x7fELF"
    data[4] = 2
    data[5] = 1
    struct.pack_into("<H", data, 18, machine)
    return bytes(data)


class PackagingTests(unittest.TestCase):
    def test_binary_arch_detection(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cases = {
                "mach_x64": (_macho(0x01000007), "x64"),
                "mach_arm64": (_macho(0x0100000C), "arm64"),
                "mach_arm64e": (_macho(0x0100000C, 2), "arm64e"),
                "mach_arm64e_x1": (_macho(0x0100000C, 12), "arm64e.x1"),
                "pe_x64": (_pe(0x8664), "x64"),
                "pe_arm64": (_pe(0xAA64), "arm64"),
                "elf_x64": (_elf(62), "x64"),
                "elf_arm64": (_elf(183), "arm64"),
                "elf_armv7": (_elf(40), "armv7"),
                "elf_riscv64": (_elf(243), "riscv64"),
                "elf_loongarch64": (_elf(258), "loongarch64"),
            }
            for name, (data, expected) in cases.items():
                path = root / name
                path.write_bytes(data)
                self.assertEqual(pkg._binary_arch(path), expected, name)

    def test_resolve_arches_all(self):
        self.assertEqual(pkg.resolve_arches("all", "macos"), ["x64", "arm64", "arm64e.x1"])
        self.assertEqual(pkg.resolve_arches("arm64e.x1", "macos"), ["arm64e.x1"])
        self.assertEqual(pkg.normalize_arch("arm64e.x1"), "arm64e.x1")
        self.assertEqual(pkg.conda_platform("macos", "arm64e.x1"), "osx-arm64")
        self.assertEqual(pkg.runtime_arch_for("macos", "arm64e.x1"), "arm64")
        self.assertEqual(pkg.resolve_arches("all", "windows"), ["x64", "arm64"])
        self.assertEqual(pkg.resolve_arches("all", "linux"), ["x64", "arm64"])
        self.assertIn("loongarch64", pkg.resolve_arches("all", "linux-musl"))

    def _make_macos_bundle(self, root: Path, arch: str = "x64"):
        app = root / "QcoreToolkit.app"
        (app / "Contents" / "MacOS").mkdir(parents=True)
        (app / "Contents" / "MacOS" / "QcoreToolkit").write_text("#!/bin/sh\n", encoding="utf-8")
        (app / "Contents" / "Info.plist").write_text("<plist/>", encoding="utf-8")
        runtime = app / "Contents" / "Resources" / "runtime"
        (runtime / "bin").mkdir(parents=True)
        (runtime / "bin" / "python3").write_bytes(_macho(0x01000007 if arch == "x64" else 0x0100000C))
        (runtime / "bin" / "ffmpeg").write_bytes(_macho(0x01000007 if arch == "x64" else 0x0100000C))
        (runtime / "bin" / "ffprobe").write_bytes(_macho(0x01000007 if arch == "x64" else 0x0100000C))
        plugins = runtime / "lib" / "qt6" / "plugins" / "platforms"
        plugins.mkdir(parents=True)
        (plugins / "libqcocoa.dylib").write_bytes(_macho(0x01000007 if arch == "x64" else 0x0100000C))
        site = runtime / "lib" / "python3.12" / "site-packages"
        for name in ("PySide6", "numpy", "PIL", "cv2"):
            (site / name).mkdir(parents=True)
        (site / "qcore_launch.py").write_text("", encoding="utf-8")
        (site / "qcore_launch.pth").write_text("", encoding="utf-8")
        app_dir = app / "Contents" / "Resources" / "app"
        (app_dir / "qcore_watermark" / "gui").mkdir(parents=True)
        (app_dir / "run_gui.py").write_text("", encoding="utf-8")
        (app_dir / "qcore_watermark" / "gui" / "app.py").write_text("", encoding="utf-8")
        return app, plugins

    def test_macos_cross_bundle_requires_cocoa_plugin_and_matching_arch(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app, plugins = self._make_macos_bundle(root, "x64")
            pkg.verify_cross_bundle("macos", app, "x64")

            # 仅存在 xcb 插件时仍应判定缺少 macOS 的 libqcocoa.dylib。
            cocoa = plugins / "libqcocoa.dylib"
            cocoa.rename(plugins / "libqxcb.so")
            with self.assertRaises(SystemExit) as ctx:
                pkg.verify_cross_bundle("macos", app, "x64")
            self.assertIn("libqcocoa.dylib", str(ctx.exception))

            # 目标架构标注为 arm64 但运行时为 x64 时应拒绝。
            (plugins / "libqxcb.so").rename(cocoa)
            with self.assertRaises(SystemExit) as ctx:
                pkg.verify_cross_bundle("macos", app, "arm64")
            self.assertIn("架构不匹配", str(ctx.exception))

    def test_cross_bundle_requires_ffmpeg_and_opencv(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app, _plugins = self._make_macos_bundle(root, "x64")
            runtime = app / "Contents" / "Resources" / "runtime"
            site = runtime / "lib" / "python3.12" / "site-packages"
            ffmpeg = runtime / "bin" / "ffmpeg"
            ffmpeg.unlink()
            with self.assertRaises(SystemExit) as ctx:
                pkg.verify_cross_bundle("macos", app, "x64")
            self.assertIn("ffmpeg/ffprobe", str(ctx.exception))
            ffmpeg.write_bytes(_macho(0x01000007))
            cv2_dir = site / "cv2"
            for item in sorted(cv2_dir.rglob("*"), reverse=True):
                item.unlink()
            cv2_dir.rmdir()
            with self.assertRaises(SystemExit) as ctx:
                pkg.verify_cross_bundle("macos", app, "x64")
            self.assertIn("OpenCV", str(ctx.exception))

    def test_macos_x1_bundle_requires_native_x1_launcher(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app, _plugins = self._make_macos_bundle(root, "arm64")
            launcher = app / "Contents" / "MacOS" / "QcoreToolkit"
            launcher.write_bytes(_macho(0x0100000C, 12))
            pkg.verify_cross_bundle("macos", app, "arm64e.x1")

            # 启动器不是 arm64e.x1 时应拒绝
            launcher.write_bytes(_macho(0x0100000C, 0))
            with self.assertRaises(SystemExit) as ctx:
                pkg.verify_cross_bundle("macos", app, "arm64e.x1")
            self.assertIn("arm64e.x1", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
