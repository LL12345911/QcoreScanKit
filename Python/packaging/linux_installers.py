"""Linux 发行版原生安装包生成器（纯 Python，跨平台构建主机可用）。

在不依赖目标发行版、Docker、dpkg-deb 或 rpmbuild 的前提下，把已组装好的 Linux
独立应用目录封装为各发行版对应的安装包：

- Debian / Ubuntu：``.deb``（ar + control.tar.gz + data.tar.gz）
- Fedora / RHEL / CentOS / openSUSE：``.rpm``（RPM v4：lead + 签名头 + 主头 + cpio.gz）
- Alpine Linux：``.apk``（v2 格式：control 段 + data 段，datahash 校验）
- Arch Linux / Arch Linux ARM：``.pkg.tar.zst``（无 zstd 时回退 xz/gzip）

安装布局统一为：
- ``/opt/qcore-watermark/``：应用主体（启动器、runtime、app）
- ``/usr/bin/qcore-watermark``：命令行启动包装脚本
- ``/usr/share/applications/qcore-watermark.desktop``：桌面菜单项
- ``/usr/share/icons/hicolor/1024x1024/apps/qcore-watermark.png`` 与 ``/usr/share/pixmaps/qcore-watermark.png``
- ``/usr/share/doc/qcore-watermark/copyright``：许可证信息
"""

from __future__ import annotations

import base64
import gzip
import hashlib
import os
import posixpath
import re
import shutil
import stat
import struct
import subprocess
import tarfile
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

PACKAGING_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = PACKAGING_DIR.parent
REPO_ROOT = PROJECT_ROOT.parent

APP_ID = "qcore-watermark"
APP_BUNDLE_NAME = "QcoreWatermark"
DISPLAY_NAME = "Qcore Watermark"
SUMMARY = "QcoreScanKit image watermark desktop application"
LONG_DESCRIPTION = (
    "QcoreScanKit image watermark GUI tool for generating and extracting visible "
    "and blind watermarks, with support for QR/barcode tooling and batch processing."
)
HOMEPAGE = "https://github.com/LL12345911/QcoreScanKit"
MAINTAINER = "QcoreScanKit <noreply@qcore.local>"
LICENSE_NAME = "MIT"
RPM_RELEASE = "1"
ALPINE_RELEASE = "r0"
BUILD_EPOCH = int(os.environ.get("SOURCE_DATE_EPOCH") or time.time())

# 1x1 蓝色 PNG：在缺少 packaging/app_icon.png 时兜底，保证桌面入口与图标路径存在。
_FALLBACK_ICON_PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M/wHwAF/gL+Xw3IAAAAAElFTkSuQmCC"
)


def _log(message: str) -> None:
    print(f"[package] {message}")


def read_app_version() -> str:
    init_file = PROJECT_ROOT / "qcore_watermark" / "__init__.py"
    try:
        match = re.search(
            r'__version__\s*=\s*["\']([^"\']+)["\']',
            init_file.read_text(encoding="utf-8"),
        )
        if match:
            return match.group(1)
    except OSError:
        pass
    return "1.2.0"


DEB_ARCH = {"x64": "amd64", "arm64": "arm64"}
RPM_ARCH = {"x64": "x86_64", "arm64": "aarch64"}
ARCH_ARCH = {"x64": "x86_64", "arm64": "aarch64"}
APK_ARCH = {
    "x64": "x86_64",
    "arm64": "aarch64",
    "armv7": "armv7",
    "ppc64le": "ppc64le",
    "riscv64": "riscv64",
    "s390x": "s390x",
    "loongarch64": "loongarch64",
}


@dataclass
class PayloadEntry:
    path: str
    kind: str  # dir / file / symlink
    mode: int
    size: int = 0
    source: Path | None = None
    data: bytes | None = None
    link_target: str = ""

    @property
    def is_dir(self) -> bool:
        return self.kind == "dir"

    @property
    def is_symlink(self) -> bool:
        return self.kind == "symlink"

    def read_bytes(self) -> bytes:
        if self.data is not None:
            return self.data
        if self.source is None:
            return b""
        return self.source.read_bytes()

    def open_stream(self):
        if self.data is not None:
            import io

            return io.BytesIO(self.data)
        if self.source is None:
            import io

            return io.BytesIO(b"")
        return open(self.source, "rb")


def _link_or_copy(src: str, dst: str) -> None:
    try:
        os.link(src, dst)
    except OSError:
        shutil.copy2(src, dst)


