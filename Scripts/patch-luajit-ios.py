#!/usr/bin/env python3
"""Idempotently patches LuaJIT for safe iOS MAP_JIT + W^X toggle and fixes mcode_setprot return bug."""

import sys
from pathlib import Path


def main() -> None:
    if len(sys.argv) != 2:
        print("Usage: patch-luajit-ios.py <luajit-src-dir>", file=sys.stderr)
        sys.exit(1)

    mcode_path = Path(sys.argv[1]).resolve() / "src" / "lj_mcode.c"
    text = mcode_path.read_text(encoding="utf-8")

    marker = "/* GALNEXUS_IOS_JIT_PATCHED */"
    if marker not in text:
        old_cond = (
            "#if defined(LUAJIT_ENABLE_OSX_HRT) && LUAJIT_SECURITY_MCODE != 0 && "
            "defined(MAP_JIT) && __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ >= 110000"
        )
        new_cond = (
            f"{marker}\n"
            "#if (defined(LUAJIT_ENABLE_OSX_HRT) && LUAJIT_SECURITY_MCODE != 0 && "
            "defined(MAP_JIT) && __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ >= 110000) || "
            "(LJ_TARGET_IOS && LUAJIT_SECURITY_MCODE != 0 && defined(MAP_JIT))"
        )
        if old_cond not in text:
            raise RuntimeError("Expected OSX_HRT MAP_JIT condition not found in lj_mcode.c")
        text = text.replace(old_cond, new_cond, 1)

        # Fix upstream void function `mcode_setprot` erroneously returning `0`.
        old_ret = "  pthread_jit_write_protect_np((prot & PROT_EXEC));\n  return 0;"
        new_ret = "  pthread_jit_write_protect_np((prot & PROT_EXEC));\n  return;"
        if old_ret in text:
            text = text.replace(old_ret, new_ret, 1)

        mcode_path.write_text(text, encoding="utf-8")

    print(f"[OK] Patched LuaJIT lj_mcode.c for iOS at {mcode_path}")


if __name__ == "__main__":
    main()
