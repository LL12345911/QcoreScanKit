#!/usr/bin/env python3
"""生成 QcoreScanKit.xcodeproj（pbxproj + 共享 scheme）。

目标：
- QCore        静态库（libQCore.a，macOS / iOS）
- QCore        Framework（QCore.framework，模块名 QCore，macOS / iOS）
- qore         命令行工具（链接 libQCore.a）
- qore-bench   基准评测工具（链接 libQCore.a）
- QCoreTests   XCTest 单元测试包（链接 libQCore.a 与 XCTest）
"""

import hashlib
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROJECT_NAME = "QcoreScanKit"

_id_counter = 0


def uid(key: str) -> str:
    h = hashlib.md5(key.encode()).hexdigest().upper()
    return h[:24]


CLASSES_ROOT = os.path.join("QcoreScanKit", "Classes")
CORE_ROOT = os.path.join(CLASSES_ROOT, "Core")
SCANNER_ROOT = os.path.join(CLASSES_ROOT, "Scanner")
ASSETS_ROOT = os.path.join("QcoreScanKit", "Assets")


def compute_sources():
    qcore_sources = []
    qcore_headers = []
    for sub in ("Geom", "ImageProc", "Decoder", "Detector", "OneD", "TwoD", "MaxiCode", "Watermark", "Public"):
        d = os.path.join(ROOT, CORE_ROOT, sub)
        if not os.path.isdir(d):
            continue
        for f in sorted(os.listdir(d)):
            rel = os.path.join(CORE_ROOT, sub, f)
            if f.endswith(".m"):
                qcore_sources.append(rel)
            elif f.endswith(".h"):
                qcore_headers.append(rel)
    scanner_sources = []
    scanner_headers = []
    scanner_dir = os.path.join(ROOT, SCANNER_ROOT)
    if os.path.isdir(scanner_dir):
        for f in sorted(os.listdir(scanner_dir)):
            rel = os.path.join(SCANNER_ROOT, f)
            if f.endswith(".m"):
                scanner_sources.append(rel)
            elif f.endswith(".h"):
                scanner_headers.append(rel)
    umbrella_rel = os.path.join(CLASSES_ROOT, "QcoreScanKit.h")
    if os.path.isfile(os.path.join(ROOT, umbrella_rel)):
        scanner_headers.append(umbrella_rel)
    test_sources = []
    test_headers = []
    for f in sorted(os.listdir(os.path.join(ROOT, "Tests"))):
        rel = os.path.join("Tests", f)
        if f.endswith(".m"):
            test_sources.append(rel)
        elif f.endswith(".h"):
            test_headers.append(rel)
    return qcore_sources, qcore_headers, scanner_sources, scanner_headers, test_sources, test_headers


def _array(items):
    return "(\n" + "".join(f'\t\t\t\t\t"{x}",\n' for x in items) + "\t\t\t\t)"

CORE_INCLUDE_DIRS = ["Geom", "ImageProc", "Decoder", "Detector", "OneD", "TwoD", "MaxiCode", "Watermark", "Public"]

HEADER_SEARCH_PATHS = _array([
    "$(SRCROOT)/QcoreScanKit/Classes/Core/" + d for d in CORE_INCLUDE_DIRS
])


