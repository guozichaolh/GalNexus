#!/usr/bin/env python3
"""Idempotently patches CPython 3.12.x for iOS static cross-compilation.

1. Adds `*-*-darwin*` cross-compilation support to `configure` and `configure.ac`
   (matching upstream renpy-build's cross-darwin patch while preserving timestamps
   so `make` does not require `autoreconf`).
2. Disables `HAVE_SYSTEM` in `Modules/posixmodule.c` cleanly (`ios-posixmodule.diff`)
   since `system()` is prohibited on iOS.
3. Provides helper mode `--write-setup <build-dir>` to write a deterministic static
   `Modules/Setup.local` and neutralize `*shared*` rules in `Modules/Setup.stdlib`
   so `libpython3.12.a` embeds all required stdlib C modules statically.
"""

import os
import re
import sys
from pathlib import Path

MARKER_CONFIGURE = "# GALNEXUS_CPYTHON_DARWIN_CROSS"
MARKER_POSIX = "/* GALNEXUS_CPYTHON_IOS_POSIX */"


def patch_configure_file(path: Path) -> None:
    text = path.read_text(encoding="utf-8", errors="replace")
    if MARKER_CONFIGURE in text:
        return

    # 1. Move `ac_sys_release=` above `case "$host" in` inside cross_compiling branch,
    #    and insert `*-*-darwin*)` case before `*)`.
    if path.name == "configure.ac":
        wasi_re = re.compile(
            r"(case\s+\"\$host\"\s+in\s*\r?\n\s*\*-\*-linux-android\*\))"
        )
        tail_re = re.compile(
            r"(\*-\*-wasi\)\s*\r?\n\s*ac_sys_system=WASI\s*\r?\n\s*;;\s*\r?\n)(\s*\*\)\s*\r?\n\s*#[^\n]*\r?\n\s*MACHDEP=\"unknown\"\s*\r?\n\s*AC_MSG_ERROR\(\[cross build not supported for \$host\]\)\s*\r?\n\s*esac\s*\r?\n)(\s*ac_sys_release=\s*\r?\n)"
        )
    else:
        wasi_re = re.compile(
            r"(case\s+\"\$host\"\s+in\s*\r?\n\s*\*-\*-linux-android\*\))"
        )
        tail_re = re.compile(
            r"(\*-\*-wasi\)\s*\r?\n\s*ac_sys_system=WASI\s*\r?\n\s*;;\s*\r?\n)(\s*\*\)\s*\r?\n\s*#[^\n]*\r?\n\s*MACHDEP=\"unknown\"\s*\r?\n\s*as_fn_error \$\? \"cross build not supported for \$host\" \"\$LINENO\" 5\s*\r?\n\s*esac\s*\r?\n)(\s*ac_sys_release=\s*\r?\n)"
        )

    if not wasi_re.search(text):
        raise RuntimeError(f"Cross host switch start not found in {path.name}")
    if not tail_re.search(text):
        raise RuntimeError(f"Cross wasi/esac anchor not found in {path.name}")

    text = wasi_re.sub("ac_sys_release=\n\t\\1", text, count=1)
    text = tail_re.sub(
        r"\1\t*-*-darwin*)\n\t    ac_sys_system=Darwin\n\t    ac_sys_release=10.0\n\t    ;;\n\2",
        text,
        count=1,
    )

    # 2. Add `*-*-darwin*)` to the `_host_cpu` case inside `if test "$cross_compiling" = yes`.
    if path.name == "configure.ac":
        cpu_re = re.compile(
            r"(wasm32-\*-\*\s*\|\s*wasm64-\*-\*\)\s*\r?\n\s*_host_cpu=\$host_cpu\s*\r?\n\s*;;\s*\r?\n)(\s*\*\)\s*\r?\n\s*#[^\n]*\r?\n\s*MACHDEP=\"unknown\"\s*\r?\n\s*AC_MSG_ERROR\(\[cross build not supported for \$host\]\)\s*\r?\n\s*esac)"
        )
    else:
        cpu_re = re.compile(
            r"(wasm32-\*-\*\s*\|\s*wasm64-\*-\*\)\s*\r?\n\s*_host_cpu=\$host_cpu\s*\r?\n\s*;;\s*\r?\n)(\s*\*\)\s*\r?\n\s*#[^\n]*\r?\n\s*MACHDEP=\"unknown\"\s*\r?\n\s*as_fn_error \$\? \"cross build not supported for \$host\" \"\$LINENO\" 5\s*\r?\n\s*esac)"
        )

    if not cpu_re.search(text):
        raise RuntimeError(f"Cross _host_cpu anchor not found in {path.name}")

    text = cpu_re.sub(
        r'\1\t*-*-darwin*)\n\t\tcase "$host_cpu" in\n\t\tarm*)\n\t\t\t_host_cpu=arm\n\t\t\t;;\n\t\t*)\n\t\t\t_host_cpu=$host_cpu\n\t\t\t;;\n\t\tesac\n\t\t;;\n\2',
        text,
        count=1,
    )

    # 3. Skip exporting MACOSX_DEPLOYMENT_TARGET when GAL_TARGET_IOS=1 so Apple Clang
    #    never rejects -miphoneos-version-min / -mios-simulator-version-min.
    macos_dt_re = re.compile(
        r'([ \t]*)MACOSX_DEPLOYMENT_TARGET="\$CONFIGURE_MACOSX_DEPLOYMENT_TARGET"\r?\n'
        r'[ \t]*export MACOSX_DEPLOYMENT_TARGET\r?\n'
        r"[ \t]*EXPORT_MACOSX_DEPLOYMENT_TARGET=''"
    )
    m_dt = macos_dt_re.search(text)
    if not m_dt:
        raise RuntimeError(f"MACOSX_DEPLOYMENT_TARGET export block not found in {path.name}")
    ind = m_dt.group(1)
    dt_replacement = (
        f'{ind}if test "${{GAL_TARGET_IOS:-0}}" = "1"; then\n'
        f"{ind}    unset MACOSX_DEPLOYMENT_TARGET\n"
        f"{ind}    CONFIGURE_MACOSX_DEPLOYMENT_TARGET=''\n"
        f"{ind}    EXPORT_MACOSX_DEPLOYMENT_TARGET='#'\n"
        f"{ind}else\n"
        f'{ind}    MACOSX_DEPLOYMENT_TARGET="$CONFIGURE_MACOSX_DEPLOYMENT_TARGET"\n'
        f"{ind}    export MACOSX_DEPLOYMENT_TARGET\n"
        f"{ind}    EXPORT_MACOSX_DEPLOYMENT_TARGET=''\n"
        f"{ind}fi"
    )
    text = text[:m_dt.start()] + dt_replacement + text[m_dt.end():]

    path.write_text(f"{MARKER_CONFIGURE}\n" + text, encoding="utf-8")


