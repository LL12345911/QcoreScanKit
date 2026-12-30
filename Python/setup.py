# -*- coding: utf-8 -*-
"""构建 qcore_watermark._numeric_c：通过 Python C-API 桥接共享 C 数值内核
（QcoreScanKit/Classes/Core/Watermark/QCBlindNumericCore.h）。

扩展为可选构建：缺少 C 编译器时自动跳过，Python 端仍回退纯 NumPy 实现，
不影响 PyInstaller / 跨平台打包。
"""
from pathlib import Path

from setuptools import Extension, setup
from setuptools.command.build_ext import build_ext

ROOT = Path(__file__).resolve().parent
HEADER_DIR = ROOT.parent / "QcoreScanKit" / "Classes" / "Core" / "Watermark"


class OptionalBuildExt(build_ext):
    def run(self):
        try:
            super().run()
        except Exception as exc:  # noqa: BLE001
            self._failed = True
            self.warn(f"跳过可选 C 扩展 _numeric_c 构建：{exc}")

    def build_extension(self, ext):
        try:
            super().build_extension(ext)
        except Exception as exc:  # noqa: BLE001
            self.warn(f"跳过可选 C 扩展 {ext.name} 构建：{exc}")


setup(
    ext_modules=[
        Extension(
            "qcore_watermark._numeric_c",
            sources=["qcore_watermark/_numeric_c.c"],
            include_dirs=[str(HEADER_DIR)],
            extra_compile_args=["-O2", "-ffp-contract=off"],
        )
    ],
    cmdclass={"build_ext": OptionalBuildExt},
)