def main():
    qcore_sources, qcore_headers, scanner_sources, scanner_headers, test_sources, test_headers = compute_sources()
    assets_dir = os.path.join(ROOT, ASSETS_ROOT)
    asset_rels = []
    if os.path.isdir(assets_dir):
        for f in sorted(os.listdir(assets_dir)):
            if f.endswith(".png"):
                asset_rels.append(os.path.join(ASSETS_ROOT, f))
    privacy_rel = os.path.join("QcoreScanKit", "PrivacyInfo.xcprivacy")
    if os.path.isfile(os.path.join(ROOT, privacy_rel)):
        asset_rels.append(privacy_rel)

    # 产品文件引用
    products = {
        "libQCore.a": ("archive.ar", "QCore", "libQCore.a"),
        "QCore.framework": ("wrapper.framework", "QCoreKit", "QCore.framework"),
        "QCoreScanner.framework": ("wrapper.framework", "QCoreScanner", "QCoreScanner.framework"),
        "qore": ("compiled.mach-o.executable", "qore", "qore"),
        "qore-bench": ("compiled.mach-o.executable", "qore-bench", "qore-bench"),
        "QCoreTests.xctest": ("wrapper.cfbundle", "QCoreTests", "QCoreTests.xctest"),
    }

    file_refs = []       # (id, name, path, filetype, root-relative-path)
    build_files = []     # (id, fileref_id, name, settings)
    groups = []          # (id, name, path, children_ids, is_main)
    targets = []         # dicts

    # 目录分组
    dir_groups = {}
    all_rels = (qcore_sources + qcore_headers + scanner_sources + scanner_headers +
                test_sources + test_headers + asset_rels + ["CLI/main.m", "Bench/main.m"])
    for rel in all_rels:
        parts = rel.split(os.sep)
        if len(parts) == 2:
            subdir = "."
        else:
            subdir = "/".join(parts[:-1])
        dir_groups.setdefault(subdir, []).append(rel)

    def add_file_ref(rel):
        path = os.path.join(ROOT, rel)
        hrel = rel.replace("/", "_").replace(".", "_")
        fid = uid("fref:" + rel)
        if rel.endswith(".m"):
            ft = "sourcecode.c.objc"
        elif rel.endswith(".h"):
            ft = "sourcecode.c.h"
        elif rel.endswith(".png"):
            ft = "image.png"
        else:
            ft = "text"
        file_refs.append((fid, os.path.basename(rel), rel, ft, path, "SOURCE_ROOT"))
        return fid

    fref_ids = {}
    for subdir, rels in sorted(dir_groups.items()):
        for rel in sorted(rels):
            fref_ids[rel] = add_file_ref(rel)

    # 产品 file refs（BUILT_PRODUCTS_DIR）
    prod_fids = {}
    for name, (ft, _tname, path) in products.items():
        fid = uid("product:" + name)
        prod_fids[name] = fid
        file_refs.append((fid, name, name, ft, path, "BUILT_PRODUCTS_DIR"))
    static_lib_fid = uid("product:QCore")
    prod_fids["QCore"] = static_lib_fid
    file_refs.append((static_lib_fid, "libQCore.a", "libQCore.a", "archive.ar", "libQCore.a", "BUILT_PRODUCTS_DIR"))

    # 分组：子目录组
    group_records = []  # (id, name, path, child_fids)
    dir_gids = {}
    for subdir in sorted(dir_groups):
        gid = uid("group:" + subdir)
        dir_gids[subdir] = gid
        child_fids = [fref_ids[rel] for rel in sorted(dir_groups[subdir])]
        name = subdir
        group_records.append((gid, name, subdir, child_fids))

    # 顶层组
    root_children_spec = []  # (kind, key, name)
    for subdir in sorted(dir_groups):
        root_children_spec.append(("group", dir_gids[subdir], subdir))

    root_children_ids = [x[1] for x in root_children_spec]
    products_group_id = uid("group:Products")
    top_group_id = uid("group:Top")
    project_group_id = uid("project:main")

    # targets 定义
    def make_target(key, name, product_name, prod_type, prod_fid, sources, headers, header_public,
                    settings, deps=(), resources=()):
        tid = uid("target:" + key)
        src_phase = uid("phase:src:" + key)
        hdr_phase = uid("phase:hdr:" + key) if headers is not None else None
        frm_phase = uid("phase:frm:" + key)
        res_phase = uid("phase:res:" + key)
        cfg_list = uid("cfglist:" + key)
        debug_cfg = uid("cfg:debug:" + key)
        release_cfg = uid("cfg:release:" + key)

        src_build_ids = []
        for rel in sources:
            bid = uid("bf:src:" + key + ":" + rel)
            build_files.append((bid, fref_ids[rel], os.path.basename(rel), 'settings = {ATTRIBUTES = (); };'))
            src_build_ids.append(bid)

        hdr_build_ids = []
        if headers is not None:
            for rel in headers:
                bid = uid("bf:hdr:" + key + ":" + rel)
                attr = "Public" if rel in header_public else "Project"
                build_files.append((bid, fref_ids[rel], os.path.basename(rel), f'settings = {{ATTRIBUTES = ({attr},); }};'))
                hdr_build_ids.append(bid)

        res_build_ids = []
        for rel in resources:
            bid = uid("bf:res:" + key + ":" + rel)
            build_files.append((bid, fref_ids[rel], os.path.basename(rel), 'settings = {ATTRIBUTES = (); };'))
            res_build_ids.append(bid)

        frm_build_ids = []
        targets.append({
            "id": tid, "key": key, "name": name, "product_name": product_name,
            "product_type": prod_type, "product_fid": prod_fid,
            "src_phase": src_phase, "hdr_phase": hdr_phase, "frm_phase": frm_phase,
            "res_phase": res_phase, "cfg_list": cfg_list,
            "debug_cfg": debug_cfg, "release_cfg": release_cfg,
            "src_build_ids": src_build_ids, "hdr_build_ids": hdr_build_ids,
            "frm_build_ids": frm_build_ids, "res_build_ids": res_build_ids, "deps": list(deps),
            "settings": settings,
        })
        return tid

    public_headers = {
        os.path.join(CORE_ROOT, "OneD", "QC1D.h") if os.path.isfile(
            os.path.join(ROOT, CORE_ROOT, "OneD", "QC1D.h")) else os.path.join(CORE_ROOT, "Public", "QC1D.h"),
        os.path.join(CORE_ROOT, "TwoD", "QC2D.h"),
        os.path.join(CORE_ROOT, "MaxiCode", "QCMaxiCode.h"),
        os.path.join(CORE_ROOT, "Watermark", "QCWatermark.h"),
        os.path.join(CORE_ROOT, "Geom", "QCGeom.h"),
        os.path.join(CORE_ROOT, "Geom", "QCGeomCurve.h"),
        os.path.join(CORE_ROOT, "ImageProc", "QCImage.h"),
        os.path.join(CORE_ROOT, "ImageProc", "QCImageProc.h"),
        os.path.join(CORE_ROOT, "Decoder", "QCDecoder.h"),
        os.path.join(CORE_ROOT, "Public", "QCQR.h"),
        os.path.join(CORE_ROOT, "Public", "QCQRCodec.h"),
        os.path.join(CORE_ROOT, "Detector", "QCDetector.h"),
        os.path.join(CORE_ROOT, "Public", "QCore.h"),
        os.path.join(SCANNER_ROOT, "QC1DScannerViewController.h"),
        os.path.join(SCANNER_ROOT, "QC2DScannerViewController.h"),
        os.path.join(SCANNER_ROOT, "QCMaxiCodeScannerViewController.h"),
        os.path.join(SCANNER_ROOT, "QCWatermarkViewController.h"),
        os.path.join(SCANNER_ROOT, "QCScannerViewController.h"),
        os.path.join(SCANNER_ROOT, "QCScannerOverlayView.h"),
        os.path.join(SCANNER_ROOT, "UIImage+QCQRCode.h"),
        os.path.join(CLASSES_ROOT, "QcoreScanKit.h"),
    }

    qcore_target_id = make_target(
        "QCore", "QCore", "QCore", "com.apple.product-type.library.static",
        static_lib_fid, qcore_sources, qcore_headers, public_headers,
        {
            "PRODUCT_NAME": "QCore",
            "SUPPORTED_PLATFORMS": '"macosx iphoneos iphonesimulator"',
            "SDKROOT": "auto",
            "MACH_O_TYPE": "staticlib",
            "TARGETED_DEVICE_FAMILY": '"1,2"',
            "HEADER_SEARCH_PATHS": HEADER_SEARCH_PATHS,
            "WARNING_CFLAGS": '"-Wall -Wextra -Wno-unused-parameter"',
            "CODE_SIGNING_ALLOWED": "NO",
        },
    )

    framework_target_id = make_target(
        "QCoreKit", "QCoreKit", "QCore", "com.apple.product-type.framework",
        prod_fids["QCore.framework"], qcore_sources, qcore_headers, public_headers,
        {
            "PRODUCT_NAME": "QCore",
            "PRODUCT_MODULE_NAME": "QCore",
            "DEFINES_MODULE": "YES",
            "SKIP_INSTALL": "YES",
            "SUPPORTED_PLATFORMS": '"macosx iphoneos iphonesimulator"',
            "SDKROOT": "auto",
            "TARGETED_DEVICE_FAMILY": '"1,2"',
            "DYLIB_INSTALL_NAME_BASE": "@rpath",
            "INSTALL_PATH": "$(LOCAL_LIBRARY_DIR)/Frameworks",
            "HEADER_SEARCH_PATHS": HEADER_SEARCH_PATHS,
            "WARNING_CFLAGS": '"-Wall -Wextra -Wno-unused-parameter"',
            "CODE_SIGNING_ALLOWED": "NO",
            "GENERATE_INFOPLIST_FILE": "YES",
            "OTHER_LDFLAGS": '"-framework Vision -framework CoreImage"',
        },
    )

    cli_target_id = make_target(
        "qore", "qore", "qore", "com.apple.product-type.tool",
        prod_fids["qore"], ["CLI/main.m"], None, set(),
        {
            "PRODUCT_NAME": "qore",
            "HEADER_SEARCH_PATHS": HEADER_SEARCH_PATHS,
            "OTHER_LDFLAGS": '"-framework Foundation -framework CoreGraphics -framework ImageIO -framework Vision -framework CoreImage"',
            "WARNING_CFLAGS": '"-Wall -Wextra -Wno-unused-parameter"',
            "CODE_SIGNING_ALLOWED": "NO",
        },
        deps=[qcore_target_id],
    )

    bench_target_id = make_target(
        "qore-bench", "qore-bench", "qore-bench", "com.apple.product-type.tool",
        prod_fids["qore-bench"], ["Bench/main.m"], None, set(),
        {
            "PRODUCT_NAME": "qore-bench",
            "HEADER_SEARCH_PATHS": HEADER_SEARCH_PATHS,
            "OTHER_LDFLAGS": '"-framework Foundation -framework CoreGraphics -framework ImageIO -framework Vision -framework CoreImage"',
            "WARNING_CFLAGS": '"-Wall -Wextra -Wno-unused-parameter"',
            "CODE_SIGNING_ALLOWED": "NO",
        },
        deps=[qcore_target_id],
    )

    tests_target_id = make_target(
        "QCoreTests", "QCoreTests", "QCoreTests", "com.apple.product-type.bundle.unit-test",
        prod_fids["QCoreTests.xctest"], test_sources, test_headers, set(),
        {
            "PRODUCT_NAME": "QCoreTests",
            "PRODUCT_BUNDLE_IDENTIFIER": "com.qorescankit.QCoreTests",
            "HEADER_SEARCH_PATHS": _array([
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Geom",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/ImageProc",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Decoder",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Detector",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/OneD",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/TwoD",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/MaxiCode",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Watermark",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Public",
                "$(SRCROOT)/Tests", "$(PLATFORM_DIR)/Developer/Library/Frameworks",
            ]),
            "FRAMEWORK_SEARCH_PATHS": _array(["$(inherited)", "$(PLATFORM_DIR)/Developer/Library/Frameworks"]),
            "OTHER_LDFLAGS": '"-framework XCTest -framework Foundation -framework CoreGraphics -framework ImageIO -framework Vision -framework CoreImage -ldl"',
            "LD_RUNPATH_SEARCH_PATHS": _array(["$(inherited)", "@loader_path/../Frameworks", "$(PLATFORM_DIR)/Developer/Library/Frameworks"]),
            "WARNING_CFLAGS": '"-Wall -Wextra -Wno-unused-parameter"',
            "CODE_SIGNING_ALLOWED": "NO",
            "GENERATE_INFOPLIST_FILE": "YES",
            "MACOSX_DEPLOYMENT_TARGET": "14.0",
        },
        deps=[qcore_target_id],
    )

    scanner_target_id = make_target(
        "QCoreScanner", "QCoreScanner", "QCoreScanner", "com.apple.product-type.framework",
        prod_fids["QCoreScanner.framework"], qcore_sources + scanner_sources,
        qcore_headers + scanner_headers, public_headers,
        {
            "PRODUCT_NAME": "QCoreScanner",
            "PRODUCT_MODULE_NAME": "QcoreScanKit",
            "DEFINES_MODULE": "YES",
            "SKIP_INSTALL": "YES",
            "SUPPORTED_PLATFORMS": '"iphoneos iphonesimulator"',
            "SDKROOT": "auto",
            "IPHONEOS_DEPLOYMENT_TARGET": "15.0",
            "TARGETED_DEVICE_FAMILY": '"1,2"',
            "DYLIB_INSTALL_NAME_BASE": "@rpath",
            "INSTALL_PATH": "$(LOCAL_LIBRARY_DIR)/Frameworks",
            "HEADER_SEARCH_PATHS": _array([
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Geom",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/ImageProc",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Decoder",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Detector",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/OneD",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/TwoD",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/MaxiCode",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Watermark",
                "$(SRCROOT)/QcoreScanKit/Classes/Core/Public",
                "$(SRCROOT)/QcoreScanKit/Classes/Scanner",
                "$(SRCROOT)/QcoreScanKit/Classes",
            ]),
            "OTHER_LDFLAGS": '"-framework Foundation -framework UIKit -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework CoreGraphics -framework ImageIO -framework PhotosUI -framework QuartzCore -framework Vision -framework CoreImage"',
            "WARNING_CFLAGS": '"-Wall -Wextra -Wno-unused-parameter"',
            "CODE_SIGNING_ALLOWED": "NO",
            "GENERATE_INFOPLIST_FILE": "YES",
        },
        resources=asset_rels,
    )

    # 依赖：tools / tests 链接 libQCore.a（加入 Frameworks build phase 与 target dependency）
    lib_fid = static_lib_fid
    for t in targets:
        if t["key"] in ("qore", "qore-bench", "QCoreTests"):
            bid = uid("bf:link:" + t["key"] + ":libQCore")
            build_files.append((bid, lib_fid, "libQCore.a", "settings = {ATTRIBUTES = (); };"))
            t["frm_build_ids"].append(bid)

    # 生成 pbxproj 文本
    out = []
    out.append("// !$*UTF8*$!")
    out.append("{")
    out.append("\tarchiveVersion = 1;")
    out.append("\tclasses = {\n\t};")
    out.append("\tobjectVersion = 56;")
    out.append("\tobjects = {")

    # PBXBuildFile
    out.append("\n/* Begin PBXBuildFile section */")
    for bid, fid, name, settings in build_files:
        out.append(f"\t\t{bid} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fid} /* {name} */; {settings} }};")
    out.append("/* End PBXBuildFile section */")

    # PBXFileReference
    out.append("\n/* Begin PBXFileReference section */")
    for fid, name, rel, ft, path, src_tree in file_refs:
        if ft == "archive.ar":
            out.append(f'\t\t{fid} /* {name} */ = {{isa = PBXFileReference; explicitFileType = archive.ar; includeInIndex = 0; path = "{path}"; sourceTree = BUILT_PRODUCTS_DIR; }};')
        elif ft == "wrapper.framework":
            out.append(f'\t\t{fid} /* {name} */ = {{isa = PBXFileReference; explicitFileType = wrapper.framework; includeInIndex = 0; path = "{path}"; sourceTree = BUILT_PRODUCTS_DIR; }};')
        elif ft == "compiled.mach-o.executable":
            out.append(f'\t\t{fid} /* {name} */ = {{isa = PBXFileReference; explicitFileType = compiled.mach-o.executable; includeInIndex = 0; path = "{path}"; sourceTree = BUILT_PRODUCTS_DIR; }};')
        elif ft == "wrapper.cfbundle":
            out.append(f'\t\t{fid} /* {name} */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = "{path}"; sourceTree = BUILT_PRODUCTS_DIR; }};')
        elif ft == "sourcecode.c.objc":
            out.append(f'\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.c.objc; name = "{name}"; path = "{rel}"; sourceTree = SOURCE_ROOT; }};')
        elif ft == "sourcecode.c.h":
            out.append(f'\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; name = "{name}"; path = "{rel}"; sourceTree = SOURCE_ROOT; }};')
        else:
            out.append(f'\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {ft}; name = "{name}"; path = "{rel}"; sourceTree = SOURCE_ROOT; }};')
    out.append("/* End PBXFileReference section */")

    # PBXFrameworksBuildPhase
    out.append("\n/* Begin PBXFrameworksBuildPhase section */")
    for t in targets:
        out.append("\t\t%s /* Frameworks */ = {" % t["frm_phase"])
        out.append("\t\t\tisa = PBXFrameworksBuildPhase;")
        out.append("\t\t\tbuildActionMask = 2147483647;")
        out.append("\t\t\tfiles = (")
        for bid in t["frm_build_ids"]:
            out.append(f"\t\t\t\t{bid},")
        out.append("\t\t\t);")
        out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        out.append("\t\t};")
    out.append("/* End PBXFrameworksBuildPhase section */")

    # PBXGroup
    out.append("\n/* Begin PBXGroup section */")
    out.append(f"\t\t{top_group_id} /* Root */ = {{")
    out.append("\t\t\tisa = PBXGroup;")
    out.append("\t\t\tchildren = (")
    for cid in root_children_ids:
        out.append(f"\t\t\t\t{cid},")
    out.append(f"\t\t\t\t{products_group_id} /* Products */,")
    out.append("\t\t\t);")
    out.append('\t\t\tsourceTree = "<group>";')
    out.append("\t\t};")
    for gid, name, path, child_fids in group_records:
        out.append(f"\t\t{gid} /* {name} */ = {{")
        out.append("\t\t\tisa = PBXGroup;")
        out.append("\t\t\tchildren = (")
        for cid in child_fids:
            out.append(f"\t\t\t\t{cid},")
        out.append("\t\t\t);")
        out.append(f'\t\t\tpath = "{path}";')
        out.append('\t\t\tsourceTree = "<group>";')
        out.append("\t\t};")
    out.append(f"\t\t{products_group_id} /* Products */ = {{")
    out.append("\t\t\tisa = PBXGroup;")
    out.append("\t\t\tchildren = (")
    for fid, name in [(static_lib_fid, "libQCore.a"), (prod_fids["QCore.framework"], "QCore.framework"),
                      (prod_fids["QCoreScanner.framework"], "QCoreScanner.framework"),
                      (prod_fids["qore"], "qore"), (prod_fids["qore-bench"], "qore-bench"),
                      (prod_fids["QCoreTests.xctest"], "QCoreTests.xctest")]:
        out.append(f"\t\t\t\t{fid} /* {name} */,")
    out.append("\t\t\t);")
    out.append("\t\t\tname = Products;")
    out.append('\t\t\tsourceTree = "<group>";')
    out.append("\t\t};")
    out.append("/* End PBXGroup section */")

    # PBXHeadersBuildPhase
    out.append("\n/* Begin PBXHeadersBuildPhase section */")
    for t in targets:
        if t["hdr_phase"] is None:
            continue
        out.append(f"\t\t{t['hdr_phase']} /* Headers */ = {{")
        out.append("\t\t\tisa = PBXHeadersBuildPhase;")
        out.append("\t\t\tbuildActionMask = 2147483647;")
        out.append("\t\t\tfiles = (")
        for bid in t["hdr_build_ids"]:
            out.append(f"\t\t\t\t{bid},")
        out.append("\t\t\t);")
        out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        out.append("\t\t};")
    out.append("/* End PBXHeadersBuildPhase section */")

    # PBXNativeTarget
    out.append("\n/* Begin PBXNativeTarget section */")
    for t in targets:
        out.append(f"\t\t{t['id']} /* {t['name']} */ = {{")
        out.append("\t\t\tisa = PBXNativeTarget;")
        out.append(f"\t\t\tbuildConfigurationList = {t['cfg_list']} /* Build configuration list for PBXNativeTarget \"{t['name']}\" */;")
        out.append("\t\t\tbuildPhases = (")
        out.append(f"\t\t\t\t{t['src_phase']} /* Sources */,")
        if t["hdr_phase"] is not None:
            out.append(f"\t\t\t\t{t['hdr_phase']} /* Headers */,")
        out.append(f"\t\t\t\t{t['frm_phase']} /* Frameworks */,")
        out.append(f"\t\t\t\t{t['res_phase']} /* Resources */,")
        out.append("\t\t\t);")
        out.append("\t\t\tbuildRules = (\n\t\t\t);")
        out.append("\t\t\tdependencies = (")
        for dep_id in t["deps"]:
            did = uid(f"dep:{t['key']}:{dep_id}")
            out.append(f"\t\t\t\t{did} /* PBXTargetDependency */,")
        out.append("\t\t\t);")
        out.append(f'\t\t\tname = "{t["name"]}";')
        out.append(f'\t\t\tproductName = "{t["product_name"]}";')
        out.append(f"\t\t\tproductReference = {t['product_fid']} /* {t['product_name']} */;")
        out.append(f"\t\t\tproductType = \"{t['product_type']}\";")
        out.append("\t\t};")
    out.append("/* End PBXNativeTarget section */")

    proxies = []
    for t in targets:
        for dep_id in t["deps"]:
            dep = next(x for x in targets if x["id"] == dep_id)
            proxy_id = uid(f"proxy:{t['key']}:{dep_id}")
            proxies.append((proxy_id, t, dep))
    # 插入到 PBXNativeTarget 之前
    ins_idx = next(i for i, l in enumerate(out) if "Begin PBXNativeTarget section" in l)
    proxy_lines = ["/* Begin PBXContainerItemProxy section */"]
    for proxy_id, t, dep in proxies:
        proxy_lines += [
            f"\t\t{proxy_id} /* PBXContainerItemProxy */ = {{",
            "\t\t\tisa = PBXContainerItemProxy;",
            f"\t\t\tcontainerPortal = {project_group_id} /* Project object */;",
            "\t\t\tproxyType = 1;",
            f"\t\t\tremoteGlobalIDString = {dep['id']};",
            f"\t\t\tremoteInfo = {dep['name']};",
            "\t\t};",
        ]
    proxy_lines.append("/* End PBXContainerItemProxy section */")
    proxy_lines.append("")
    out[ins_idx:ins_idx] = proxy_lines

    # 头部构建段与 PBXProject
    project_section_idx = next(i for i, l in enumerate(out) if "Begin PBXNativeTarget section" in l)
    proj_lines = [
        "/* Begin PBXProject section */",
        f"\t\t{project_group_id} /* Project object */ = {{",
        "\t\t\tisa = PBXProject;",
        "\t\t\tattributes = {",
        '\t\t\t\tBuildIndependentTargetsInParallel = 1;',
        "\t\t\t\tLastUpgradeCheck = 1500;",
        "\t\t\t\tTargetAttributes = {",
    ]
    for t in targets:
        proj_lines += [
            f"\t\t\t\t\t{t['id']} = {{",
            "\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;",
            "\t\t\t\t\t};",
        ]
    proj_lines += [
        "\t\t\t\t};",
        "\t\t\t};",
        f"\t\t\tbuildConfigurationList = {uid('cfglist:project')} /* Build configuration list for PBXProject \"{PROJECT_NAME}\" */;",
        '\t\t\tcompatibilityVersion = "Xcode 14.0";',
        "\t\t\tdevelopmentRegion = en;",
        "\t\t\thasScannedForEncodings = 0;",
        "\t\t\tknownRegions = (\n\t\t\t\ten,\n\t\t\t\tBase,\n\t\t\t);",
        f"\t\t\tmainGroup = {top_group_id};",
        f"\t\t\tproductRefGroup = {products_group_id} /* Products */;",
        '\t\t\tprojectDirPath = "";',
        '\t\t\tprojectRoot = "";',
        "\t\t\ttargets = (",
    ]
    for t in targets:
        proj_lines.append(f"\t\t\t\t{t['id']} /* {t['name']} */,")
    proj_lines += [
        "\t\t\t);",
        "\t\t};",
        "/* End PBXProject section */",
        "",
    ]
    out[project_section_idx:project_section_idx] = proj_lines

    # PBXResourcesBuildPhase
    out.append("\n/* Begin PBXResourcesBuildPhase section */")
    for t in targets:
        out.append(f"\t\t{t['res_phase']} /* Resources */ = {{")
        out.append("\t\t\tisa = PBXResourcesBuildPhase;")
        out.append("\t\t\tbuildActionMask = 2147483647;")
        out.append("\t\t\tfiles = (")
        for bid in t["res_build_ids"]:
            out.append(f"\t\t\t\t{bid},")
        out.append("\t\t\t);")
        out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        out.append("\t\t};")
    out.append("/* End PBXResourcesBuildPhase section */")

    # PBXSourcesBuildPhase
    out.append("\n/* Begin PBXSourcesBuildPhase section */")
    for t in targets:
        out.append(f"\t\t{t['src_phase']} /* Sources */ = {{")
        out.append("\t\t\tisa = PBXSourcesBuildPhase;")
        out.append("\t\t\tbuildActionMask = 2147483647;")
        out.append("\t\t\tfiles = (")
        for bid in t["src_build_ids"]:
            out.append(f"\t\t\t\t{bid},")
        out.append("\t\t\t);")
        out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        out.append("\t\t};")
    out.append("/* End PBXSourcesBuildPhase section */")

    # 依赖 section
    out.append("\n/* Begin PBXTargetDependency section */")
    for proxy_id, t, dep in proxies:
        did = uid(f"dep:{t['key']}:{dep['id']}")
        out += [
            f"\t\t{did} /* PBXTargetDependency */ = {{",
            "\t\t\tisa = PBXTargetDependency;",
            f"\t\t\ttarget = {dep['id']} /* {dep['name']} */;",
            f"\t\t\ttargetProxy = {proxy_id} /* PBXContainerItemProxy */;",
            "\t\t};",
        ]
    out.append("/* End PBXTargetDependency section */")

    # XCBuildConfiguration
    common_debug = {
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "CLANG_ENABLE_MODULES": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "CLANG_ENABLE_OBJC_WEAK": "YES",
        "ENABLE_TESTABILITY": "YES",
        "GCC_OPTIMIZATION_LEVEL": "0",
        "DEBUG_INFORMATION_FORMAT": "dwarf",
        "GCC_PREPROCESSOR_DEFINITIONS": '(\n\t\t\t\t\t"DEBUG=1",\n\t\t\t\t\t"$(inherited)",\n\t\t\t\t)',
        "MACOSX_DEPLOYMENT_TARGET": "12.0",
        "IPHONEOS_DEPLOYMENT_TARGET": "15.0",
        "CLANG_WARN_INT_CONVERSION": "YES",
        "CLANG_WARN_DOCUMENTATION_COMMENTS": "YES",
        "GCC_WARN_ABOUT_RETURN_TYPE": "YES_ERROR",
    }
    common_release = {
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "CLANG_ENABLE_MODULES": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "CLANG_ENABLE_OBJC_WEAK": "YES",
        "ENABLE_NS_ASSERTIONS": "NO",
        "GCC_OPTIMIZATION_LEVEL": "s",
        "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
        "MACOSX_DEPLOYMENT_TARGET": "12.0",
        "IPHONEOS_DEPLOYMENT_TARGET": "15.0",
        "VALIDATE_PRODUCT": "YES",
    }

    def settings_lines(d):
        lines = []
        for k, v in d.items():
            _v = v
            if not (_v.startswith('"') or _v.startswith('(')) and not re.fullmatch(r'[A-Za-z0-9_./$]+', _v):
                _v = '"' + _v + '"'
            lines.append(f"\t\t\t\t{k} = {_v};")
        return lines

    out.append("\n/* Begin XCBuildConfiguration section */")
    # project configs
    for cfg_id, name, base in ((uid("cfg:debug:project"), "Debug", common_debug),
                               (uid("cfg:release:project"), "Release", common_release)):
        out.append(f"\t\t{cfg_id} /* {name} */ = {{")
        out.append("\t\t\tisa = XCBuildConfiguration;")
        out.append("\t\t\tbuildSettings = {")
        out += settings_lines(base)
        out.append("\t\t\t};")
        out.append(f"\t\t\tname = {name};")
        out.append("\t\t};")
    for t in targets:
        for cfg_id, name, is_debug in ((t["debug_cfg"], "Debug", True), (t["release_cfg"], "Release", False)):
            out.append(f"\t\t{cfg_id} /* {name} */ = {{")
            out.append("\t\t\tisa = XCBuildConfiguration;")
            out.append("\t\t\tbuildSettings = {")
            s = dict(t["settings"])
            if is_debug:
                s["GCC_PREPROCESSOR_DEFINITIONS"] = '(\n\t\t\t\t\t"DEBUG=1",\n\t\t\t\t\t"$(inherited)",\n\t\t\t\t)'
            out += settings_lines(s)
            out.append("\t\t\t};")
            out.append(f"\t\t\tname = {name};")
            out.append("\t\t};")
    out.append("/* End XCBuildConfiguration section */")

    # XCConfigurationList
    out.append("\n/* Begin XCConfigurationList section */")
    out.append(f"\t\t{uid('cfglist:project')} /* Build configuration list for PBXProject \"{PROJECT_NAME}\" */ = {{")
    out.append("\t\t\tisa = XCConfigurationList;")
    out.append("\t\t\tbuildConfigurations = (")
    out.append(f"\t\t\t\t{uid('cfg:debug:project')} /* Debug */,")
    out.append(f"\t\t\t\t{uid('cfg:release:project')} /* Release */,")
    out.append("\t\t\t);")
    out.append("\t\t\tdefaultConfigurationIsVisible = 0;")
    out.append("\t\t\tdefaultConfigurationName = Release;")
    out.append("\t\t};")
    for t in targets:
        out.append(f"\t\t{t['cfg_list']} /* Build configuration list for PBXNativeTarget \"{t['name']}\" */ = {{")
        out.append("\t\t\tisa = XCConfigurationList;")
        out.append("\t\t\tbuildConfigurations = (")
        out.append(f"\t\t\t\t{t['debug_cfg']} /* Debug */,")
        out.append(f"\t\t\t\t{t['release_cfg']} /* Release */,")
        out.append("\t\t\t);")
        out.append("\t\t\tdefaultConfigurationIsVisible = 0;")
        out.append("\t\t\tdefaultConfigurationName = Release;")
        out.append("\t\t};")
    out.append("/* End XCConfigurationList section */")

    out.append("\t};")
    out.append(f"\trootObject = {project_group_id} /* Project object */;")
    out.append("}")

    proj_dir = os.path.join(ROOT, f"{PROJECT_NAME}.xcodeproj")
    os.makedirs(proj_dir, exist_ok=True)
    with open(os.path.join(proj_dir, "project.pbxproj"), "w") as f:
        f.write("\n".join(out) + "\n")

    # 共享 scheme：QCoreTests（用于 xcodebuild test）
    schemes_dir = os.path.join(proj_dir, "xcshareddata", "xcschemes")
    os.makedirs(schemes_dir, exist_ok=True)
    scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1500"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "NO"
            buildForArchiving = "NO"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{qcore_target_id}"
               BuildableName = "libQCore.a"
               BlueprintName = "QCore"
               ReferencedContainer = "container:{PROJECT_NAME}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "NO"
            buildForProfiling = "NO"
            buildForArchiving = "NO"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{tests_target_id}"
               BuildableName = "QCoreTests.xctest"
               BlueprintName = "QCoreTests"
               ReferencedContainer = "container:{PROJECT_NAME}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference
            skipped = "NO">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{tests_target_id}"
               BuildableName = "QCoreTests.xctest"
               BlueprintName = "QCoreTests"
               ReferencedContainer = "container:{PROJECT_NAME}.xcodeproj">
            </BuildableReference>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
