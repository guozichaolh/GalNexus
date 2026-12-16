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

        old_mcmap = "#define MCMAP_CREATE\tMAP_JIT"
        new_mcmap = (
            "#define MCMAP_CREATE\tMAP_JIT\n"
            "#if LJ_TARGET_IOS\n"
            "#include <dlfcn.h>\n"
            "static int gal_lj_jit_write_protect(int enable_exec)\n"
            "{\n"
            "  typedef void (*gal_pjw_fn)(int);\n"
            "  static gal_pjw_fn cached_fn = (gal_pjw_fn)0;\n"
            "  static int resolved = 0;\n"
            "  if (!__atomic_load_n(&resolved, __ATOMIC_ACQUIRE)) {\n"
            "    gal_pjw_fn sym = (gal_pjw_fn)dlsym(RTLD_DEFAULT, \"pthread_jit_write_protect_np\");\n"
            "    __atomic_store_n(&cached_fn, sym, __ATOMIC_RELEASE);\n"
            "    __atomic_store_n(&resolved, 1, __ATOMIC_RELEASE);\n"
            "  }\n"
            "  gal_pjw_fn fn = __atomic_load_n(&cached_fn, __ATOMIC_ACQUIRE);\n"
            "  if (fn) {\n"
            "    fn(enable_exec);\n"
            "    return 1;\n"
            "  }\n"
            "  return 0;\n"
            "}\n"
            "#else\n"
            "static int gal_lj_jit_write_protect(int enable_exec)\n"
            "{\n"
            "  pthread_jit_write_protect_np(enable_exec);\n"
            "  return 1;\n"
            "}\n"
            "#endif"
        )
        if old_mcmap not in text:
            raise RuntimeError("Expected MCMAP_CREATE anchor not found in lj_mcode.c")
        text = text.replace(old_mcmap, new_mcmap, 1)

        old_alloc_wp = "  pthread_jit_write_protect_np(0);"
        new_alloc_wp = "  (void)gal_lj_jit_write_protect(0);"
        if old_alloc_wp not in text:
            raise RuntimeError("Expected mcode_alloc_at pthread_jit_write_protect_np(0) anchor not found in lj_mcode.c")
        text = text.replace(old_alloc_wp, new_alloc_wp, 1)

        # Fix upstream void function `mcode_setprot` erroneously returning `0` and use safe iOS wrapper.
        old_ret = "  pthread_jit_write_protect_np((prot & PROT_EXEC));\n  return 0;"
        new_ret = (
            "  if (gal_lj_jit_write_protect((prot & PROT_EXEC) ? 1 : 0)) return;\n"
            "  if (mprotect(p, sz, prot)) mcode_protfail(J);"
        )
        if old_ret not in text:
            raise RuntimeError("Expected mcode_setprot pthread_jit_write_protect_np anchor not found in lj_mcode.c")
        text = text.replace(old_ret, new_ret, 1)

        mcode_path.write_text(text, encoding="utf-8")

    print(f"[OK] Patched LuaJIT lj_mcode.c for iOS at {mcode_path}")


if __name__ == "__main__":
    main()
