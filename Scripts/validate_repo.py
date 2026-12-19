#!/usr/bin/env python3
"""Static integrity and consistency validator for GalNexus repository."""

import json
import os
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

REQUIRED_ABI_FUNCTIONS = [
    "gal_core_init",
    "gal_core_load_game",
    "gal_core_frame_step",
    "gal_core_send_input",
    "gal_core_get_video_surface",
    "gal_core_audio_callback",
    "gal_core_save_state",
    "gal_core_teardown",
    "gal_mmap_open_readonly",
    "gal_mmap_close",
    "gal_archive_list_entries",
    "gal_sdl_host_submit_frame",
    "gal_wasm_init",
    "gal_media_open",
]


def fail(msg: str) -> None:
    print(f"[FAIL] {msg}", file=sys.stderr)
    sys.exit(1)


def check_no_pbxproj() -> None:
    for p in ROOT.rglob("*.pbxproj"):
        fail(f"Forbidden .pbxproj file found: {p}")


def check_json_files() -> None:
    json_paths = [
        ROOT / "deps" / "deps-manifest.json",
        *ROOT.glob("Resources/**/Contents.json"),
    ]
    for p in json_paths:
        if not p.exists():
            fail(f"Missing expected JSON file: {p}")
        try:
            json.loads(p.read_text(encoding="utf-8"))
        except Exception as exc:
            fail(f"Invalid JSON in {p}: {exc}")

    manifest = json.loads((ROOT / "deps" / "deps-manifest.json").read_text(encoding="utf-8"))
    if len(manifest.get("shared_dependencies", [])) < 15:
        fail("deps-manifest.json missing expected shared dependencies")
    if len(manifest.get("engines", [])) < 18:
        fail("deps-manifest.json missing expected engines")


def check_yaml_files() -> None:
    yaml_files = [
        ROOT / "project.yml",
        ROOT / ".github" / "workflows" / "build-deps.yml",
        ROOT / ".github" / "workflows" / "build-ipa.yml",
    ]
    try:
        import yaml  # type: ignore
    except ImportError:
        yaml = None

    for p in yaml_files:
        if not p.exists():
            fail(f"Missing expected YAML file: {p}")
        text = p.read_text(encoding="utf-8")
        if "\t" in text:
            fail(f"Tab character found in YAML file {p}")
        if yaml is not None:
            try:
                yaml.safe_load(text)
            except Exception as exc:
                fail(f"Invalid YAML in {p}: {exc}")

    proj_text = (ROOT / "project.yml").read_text(encoding="utf-8")
    for rel in [
        "Sources/GalNexus",
        "Sources/GalNexus/Info.plist",
        "Sources/GalNexus/Entitlements/GalNexus-FreeSideload.entitlements",
        "Sources/GalNexus/Entitlements/GalNexus-PaidSign.entitlements",
        "Resources/Assets.xcassets",
        "Resources/WebBridge/galnexus_web_bridge.js",
        "Resources/Fonts/GalNexusFallbackCJK.ttf",
        "Tests/UnitTests",
    ]:
        if rel not in proj_text:
            fail(f"project.yml missing path reference: {rel}")
        if not (ROOT / rel).exists():
            fail(f"Path referenced by project.yml does not exist: {rel}")

    if "\n    info:\n" in proj_text:
        fail("project.yml must not declare an `info:` block (XcodeGen overwrites Info.plist); use INFOPLIST_FILE instead")
    if "INFOPLIST_FILE: Sources/GalNexus/Info.plist" not in proj_text:
        fail("project.yml missing INFOPLIST_FILE: Sources/GalNexus/Info.plist")
    if "GENERATE_INFOPLIST_FILE: NO" not in proj_text:
        fail("project.yml missing GENERATE_INFOPLIST_FILE: NO")

    for prebuilt_ref in [
        "prebuilt/xcframeworks/GalCoreABI.xcframework",
        "prebuilt/xcframeworks/GalCoreONS.xcframework",
        "prebuilt/xcframeworks/GalCoreVNDS.xcframework",
        "prebuilt/xcframeworks/GalCoreKiriKiri.xcframework",
        "prebuilt/xcframeworks/GalCoreRenPy.xcframework",
        "prebuilt/xcframeworks/GalCoreAVG32.xcframework",
        "prebuilt/xcframeworks/GalCoreRealLive.xcframework",
        "prebuilt/xcframeworks/GalCoreXSystem35.xcframework",
        "prebuilt/xcframeworks/GalCoreEasyRPG.xcframework",
        "prebuilt/xcframeworks/GalCoreXSystem4.xcframework",
        "prebuilt/xcframeworks/GalCoreMkxpZ.xcframework",
        "prebuilt/xcframeworks/GalCoreBGI.xcframework",
        "prebuilt/xcframeworks/GalCoreCatSystem2.xcframework",
        "prebuilt/xcframeworks/GalCoreArtemis.xcframework",
        "prebuilt/xcframeworks/GalCoreSiglus.xcframework",
        "prebuilt/xcframeworks/GalCoreYuris.xcframework",
        "prebuilt/xcframeworks/GalCoreWin32.xcframework",
        "prebuilt/xcframeworks/GalCoreDroid.xcframework",
        "prebuilt/xcframeworks/libEGL.xcframework",
        "prebuilt/xcframeworks/libGLESv2.xcframework",
        "prebuilt/xcframeworks/MoltenVK.xcframework",
        "prebuilt/xcframeworks/GalSharedDeps.xcframework",
        "prebuilt/resources/renpy_runtime.zip",
        "prebuilt/resources/ruby_stdlib.zip",
    ]:
        if prebuilt_ref not in proj_text:
            fail(f"project.yml missing prebuilt framework reference: {prebuilt_ref}")


