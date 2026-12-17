#!/usr/bin/env python3
"""Patches PhysicsFS release-3.2.0 for iOS static cross-compilation (strips macOS IOKit)."""

import sys
from pathlib import Path


def patch_cmakelists(cmake_path: Path) -> None:
    text = cmake_path.read_text(encoding="utf-8")
    marker = "# GALNEXUS_PHYSFS_IOS_PATCHED"
    if marker in text:
        return
    old_block = 'if(APPLE)\n    set(OTHER_LDFLAGS ${OTHER_LDFLAGS} "-framework IOKit -framework Foundation")'
    new_block = (
        f"{marker}\n"
        "if(APPLE)\n"
        "    if(IOS)\n"
        '        add_definitions(-DPHYSFS_NO_CDROM_SUPPORT=1)\n'
        '        set(OTHER_LDFLAGS ${OTHER_LDFLAGS} "-framework Foundation")\n'
        "    else()\n"
        '        set(OTHER_LDFLAGS ${OTHER_LDFLAGS} "-framework IOKit -framework Foundation")\n'
        "    endif()"
    )
    if old_block in text:
        text = text.replace(old_block, new_block, 1)
    else:
        text = text.replace("-framework IOKit ", "", 1)
        text = f"{marker}\nadd_definitions(-DPHYSFS_NO_CDROM_SUPPORT=1)\n" + text
    cmake_path.write_text(text, encoding="utf-8")


def patch_apple_platform(apple_m: Path) -> None:
    text = apple_m.read_text(encoding="utf-8")
    marker = "/* GALNEXUS_PHYSFS_APPLE_IOS */"
    if marker in text:
        return
    anchor = "#ifdef PHYSFS_PLATFORM_APPLE"
    if anchor not in text:
        raise RuntimeError(f"Anchor not found in {apple_m}")
    replacement = (
        f"{anchor}\n"
        f"{marker}\n"
        "#include <TargetConditionals.h>\n"
        "#if defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE && !defined(PHYSFS_NO_CDROM_SUPPORT)\n"
        "#define PHYSFS_NO_CDROM_SUPPORT 1\n"
        "#endif\n"
    )
    apple_m.write_text(text.replace(anchor, replacement, 1), encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 2:
        print("Usage: patch-physfs-ios.py <physfs-src-dir>", file=sys.stderr)
        sys.exit(1)
    physfs_dir = Path(sys.argv[1]).resolve()
    patch_cmakelists(physfs_dir / "CMakeLists.txt")
    patch_apple_platform(physfs_dir / "src" / "physfs_platform_apple.m")
    print(f"[OK] Patched physfs for iOS at {physfs_dir}")


if __name__ == "__main__":
    main()
