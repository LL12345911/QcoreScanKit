#!/usr/bin/env python3
"""生成 Example/QcoreScanKitDemo.xcodeproj。

工程包含两个 app target：
- QcoreScanKitDemo：标准 CocoaPods 示例 target，执行 `cd Example && pod install` 后使用本地 pod。
- QcoreScanKitStandaloneDemo：不依赖 CocoaPods 的直接源码 target，便于本机立即运行与验证。
"""

import hashlib
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXAMPLE = os.path.join(ROOT, "Example")
PROJECT_DIR = os.path.join(EXAMPLE, "QcoreScanKitDemo.xcodeproj")
DEMO_DIR = "QcoreScanKitDemo"
CLASSES_ROOT = os.path.join(ROOT, "QcoreScanKit", "Classes")


def uid(key):
    return hashlib.md5(key.encode()).hexdigest().upper()[:24]


def q(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def array(items, indent=4):
    pad = "\t" * indent
    if not items:
        return "(\n" + pad + ")"
    return "(\n" + "".join(f"{pad}\t{q(x)},\n" for x in items) + pad + ")"


def dict_block(pairs, indent=4):
    pad = "\t" * indent
    out = "{\n"
    for key, value in pairs:
        out += f"{pad}\t{key} = {value};\n"
    out += pad + "}"
    return out


def collect_qcore_files():
    sources = []
    headers = []
    for dp, _, fs in os.walk(CLASSES_ROOT):
        for f in sorted(fs):
            full = os.path.join(dp, f)
            rel_from_classes = os.path.relpath(full, CLASSES_ROOT)
            rel_from_example = os.path.join("../QcoreScanKit/Classes", rel_from_classes)
            if f.endswith(".m"):
                sources.append(rel_from_example)
            elif f.endswith(".h"):
                headers.append(rel_from_example)
    return sorted(sources), sorted(headers)


def main():
    demo_sources = [
        os.path.join(DEMO_DIR, "main.m"),
        os.path.join(DEMO_DIR, "AppDelegate.m"),
        os.path.join(DEMO_DIR, "SceneDelegate.m"),
        os.path.join(DEMO_DIR, "ViewController.m"),
        os.path.join(DEMO_DIR, "CustomScannerViewController.m"),
        os.path.join(DEMO_DIR, "GenerateCodeViewController.m"),
    ]
    demo_headers = [
        os.path.join(DEMO_DIR, "AppDelegate.h"),
        os.path.join(DEMO_DIR, "SceneDelegate.h"),
        os.path.join(DEMO_DIR, "ViewController.h"),
        os.path.join(DEMO_DIR, "CustomScannerViewController.h"),
        os.path.join(DEMO_DIR, "GenerateCodeViewController.h"),
    ]
    info_plist = os.path.join(DEMO_DIR, "Info.plist")
    qcore_sources, qcore_headers = collect_qcore_files()

    file_refs = []   # (fid, name, path, filetype, sourceTree)
    build_files = []  # (bid, fref, name, settings)

    def add_ref(key, name, path, filetype, source_tree="SOURCE_ROOT"):
        fid = uid("fref:" + key)
        file_refs.append((fid, name, path, filetype, source_tree))
        return fid

    def add_build(target_key, phase, fref, name, settings="settings = {ATTRIBUTES = (); };"):
        bid = uid(f"bf:{target_key}:{phase}:{name}")
        build_files.append((bid, fref, name, settings))
        return bid

    demo_refs = {}
    for path in demo_sources + demo_headers:
        name = os.path.basename(path)
        ft = "sourcecode.c.objc" if path.endswith(".m") else "sourcecode.c.h"
        demo_refs[path] = add_ref("demo:" + path, name, path, ft)
    info_ref = add_ref("demo:plist", "Info.plist", info_plist, "text.plist.xml")

    qcore_refs = {}
    for path in qcore_sources + qcore_headers:
        name = os.path.basename(path)
        ft = "sourcecode.c.objc" if path.endswith(".m") else "sourcecode.c.h"
        qcore_refs[path] = add_ref("qcore:" + path, name, path, ft)

    product_refs = {}
    for target_name in ("QcoreScanKitDemo", "QcoreScanKitStandaloneDemo"):
        product_refs[target_name] = add_ref(
            "product:" + target_name, target_name + ".app", target_name + ".app",
            "wrapper.application", "BUILT_PRODUCTS_DIR"
        )

    targets = []

    def make_target(key, name, bundle_id, sources, qcore_source_list, resources, extra_settings, copy_assets=False):
        tid = uid("target:" + key)
        src_phase = uid("phase:src:" + key)
        frm_phase = uid("phase:frm:" + key)
        res_phase = uid("phase:res:" + key)
        cfg_list = uid("cfglist:" + key)
        debug_cfg = uid("cfg:debug:" + key)
        release_cfg = uid("cfg:release:" + key)

        src_ids = [add_build(key, "src", demo_refs[p], os.path.basename(p)) for p in sources]
        src_ids += [add_build(key, "src", qcore_refs[p], os.path.basename(p)) for p in qcore_source_list]
        res_ids = [add_build(key, "res", r[0], r[1]) for r in resources]

        common_settings = [
            ("CODE_SIGN_STYLE", "Automatic"),
            ("CURRENT_PROJECT_VERSION", "1"),
            ("MARKETING_VERSION", "1.0"),
            ("GENERATE_INFOPLIST_FILE", "NO"),
            ("INFOPLIST_FILE", q(info_plist)),
            ("PRODUCT_BUNDLE_IDENTIFIER", q(bundle_id)),
            ("PRODUCT_NAME", "\"$(TARGET_NAME)\""),
            ("TARGETED_DEVICE_FAMILY", q("1,2")),
            ("LD_RUNPATH_SEARCH_PATHS", array(["$(inherited)", "@executable_path/Frameworks"])),
            ("OTHER_LDFLAGS", array([
                "$(inherited)", "-ObjC",
                "-framework", "Foundation", "-framework", "UIKit",
                "-framework", "CoreGraphics", "-framework", "CoreImage",
                "-framework", "ImageIO", "-framework", "QuartzCore",
                "-framework", "AVFoundation", "-framework", "CoreMedia",
                "-framework", "CoreVideo", "-framework", "PhotosUI", "-framework", "Photos",
                "-framework", "Vision",
            ])),
            ("WARNING_CFLAGS", q("$(inherited) -Wall -Wextra -Wno-unused-parameter")),
        ]
        common_settings.extend(extra_settings)
        debug_settings = common_settings + [("ONLY_ACTIVE_ARCH", "YES")]
        release_settings = common_settings

        script_phase = uid("phase:script:" + key) if copy_assets else None
        targets.append({
            "id": tid, "key": key, "name": name, "product_ref": product_refs[name],
            "src_phase": src_phase, "frm_phase": frm_phase, "res_phase": res_phase,
            "script_phase": script_phase,
            "cfg_list": cfg_list, "debug_cfg": debug_cfg, "release_cfg": release_cfg,
            "src_ids": src_ids, "res_ids": res_ids,
            "debug_settings": debug_settings, "release_settings": release_settings,
        })

    make_target(
        "demo", "QcoreScanKitDemo", "com.example.QcoreScanKitDemo",
        demo_sources, [], [], [],
    )
    header_paths = [
        "$(SRCROOT)/Headers",
        "$(SRCROOT)/../QcoreScanKit/Classes",
        "$(SRCROOT)/../QcoreScanKit/Classes/Core/Geom",
        "$(SRCROOT)/../QcoreScanKit/Classes/Core/ImageProc",
        "$(SRCROOT)/../QcoreScanKit/Classes/Core/Decoder",
        "$(SRCROOT)/../QcoreScanKit/Classes/Core/Detector",
        "$(SRCROOT)/../QcoreScanKit/Classes/Core/OneD",
        "$(SRCROOT)/../QcoreScanKit/Classes/Core/TwoD",
        "$(SRCROOT)/../QcoreScanKit/Classes/Core/Public",
        "$(SRCROOT)/../QcoreScanKit/Classes/Scanner",
    ]
    make_target(
        "standalone", "QcoreScanKitStandaloneDemo", "com.example.QcoreScanKitDemo.standalone",
        demo_sources, qcore_sources, [],
        [("HEADER_SEARCH_PATHS", array(header_paths)), ("ENABLE_USER_SCRIPT_SANDBOXING", "NO")],
        copy_assets=True,
    )

    # 分组
    demo_children = [demo_refs[p] for p in demo_sources + demo_headers] + [info_ref]
    demo_group = uid("group:Demo")
    qcore_children = [qcore_refs[p] for p in qcore_sources + qcore_headers]
    qcore_group = uid("group:QcoreScanKit")
    products_group = uid("group:Products")
    main_group = uid("group:Main")
    products_children = [product_refs["QcoreScanKitDemo"], product_refs["QcoreScanKitStandaloneDemo"]]

    out = []
    out.append("// !$*UTF8*$!")
    out.append("{")
    out.append("\tarchiveVersion = 1;")
    out.append("\tclasses = {\n\t};")
    out.append("\tobjectVersion = 56;")
    out.append("\tobjects = {")

    out.append("\n/* Begin PBXBuildFile section */")
    for bid, fref, name, settings in build_files:
        out.append(f"\t\t{bid} /* {name} in Build */ = {{isa = PBXBuildFile; fileRef = {fref} /* {name} */; {settings} }};")
    out.append("/* End PBXBuildFile section */")

    out.append("\n/* Begin PBXFileReference section */")
    for fid, name, path, ft, st in file_refs:
        out.append(f"\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {ft}; name = {q(name)}; path = {q(path)}; sourceTree = {q(st)}; }};")
    out.append("/* End PBXFileReference section */")

    out.append("\n/* Begin PBXFrameworksBuildPhase section */")
    for t in targets:
        out.append(f"\t\t{t['frm_phase']} /* Frameworks */ = {{")
        out.append("\t\t\tisa = PBXFrameworksBuildPhase;")
        out.append("\t\t\tbuildActionMask = 2147483647;")
        out.append("\t\t\tfiles = (\n\t\t\t);")
        out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        out.append("\t\t};")
    out.append("/* End PBXFrameworksBuildPhase section */")

    out.append("\n/* Begin PBXGroup section */")
    out.append(f"\t\t{main_group} = {{")
    out.append("\t\t\tisa = PBXGroup;")
    out.append("\t\t\tchildren = (")
    out.append(f"\t\t\t\t{demo_group} /* QcoreScanKitDemo */,")
    out.append(f"\t\t\t\t{qcore_group} /* QcoreScanKit */,")
    out.append(f"\t\t\t\t{products_group} /* Products */,")
    out.append("\t\t\t);")
    out.append("\t\t\tsourceTree = \"<group>\";")
    out.append("\t\t};")
    out.append(f"\t\t{demo_group} /* QcoreScanKitDemo */ = {{")
    out.append("\t\t\tisa = PBXGroup;")
    out.append("\t\t\tchildren = (")
    for fid in demo_children:
        out.append(f"\t\t\t\t{fid},")
    out.append("\t\t\t);")
    out.append("\t\t\tname = QcoreScanKitDemo;")
    out.append("\t\t\tsourceTree = \"<group>\";")
    out.append("\t\t};")
    out.append(f"\t\t{qcore_group} /* QcoreScanKit */ = {{")
    out.append("\t\t\tisa = PBXGroup;")
    out.append("\t\t\tchildren = (")
    for fid in qcore_children:
        out.append(f"\t\t\t\t{fid},")
    out.append("\t\t\t);")
    out.append("\t\t\tname = QcoreScanKit;")
    out.append("\t\t\tsourceTree = \"<group>\";")
    out.append("\t\t};")
    out.append(f"\t\t{products_group} /* Products */ = {{")
    out.append("\t\t\tisa = PBXGroup;")
    out.append("\t\t\tchildren = (")
    for fid in products_children:
        out.append(f"\t\t\t\t{fid},")
    out.append("\t\t\t);")
    out.append("\t\t\tname = Products;")
    out.append("\t\t\tsourceTree = \"<group>\";")
    out.append("\t\t};")
    out.append("/* End PBXGroup section */")

    out.append("\n/* Begin PBXNativeTarget section */")
    for t in targets:
        out.append(f"\t\t{t['id']} /* {t['name']} */ = {{")
        out.append("\t\t\tisa = PBXNativeTarget;")
        out.append(f"\t\t\tbuildConfigurationList = {t['cfg_list']} /* Build configuration list for PBXNativeTarget \"{t['name']}\" */;")
        out.append("\t\t\tbuildPhases = (")
        out.append(f"\t\t\t\t{t['src_phase']} /* Sources */,")
        out.append(f"\t\t\t\t{t['frm_phase']} /* Frameworks */,")
        out.append(f"\t\t\t\t{t['res_phase']} /* Resources */,")
        if t["script_phase"]:
            out.append(f"\t\t\t\t{t['script_phase']} /* Copy QcoreScanKit Images */,")
        out.append("\t\t\t);")
        out.append("\t\t\tbuildRules = (\n\t\t\t);")
        out.append("\t\t\tdependencies = (\n\t\t\t);")
        out.append(f"\t\t\tname = {t['name']};")
        out.append(f"\t\t\tproductName = {t['name']};")
        out.append(f"\t\t\tproductReference = {t['product_ref']} /* {t['name']}.app */;")
        out.append("\t\t\tproductType = \"com.apple.product-type.application\";")
        out.append("\t\t};")
    out.append("/* End PBXNativeTarget section */")

    out.append("\n/* Begin PBXProject section */")
    project_id = uid("project")
    out.append(f"\t\t{project_id} /* Project object */ = {{")
    out.append("\t\t\tisa = PBXProject;")
    out.append("\t\t\tattributes = {")
    out.append("\t\t\t\tLastUpgradeCheck = 2700;")
    out.append("\t\t\t};")
    out.append("\t\t\tbuildConfigurationList = " + uid("cfglist:project") + " /* Build configuration list for PBXProject \"QcoreScanKitDemo\" */;")
    out.append("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
    out.append("\t\t\tdevelopmentRegion = en;")
    out.append("\t\t\thasScannedForEncodings = 0;")
    out.append("\t\t\tknownRegions = (\n\t\t\t\ten,\n\t\t\t\tBase,\n\t\t\t);")
    out.append(f"\t\t\tmainGroup = {main_group};")
    out.append(f"\t\t\tproductRefGroup = {products_group} /* Products */;")
    out.append("\t\t\tprojectDirPath = \"\";")
    out.append("\t\t\tprojectRoot = \"\";")
    out.append("\t\t\ttargets = (")
    for t in targets:
        out.append(f"\t\t\t\t{t['id']} /* {t['name']} */,")
    out.append("\t\t\t);")
    out.append("\t\t};")
    out.append("/* End PBXProject section */")

    out.append("\n/* Begin PBXResourcesBuildPhase section */")
    for t in targets:
        out.append(f"\t\t{t['res_phase']} /* Resources */ = {{")
        out.append("\t\t\tisa = PBXResourcesBuildPhase;")
        out.append("\t\t\tbuildActionMask = 2147483647;")
        out.append("\t\t\tfiles = (")
        for bid in t["res_ids"]:
            out.append(f"\t\t\t\t{bid},")
        out.append("\t\t\t);")
        out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        out.append("\t\t};")
    out.append("/* End PBXResourcesBuildPhase section */")

    out.append("\n/* Begin PBXShellScriptBuildPhase section */")
    asset_dir = os.path.join(ROOT, "QcoreScanKit", "Assets")
    asset_names = sorted(f for f in os.listdir(asset_dir) if f.endswith(".png"))
    input_paths = [f"$(SRCROOT)/../QcoreScanKit/Assets/{f}" for f in asset_names]
    output_paths = [f"$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/QcoreScanKit.bundle/{f}" for f in asset_names]
    privacy_path = os.path.join(ROOT, "QcoreScanKit", "PrivacyInfo.xcprivacy")
    if os.path.isfile(privacy_path):
        input_paths.append("$(SRCROOT)/../QcoreScanKit/PrivacyInfo.xcprivacy")
        output_paths.append("$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/QcoreScanKit.bundle/PrivacyInfo.xcprivacy")
    script_body = (
        "set -euo pipefail\n"
        "BUNDLE_DIR=\"${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/QcoreScanKit.bundle\"\n"
        "rm -rf \"${BUNDLE_DIR}\"\n"
        "mkdir -p \"${BUNDLE_DIR}\"\n"
        "cp \"${SRCROOT}/../QcoreScanKit/Assets/\"*.png \"${BUNDLE_DIR}/\"\n"
    )
    if os.path.isfile(privacy_path):
        script_body += (
            "cp \"${SRCROOT}/../QcoreScanKit/PrivacyInfo.xcprivacy\" \"${BUNDLE_DIR}/PrivacyInfo.xcprivacy\"\n"
        )
    for t in targets:
        if not t["script_phase"]:
            continue
        out.append(f"\t\t{t['script_phase']} /* Copy QcoreScanKit Images */ = {{")
        out.append("\t\t\tisa = PBXShellScriptBuildPhase;")
        out.append("\t\t\talwaysOutOfDate = 0;")
        out.append("\t\t\tbuildActionMask = 2147483647;")
        out.append("\t\t\tfiles = (\n\t\t\t);")
        out.append("\t\t\tinputFileListPaths = (\n\t\t\t);")
        out.append("\t\t\tinputPaths = (")
        for p in input_paths:
            out.append(f"\t\t\t\t{q(p)},")
        out.append("\t\t\t);")
        out.append("\t\t\tname = \"Copy QcoreScanKit Images\";")
        out.append("\t\t\toutputFileListPaths = (\n\t\t\t);")
        out.append("\t\t\toutputPaths = (")
        for p in output_paths:
            out.append(f"\t\t\t\t{q(p)},")
        out.append("\t\t\t);")
        out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        out.append("\t\t\tshellPath = /bin/sh;")
        out.append(f"\t\t\tshellScript = {q(script_body)};")
        out.append("\t\t};")
    out.append("/* End PBXShellScriptBuildPhase section */")

    out.append("\n/* Begin PBXSourcesBuildPhase section */")
    for t in targets:
        out.append(f"\t\t{t['src_phase']} /* Sources */ = {{")
        out.append("\t\t\tisa = PBXSourcesBuildPhase;")
        out.append("\t\t\tbuildActionMask = 2147483647;")
        out.append("\t\t\tfiles = (")
        for bid in t["src_ids"]:
            out.append(f"\t\t\t\t{bid},")
        out.append("\t\t\t);")
        out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        out.append("\t\t};")
    out.append("/* End PBXSourcesBuildPhase section */")

    out.append("\n/* Begin XCBuildConfiguration section */")
    project_common = [
        ("ALWAYS_SEARCH_USER_PATHS", "NO"),
        ("CLANG_ENABLE_MODULES", "YES"),
        ("CLANG_ENABLE_OBJC_ARC", "YES"),
        ("IPHONEOS_DEPLOYMENT_TARGET", "15.0"),
        ("SDKROOT", "iphoneos"),
        ("SUPPORTED_PLATFORMS", q("iphoneos iphonesimulator")),
    ]
    project_debug = project_common + [
        ("DEBUG_INFORMATION_FORMAT", "dwarf"),
        ("ENABLE_TESTABILITY", "YES"),
        ("GCC_OPTIMIZATION_LEVEL", "0"),
        ("ONLY_ACTIVE_ARCH", "YES"),
    ]
    project_release = project_common + [
        ("DEBUG_INFORMATION_FORMAT", "\"dwarf-with-dsym\""),
        ("ENABLE_NS_ASSERTIONS", "NO"),
        ("VALIDATE_PRODUCT", "YES"),
    ]

    def write_cfg(cid, name, settings):
        out.append(f"\t\t{cid} /* {name} */ = {{")
        out.append("\t\t\tisa = XCBuildConfiguration;")
        out.append("\t\t\tbuildSettings = {")
        for k, v in settings:
            out.append(f"\t\t\t\t{k} = {v};")
        out.append("\t\t\t};")
        out.append(f"\t\t\tname = {name};")
        out.append("\t\t};")

    proj_cfg_list = uid("cfglist:project")
    write_cfg(uid("cfg:debug:project"), "Debug", project_debug)
    write_cfg(uid("cfg:release:project"), "Release", project_release)
    for t in targets:
        write_cfg(t["debug_cfg"], "Debug", t["debug_settings"])
        write_cfg(t["release_cfg"], "Release", t["release_settings"])
    out.append("/* End XCBuildConfiguration section */")

    out.append("\n/* Begin XCConfigurationList section */")
    def write_cfglist(cid, label, debug, release):
        out.append(f"\t\t{cid} /* {label} */ = {{")
        out.append("\t\t\tisa = XCConfigurationList;")
        out.append("\t\t\tbuildConfigurations = (")
        out.append(f"\t\t\t\t{debug} /* Debug */,")
        out.append(f"\t\t\t\t{release} /* Release */,")
        out.append("\t\t\t);")
        out.append("\t\t\tdefaultConfigurationIsVisible = 0;")
        out.append("\t\t\tdefaultConfigurationName = Release;")
        out.append("\t\t};")
    write_cfglist(proj_cfg_list, "Build configuration list for PBXProject \"QcoreScanKitDemo\"",
                  uid("cfg:debug:project"), uid("cfg:release:project"))
    for t in targets:
        write_cfglist(t["cfg_list"],
                      f"Build configuration list for PBXNativeTarget \"{t['name']}\"",
                      t["debug_cfg"], t["release_cfg"])
    out.append("/* End XCConfigurationList section */")

    out.append("\t};")
    out.append(f"\trootObject = {project_id} /* Project object */;")
    out.append("}")

    os.makedirs(PROJECT_DIR, exist_ok=True)
    with open(os.path.join(PROJECT_DIR, "project.pbxproj"), "w") as f:
        f.write("\n".join(out) + "\n")

    # scheme
    scheme_dir = os.path.join(PROJECT_DIR, "xcshareddata", "xcschemes")
    os.makedirs(scheme_dir, exist_ok=True)
    for t in targets:
        scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "2700" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{t['id']}" BuildableName = "{t['name']}.app" BlueprintName = "{t['name']}" ReferencedContainer = "container:QcoreScanKitDemo.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{t['id']}" BuildableName = "{t['name']}.app" BlueprintName = "{t['name']}" ReferencedContainer = "container:QcoreScanKitDemo.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{t['id']}" BuildableName = "{t['name']}.app" BlueprintName = "{t['name']}" ReferencedContainer = "container:QcoreScanKitDemo.xcodeproj"/>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug"/>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES"/>
</Scheme>
'''
        with open(os.path.join(scheme_dir, t["name"] + ".xcscheme"), "w") as f:
            f.write(scheme)

    print("Generated", PROJECT_DIR)


if __name__ == "__main__":
    main()