def check_entitlements() -> None:
    free_path = ROOT / "Sources" / "GalNexus" / "Entitlements" / "GalNexus-FreeSideload.entitlements"
    paid_path = ROOT / "Sources" / "GalNexus" / "Entitlements" / "GalNexus-PaidSign.entitlements"
    free_txt = free_path.read_text(encoding="utf-8")
    paid_txt = paid_path.read_text(encoding="utf-8")
    ET.fromstring(free_txt)
    ET.fromstring(paid_txt)
    if "increased-memory-limit" in free_txt:
        fail("GalNexus-FreeSideload.entitlements must NOT contain increased-memory-limit")
    if "com.apple.developer.kernel.increased-memory-limit" not in paid_txt:
        fail("GalNexus-PaidSign.entitlements must contain com.apple.developer.kernel.increased-memory-limit")


def check_plist() -> None:
    plist_path = ROOT / "Sources" / "GalNexus" / "Info.plist"
    if not plist_path.exists():
        fail("Missing Info.plist")
    try:
        ET.fromstring(plist_path.read_text(encoding="utf-8"))
    except Exception as exc:
        fail(f"Invalid XML in Info.plist: {exc}")


def check_core_abi_contract() -> None:
    abi_text = "\n".join(
        p.read_text(encoding="utf-8")
        for p in list((ROOT / "CoreABI" / "include").glob("*.h")) + list((ROOT / "CoreABI" / "src").glob("*.c"))
    )
    for fn in REQUIRED_ABI_FUNCTIONS:
        if fn not in abi_text:
            fail(f"CoreABI missing required symbol: {fn}")
    header_text = "\n".join(p.read_text(encoding="utf-8") for p in (ROOT / "CoreABI" / "include").glob("*.h"))
    src_text = "\n".join(p.read_text(encoding="utf-8") for p in (ROOT / "CoreABI" / "src").glob("*.c"))
    for fn in REQUIRED_ABI_FUNCTIONS:
        if fn not in header_text:
            fail(f"CoreABI/include missing declaration: {fn}")
        if fn not in src_text:
            fail(f"CoreABI/src missing implementation: {fn}")


def strip_line_comments(src: str) -> str:
    return "\n".join(re.sub(r"//.*", "", line) for line in src.splitlines())


