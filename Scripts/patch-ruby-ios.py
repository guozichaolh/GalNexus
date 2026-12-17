#!/usr/bin/env python3
"""Patches Ruby 3.3.7 for iOS ARM64 static cross-compilation + optional MAP_JIT YJIT."""

import re
import sys
from pathlib import Path


def patch_yjit_c(yjit_c: Path) -> None:
    text = yjit_c.read_text(encoding="utf-8")

    # Independent idempotent iOS icache fix (sys_icache_invalidate instead of ___clear_cache)
    icache_marker = "/* GALNEXUS_RUBY_ICACHE_IOS */"
    if icache_marker not in text:
        if "<libkern/OSCacheControl.h>" not in text:
            text = text.replace(
                "#include <errno.h>",
                "#include <errno.h>\n#if defined(__APPLE__)\n#include <libkern/OSCacheControl.h>\n#endif",
                1,
            )
        old_icache = "#ifdef __GNUC__\n    __builtin___clear_cache(start, end);"
        new_icache = (
            f"{icache_marker}\n"
            "#if defined(__APPLE__)\n"
            "    sys_icache_invalidate(start, (size_t)((uintptr_t)end - (uintptr_t)start));\n"
            "#elif defined(__GNUC__)\n"
            "    __builtin___clear_cache(start, end);"
        )
        if old_icache not in text:
            raise RuntimeError(f"rb_yjit_icache_invalidate anchor missing in {yjit_c}")
        text = text.replace(old_icache, new_icache, 1)

    marker = "/* GALNEXUS_RUBY_YJIT_IOS */"
    if marker in text:
        yjit_c.write_text(text, encoding="utf-8")
        return

    # 1. Include TargetConditionals/dlfcn and add MAP_JIT + pthread_jit_write_protect_np helpers
    anchor = "#include <errno.h>"
    if anchor not in text:
        raise RuntimeError(f"Anchor {anchor!r} not found in {yjit_c}")
    helper_block = f"""#include <errno.h>
{marker}
#if defined(__APPLE__)
#include <TargetConditionals.h>
#include <dlfcn.h>
static uint8_t *gal_yjit_map_jit_base = NULL;
static uint32_t gal_yjit_map_jit_size = 0;
typedef void (*gal_jit_wp_fn)(int);
static void gal_yjit_set_wp(int enable_exec) {{
    static gal_jit_wp_fn wp_fn = NULL;
    static int resolved = 0;
    if (!resolved) {{
        resolved = 1;
        wp_fn = (gal_jit_wp_fn)dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_np");
    }}
    if (wp_fn) {{
        wp_fn(enable_exec);
    }}
}}
static bool gal_yjit_in_map_jit(const void *ptr) {{
    if (!gal_yjit_map_jit_base || gal_yjit_map_jit_size == 0) return false;
    uintptr_t p = (uintptr_t)ptr;
    uintptr_t b = (uintptr_t)gal_yjit_map_jit_base;
    return p >= b && p < (b + (uintptr_t)gal_yjit_map_jit_size);
}}
#endif
"""
    text = text.replace(anchor, helper_block, 1)

    # 2. Wrap rb_yjit_mark_writable
    old_writable = """bool
rb_yjit_mark_writable(void *mem_block, uint32_t mem_size)
{
    return mprotect(mem_block, mem_size, PROT_READ | PROT_WRITE) == 0;
}"""
    new_writable = """bool
rb_yjit_mark_writable(void *mem_block, uint32_t mem_size)
{
#if defined(__APPLE__)
    if (gal_yjit_in_map_jit(mem_block)) {
        gal_yjit_set_wp(0);
        return true;
    }
#endif
    return mprotect(mem_block, mem_size, PROT_READ | PROT_WRITE) == 0;
}"""
    if old_writable not in text:
        raise RuntimeError("rb_yjit_mark_writable signature changed in yjit.c")
    text = text.replace(old_writable, new_writable, 1)

    # 3. Wrap rb_yjit_mark_executable
    old_exec = """void
rb_yjit_mark_executable(void *mem_block, uint32_t mem_size)
{
    // Do not call mprotect when mem_size is zero. Some platforms may return
    // an error for it. https://github.com/Shopify/ruby/issues/450
    if (mem_size == 0) {
        return;
    }
    if (mprotect(mem_block, mem_size, PROT_READ | PROT_EXEC)) {
        rb_bug("Couldn't make JIT page (%p, %lu bytes) executable, errno: %s",
            mem_block, (unsigned long)mem_size, strerror(errno));
    }
}"""
    new_exec = """void
rb_yjit_mark_executable(void *mem_block, uint32_t mem_size)
{
    // Do not call mprotect when mem_size is zero. Some platforms may return
    // an error for it. https://github.com/Shopify/ruby/issues/450
    if (mem_size == 0) {
        return;
    }
#if defined(__APPLE__)
    if (gal_yjit_in_map_jit(mem_block)) {
        gal_yjit_set_wp(1);
        return;
    }
#endif
    if (mprotect(mem_block, mem_size, PROT_READ | PROT_EXEC)) {
        rb_bug("Couldn't make JIT page (%p, %lu bytes) executable, errno: %s",
            mem_block, (unsigned long)mem_size, strerror(errno));
    }
}"""
    if old_exec not in text:
        raise RuntimeError("rb_yjit_mark_executable signature changed in yjit.c")
    text = text.replace(old_exec, new_exec, 1)

    # 4. Guard rb_yjit_mark_unused on MAP_JIT
    old_unused = "return mprotect(mem_block, mem_size, PROT_NONE) == 0;"
    new_unused = """#if defined(__APPLE__)
    if (gal_yjit_in_map_jit(mem_block)) {
        return true;
    }
#endif
    return mprotect(mem_block, mem_size, PROT_NONE) == 0;"""
    if old_unused not in text:
        raise RuntimeError("rb_yjit_mark_unused anchor missing in yjit.c")
    text = text.replace(old_unused, new_unused, 1)

    # 5. Prefer MAP_JIT in rb_yjit_reserve_addr_space on Apple platforms when permitted
    old_mmap = """    // On MacOS and other platforms
    #else
        // Try to map a chunk of memory as executable
        mem_block = mmap(
            (void *)rb_yjit_reserve_addr_space,
            mem_size,
            PROT_NONE,
            MAP_PRIVATE | MAP_ANONYMOUS,
            -1,
            0
        );
    #endif"""
    new_mmap = """    // On MacOS/iOS and other platforms
    #else
#if defined(__APPLE__) && defined(MAP_JIT)
        mem_block = mmap(
            NULL,
            mem_size,
            PROT_READ | PROT_WRITE | PROT_EXEC,
            MAP_PRIVATE | MAP_ANONYMOUS | MAP_JIT,
            -1,
            0
        );
        if (mem_block != MAP_FAILED) {
            gal_yjit_map_jit_base = mem_block;
            gal_yjit_map_jit_size = mem_size;
            gal_yjit_set_wp(1);
            return mem_block;
        }
#endif
        mem_block = mmap(
            (void *)rb_yjit_reserve_addr_space,
            mem_size,
            PROT_NONE,
            MAP_PRIVATE | MAP_ANONYMOUS,
            -1,
            0
        );
    #endif"""
    if old_mmap not in text:
        raise RuntimeError("rb_yjit_reserve_addr_space mmap anchor missing in yjit.c")
    text = text.replace(old_mmap, new_mmap, 1)

    yjit_c.write_text(text, encoding="utf-8")


