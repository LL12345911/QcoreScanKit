"""Linux 原生安装包生成器自测（.deb/.rpm/.apk/.pkg.tar.* 结构校验）。"""

import gzip
import hashlib
import io
import lzma
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zlib
from pathlib import Path

PACKAGING_DIR = Path(__file__).resolve().parents[1] / "packaging"
if str(PACKAGING_DIR) not in sys.path:
    sys.path.insert(0, str(PACKAGING_DIR))

import linux_installers as li  # noqa: E402


def _make_artifact(root: Path) -> Path:
    artifact = root / "QcoreWatermark"
    (artifact / "app").mkdir(parents=True)
    launcher = artifact / "QcoreWatermark"
    launcher.write_text("#!/bin/sh\necho qcore\n", encoding="utf-8")
    launcher.chmod(0o755)
    (artifact / "app" / "run_gui.py").write_text("print('gui')\n", encoding="utf-8")
    (artifact / "app" / "link.py").symlink_to("run_gui.py")
    return artifact


def _parse_rpm_header(buf: bytes, offset: int):
    if buf[offset:offset + 4] != b"\x8e\xad\xe8\x01":
        raise AssertionError("RPM header magic 错误")
    nindex, hsize = struct.unpack_from(">II", buf, offset + 8)
    index_off = offset + 16
    data_off = index_off + 16 * nindex
    entries = {}
    order = []
    for i in range(nindex):
        tag, typ, data_off_rel, count = struct.unpack_from(">IIII", buf, index_off + 16 * i)
        entries[tag] = (typ, data_off + data_off_rel, count)
        order.append(tag)
    end = data_off + hsize
    return entries, buf[data_off:end], end, order


def _rpm_string(data: bytes, offset: int) -> str:
    return data[offset:data.index(0, offset)].decode("utf-8")


def _cpio_names(raw: bytes):
    offset = 0
    names = []
    while raw[offset:offset + 6] == b"070701":
        fields = [int(raw[offset + 6 + 8 * i:offset + 14 + 8 * i], 16) for i in range(13)]
        filesize, namesize = fields[6], fields[11]
        name = raw[offset + 110:offset + 110 + namesize - 1].decode("utf-8")
        if name == "TRAILER!!!":
            break
        names.append(name)
        offset += 110 + namesize
        offset += (4 - offset % 4) % 4
        offset += filesize
        offset += (4 - offset % 4) % 4
    return names


class LinuxInstallerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp(prefix="qcore-installer-test-"))
        cls.artifact = _make_artifact(cls.tmp)
        cls.out = cls.tmp / "out"
        cls.glibc_outputs = li.build_linux_installers("linux", cls.artifact, "x64", cls.out)
        cls.musl_outputs = li.build_linux_installers("linux-musl", cls.artifact, "x64", cls.out)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def test_glibc_outputs(self):
        names = sorted(path.suffix for path in self.glibc_outputs)
        self.assertIn(".deb", names)
        self.assertIn(".rpm", names)
        self.assertTrue(any(".pkg.tar." in path.name for path in self.glibc_outputs))

    def test_deb_structure(self):
        deb = next(path for path in self.glibc_outputs if path.suffix == ".deb")
        data = deb.read_bytes()
        self.assertTrue(data.startswith(b"!<arch>\n"))
        self.assertEqual(data[8:24], b"debian-binary   ")
        # 按 ar 成员头顺序读取成员名
        members = []
        offset = 8
        while offset + 60 <= len(data):
            name = data[offset:offset + 16].decode().strip()
            size = int(data[offset + 48:offset + 58].decode().strip())
            members.append((name, data[offset + 60:offset + 60 + size]))
            offset += 60 + size + (size % 2)
        self.assertEqual([m[0] for m in members], ["debian-binary", "control.tar.gz", "data.tar.gz"])
        control_gz = dict(members)["control.tar.gz"]
        data_gz = dict(members)["data.tar.gz"]
        with tarfile.open(fileobj=io.BytesIO(control_gz), mode="r:gz") as tf:
            control = tf.extractfile("./control").read().decode()
        self.assertIn("Package: qcore-watermark", control)
        self.assertIn("Architecture: amd64", control)
        with tarfile.open(fileobj=io.BytesIO(data_gz), mode="r:gz") as tf:
            names = tf.getnames()
            self.assertIn("./opt/qcore-watermark/QcoreWatermark", names)
            self.assertEqual(tf.getmember("./opt/qcore-watermark/QcoreWatermark").mode & 0o777, 0o755)
            self.assertEqual(tf.getmember("./opt/qcore-watermark/app/link.py").linkname, "run_gui.py")
            self.assertIn("./usr/bin/qcore-watermark", names)
            self.assertIn("./usr/share/applications/qcore-watermark.desktop", names)

    def test_rpm_structure(self):
        rpm = next(path for path in self.glibc_outputs if path.suffix == ".rpm")
        raw = rpm.read_bytes()
        self.assertEqual(raw[:4], b"\xed\xab\xee\xdb")
        sig_entries, sig_data, sig_end, sig_order = _parse_rpm_header(raw, 96)
        self.assertEqual(sig_order[0], 62)  # 签名头 region
        main_off = (sig_end + 7) // 8 * 8
        main_entries, main_data, main_end, main_order = _parse_rpm_header(raw, main_off)
        self.assertEqual(main_order[0], 63)  # 主头 region
        payload = raw[main_end:]

        # 签名摘要与主头/载荷一致（签名头 tag 偏移为相对签名数据区起点）
        sig_data_start = sig_end - len(sig_data)
        self.assertEqual(
            _rpm_string(sig_data, sig_entries[272][1] - sig_data_start),
            hashlib.sha256(raw[main_off:main_end]).hexdigest(),
        )
        md5_abs = sig_entries[1004][1]
        self.assertEqual(raw[md5_abs:md5_abs + 16], hashlib.md5(raw[main_off:main_end] + payload).digest())

        main_data_start = main_end - len(main_data)

        def main_str(tag: int) -> str:
            typ, abs_off, _ = main_entries[tag]
            self.assertEqual(typ, 6)
            return _rpm_string(main_data, abs_off - main_data_start)

        def main_arr(tag: int):
            return main_entries[tag]

        def read_string_array(tag: int):
            _typ, abs_off, cnt = main_entries[tag]
            parts = main_data[abs_off - main_data_start:].split(b"\0")
            return [part.decode("utf-8") for part in parts[:cnt]]

        self.assertEqual(main_str(1000), "qcore-watermark")
        self.assertEqual(main_str(1022), "x86_64")
        basenames = read_string_array(1117)
        self.assertIn("QcoreWatermark", basenames)
        self.assertIn("qcore-watermark", basenames)
        file_count = len(basenames)
        # 每个文件元数据数组长度应与文件数一致，且设备/索引标签正确存在
        for tag in (1028, 1030, 1033, 1034, 1035, 1036, 1037, 1039, 1040, 1095, 1096, 1097):
            self.assertEqual(main_arr(tag)[2], file_count, f"RPM tag {tag} 长度不一致")

        # CPIO 载荷名称与数量
        cpio = gzip.decompress(payload)
        cpio_names = _cpio_names(cpio)
        self.assertIn("./opt/qcore-watermark/QcoreWatermark", cpio_names)
        self.assertIn("./opt/qcore-watermark/app/link.py", cpio_names)

    def test_apk_structure(self):
        apk = next(path for path in self.musl_outputs if path.suffix == ".apk")
        raw = apk.read_bytes()
        d1 = zlib.decompressobj(16 + zlib.MAX_WBITS)
        seg1 = d1.decompress(raw) + d1.flush()
        rest1 = d1.unused_data
        d2 = zlib.decompressobj(16 + zlib.MAX_WBITS)
        seg2 = d2.decompress(rest1) + d2.flush()
        self.assertEqual(d2.unused_data, b"")
        comp2_len = len(rest1) - len(d2.unused_data)
        datahash = hashlib.sha256(rest1[:comp2_len]).hexdigest()
        with tarfile.open(fileobj=io.BytesIO(seg1), mode="r:") as tf:
            self.assertEqual(tf.getnames(), [".PKGINFO"])
            pkginfo = tf.extractfile(".PKGINFO").read().decode()
        self.assertIn(f"datahash = {datahash}", pkginfo)
        self.assertIn("pkgver = 1.2.0-r0", pkginfo)
        self.assertIn("arch = x86_64", pkginfo)
        with tarfile.open(fileobj=io.BytesIO(seg2), mode="r:") as tf:
            names = tf.getnames()
            self.assertIn("opt/qcore-watermark/QcoreWatermark", names)
            self.assertIn("usr/share/applications/qcore-watermark.desktop", names)

    def test_arch_structure(self):
        arch = next(path for path in self.glibc_outputs if ".pkg.tar." in path.name)
        raw = arch.read_bytes()
        if arch.suffix == ".zst":
            zstd = shutil.which("zstd")
            if not zstd:
                self.skipTest("本机无 zstd，跳过 Arch 包内容校验")
            tar_bytes = subprocess.run([zstd, "-dc"], input=raw, stdout=subprocess.PIPE, check=True).stdout
        elif arch.suffix == ".xz":
            tar_bytes = lzma.decompress(raw)
        else:
            tar_bytes = gzip.decompress(raw)
        with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:") as tf:
            names = tf.getnames()
            self.assertIn(".PKGINFO", names)
            self.assertIn(".MTREE", names)
            self.assertIn("opt/qcore-watermark/QcoreWatermark", names)
            pkginfo = tf.extractfile(".PKGINFO").read().decode()
        self.assertIn("pkgname = qcore-watermark", pkginfo)
        self.assertIn("arch = x86_64", pkginfo)


if __name__ == "__main__":
    unittest.main()