def _ensure_icon(project_root: Path) -> Path:
    icon = PACKAGING_DIR / "app_icon.png"
    if icon.exists():
        return icon
    try:
        subprocess.run(
            [os.environ.get("PACKAGE_PYTHON") or "python3", str(PACKAGING_DIR / "make_icon.py")],
            cwd=str(PACKAGING_DIR),
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except Exception:  # noqa: BLE001
        pass
    if icon.exists():
        return icon
    # 生成最小可用图标文件，避免安装包缺少 desktop 图标
    icon.write_bytes(_FALLBACK_ICON_PNG)
    return icon


def _write_desktop_file(path: Path) -> None:
    path.write_text(
        "\n".join([
            "[Desktop Entry]",
            "Type=Application",
            "Name=Qcore Watermark",
            "Name[zh_CN]=Qcore 水印工具",
            f"Comment={SUMMARY}",
            "Comment[zh_CN]=QcoreScanKit 图片水印桌面工具",
            "Exec=/opt/qcore-watermark/QcoreWatermark",
            "TryExec=/opt/qcore-watermark/QcoreWatermark",
            "Icon=qcore-watermark",
            "Terminal=false",
            "Categories=Graphics;Utility;",
            "StartupNotify=true",
            "StartupWMClass=QcoreWatermark",
            "",
        ]),
        encoding="utf-8",
    )


def _prepare_stage(artifact: Path, project_root: Path) -> Path:
    """把应用目录与桌面集成文件整理到临时安装根目录（文件优先硬链接）。"""
    temp_dir = Path(tempfile.mkdtemp(prefix="qcore-linux-stage-"))
    stage = temp_dir / "root"
    opt_app = stage / "opt" / APP_ID
    opt_app.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(artifact, opt_app, symlinks=True, copy_function=_link_or_copy)

    usr_bin = stage / "usr" / "bin"
    usr_bin.mkdir(parents=True, exist_ok=True)
    wrapper = usr_bin / APP_ID
    wrapper.write_text(
        "#!/bin/sh\n"
        f'exec /opt/{APP_ID}/{APP_BUNDLE_NAME} "$@"\n',
        encoding="utf-8",
    )
    wrapper.chmod(0o755)

    applications = stage / "usr" / "share" / "applications"
    applications.mkdir(parents=True, exist_ok=True)
    _write_desktop_file(applications / f"{APP_ID}.desktop")

    icon_src = _ensure_icon(project_root)
    icon_1024 = stage / "usr" / "share" / "icons" / "hicolor" / "1024x1024" / "apps"
    icon_1024.mkdir(parents=True, exist_ok=True)
    shutil.copy2(icon_src, icon_1024 / f"{APP_ID}.png")
    pixmaps = stage / "usr" / "share" / "pixmaps"
    pixmaps.mkdir(parents=True, exist_ok=True)
    shutil.copy2(icon_src, pixmaps / f"{APP_ID}.png")

    doc_dir = stage / "usr" / "share" / "doc" / APP_ID
    doc_dir.mkdir(parents=True, exist_ok=True)
    license_file = REPO_ROOT / "LICENSE"
    if license_file.exists():
        shutil.copy2(license_file, doc_dir / "copyright")
    else:
        (doc_dir / "copyright").write_text(f"License: {LICENSE_NAME}\n", encoding="utf-8")
    return temp_dir


def _scan_entries(stage_root: Path) -> list[PayloadEntry]:
    entries: list[PayloadEntry] = []
    for dirpath, dirnames, filenames in os.walk(stage_root, followlinks=False):
        dirnames.sort()
        filenames.sort()
        for name in dirnames + filenames:
            path = Path(dirpath) / name
            rel = path.relative_to(stage_root).as_posix()
            st = path.lstat()
            mode = st.st_mode & 0o777
            if stat.S_ISLNK(st.st_mode):
                entries.append(PayloadEntry(rel, "symlink", 0o777, 0, link_target=os.readlink(path)))
            elif stat.S_ISDIR(st.st_mode):
                entries.append(PayloadEntry(rel, "dir", mode or 0o755))
            elif stat.S_ISREG(st.st_mode):
                entries.append(PayloadEntry(rel, "file", mode or 0o644, st.st_size, source=path))
    entries.sort(key=lambda item: item.path)
    return entries


def _installed_size(entries: list[PayloadEntry]) -> int:
    return sum(item.size for item in entries if item.kind == "file")


def _meta_entry(path: str, data: str | bytes, mode: int = 0o644) -> PayloadEntry:
    raw = data.encode("utf-8") if isinstance(data, str) else data
    return PayloadEntry(path, "file", mode, len(raw), data=raw)


def _tarinfo(entry: PayloadEntry, arcname: str, mtime: int) -> tarfile.TarInfo:
    info = tarfile.TarInfo(arcname)
    info.uid = 0
    info.gid = 0
    info.uname = "root"
    info.gname = "root"
    info.mtime = mtime
    info.mode = entry.mode if not entry.is_symlink else 0o777
    if entry.is_dir:
        info.type = tarfile.DIRTYPE
        info.size = 0
    elif entry.is_symlink:
        info.type = tarfile.SYMTYPE
        info.linkname = entry.link_target
        info.size = 0
    else:
        info.type = tarfile.REGTYPE
        info.size = entry.size
    return info


def _write_tar_gz(
    path: Path,
    entries: list[PayloadEntry],
    prefix: str = "",
    mtime: int = BUILD_EPOCH,
) -> None:
    with open(path, "wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, compresslevel=6, mtime=mtime) as gz:
            with tarfile.open(fileobj=gz, mode="w|", format=tarfile.PAX_FORMAT) as tf:
                for entry in entries:
                    info = _tarinfo(entry, prefix + entry.path, mtime)
                    if entry.kind == "file":
                        with entry.open_stream() as stream:
                            tf.addfile(info, stream)
                    else:
                        tf.addfile(info)


def _file_digest(path: Path, algorithms: tuple[str, ...] = ("md5", "sha256")) -> dict[str, str]:
    hashers = {name: hashlib.new(name) for name in algorithms}
    with open(path, "rb") as fh:
        while True:
            chunk = fh.read(1024 * 1024)
            if not chunk:
                break
            for hasher in hashers.values():
                hasher.update(chunk)
    return {name: hasher.hexdigest() for name, hasher in hashers.items()}


def _bytes_digest(data: bytes) -> dict[str, str]:
    return {name: hashlib.new(name, data).hexdigest() for name in ("md5", "sha256")}


# --------------------------------------------------------------------------- Debian .deb
def _ar_member(name: str, data: bytes, mode: int = 0o100644, mtime: int = BUILD_EPOCH) -> bytes:
    name_bytes = name.encode("ascii")
    if len(name_bytes) > 16:
        raise ValueError(f"ar 成员名过长：{name}")
    header = (
        name_bytes.ljust(16, b" ")
        + f"{int(mtime):<12d}".encode("ascii")
        + b"0     "
        + b"0     "
        + f"{mode:o}".encode("ascii").ljust(8, b" ")
        + f"{len(data):<10d}".encode("ascii")
        + b"`\n"
    )
    if len(header) != 60:
        raise RuntimeError("ar 头部长度错误")
    out = bytearray(header)
    out.extend(data)
    if len(data) % 2:
        out.extend(b"\n")
    return bytes(out)


def _build_deb(
    entries: list[PayloadEntry],
    arch: str,
    version: str,
    out_path: Path,
    work_dir: Path,
) -> Path:
    deb_arch = DEB_ARCH.get(arch)
    if not deb_arch:
        raise SystemExit(f"Debian 安装包不支持 CPU 架构：{arch}")
    installed_kb = max(1, (_installed_size(entries) + 1023) // 1024)
    control = "\n".join([
        f"Package: {APP_ID}",
        f"Version: {version}",
        "Section: graphics",
        "Priority: optional",
        f"Architecture: {deb_arch}",
        f"Maintainer: {MAINTAINER}",
        f"Installed-Size: {installed_kb}",
        "Depends: libc6 (>= 2.17)",
        "Recommends: libxcb-cursor0, libxkbcommon-x11-0, libegl1, libgl1, libfontconfig1, fonts-dejavu-core",
        f"Homepage: {HOMEPAGE}",
        f"Description: {SUMMARY}",
        f" {LONG_DESCRIPTION}",
        "",
    ])
    control_tar = work_dir / "deb-control.tar.gz"
    data_tar = work_dir / "deb-data.tar.gz"
    _write_tar_gz(control_tar, [_meta_entry("control", control)], prefix="./")
    _write_tar_gz(data_tar, entries, prefix="./")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with open(out_path, "wb") as fh:
        fh.write(b"!<arch>\n")
        fh.write(_ar_member("debian-binary", b"2.0\n"))
        fh.write(_ar_member("control.tar.gz", control_tar.read_bytes()))
        fh.write(_ar_member("data.tar.gz", data_tar.read_bytes()))
    return out_path


# --------------------------------------------------------------------------- RPM .rpm
_RPM_TYPE_INT16 = 3
_RPM_TYPE_INT32 = 4
_RPM_TYPE_STRING = 6
_RPM_TYPE_BIN = 7
_RPM_TYPE_STRING_ARRAY = 8
_RPM_TYPE_I18NSTRING = 9


def _enc_rpm_i16(values: list[int]) -> tuple[bytes, int, int]:
    return struct.pack(f">{len(values)}H", *(v & 0xFFFF for v in values)), len(values), 2


def _enc_rpm_i32(values: list[int]) -> tuple[bytes, int, int]:
    return struct.pack(f">{len(values)}I", *(v & 0xFFFFFFFF for v in values)), len(values), 4


def _enc_rpm_bin(data: bytes) -> tuple[bytes, int, int]:
    return data, len(data), 1


def _enc_rpm_string(value: str) -> tuple[bytes, int, int]:
    return value.encode("utf-8") + b"\0", 1, 1


def _enc_rpm_strings(values: list[str]) -> tuple[bytes, int, int]:
    return b"".join(v.encode("utf-8") + b"\0" for v in values), len(values), 1


def _rpm_header(
    entries: list[tuple[int, int, bytes, int, int]],
    region_tag: int,
) -> bytes:
    """按 RPM header 结构编码，并写入不可变区域 trailer。

    entries: (tag, type, raw, count, alignment) 列表，不包含 region 标签。
    """
    normal = sorted(entries, key=lambda item: item[0])
    for idx in range(1, len(normal)):
        if normal[idx][0] == normal[idx - 1][0]:
            raise RuntimeError(f"RPM header 存在重复标签：{normal[idx][0]}")
    nindex = len(normal) + 1
    data = bytearray()
    index_entries: list[tuple[int, int, int, int]] = []
    for tag, typ, raw, count, align in normal:
        if align > 1 and len(data) % align:
            data.extend(b"\0" * (align - len(data) % align))
        offset = len(data)
        data.extend(raw)
        index_entries.append((tag, typ, offset, count))
    trailer_offset = len(data)
    trailer = struct.pack(">IIiI", region_tag, _RPM_TYPE_BIN, -(nindex * 16), 16)
    data.extend(trailer)
    index_entries.insert(0, (region_tag, _RPM_TYPE_BIN, trailer_offset, 16))
    if len(index_entries) != nindex:
        raise RuntimeError("RPM header 索引数量不一致")
    out = bytearray(b"\x8e\xad\xe8\x01\x00\x00\x00\x00")
    out.extend(struct.pack(">II", nindex, len(data)))
    for tag, typ, offset, count in index_entries:
        out.extend(struct.pack(">IIII", tag, typ, offset, count))
    out.extend(data)
    return bytes(out)


def _cpio_pad4(length: int) -> int:
    return (4 - (length % 4)) % 4


def _cpio_name_pad(name_len: int) -> int:
    return (4 - ((110 + name_len) % 4)) % 4


def _cpio_entry_size(entry: PayloadEntry) -> int:
    name_len = len(("./" + entry.path).encode("utf-8")) + 1
    data_len = entry.size
    if entry.is_symlink:
        data_len = len(entry.link_target.encode("utf-8"))
    elif entry.is_dir:
        data_len = 0
    return 110 + name_len + _cpio_name_pad(name_len) + data_len + _cpio_pad4(data_len)


def _cpio_total_size(entries: list[PayloadEntry]) -> int:
    total = sum(_cpio_entry_size(entry) for entry in entries)
    trailer_name = b"TRAILER!!!\0"
    total += 110 + len(trailer_name) + _cpio_name_pad(len(trailer_name))
    return total


def _rpm_file_mode(entry: PayloadEntry) -> int:
    if entry.is_dir:
        return stat.S_IFDIR | (entry.mode & 0o7777)
    if entry.is_symlink:
        return stat.S_IFLNK | 0o777
    return stat.S_IFREG | (entry.mode & 0o7777)


def _cpio_header(
    ino: int,
    mode: int,
    nlink: int,
    mtime: int,
    filesize: int,
    namesize: int,
) -> bytes:
    # 070701 + ino, mode, uid, gid, nlink, mtime, filesize, devmajor, devminor,
    # rdevmajor, rdevminor, namesize, check
    return (
        "070701"
        + f"{ino & 0xFFFFFFFF:08x}"
        + f"{mode & 0xFFFFFFFF:08x}"
        + "00000000"  # uid
        + "00000000"  # gid
        + f"{nlink & 0xFFFFFFFF:08x}"
        + f"{mtime & 0xFFFFFFFF:08x}"
        + f"{filesize & 0xFFFFFFFF:08x}"
        + "00000000"  # devmajor
        + "00000000"  # devminor
        + "00000000"  # rdevmajor
        + "00000000"  # rdevminor
        + f"{namesize & 0xFFFFFFFF:08x}"
        + "00000000"  # check
    ).encode("ascii")


def _write_rpm_cpio_gz(path: Path, entries: list[PayloadEntry], mtime: int) -> None:
    with open(path, "wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, compresslevel=6, mtime=mtime) as gz:
            for ino, entry in enumerate(entries, 1):
                name = ("./" + entry.path).encode("utf-8") + b"\0"
                if entry.is_symlink:
                    data = entry.link_target.encode("utf-8")
                else:
                    data = b""
                filesize = len(data) if entry.is_symlink else (0 if entry.is_dir else entry.size)
                nlink = 2 if entry.is_dir else 1
                gz.write(_cpio_header(
                    ino,
                    _rpm_file_mode(entry),
                    nlink,
                    mtime,
                    filesize,
                    len(name),
                ))
                gz.write(name)
                pad = _cpio_name_pad(len(name))
                if pad:
                    gz.write(b"\0" * pad)
                if entry.is_symlink:
                    gz.write(data)
                    pad = _cpio_pad4(len(data))
                    if pad:
                        gz.write(b"\0" * pad)
                elif entry.kind == "file":
                    written = 0
                    with entry.open_stream() as stream:
                        while True:
                            chunk = stream.read(1024 * 1024)
                            if not chunk:
                                break
                            gz.write(chunk)
                            written += len(chunk)
                    if written != entry.size:
                        raise RuntimeError(f"文件读取长度不一致：{entry.path}")
                    pad = _cpio_pad4(written)
                    if pad:
                        gz.write(b"\0" * pad)
            trailer_name = b"TRAILER!!!\0"
            gz.write(_cpio_header(0, 0, 1, mtime, 0, len(trailer_name)))
            gz.write(trailer_name)
            pad = _cpio_name_pad(len(trailer_name))
            if pad:
                gz.write(b"\0" * pad)


def _write_rpm_lead(version: str, release: str) -> bytes:
    name = f"{APP_ID}-{version}-{release}".encode("utf-8")[:65]
    lead = struct.pack(
        ">4sBBhh66sHH16s",
        b"\xed\xab\xee\xdb",
        3,
        0,
        0,  # type: binary
        1,  # archnum (historical)
        name,
        1,  # Linux
        5,  # signature type
        b"\0" * 16,
    )
    if len(lead) != 96:
        raise RuntimeError("RPM lead 长度错误")
    return lead


def _build_rpm(
    entries: list[PayloadEntry],
    arch: str,
    version: str,
    out_path: Path,
    work_dir: Path,
) -> Path:
    rpm_arch = RPM_ARCH.get(arch)
    if not rpm_arch:
        raise SystemExit(f"RPM 安装包不支持 CPU 架构：{arch}")
    installed_size = _installed_size(entries)
    cpio_size = _cpio_total_size(entries)
    payload_path = work_dir / "rpm-payload.cpio.gz"
    _write_rpm_cpio_gz(payload_path, entries, BUILD_EPOCH)

    # 文件路径三元组（DIRNAMES / BASENAMES / DIRINDEXES）
    dirnames: list[str] = []
    dirname_index: dict[str, int] = {}
    basenames: list[str] = []
    dirindexes: list[int] = []
    for entry in entries:
        full = "/" + entry.path
        dirname, basename = posixpath.split(full)
        if not dirname:
            dirname = "/"
        if not dirname.endswith("/"):
            dirname += "/"
        if dirname not in dirname_index:
            dirname_index[dirname] = len(dirnames)
            dirnames.append(dirname)
        dirindexes.append(dirname_index[dirname])
        basenames.append(basename)

    sizes = [0 if (entry.is_dir or entry.is_symlink) else entry.size for entry in entries]
    modes = [_rpm_file_mode(entry) for entry in entries]
    digests = []
    for entry in entries:
        if entry.kind == "file":
            if entry.data is not None:
                digests.append(_bytes_digest(entry.data)["md5"])
            elif entry.source is not None:
                digests.append(_file_digest(entry.source, ("md5",))["md5"])
            else:
                digests.append("")
        else:
            digests.append("")
    linktos = [entry.link_target if entry.is_symlink else "" for entry in entries]
    count = len(entries)
    tags: list[tuple[int, int, bytes, int, int]] = []

    def add(tag: int, encoded: tuple[bytes, int, int], typ: int) -> None:
        raw, cnt, align = encoded
        tags.append((tag, typ, raw, cnt, align))

    add(100, _enc_rpm_strings(["C"]), _RPM_TYPE_STRING_ARRAY)
    add(1000, _enc_rpm_string(APP_ID), _RPM_TYPE_STRING)
    add(1001, _enc_rpm_string(version), _RPM_TYPE_STRING)
    add(1002, _enc_rpm_string(RPM_RELEASE), _RPM_TYPE_STRING)
    add(1004, _enc_rpm_string(SUMMARY), _RPM_TYPE_I18NSTRING)
    add(1005, _enc_rpm_string(LONG_DESCRIPTION), _RPM_TYPE_I18NSTRING)
    add(1006, _enc_rpm_i32([BUILD_EPOCH]), _RPM_TYPE_INT32)
    add(1007, _enc_rpm_string("localhost"), _RPM_TYPE_STRING)
    add(1009, _enc_rpm_i32([installed_size]), _RPM_TYPE_INT32)
    add(1011, _enc_rpm_string("QcoreScanKit"), _RPM_TYPE_STRING)
    add(1014, _enc_rpm_string(LICENSE_NAME), _RPM_TYPE_STRING)
    add(1016, _enc_rpm_string("Applications/Graphics"), _RPM_TYPE_I18NSTRING)
    add(1020, _enc_rpm_string(HOMEPAGE), _RPM_TYPE_STRING)
    add(1021, _enc_rpm_string("linux"), _RPM_TYPE_STRING)
    add(1022, _enc_rpm_string(rpm_arch), _RPM_TYPE_STRING)
    add(1028, _enc_rpm_i32(sizes), _RPM_TYPE_INT32)
    add(1030, _enc_rpm_i16(modes), _RPM_TYPE_INT16)
    add(1033, _enc_rpm_i16([0] * count), _RPM_TYPE_INT16)
    add(1034, _enc_rpm_i32([BUILD_EPOCH] * count), _RPM_TYPE_INT32)
    add(1035, _enc_rpm_strings(digests), _RPM_TYPE_STRING_ARRAY)
    add(1036, _enc_rpm_strings(linktos), _RPM_TYPE_STRING_ARRAY)
    add(1037, _enc_rpm_i32([0] * count), _RPM_TYPE_INT32)
    add(1039, _enc_rpm_strings(["root"] * count), _RPM_TYPE_STRING_ARRAY)
    add(1040, _enc_rpm_strings(["root"] * count), _RPM_TYPE_STRING_ARRAY)
    add(1044, _enc_rpm_string(f"{APP_ID}-{version}-{RPM_RELEASE}.src.rpm"), _RPM_TYPE_STRING)
    add(1046, _enc_rpm_i32([cpio_size]), _RPM_TYPE_INT32)
    add(1047, _enc_rpm_strings([APP_ID]), _RPM_TYPE_STRING_ARRAY)
    add(1048, _enc_rpm_i32([0]), _RPM_TYPE_INT32)
    add(1049, _enc_rpm_strings(["glibc"]), _RPM_TYPE_STRING_ARRAY)
    add(1050, _enc_rpm_strings([""]), _RPM_TYPE_STRING_ARRAY)
    add(1095, _enc_rpm_i32([1] * count), _RPM_TYPE_INT32)
    add(1096, _enc_rpm_i32([0] * count), _RPM_TYPE_INT32)
    add(1097, _enc_rpm_i32(list(range(1, count + 1))), _RPM_TYPE_INT32)
    add(1112, _enc_rpm_i32([8]), _RPM_TYPE_INT32)
    add(1113, _enc_rpm_strings([f"{version}-{RPM_RELEASE}"]), _RPM_TYPE_STRING_ARRAY)
    add(1116, _enc_rpm_i32(dirindexes), _RPM_TYPE_INT32)
    add(1117, _enc_rpm_strings(basenames), _RPM_TYPE_STRING_ARRAY)
    add(1118, _enc_rpm_strings(dirnames), _RPM_TYPE_STRING_ARRAY)
    add(1124, _enc_rpm_string("cpio"), _RPM_TYPE_STRING)
    add(1125, _enc_rpm_string("gzip"), _RPM_TYPE_STRING)
    add(1126, _enc_rpm_string("9"), _RPM_TYPE_STRING)
    add(5011, _enc_rpm_i32([1]), _RPM_TYPE_INT32)

    main_header = _rpm_header(tags, 63)
    md5 = hashlib.md5()
    md5.update(main_header)
    with open(payload_path, "rb") as fh:
        while True:
            chunk = fh.read(1024 * 1024)
            if not chunk:
                break
            md5.update(chunk)
    payload_len = payload_path.stat().st_size
    sha1 = hashlib.sha1(main_header).hexdigest().encode("ascii")
    sha256 = hashlib.sha256(main_header).hexdigest().encode("ascii")

    sig_tags: list[tuple[int, int, bytes, int, int]] = []
    sig_tags.append((269, _RPM_TYPE_STRING, sha1 + b"\0", 1, 1))
    sig_tags.append((272, _RPM_TYPE_STRING, sha256 + b"\0", 1, 1))
    sig_tags.append((1000, _RPM_TYPE_INT32, struct.pack(">I", (len(main_header) + payload_len) & 0xFFFFFFFF), 1, 4))
    sig_tags.append((1004, _RPM_TYPE_BIN, md5.digest(), 16, 1))
    sig_tags.append((1007, _RPM_TYPE_INT32, struct.pack(">I", cpio_size & 0xFFFFFFFF), 1, 4))
    sig_header = _rpm_header(sig_tags, 62)
    sig_pad = (8 - (len(sig_header) % 8)) % 8

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with open(out_path, "wb") as out:
        out.write(_write_rpm_lead(version, RPM_RELEASE))
        out.write(sig_header)
        if sig_pad:
            out.write(b"\0" * sig_pad)
        out.write(main_header)
        with open(payload_path, "rb") as payload:
            shutil.copyfileobj(payload, out, length=1024 * 1024)
    return out_path


# --------------------------------------------------------------------------- Alpine .apk
def _build_apk(
    entries: list[PayloadEntry],
    arch: str,
    version: str,
    out_path: Path,
    work_dir: Path,
) -> Path:
    apk_arch = APK_ARCH.get(arch)
    if not apk_arch:
        raise SystemExit(f"Alpine APK 安装包不支持 CPU 架构：{arch}")
    installed_size = _installed_size(entries)
    data_tar = work_dir / "apk-data.tar.gz"
    _write_tar_gz(data_tar, entries)
    datahash = hashlib.sha256(data_tar.read_bytes()).hexdigest()
    pkgver = f"{version}-{ALPINE_RELEASE}"
    pkginfo = "\n".join([
        "# Generated by QcoreScanKit package.py",
        f"pkgname = {APP_ID}",
        f"pkgver = {pkgver}",
        f"pkgdesc = {SUMMARY}",
        f"url = {HOMEPAGE}",
        f"builddate = {BUILD_EPOCH}",
        f"packager = {MAINTAINER}",
        f"size = {installed_size}",
        f"arch = {apk_arch}",
        f"origin = {APP_ID}",
        f"maintainer = {MAINTAINER}",
        f"license = {LICENSE_NAME}",
        f"datahash = {datahash}",
        "",
    ])
    control_tar = work_dir / "apk-control.tar.gz"
    _write_tar_gz(control_tar, [_meta_entry(".PKGINFO", pkginfo)])
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with open(out_path, "wb") as out:
        with open(control_tar, "rb") as fh:
            shutil.copyfileobj(fh, out, length=1024 * 1024)
        with open(data_tar, "rb") as fh:
            shutil.copyfileobj(fh, out, length=1024 * 1024)
    return out_path


# --------------------------------------------------------------------------- Arch Linux
def _mtree_escape(value: str) -> str:
    out = []
    for ch in value:
        if ch == " ":
            out.append("\\040")
        elif ch == "\\":
            out.append("\\\\")
        elif ch == "\t":
            out.append("\\011")
        else:
            out.append(ch)
    return "".join(out)


def _build_arch_pkg(
    entries: list[PayloadEntry],
    arch: str,
    version: str,
    out_dir: Path,
    work_dir: Path,
) -> Path:
    arch_name = ARCH_ARCH.get(arch)
    if not arch_name:
        raise SystemExit(f"Arch Linux 安装包不支持 CPU 架构：{arch}")
    installed_size = _installed_size(entries)
    pkginfo = "\n".join([
        f"pkgname = {APP_ID}",
        f"pkgbase = {APP_ID}",
        f"pkgver = {version}-{RPM_RELEASE}",
        f"pkgdesc = {SUMMARY}",
        f"url = {HOMEPAGE}",
        f"builddate = {BUILD_EPOCH}",
        f"packager = {MAINTAINER}",
        f"size = {installed_size}",
        f"arch = {arch_name}",
        f"license = {LICENSE_NAME}",
        "depend = glibc",
        "",
    ])
    pkginfo_entry = _meta_entry(".PKGINFO", pkginfo)

    mtree_lines = ["#mtree"]
    for entry in [pkginfo_entry] + entries:
        name = "./" + entry.path
        mode = f"0{entry.mode:o}"
        if entry.is_dir:
            mtree_lines.append(
                f"{_mtree_escape(name)} type=dir uid=0 gid=0 mode={mode} time={BUILD_EPOCH}.0"
            )
        elif entry.is_symlink:
            mtree_lines.append(
                f"{_mtree_escape(name)} type=link uid=0 gid=0 mode=0777 time={BUILD_EPOCH}.0 "
                f"link={_mtree_escape(entry.link_target)}"
            )
        else:
            if entry.kind == "file":
                if entry.data is not None:
                    digests = _bytes_digest(entry.data)
                elif entry.source is not None:
                    digests = _file_digest(entry.source, ("md5", "sha256"))
                else:
                    digests = {"md5": "", "sha256": ""}
            else:
                digests = {"md5": "", "sha256": ""}
            mtree_lines.append(
                f"{_mtree_escape(name)} type=file uid=0 gid=0 mode={mode} time={BUILD_EPOCH}.0 "
                f"size={entry.size} md5digest={digests['md5']} sha256digest={digests['sha256']}"
            )
    mtree_entry = _meta_entry(".MTREE", "\n".join(mtree_lines) + "\n")

    tar_path = work_dir / "arch-package.tar"
    all_entries = [pkginfo_entry, mtree_entry] + entries
    with open(tar_path, "wb") as raw:
        with tarfile.open(fileobj=raw, mode="w|", format=tarfile.PAX_FORMAT) as tf:
            for entry in all_entries:
                info = _tarinfo(entry, entry.path, BUILD_EPOCH)
                if entry.kind == "file":
                    with entry.open_stream() as stream:
                        tf.addfile(info, stream)
                else:
                    tf.addfile(info)

    zstd = shutil.which("zstd")
    if zstd:
        suffix = "zst"
        out_path = out_dir / f"{APP_ID}-{version}-{RPM_RELEASE}-{arch_name}.pkg.tar.zst"
        cmd = [zstd, "-q", "-f", "-T0", "-9", "-o", str(out_path), str(tar_path)]
    else:
        xz = shutil.which("xz")
        if xz:
            suffix = "xz"
            out_path = out_dir / f"{APP_ID}-{version}-{RPM_RELEASE}-{arch_name}.pkg.tar.xz"
            cmd = [xz, "-q", "-f", "-T0", "-6", "-c", str(tar_path)]
        else:
            suffix = "gz"
            out_path = out_dir / f"{APP_ID}-{version}-{RPM_RELEASE}-{arch_name}.pkg.tar.gz"
            cmd = None
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if cmd is not None:
        if suffix == "xz":
            with open(out_path, "wb") as out_fh:
                subprocess.run(cmd, check=True, stdout=out_fh)
        else:
            subprocess.run(cmd, check=True)
    else:
        with open(out_path, "wb") as raw, open(tar_path, "rb") as src:
            with gzip.GzipFile(filename="", mode="wb", fileobj=raw, compresslevel=6, mtime=BUILD_EPOCH) as gz:
                shutil.copyfileobj(src, gz, length=1024 * 1024)
    return out_path


def build_linux_installers(target: str, artifact: Path, arch: str, out_dir: Path) -> list[Path]:
    """生成目标 Linux 发行版的原生安装包。

    - ``target == "linux"``：.deb、.rpm、.pkg.tar.zst
    - ``target == "linux-musl"``：.apk
    """
    if target not in ("linux", "linux-musl"):
        return []
    if not artifact.is_dir():
        raise SystemExit(f"安装包生成失败，应用目录不存在：{artifact}")
    version = read_app_version()
    out_dir.mkdir(parents=True, exist_ok=True)
    temp_dir = _prepare_stage(artifact, PROJECT_ROOT)
    stage_root = temp_dir / "root"
    work_dir = temp_dir / "work"
    work_dir.mkdir(parents=True, exist_ok=True)
    outputs: list[Path] = []
    try:
        entries = _scan_entries(stage_root)
        _log(f"生成 Linux 安装包（{target}/{arch}，共 {len(entries)} 个文件/目录项）")
        if target == "linux":
            deb_path = out_dir / f"{APP_ID}_{version}_{DEB_ARCH[arch]}.deb"
            _log(f"  Debian/Ubuntu 安装包：{deb_path.name}")
            outputs.append(_build_deb(entries, arch, version, deb_path, work_dir))
            rpm_path = out_dir / f"{APP_ID}-{version}-{RPM_RELEASE}.{RPM_ARCH[arch]}.rpm"
            _log(f"  RPM 安装包：{rpm_path.name}")
            outputs.append(_build_rpm(entries, arch, version, rpm_path, work_dir))
            arch_path = _build_arch_pkg(entries, arch, version, out_dir, work_dir)
            _log(f"  Arch Linux 安装包：{arch_path.name}")
            outputs.append(arch_path)
        else:
            apk_path = out_dir / f"{APP_ID}-{version}-{ALPINE_RELEASE}.{APK_ARCH[arch]}.apk"
            _log(f"  Alpine APK 安装包：{apk_path.name}")
            outputs.append(_build_apk(entries, arch, version, apk_path, work_dir))
    finally:
        shutil.rmtree(temp_dir, ignore_errors=True)
    return outputs