def patch_common_mk(common_mk: Path) -> None:
    text = common_mk.read_text(encoding="utf-8")
    text = text.replace("\t-C embed-bitcode=no \\\n", "")
    marker = "# GALNEXUS_YJIT_RUSTC_PATCHED"
    if marker in text:
        common_mk.write_text(text, encoding="utf-8")
        return
    old_args = """YJIT_RUSTC_ARGS = --crate-name=yjit \\
\t--crate-type=staticlib \\
\t--edition=2021 \\
\t-g \\
\t-C lto=thin \\
\t-C opt-level=3 \\
\t-C overflow-checks=on \\"""
    new_args = f"""{marker}
YJIT_RUSTC_ARGS = --crate-name=yjit \\
\t--crate-type=staticlib \\
\t--edition=2021 \\
\t-g \\
\t-C panic=abort \\
\t-C lto=thin \\
\t-C opt-level=3 \\
\t-C overflow-checks=on \\"""
    if old_args not in text:
        # Handle space/tab variations cleanly via regex
        pat = re.compile(r"(YJIT_RUSTC_ARGS\s*=.*?--edition=2021\s*\\)", re.S)
        if not pat.search(text):
            raise RuntimeError(f"Could not find YJIT_RUSTC_ARGS in {common_mk}")
        text = pat.sub(f"{marker}\n\\1\n\t-C panic=abort \\", text, count=1)
    else:
        text = text.replace(old_args, new_args, 1)
    common_mk.write_text(text, encoding="utf-8")