'''
    with open(os.path.join(schemes_dir, "QCoreTests.xcscheme"), "w") as f:
        f.write(scheme)

    target_by_key = {t["key"]: t for t in targets}

    def write_simple_scheme(target_key, blueprint_name, buildable_name, build_for_testing=False):
        entry = target_by_key[target_key]
        xml = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1500" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "{"YES" if build_for_testing else "NO"}" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{entry["id"]}"
               BuildableName = "{buildable_name}"
               BlueprintName = "{blueprint_name}"
               ReferencedContainer = "container:{PROJECT_NAME}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES"/>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{entry["id"]}"
            BuildableName = "{buildable_name}"
            BlueprintName = "{blueprint_name}"
            ReferencedContainer = "container:{PROJECT_NAME}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{entry["id"]}"
            BuildableName = "{buildable_name}"
            BlueprintName = "{blueprint_name}"
            ReferencedContainer = "container:{PROJECT_NAME}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug"/>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES"/>
</Scheme>
'''
        with open(os.path.join(schemes_dir, f"{blueprint_name}.xcscheme"), "w") as f:
            f.write(xml)

    write_simple_scheme("QCore", "QCore", "libQCore.a")
    write_simple_scheme("QCoreKit", "QCoreKit", "QCore.framework")
    write_simple_scheme("QCoreScanner", "QCoreScanner", "QCoreScanner.framework")
    write_simple_scheme("qore", "qore", "qore")
    write_simple_scheme("qore-bench", "qore-bench", "qore-bench")
    print("Generated", proj_dir)


if __name__ == "__main__":
    main()