def patch_posixmodule(py_dir: Path) -> None:
    p = py_dir / "Modules" / "posixmodule.c"
    text = p.read_text(encoding="utf-8", errors="replace")
    if MARKER_POSIX in text:
        return

    anchor = "os_rmdir_impl(PyObject *module, path_t *path, int dir_fd)"
    idx = text.find(anchor)
    if idx == -1:
        raise RuntimeError("Expected os_rmdir_impl anchor not found in Modules/posixmodule.c")

    # Insert `#undef HAVE_SYSTEM` cleanly after `os_rmdir_impl` closes and before `#ifdef HAVE_SYSTEM`.
    have_sys_idx = text.find("#ifdef HAVE_SYSTEM", idx)
    if have_sys_idx == -1:
        raise RuntimeError("Expected #ifdef HAVE_SYSTEM anchor not found in Modules/posixmodule.c")

    text = (
        text[:have_sys_idx]
        + f"{MARKER_POSIX}\n#undef HAVE_SYSTEM\n#undef HAVE_FORK\n#undef HAVE_VFORK\n#undef HAVE_FORKPTY\n"
        + text[have_sys_idx:]
    )
    p.write_text(text, encoding="utf-8")


def write_static_setup(build_dir: Path, sysroot: Path) -> None:
    """Writes static Modules/Setup.local and clears Setup.stdlib *shared* targets."""
    mods_dir = build_dir / "Modules"
    mods_dir.mkdir(parents=True, exist_ok=True)

    setup_stdlib = mods_dir / "Setup.stdlib"
    setup_stdlib.write_text(
        "# Disabled by GalNexus: all static stdlib C extensions live in Modules/Setup.local\n",
        encoding="utf-8",
    )

    ssl_inc = f"-I{sysroot}/include"
    ssl_lib = f"-L{sysroot}/lib"

    setup_local = f"""# Generated by GalNexus patch-cpython-ios.py for iOS static libpython3.12.a
*static*

array -DPy_BUILD_CORE_BUILTIN arraymodule.c
_asyncio -DPy_BUILD_CORE_BUILTIN _asynciomodule.c
_bisect -DPy_BUILD_CORE_BUILTIN _bisectmodule.c
_bz2 -DPy_BUILD_CORE_BUILTIN _bz2module.c -lbz2
_contextvars -DPy_BUILD_CORE_BUILTIN _contextvarsmodule.c
_csv -DPy_BUILD_CORE_BUILTIN _csv.c
_datetime -DPy_BUILD_CORE_BUILTIN _datetimemodule.c
_heapq -DPy_BUILD_CORE_BUILTIN _heapqmodule.c
_json -DPy_BUILD_CORE_BUILTIN _json.c
_lsprof -DPy_BUILD_CORE_BUILTIN _lsprof.c rotatingtree.c
_lzma -DPy_BUILD_CORE_BUILTIN {ssl_inc} {ssl_lib} _lzmamodule.c -llzma
_opcode -DPy_BUILD_CORE_BUILTIN _opcode.c
_pickle -DPy_BUILD_CORE_BUILTIN _pickle.c
_queue -DPy_BUILD_CORE_BUILTIN _queuemodule.c
_random -DPy_BUILD_CORE_BUILTIN _randommodule.c
_statistics -DPy_BUILD_CORE_BUILTIN _statisticsmodule.c
_struct -DPy_BUILD_CORE_BUILTIN _struct.c
_zoneinfo -DPy_BUILD_CORE_BUILTIN _zoneinfo.c

binascii -DPy_BUILD_CORE_BUILTIN binascii.c
cmath -DPy_BUILD_CORE_BUILTIN cmathmodule.c
math -DPy_BUILD_CORE_BUILTIN mathmodule.c
mmap -DPy_BUILD_CORE_BUILTIN mmapmodule.c
select -DPy_BUILD_CORE_BUILTIN selectmodule.c
unicodedata -DPy_BUILD_CORE_BUILTIN unicodedata.c
zlib -DPy_BUILD_CORE_BUILTIN {ssl_inc} {ssl_lib} zlibmodule.c -lz

pyexpat -DPy_BUILD_CORE_BUILTIN expat/xmlparse.c expat/xmlrole.c expat/xmltok.c pyexpat.c -I$(srcdir)/Modules/expat -DHAVE_EXPAT_CONFIG_H -DXML_POOR_ENTROPY -DUSE_PYEXPAT_CAPI
_elementtree -DPy_BUILD_CORE_BUILTIN -I$(srcdir)/Modules/expat -DHAVE_EXPAT_CONFIG_H -DUSE_PYEXPAT_CAPI _elementtree.c

_md5 md5module.c -DPy_BUILD_CORE_BUILTIN -I$(srcdir)/Modules/_hacl/include -I$(srcdir)/Modules/_hacl _hacl/Hacl_Hash_MD5.c -D_BSD_SOURCE -D_DEFAULT_SOURCE
_sha1 sha1module.c -DPy_BUILD_CORE_BUILTIN -I$(srcdir)/Modules/_hacl/include -I$(srcdir)/Modules/_hacl _hacl/Hacl_Hash_SHA1.c -D_BSD_SOURCE -D_DEFAULT_SOURCE
_sha2 sha2module.c -DPy_BUILD_CORE_BUILTIN -I$(srcdir)/Modules/_hacl/include -I$(srcdir)/Modules/_hacl _hacl/Hacl_Hash_SHA2.c -D_BSD_SOURCE -D_DEFAULT_SOURCE
_sha3 sha3module.c -DPy_BUILD_CORE_BUILTIN -I$(srcdir)/Modules/_hacl/include -I$(srcdir)/Modules/_hacl _hacl/Hacl_Hash_SHA3.c -D_BSD_SOURCE -D_DEFAULT_SOURCE
_blake2 -DPy_BUILD_CORE_BUILTIN _blake2/blake2module.c _blake2/blake2b_impl.c _blake2/blake2s_impl.c -D_BSD_SOURCE -D_DEFAULT_SOURCE

_codecs_cn -DPy_BUILD_CORE_BUILTIN cjkcodecs/_codecs_cn.c
_codecs_hk -DPy_BUILD_CORE_BUILTIN cjkcodecs/_codecs_hk.c
_codecs_iso2022 -DPy_BUILD_CORE_BUILTIN cjkcodecs/_codecs_iso2022.c
_codecs_jp -DPy_BUILD_CORE_BUILTIN cjkcodecs/_codecs_jp.c
_codecs_kr -DPy_BUILD_CORE_BUILTIN cjkcodecs/_codecs_kr.c
_codecs_tw -DPy_BUILD_CORE_BUILTIN cjkcodecs/_codecs_tw.c
_multibytecodec -DPy_BUILD_CORE_BUILTIN cjkcodecs/multibytecodec.c

_socket -DPy_BUILD_CORE_BUILTIN socketmodule.c -lm
_ssl -DPy_BUILD_CORE_BUILTIN {ssl_inc} {ssl_lib} _ssl.c -lssl -lcrypto
_hashlib -DPy_BUILD_CORE_BUILTIN {ssl_inc} {ssl_lib} _hashopenssl.c -lssl -lcrypto
fcntl -DPy_BUILD_CORE_BUILTIN fcntlmodule.c
grp -DPy_BUILD_CORE_BUILTIN grpmodule.c
resource -DPy_BUILD_CORE_BUILTIN resource.c
termios -DPy_BUILD_CORE_BUILTIN termios.c
"""
    (mods_dir / "Setup.local").write_text(setup_local, encoding="utf-8")