def patch_yjit_mk(yjit_mk: Path) -> None:
    text = yjit_mk.read_text(encoding="utf-8")
    marker = "# GALNEXUS_YJIT_MK_PATCHED"
    if marker in text:
        return
    old_ld = "$(Q) $(CC) -nodefaultlibs -r -o $@ -exported_symbols_list $(YJIT_LIB_SYMBOLS) $(YJIT_LIBS)"
    new_ld = f"{marker}\n\t$(Q) $(CC) $(CFLAGS) -nodefaultlibs -r -o $@ -exported_symbols_list $(YJIT_LIB_SYMBOLS) $(YJIT_LIBS)"
    if old_ld not in text:
        raise RuntimeError(f"Could not find darwin ld -r line in {yjit_mk}")
    text = text.replace(old_ld, new_ld, 1)
    # Also ensure darwin-ar nm pipeline ignores empty / error bitcode warnings cleanly or passes valid symbols
    yjit_mk.write_text(text, encoding="utf-8")


def patch_dir_c(dir_c: Path) -> None:
    text = dir_c.read_text(encoding="utf-8")
    marker = "/* GALNEXUS_RUBY_DIR_IOS */"
    if marker in text:
        return
    old_block = """#ifdef __APPLE__
# define NORMALIZE_UTF8PATH 1
# include <sys/param.h>
# include <sys/mount.h>
# include <sys/vnode.h>
#else"""
    new_block = f"""{marker}
#ifdef __APPLE__
# include <TargetConditionals.h>
#endif
#if defined(__APPLE__) && (!defined(TARGET_OS_IPHONE) || !TARGET_OS_IPHONE)
# define NORMALIZE_UTF8PATH 1
# include <sys/param.h>
# include <sys/mount.h>
# include <sys/vnode.h>
#else"""
    if old_block not in text:
        raise RuntimeError(f"NORMALIZE_UTF8PATH anchor missing in {dir_c}")
    dir_c.write_text(text.replace(old_block, new_block, 1), encoding="utf-8")