def check_no_premature_tier2_tier3_code() -> None:
    forbidden_os_images = ["qemu", "wine", "twoyi", "bochs"]
    for name in forbidden_os_images:
        if (ROOT / "Sources" / name).exists() or (ROOT / "CoreABI" / name).exists() or (ROOT / name).exists():
            fail(f"Forbidden full OS image/container directory found: {name}")


def check_swift_and_c_rules() -> None:
    swift_files = list((ROOT / "Sources").rglob("*.swift")) + list((ROOT / "Tests").rglob("*.swift"))
    c_files = list((ROOT / "CoreABI").rglob("*.c")) + list((ROOT / "CoreABI").rglob("*.h"))

    forbidden_swift = [
        (".withSecurityScope", "macOS-only .withSecurityScope used in iOS Swift code"),
        ("fatalError(\"not implemented\"", "Stub fatalError found"),
    ]
    for p in swift_files:
        raw_txt = p.read_text(encoding="utf-8")
        code_only = strip_line_comments(raw_txt)
        for pat, err in forbidden_swift:
            if pat in code_only:
                fail(f"{p}: {err}")
        if re.search(r"\bTODO\b|\bFIXME\b", raw_txt):
            fail(f"{p}: Forbidden TODO/FIXME found")
        if "UI" in p.parts and ".caption2" in code_only:
            fail(f"{p}: Forbidden tiny font .caption2 in UI view")

    for p in c_files:
        txt = p.read_text(encoding="utf-8")
        if re.search(r"\bTODO\b|\bFIXME\b", txt):
            fail(f"{p}: Forbidden TODO/FIXME found in CoreABI")
        if "MAP_JIT" in txt or "PROT_EXEC" in txt:
            # Ensure gal_jit_probe.c never allocates or maps executable pages during probe
            if p.name == "gal_jit_probe.c":
                fail(f"{p}: Probe must never call mmap/MAP_JIT/PROT_EXEC")

    required_phase4 = [
        ROOT / "Cores" / "GalCoreONS" / "gal_core_ons.cpp",
        ROOT / "Cores" / "GalCoreVNDS" / "gal_core_vnds.cpp",
        ROOT / "Cores" / "GalCoreKiriKiri" / "gal_core_kirikiri.cpp",
        ROOT / "Cores" / "GalCoreKiriKiri" / "gal_krkr_plugins.cpp",
        ROOT / "Cores" / "GalCoreRenPy" / "CMakeLists.txt",
        ROOT / "Cores" / "GalCoreRenPy" / "gal_core_renpy.cpp",
        ROOT / "Cores" / "GalCoreRenPy" / "gal_renpy_bootstrap.py",
        ROOT / "Cores" / "GalCoreRenPy" / "gal_renpy_py2compat.py",
        ROOT / "Cores" / "GalCoreAVG32" / "Cargo.toml",
        ROOT / "Cores" / "GalCoreAVG32" / "src" / "lib.rs",
        ROOT / "Cores" / "GalCoreAVG32" / "gal_core_avg32.c",
        ROOT / "Cores" / "GalCoreRealLive" / "Cargo.toml",
        ROOT / "Cores" / "GalCoreRealLive" / "src" / "lib.rs",
        ROOT / "Cores" / "GalCoreRealLive" / "gal_core_reallive.c",
        ROOT / "Cores" / "GalCoreXSystem35" / "CMakeLists.txt",
        ROOT / "Cores" / "GalCoreXSystem35" / "gal_core_xsystem35.cpp",
        ROOT / "Cores" / "GalCoreEasyRPG" / "CMakeLists.txt",
        ROOT / "Cores" / "GalCoreEasyRPG" / "gal_core_easyrpg.cpp",
        ROOT / "Cores" / "GalCoreXSystem4" / "CMakeLists.txt",
        ROOT / "Cores" / "GalCoreXSystem4" / "gal_core_xsystem4.cpp",
        ROOT / "Cores" / "GalCoreMkxpZ" / "CMakeLists.txt",
        ROOT / "Cores" / "GalCoreMkxpZ" / "gal_core_mkxpz.cpp",
        ROOT / "Cores" / "GalCoreBGI" / "CMakeLists.txt",
        ROOT / "Cores" / "GalCoreBGI" / "gal_bgi_nofonts.c",
        ROOT / "Cores" / "GalCoreBGI" / "gal_core_bgi.c",
        ROOT / "Cores" / "GalCoreCatSystem2" / "CMakeLists.txt",
        ROOT / "Cores" / "GalCoreCatSystem2" / "gal_core_catsystem2.c",
        ROOT / "Cores" / "GalCoreArtemis" / "CMakeLists.txt",
        ROOT / "Cores" / "GalCoreArtemis" / "gal_core_artemis.cpp",
        ROOT / "Cores" / "GalCoreSiglus" / "Cargo.toml",
        ROOT / "Cores" / "GalCoreSiglus" / "src" / "lib.rs",
        ROOT / "Cores" / "GalCoreSiglus" / "gal_core_siglus.c",
        ROOT / "Cores" / "GalCoreYuris" / "gal_core_yuris.c",
        ROOT / "Cores" / "GalCoreWin32" / "Cargo.toml",
        ROOT / "Cores" / "GalCoreWin32" / "src" / "lib.rs",
        ROOT / "Cores" / "GalCoreWin32" / "gal_core_win32.c",
        ROOT / "Cores" / "GalCoreDroid" / "gal_core_droid.c",
        ROOT / "Cores" / "GalCoreDroid" / "gal_dynarmic_bridge.h",
        ROOT / "Cores" / "GalCoreDroid" / "gal_dynarmic_bridge.cpp",
        ROOT / "Scripts" / "patch-cpython-ios.py",
        ROOT / "Scripts" / "patch-renpy-ios.py",
        ROOT / "Scripts" / "patch-xsystem35-ios.py",
        ROOT / "Scripts" / "patch-physfs-ios.py",
        ROOT / "Scripts" / "patch-ruby-ios.py",
        ROOT / "Scripts" / "patch-xsystem4-ios.py",
        ROOT / "Scripts" / "patch-mkxpz-ios.py",
        ROOT / "Scripts" / "patch-artemis-ios.py",
        ROOT / "Scripts" / "patch-siglus-ios.py",
        ROOT / "Scripts" / "patch-retrowin32-ios.py",
        ROOT / "Scripts" / "patch-husk-ios.py",
        ROOT / "docs" / "Phase6-Upstream-Audit.md",
        ROOT / "docs" / "RFC-Phase7-Win32Core.md",
        ROOT / "docs" / "RFC-Phase8-DroidCore.md",
        ROOT / "Sources" / "GalNexus" / "NativeRuntime" / "GalMetalShaders.metal",
        ROOT / "Sources" / "GalNexus" / "Theme" / "AnimeTheme.swift",
    ]
    for rp in required_phase4:
        if not rp.exists():
            fail(f"Missing required Phase 4/5A file: {rp}")

    native_hdr = (ROOT / "CoreABI" / "include" / "gal_native_cores.h").read_text(encoding="utf-8")
    for req_reg in [
        "gal_core_renpy_register",
        "gal_core_avg32_register",
        "gal_core_reallive_register",
        "gal_core_xsystem35_register",
        "gal_core_easyrpg_register",
        "gal_core_xsystem4_register",
        "gal_core_mkxpz_register",
        "gal_core_bgi_register",
        "gal_core_catsystem2_register",
        "gal_core_artemis_register",
        "gal_core_siglus_register",
        "gal_core_yuris_register",
        "gal_core_win32_register",
        "gal_core_droid_register",
    ]:
        if req_reg not in native_hdr:
            fail(f"CoreABI/include/gal_native_cores.h missing {req_reg}")


def main() -> None:
    check_no_pbxproj()
    check_json_files()
    check_yaml_files()
    check_entitlements()
    check_plist()
    check_core_abi_contract()
    check_no_premature_tier2_tier3_code()
    check_swift_and_c_rules()
    print("[PASS] All GalNexus repository static validation checks succeeded.")


if __name__ == "__main__":
    main()