def main() -> None:
    if len(sys.argv) == 4 and sys.argv[1] == "--write-setup":
        write_static_setup(Path(sys.argv[2]).resolve(), Path(sys.argv[3]).resolve())
        print(f"[OK] Wrote CPython iOS static Setup.local at {sys.argv[2]}")
        return

    if len(sys.argv) != 2:
        print("Usage: patch-cpython-ios.py <cpython-src-dir> | --write-setup <build-dir> <sysroot>", file=sys.stderr)
        sys.exit(1)

    py_dir = Path(sys.argv[1]).resolve()
    if not (py_dir / "configure").exists():
        raise RuntimeError(f"Invalid CPython source directory: {py_dir}")

    patch_configure_file(py_dir / "configure.ac")
    patch_configure_file(py_dir / "configure")
    # Ensure `configure` stays newer than `configure.ac` so make doesn't trigger autoreconf.
    cfg_stat = (py_dir / "configure").stat()
    os.utime(py_dir / "configure.ac", (cfg_stat.st_atime, cfg_stat.st_mtime - 2.0))
    os.utime(py_dir / "configure", (cfg_stat.st_atime, cfg_stat.st_mtime + 2.0))
    os.chmod(py_dir / "configure", 0o755)

    patch_posixmodule(py_dir)
    print(f"[OK] Patched CPython 3.12 iOS cross-compile sources at {py_dir}")


if __name__ == "__main__":
    main()