def patch_ios_unavailable_calls(ruby_dir: Path) -> None:
    proc_c = ruby_dir / "process.c"
    proc_txt = proc_c.read_text(encoding="utf-8")
    proc_marker = "/* GALNEXUS_RUBY_PROC_IOS */"
    if proc_marker not in proc_txt:
        old_sys = """    status = system(rb_execarg_commandline(eargp, &prog));
    pid = 1;\t\t\t/* dummy */
    rb_last_status_set((status & 0xff) << 8, pid);"""
        new_sys = f"""{proc_marker}
#if defined(__APPLE__) && TARGET_OS_IPHONE
    (void)status;
    errno = ENOSYS;
    pid = -1;
    rb_last_status_set(0x7f << 8, pid);
#else
    status = system(rb_execarg_commandline(eargp, &prog));
    pid = 1;\t\t\t/* dummy */
    rb_last_status_set((status & 0xff) << 8, pid);
#endif"""
        if old_sys not in proc_txt:
            raise RuntimeError(f"system() anchor not found in {proc_c}")
        proc_txt = "#ifdef __APPLE__\n# include <TargetConditionals.h>\n#endif\n" + proc_txt.replace(old_sys, new_sys, 1)
        proc_c.write_text(proc_txt, encoding="utf-8")

    dump_c = ruby_dir / "vm_dump.c"
    dump_txt = dump_c.read_text(encoding="utf-8")
    dump_marker = "/* GALNEXUS_RUBY_VMDUMP_IOS */"
    if dump_marker not in dump_txt:
        old_dump = "        int r = system(buf);"
        new_dump = f"""{dump_marker}
#if defined(__APPLE__) && TARGET_OS_IPHONE
        (void)buf;
        int r = -1;
#else
        int r = system(buf);
#endif"""
        if old_dump not in dump_txt:
            raise RuntimeError(f"system(buf) anchor not found in {dump_c}")
        dump_txt = "#ifdef __APPLE__\n# include <TargetConditionals.h>\n#endif\n" + dump_txt.replace(old_dump, new_dump, 1)
        dump_c.write_text(dump_txt, encoding="utf-8")

    # Skip bundled gem dynamic .bundle extensions in static iOS cross-builds
    cfg_tmpl = ruby_dir / "template" / "configure-ext.mk.tmpl"
    cfg_txt = cfg_tmpl.read_text(encoding="utf-8")
    if "GALNEXUS_NO_DYNAMIC_GEM_EXTS" not in cfg_txt:
        old_gem_line = '  ["gems", ".bundle/gems", "--no-extstatic"],'
        if old_gem_line not in cfg_txt:
            raise RuntimeError(f"gems anchor not found in {cfg_tmpl}")
        cfg_txt = cfg_txt.replace(
            old_gem_line,
            '  # GALNEXUS_NO_DYNAMIC_GEM_EXTS\n  # ["gems", ".bundle/gems", "--no-extstatic"],',
            1,
        )
        cfg_tmpl.write_text(cfg_txt, encoding="utf-8")

    exts_tmpl = ruby_dir / "template" / "exts.mk.tmpl"
    exts_txt = exts_tmpl.read_text(encoding="utf-8")
    if "GALNEXUS_NO_DYNAMIC_GEM_EXTS" not in exts_txt:
        old_glob = 'Dir.glob("{ext,.bundle/gems}/*/exts.mk")'
        if old_glob not in exts_txt:
            raise RuntimeError(f"Dir.glob anchor not found in {exts_tmpl}")
        exts_txt = exts_txt.replace(
            old_glob,
            '# GALNEXUS_NO_DYNAMIC_GEM_EXTS\nDir.glob("ext/*/exts.mk")',
            1,
        )
        exts_tmpl.write_text(exts_txt, encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 2:
        print("Usage: patch-ruby-ios.py <ruby-src-dir>", file=sys.stderr)
        sys.exit(1)
    ruby_dir = Path(sys.argv[1]).resolve()
    patch_yjit_c(ruby_dir / "yjit.c")
    patch_common_mk(ruby_dir / "common.mk")
    patch_yjit_mk(ruby_dir / "yjit" / "yjit.mk")
    patch_dir_c(ruby_dir / "dir.c")
    patch_ios_unavailable_calls(ruby_dir)
    print(f"[OK] Patched Ruby 3.3 for iOS + YJIT at {ruby_dir}")


if __name__ == "__main__":
    main()
