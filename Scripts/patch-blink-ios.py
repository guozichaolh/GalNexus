#!/usr/bin/env python3
"""
Idempotently patch jart/blink (v1.1.0, ISC) for GalNexus Phase 7B iOS ARM64 JIT + safe non-JIT fallback:
- Generate deterministic iOS-arm64 config.h (HAVE_JIT, NOLINEAR, DISABLE_AVX/VFS/SOCKETS/DISASSEMBLER/ROM).
- Remove privileged Apple APRR `msr` writes & __API_UNAVAILABLE(ios) calls; resolve W^X via dlsym(RTLD_DEFAULT, ...).
- Replace 31MB static g_code BSS with dynamic 8-48MB MAP_JIT ring buffer (zero alloc when JIT disabled/unavailable, full munmap on ShutdownJit).
- Widen JitHooks.funcs & Jit.staging from 32-bit IMAGE_END relative int to uintptr_t (eliminates ±2GB distance limit).
- Support ARM64 long calls (MOVZ/MOVK x16 + BLR x16) when host C helper exceeds ±128MB BL range.
- Support cooperative jit_budget counter inside generated JIT traces + dynamic cbz backpatch in AddPath_EndOp.
- Map XED_MODE_LEGACY flat guest addresses directly to retrowin32 BoxMem via System::{real,realsize,real_external}.
- Wire 0F 34 (sysenter) -> OpSysenter -> HaltMachine(kMachineSysenter) & signal-free/no-exit HaltMachine in metal mode.
- Provide blink/gal_ios_shims.c cleanly stubbing excluded Linux syscall/VFS/signal handlers so Blink never aborts or exits iOS host.
"""

from pathlib import Path
import sys

MARKER = "GALNEXUS_BLINK_IOS_PATCHED_V1"


def replace_once(src: str, target: str, replacement: str, label: str) -> str:
    count = src.count(target)
    if count != 1:
        raise RuntimeError(f"Expected 1 occurrence of [{label}], found {count}")
    return src.replace(target, replacement, 1)


def write_config_h(root: Path) -> None:
    cfg = f"""#ifndef BLINK_CONFIG_H_
#define BLINK_CONFIG_H_
/* {MARKER} */

#define DISABLE_VFS
#define DISABLE_OVERLAYS
#define DISABLE_SOCKETS
#define DISABLE_ANCILLARY
#define DISABLE_DISASSEMBLER
#define DISABLE_BACKTRACE
#define DISABLE_STRACE
#define DISABLE_NONPOSIX
#define DISABLE_AVX
#define DISABLE_ROM
#define DISABLE_NANFIX
#define NOLINEAR

#define HAVE_INT128
#define HAVE_FMA
#define HAVE_FMAF
#define HAVE_SYSCTL
#define HAVE_MEMCCPY
#define HAVE_REALPATH
#define HAVE_VASPRINTF
#define HAVE_WCWIDTH
#define HAVE_SCHED_YIELD
#define HAVE_PTHREAD_SETCANCELSTATE
#define HAVE_SA_LEN
#define HAVE_STRUCT_TIMEZONE
#define HAVE_PREADV
#define HAVE_MKFIFO
#define HAVE_MKFIFOAT
#define HAVE_MAP_SHARED
#define HAVE_MAP_ANONYMOUS

#endif /* BLINK_CONFIG_H_ */
"""
    (root / "config.h").write_text(cfg, encoding="utf-8")
    (root / "blink" / "config.h").write_text(cfg, encoding="utf-8")


def patch_jit_h(blink_dir: Path) -> None:
    p = blink_dir / "jit.h"
    src = p.read_text(encoding="utf-8")
    if MARKER in src:
        return

    src = replace_once(
        src,
        """struct JitHooks {
  unsigned i;
  _Atomic(unsigned) n;
  _Atomic(_Atomic(int) *) funcs;
  _Atomic(_Atomic(uintptr_t) *) virts;
};

struct Jit {
  int staging;""",
        f"""/* {MARKER} */
struct JitHooks {{
  unsigned i;
  _Atomic(unsigned) n;
  _Atomic(_Atomic(uintptr_t) *) funcs;
  _Atomic(_Atomic(uintptr_t) *) virts;
}};

struct Jit {{
  uintptr_t staging;""",
        "jit.h JitHooks/Jit uintptr_t",
    )

    src = replace_once(
        src,
        "int ShutdownJit(void);",
        """void GalBlinkConfigureJit(bool permitted, size_t max_bytes);
bool GalBlinkIsJitMapped(void);
size_t GalBlinkGetJitBufferBytes(void);
int ShutdownJit(void);""",
        "jit.h GalBlinkConfigureJit decls",
    )

    p.write_text(src, encoding="utf-8")


def patch_jit_c(blink_dir: Path) -> None:
    p = blink_dir / "jit.c"
    src = p.read_text(encoding="utf-8")
    if MARKER in src:
        return

    src = replace_once(
        src,
        "#include <unistd.h>",
        "#include <dlfcn.h>\n#include <unistd.h>",
        "jit.c include dlfcn.h",
    )

    src = replace_once(
        src,
        """static u8 g_code[kJitMemorySize];

static struct JitGlobals {
  pthread_mutex_t_ lock;
  _Atomic(long) prot;
  int freecount;
  bool carved;     // g_code has been divided into JitBlocks
  bool jitmapped;  // all of g_code was remapped using MAP_JIT
  struct Dll *freeblocks;
} g_jit = {
    PTHREAD_MUTEX_INITIALIZER_,
    PROT_READ | PROT_WRITE | PROT_EXEC,
};""",
        f"""/* {MARKER} */
static u8 *g_code = NULL;
static size_t g_jit_mem_size = 32u * 1024u * 1024u;
static bool g_jit_permitted = false;
static _Atomic(int) g_jit_refcount = 0;

static struct JitGlobals {{
  pthread_mutex_t_ lock;
  _Atomic(long) prot;
  int freecount;
  bool carved;     // g_code has been divided into JitBlocks
  bool jitmapped;  // all of g_code was remapped using MAP_JIT
  struct Dll *freeblocks;
}} g_jit = {{
    PTHREAD_MUTEX_INITIALIZER_,
    PROT_READ | PROT_WRITE | PROT_EXEC,
}};

static inline int GalJitRetireThreshold(void) {{
  long blocks = (long)(g_jit_mem_size / kJitBlockSize);
  long q = blocks / 10;
  return (int)(q > 0 ? q : 1);
}}

void GalBlinkConfigureJit(bool permitted, size_t max_bytes) {{
  LOCK(&g_jit.lock);
  g_jit_permitted = permitted;
  if (max_bytes > 0) {{
    size_t min_bytes = 8u * 1024u * 1024u;
    size_t max_cap = 48u * 1024u * 1024u;
    size_t clamped = max_bytes;
    if (clamped < min_bytes) clamped = min_bytes;
    if (clamped > max_cap) clamped = max_cap;
    clamped = (clamped / kJitBlockSize) * kJitBlockSize;
    if (clamped < kJitBlockSize) clamped = kJitBlockSize;
    if (!g_jit.carved) {{
      g_jit_mem_size = clamped;
    }}
  }}
  UNLOCK(&g_jit.lock);
}}

bool GalBlinkIsJitMapped(void) {{
  return g_jit.jitmapped && g_code != NULL;
}}

size_t GalBlinkGetJitBufferBytes(void) {{
  return g_jit.jitmapped && g_code != NULL ? g_jit_mem_size : 0;
}}""",
        "jit.c dynamic g_code globals",
    )

    src = replace_once(
        src,
        """static void pthread_jit_write_protect_np_workaround(int enabled) {
#if defined(__APPLE__) && defined(__aarch64__)
  int count_start = 8192;
  volatile int count = count_start;
  uint64_t *addr, val, val2, reread = -1;
  addr = (uint64_t *)(!enabled ? _COMM_PAGE_APRR_WRITE_ENABLE
                               : _COMM_PAGE_APRR_WRITE_DISABLE);
  // other = (uint64_t *)(enabled ? _COMM_PAGE_APRR_WRITE_ENABLE
  //                              : _COMM_PAGE_APRR_WRITE_DISABLE);
  switch (*(volatile uint8_t *)_COMM_PAGE_APRR_SUPPORT) {
    case 1:
      do {
        val = *addr;
        reread = -1;
        asm volatile("msr S3_4_c15_c2_7, %0\\n"
                     "isb sy\\n"
                     : /* no outputs */
                     : "r"(val)
                     : "memory");
        val2 = *addr;
        asm volatile("mrs %0, S3_4_c15_c2_7\\n"
                     : "=r"(reread)
                     : /* no inputs */
                     : "memory");
        if (val2 == reread) {
          return;
        }
        usleep(10);
      } while (count-- > 0);
      break;
    case 3:
      do {
        val = *addr;
        reread = -1;
        asm volatile("msr S3_6_c15_c1_5, %0\\n"
                     "isb sy\\n"
                     : /* no outputs */
                     : "r"(val)
                     : "memory");
        val2 = *addr;
        asm volatile("mrs %0, S3_6_c15_c1_5\\n"
                     : "=r"(reread)
                     : /* no inputs */
                     : "memory");
        if (val2 == reread) {
          return;
        }
        usleep(10);
      } while (count-- > 0);
      break;
    default:
      pthread_jit_write_protect_np(enabled);
      return;
  }
  ERRF("failed to set jit write protection");
  Abort();
#else
  pthread_jit_write_protect_np(enabled);
#endif
}""",
        """static int gal_blink_wx_supported(void) {
  static int (*fn)(void) = NULL;
  static int resolved = 0;
  if (!resolved) {
    void *sym = dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_supported_np");
    if (sym) {
      memcpy(&fn, &sym, sizeof(fn));
    }
    resolved = 1;
  }
  return fn ? fn() : 0;
}

static void gal_blink_wx_protect(int enabled) {
  static void (*fn)(int) = NULL;
  static int resolved = 0;
  if (!resolved) {
    void *sym = dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_np");
    if (sym) {
      memcpy(&fn, &sym, sizeof(fn));
    }
    resolved = 1;
  }
  if (fn) {
    fn(enabled);
  }
}""",
        "jit.c dlsym W^X helpers",
    )

    src = replace_once(
        src,
        """static inline uintptr_t DecodeJitFunc(int func) {
  unassert(func);
  return (intptr_t)IMAGE_END + func;
}

static nosideeffect int EncodeJitFunc(intptr_t addr) {
  int func;
  intptr_t base, disp;
  if (addr) {
    base = (intptr_t)IMAGE_END;
    disp = addr - base;
    func = disp;
    unassert(func && func == disp);
  } else {
    func = 0;
  }
  return func;
}""",
        """static inline uintptr_t DecodeJitFunc(uintptr_t func) {
  unassert(func);
  return func;
}

static nosideeffect uintptr_t EncodeJitFunc(intptr_t addr) {
  return (uintptr_t)addr;
}""",
        "jit.c uintptr_t Decode/EncodeJitFunc",
    )

    src = replace_once(
        src,
        """static u8 *AllocateJitMemory(long *state) {
  long i, brk;
  uintptr_t p;
  brk = *state;
  p = (uintptr_t)g_code;
  i = ROUNDUP(p + brk, FLAG_pagesize) - p;
  if (i + kJitBlockSize > kJitMemorySize) {
    return 0;
  }
  *state = i + kJitBlockSize;
  return g_code + i;
}""",
        """static u8 *AllocateJitMemory(long *state) {
  long i, brk;
  uintptr_t p;
  if (!g_code) {
    return 0;
  }
  brk = *state;
  p = (uintptr_t)g_code;
  i = ROUNDUP(p + brk, FLAG_pagesize) - p;
  if (i + kJitBlockSize > (long)g_jit_mem_size) {
    return 0;
  }
  *state = i + kJitBlockSize;
  return g_code + i;
}""",
        "jit.c AllocateJitMemory",
    )

    src = replace_once(
        src,
        """#ifdef MAP_JIT
// Apple M1 only permits RWX memory if we use MAP_JIT, which Apple has
// chosen to make incompatible with MAP_FIXED. so we have to munmap() a
// region of g_code and then ask mmap() to put it back at the same spot.
// doing that per block, while other threads are running, is a race. if
// any other thread maps memory in the meantime, then it can steal that
// hole, so we remap all of g_code at once, before threads are created.
// @assume g_jit.lock
static void MapJitMemory(void) {
  void *got;
  uintptr_t a, b;
  a = ROUNDUP((uintptr_t)g_code, FLAG_pagesize);
  b = ROUNDDOWN((uintptr_t)g_code + kJitMemorySize, FLAG_pagesize);
  if (Munmap((void *)a, b - a)) {
    LOGF("failed to munmap() jit memory: %s", DescribeHostErrno(errno));
    return;
  }
  got = Mmap((void *)a, b - a, PROT_READ | PROT_WRITE | PROT_EXEC,
             MAP_JIT | MAP_PRIVATE | MAP_ANONYMOUS_, -1, 0, "jit");
  if (got == (void *)a) {
    g_jit.jitmapped = true;
  } else if (got == MAP_FAILED) {
    LOGF("failed to mmap() jit memory: %s", DescribeHostErrno(errno));
  } else {
    LOGF("jit memory mmap(%p) returned unexpected address %p", (void *)a, got);
    Munmap(got, b - a);
  }
}
#endif""",
        """#ifdef MAP_JIT
// @assume g_jit.lock
static void MapJitMemory(void) {
  void *got;
  if (!g_jit_permitted) {
    g_code = NULL;
    g_jit.jitmapped = false;
    return;
  }
  if (g_code && g_jit.jitmapped) {
    return;
  }
  got = Mmap(NULL, g_jit_mem_size, PROT_READ | PROT_WRITE | PROT_EXEC,
             MAP_JIT | MAP_PRIVATE | MAP_ANONYMOUS_, -1, 0, "jit");
  if (got != MAP_FAILED && got != NULL) {
    g_code = (u8 *)got;
    g_jit.jitmapped = true;
  } else {
    g_code = NULL;
    g_jit.jitmapped = false;
  }
}
#endif""",
        "jit.c dynamic MapJitMemory",
    )

    src = replace_once(
        src,
        """int InitJit(struct Jit *jit, uintptr_t opt_staging_function) {
  long brk;
  unsigned n;
  struct JitBlock *jb;
  _Atomic(int) *funcs;
  _Atomic(uintptr_t) *virts;
  _Static_assert(kJitAlign >= 1, "");
  _Static_assert(kJitBlockSize >= 4096, "");
  _Static_assert(kJitInitialHooks >= 2, "");
  unassert(FLAG_pagesize >= 4096);
  unassert(kJitBlockSize >= FLAG_pagesize);
  unassert(!(kJitBlockSize % FLAG_pagesize));
  memset(jit, 0, sizeof(*jit));
  InitEdges(&jit->edges);
  InitEdges(&jit->redges);
  jit->staging = EncodeJitFunc(opt_staging_function);
  unassert(!pthread_mutex_init(&jit->lock, 0));
  jit->hooks.n = n = RoundupTwoPow(kJitInitialHooks);
  unassert(virts = (_Atomic(uintptr_t) *)Calloc(n, sizeof(*virts)));
  unassert(funcs = (_Atomic(int) *)Calloc(n, sizeof(*funcs)));
  atomic_store_explicit(&jit->hooks.virts, virts, memory_order_relaxed);
  atomic_store_explicit(&jit->hooks.funcs, funcs, memory_order_relaxed);
  // g_code must only be divided into blocks once per process. execve()
  // creates the new System (and hence calls this) while the old System
  // still owns its blocks, which DestroyJit() later returns to the free
  // list. carving g_code again would put two JitBlocks for each region
  // of g_code on the free list, so the new program would eventually end
  // up overwriting jit code that's still live, causing random crashes.
  LOCK(&g_jit.lock);
  if (!g_jit.carved) {
#ifdef MAP_JIT
    MapJitMemory();
#endif
    for (brk = 0; (jb = InitJitBlock(jit, &brk));) {
      dll_make_last(&g_jit.freeblocks, &jb->elem);
      ++g_jit.freecount;
    }
    g_jit.carved = true;
  }
  UNLOCK(&g_jit.lock);
  JIT_LOGF("initialized jit %p", jit);
  return 0;
}""",
        """int InitJit(struct Jit *jit, uintptr_t opt_staging_function) {
  long brk;
  unsigned n;
  struct JitBlock *jb;
  _Atomic(uintptr_t) *funcs;
  _Atomic(uintptr_t) *virts;
  _Static_assert(kJitAlign >= 1, "");
  _Static_assert(kJitBlockSize >= 4096, "");
  _Static_assert(kJitInitialHooks >= 2, "");
  unassert(FLAG_pagesize >= 4096);
  unassert(kJitBlockSize >= FLAG_pagesize);
  unassert(!(kJitBlockSize % FLAG_pagesize));
  memset(jit, 0, sizeof(*jit));
  InitEdges(&jit->edges);
  InitEdges(&jit->redges);
  jit->staging = EncodeJitFunc((intptr_t)opt_staging_function);
  unassert(!pthread_mutex_init(&jit->lock, 0));
  jit->hooks.n = n = RoundupTwoPow(kJitInitialHooks);
  unassert(virts = (_Atomic(uintptr_t) *)Calloc(n, sizeof(*virts)));
  unassert(funcs = (_Atomic(uintptr_t) *)Calloc(n, sizeof(*funcs)));
  atomic_store_explicit(&jit->hooks.virts, virts, memory_order_relaxed);
  atomic_store_explicit(&jit->hooks.funcs, funcs, memory_order_relaxed);
  atomic_fetch_add_explicit(&g_jit_refcount, 1, memory_order_acq_rel);
  LOCK(&g_jit.lock);
  if (!g_jit_permitted) {
    DisableJit(jit);
  } else {
    if (!g_jit.carved) {
#ifdef MAP_JIT
      MapJitMemory();
#endif
      if (g_jit.jitmapped && g_code) {
        for (brk = 0; (jb = InitJitBlock(jit, &brk));) {
          dll_make_last(&g_jit.freeblocks, &jb->elem);
          ++g_jit.freecount;
        }
        g_jit.carved = true;
      } else {
        DisableJit(jit);
      }
    }
  }
  UNLOCK(&g_jit.lock);
  JIT_LOGF("initialized jit %p", jit);
  return 0;
}""",
        "jit.c InitJit",
    )

    src = replace_once(
        src,
        """  Free(jit->hooks.funcs);
  Free(jit->hooks.virts);
  return 0;
}

/**
 * Releases global JIT resources at shutdown.
 */
int ShutdownJit(void) {
  struct Dll *e;
  JIT_LOGF("shutting down jit");
  while ((e = dll_first(g_jit.freeblocks))) {
    dll_remove(&g_jit.freeblocks, e);
    FreeJitBlock(JITBLOCK_CONTAINER(e));
    --g_jit.freecount;
  }
  unassert(!g_jit.freecount);
  g_jit.carved = false;
  return 0;
}""",
        """  Free(jit->hooks.funcs);
  Free(jit->hooks.virts);
  if (atomic_fetch_sub_explicit(&g_jit_refcount, 1, memory_order_acq_rel) <= 1) {
    ShutdownJit();
  }
  return 0;
}

/**
 * Releases global JIT resources at shutdown.
 */
int ShutdownJit(void) {
  struct Dll *e;
  JIT_LOGF("shutting down jit");
  LOCK(&g_jit.lock);
  while ((e = dll_first(g_jit.freeblocks))) {
    dll_remove(&g_jit.freeblocks, e);
    FreeJitBlock(JITBLOCK_CONTAINER(e));
    --g_jit.freecount;
  }
  g_jit.freecount = 0;
  g_jit.carved = false;
  if (g_code) {
    Munmap(g_code, g_jit_mem_size);
    g_code = NULL;
  }
  g_jit.jitmapped = false;
  UNLOCK(&g_jit.lock);
  return 0;
}""",
        "jit.c DestroyJit + ShutdownJit munmap",
    )

    src = replace_once(
        src,
        """void FixJitWriteProtection(void) {
  if (pthread_jit_write_protect_supported_np()) {
    pthread_jit_write_protect_np_workaround(true);
  }
}""",
        """void FixJitWriteProtection(void) {
  if (gal_blink_wx_supported()) {
    gal_blink_wx_protect(true);
  }
}""",
        "jit.c FixJitWriteProtection",
    )

    src = replace_once(
        src,
        "  if (jit->freeds.n > kJitRetireQueue) {",
        "  if (jit->freeds.n > GalJitRetireThreshold()) {",
        "jit.c GetJitHeap retire threshold",
    )

    src = replace_once(
        src,
        """static unsigned RehashJitHooks(struct Jit *jit) {
  int func;
  uintptr_t key, virt;
  unsigned i, i2, n1, n2, used, hash, spot, step, kgen;
  _Atomic(int) *funcs, *funcs2;
  _Atomic(uintptr_t) *virts, *virts2;""",
        """static unsigned RehashJitHooks(struct Jit *jit) {
  uintptr_t func, key, virt;
  unsigned i, i2, n1, n2, used, hash, spot, step, kgen;
  _Atomic(uintptr_t) *funcs, *funcs2;
  _Atomic(uintptr_t) *virts, *virts2;""",
        "jit.c RehashJitHooks locals",
    )

    src = replace_once(
        src,
        "      !(funcs2 = (_Atomic(int) *)GetJitHeap(jit, n2, sizeof(*funcs2)))) {",
        "      !(funcs2 = (_Atomic(uintptr_t) *)GetJitHeap(jit, n2, sizeof(*funcs2)))) {",
        "jit.c RehashJitHooks cast",
    )

    src = replace_once(
        src,
        """static bool SetJitHookUnlocked(struct Jit *jit, u64 virt, int cas,
                               intptr_t funcaddr) {
  uintptr_t key;
  int func, oldfunc;
  struct JitPage *jp;
  _Atomic(int) *funcs;""",
        """static bool SetJitHookUnlocked(struct Jit *jit, u64 virt, uintptr_t cas,
                               intptr_t funcaddr) {
  uintptr_t key, func, oldfunc;
  struct JitPage *jp;
  _Atomic(uintptr_t) *funcs;""",
        "jit.c SetJitHookUnlocked",
    )

    src = replace_once(
        src,
        "static bool SetJitHook(struct Jit *jit, u64 virt, int cas, intptr_t funcaddr) {",
        "static bool SetJitHook(struct Jit *jit, u64 virt, uintptr_t cas, intptr_t funcaddr) {",
        "jit.c SetJitHook",
    )

    src = replace_once(
        src,
        """uintptr_t GetJitHook(struct Jit *jit, u64 virt) {
  int off;
  uintptr_t key, res;
  _Atomic(int) *funcs;""",
        """uintptr_t GetJitHook(struct Jit *jit, u64 virt) {
  uintptr_t off, key, res;
  _Atomic(uintptr_t) *funcs;""",
        "jit.c GetJitHook",
    )

    src = replace_once(
        src,
        """static void DeleteJitHook(struct Jit *jit, i64 virt) {
  int old;
  uintptr_t key;
  _Atomic(int) *funcs;""",
        """static void DeleteJitHook(struct Jit *jit, i64 virt) {
  uintptr_t old, key;
  _Atomic(uintptr_t) *funcs;""",
        "jit.c DeleteJitHook",
    )

    src = replace_once(
        src,
        """static bool PrepareJitMemory(void *addr, size_t size) {
#ifdef MAP_JIT
  // see MapJitMemory()
  if (g_jit.jitmapped)
    return true;
  if (Munmap(addr, size)) {
    LOGF("failed to munmap() jit block: %s", DescribeHostErrno(errno));
    return false;
  }
  return CheckMmapResult(
      addr,
      Mmap(addr, size, PROT_READ | PROT_WRITE | PROT_EXEC,
           MAP_JIT | MAP_PRIVATE | MAP_ANONYMOUS_, -1, 0, "jit"),
      size);""",
        """static bool PrepareJitMemory(void *addr, size_t size) {
#ifdef MAP_JIT
  (void)addr;
  (void)size;
  return g_jit.jitmapped && g_code != NULL;""",
        "jit.c PrepareJitMemory",
    )

    src = replace_once(
        src,
        """  if (!IsJitDisabled(jit)) {
    LockJit(jit);
    if ((e = dll_first(jit->blocks)) &&  //
        (jb = JITBLOCK_CONTAINER(e)) &&  //
        jb->index + kJitFit <= kJitBlockSize) {
      // we found a block with adequate free space owned by jit
      dll_remove(&jit->blocks, &jb->elem);
    } else {
      if (g_jit.freecount <= kJitRetireQueue) {""",
        """  if (!IsJitDisabled(jit) && g_jit.jitmapped && g_code) {
    LockJit(jit);
    if ((e = dll_first(jit->blocks)) &&  //
        (jb = JITBLOCK_CONTAINER(e)) &&  //
        jb->index + kJitFit <= kJitBlockSize) {
      // we found a block with adequate free space owned by jit
      dll_remove(&jit->blocks, &jb->elem);
    } else {
      if (g_jit.freecount <= GalJitRetireThreshold()) {""",
        "jit.c StartJit guard",
    )

    src = replace_once(
        src,
        """    if (pthread_jit_write_protect_supported_np()) {
      pthread_jit_write_protect_np_workaround(false);
    }""",
        """    if (gal_blink_wx_supported()) {
      gal_blink_wx_protect(false);
    }""",
        "jit.c StartJit unlock W^X",
    )

    src = replace_once(
        src,
        """  if (pthread_jit_write_protect_supported_np()) {
    pthread_jit_write_protect_np_workaround(true);
  }
  return ok;""",
        """  if (gal_blink_wx_supported()) {
    gal_blink_wx_protect(true);
  }
  return ok;""",
        "jit.c FinishJit lock W^X",
    )

    src = replace_once(
        src,
        """  if (pthread_jit_write_protect_supported_np()) {
    pthread_jit_write_protect_np_workaround(true);
  }
  return false;""",
        """  if (gal_blink_wx_supported()) {
    gal_blink_wx_protect(true);
  }
  return false;""",
        "jit.c AbandonJit lock W^X",
    )

    src = replace_once(
        src,
        """  disp = addr - GetJitPc(jb);
  disp >>= 2;
  unassert(kArmDispMin <= disp && disp <= kArmDispMax);
  buf[0] = kArmCall | (disp & kArmDispMask);
  n = 4;
#endif
  return AppendJit(jb, buf, n);""",
        """  disp = addr - GetJitPc(jb);
  disp >>= 2;
  if (kArmDispMin <= disp && disp <= kArmDispMax) {
    buf[0] = kArmCall | (disp & kArmDispMask);
    n = 4;
  } else {
    if (!AppendJitSetReg(jb, 16, addr)) {
      return false;
    }
    buf[0] = 0xd63f0200u; /* blr x16 */
    n = 4;
  }
#endif
  return AppendJit(jb, buf, n);""",
        "jit.c AppendJitCall ARM64 long call",
    )

    p.write_text(src, encoding="utf-8")


def patch_map_c(blink_dir: Path) -> None:
    p = blink_dir / "map.c"
    src = p.read_text(encoding="utf-8")
    if MARKER in src:
        return

    src = replace_once(
        src,
        "#include <unistd.h>",
        f"/* {MARKER} */\n#include <unistd.h>\n#ifdef __APPLE__\n#include <TargetConditionals.h>\n#endif",
        "map.c include TargetConditionals",
    )

    src = replace_once(
        src,
        """static int GetBitsInAddressSpace(void) {
#ifdef __EMSCRIPTEN__
  return 32;
#else""",
        """static int GetBitsInAddressSpace(void) {
#ifdef __EMSCRIPTEN__
  return 32;
#elif defined(__APPLE__) && TARGET_OS_IPHONE
  return 47;
#else""",
        "map.c iOS GetBitsInAddressSpace",
    )

    p.write_text(src, encoding="utf-8")


def patch_machine_h(blink_dir: Path) -> None:
    p = blink_dir / "machine.h"
    src = p.read_text(encoding="utf-8")
    if MARKER in src:
        return

    src = replace_once(
        src,
        "#define kMachineFatalSystemSignal    -11",
        f"""/* {MARKER} */
#define kMachineFatalSystemSignal    -11
#define kMachineSysenter             -12
#define kMachineMagicReturn          -13
#define kMachineBudgetYield          -14""",
        "machine.h halt codes",
    )

    src = replace_once(
        src,
        "  u8 *real;",
        "  u8 *real;\n  u64 realsize;\n  bool real_external;\n  u64 jit_paths_built;",
        "machine.h System fields",
    )

    src = replace_once(
        src,
        "  u32 flags;                   // x86 eflags register",
        "  u32 flags;                   // x86 eflags register\n  u32 jit_budget;              // cooperative jit block budget",
        "machine.h Machine jit_budget",
    )

    p.write_text(src, encoding="utf-8")


def patch_memory_c(blink_dir: Path) -> None:
    p = blink_dir / "memory.c"
    src = p.read_text(encoding="utf-8")
    if MARKER in src:
        return

    src = replace_once(
        src,
        """  } else if (virt >= 0 && virt <= 0xffffffff &&
             (virt & 0xffffffff) + 4095 < kRealSize) {
    unassert(m->system->real);
    return m->system->real + virt;""",
        f"""  /* {MARKER} */
  }} else if (virt >= 0 && virt <= 0xffffffff) {{
    u64 rlimit = m->system->realsize ? m->system->realsize : (u64)kRealSize;
    u64 u = (u64)(virt & 0xffffffff);
    if (u < rlimit) {{
      unassert(m->system->real);
      return m->system->real + u;
    }}
    m->segvcode = SEGV_MAPERR_LINUX;
    return (u8 *)efault0();""",
        "memory.c LookupAddress2 realsize",
    )

    src = replace_once(
        src,
        """  if (HasLinearMapping()) {
    return ToHost(v);
  }""",
        f"""  if (HasLinearMapping()) {{
    return ToHost(v);
  }}
  if (m->metal && m->mode.omode == XED_MODE_LEGACY &&
      m->mode.genmode != XED_GEN_MODE_REAL && !(m->system->cr0 & CR0_PG)) {{
    u64 rlimit = m->system->realsize ? m->system->realsize : (u64)kRealSize;
    u64 u = (u64)(v & 0xffffffff);
    if (v >= 0 && v <= 0xffffffff && n <= rlimit && u <= rlimit - n) {{
      unassert(m->system->real);
      return m->system->real + u;
    }}
    ThrowSegmentationFault(m, v);
  }}""",
        "memory.c ReserveAddress flat 32-bit fast path",
    )

    p.write_text(src, encoding="utf-8")


def patch_memorymalloc_c(blink_dir: Path) -> None:
    p = blink_dir / "memorymalloc.c"
    src = p.read_text(encoding="utf-8")
    if MARKER in src:
        return

    src = replace_once(
        src,
        """  } else if (s->real) {
    Munmap(s->real, ROUNDUP(kRealSize, FLAG_pagesize));
  }""",
        f"""  /* {MARKER} */
  }} else if (s->real) {{
    if (!s->real_external) {{
      Munmap(s->real, ROUNDUP(kRealSize, FLAG_pagesize));
    }}
  }}""",
        "memorymalloc.c FreeHostPages real_external",
    )

    src = replace_once(
        src,
        """_Noreturn static void PanicDueToMmap(void) {
#ifndef NDEBUG
  WriteErrorString(
      "unrecoverable mmap() crisis: see log for further details\\n");
#else
  WriteErrorString(
      "unrecoverable mmap() crisis: Blink was built with NDEBUG\\n");
#endif
  exit(EXIT_FAILURE_MMAP_PANIC);
}""",
        """static void PanicDueToMmap(void) {
  WriteErrorString("mmap() crisis in blink\\n");
}""",
        "memorymalloc.c PanicDueToMmap no-exit",
    )

    src = replace_once(
        src,
        """          if ((pt = AllocatePageTable(s)) == -1) {
            WriteErrorString("mmap() crisis: ran out of page table memory\\n");
            exit(EXIT_FAILURE_MMAP_PANIC);
          }""",
        """          if ((pt = AllocatePageTable(s)) == -1) {
            WriteErrorString("mmap() crisis: ran out of page table memory\\n");
            return -1;
          }""",
        "memorymalloc.c ReserveVirtual no-exit",
    )

    p.write_text(src, encoding="utf-8")


def patch_machine_and_deps(blink_dir: Path) -> None:
    mp = blink_dir / "machine.c"
    msrc = mp.read_text(encoding="utf-8")
    if MARKER not in msrc:
        msrc = replace_once(
            msrc,
            "static void OpHintNopEv(P) {\n}",
            f"""/* {MARKER} */
static void OpHintNopEv(P) {{
}}

static void OpSysenter(P) {{
  HaltMachine(m, kMachineSysenter);
}}""",
            "machine.c OpSysenter decl",
        )
        msrc = replace_once(
            msrc,
            "    /*134*/ OpUd,                    //",
            "    /*134*/ OpSysenter,              //",
            "machine.c opcode 134 OpSysenter",
        )
        mp.write_text(msrc, encoding="utf-8")

    dp = blink_dir / "deps.c"
    dsrc = dp.read_text(encoding="utf-8")
    if MARKER not in dsrc:
        dsrc = replace_once(
            dsrc,
            "    case 0x105:  // OpSyscall",
            f"    /* {MARKER} */\n    case 0x105:  // OpSyscall\n    case 0x134:  // OpSysenter",
            "deps.c ClassifyOp 0x134",
        )
        dp.write_text(dsrc, encoding="utf-8")


def patch_path_c(blink_dir: Path) -> None:
    p = blink_dir / "path.c"
    src = p.read_text(encoding="utf-8")
    if MARKER in src:
        return

    src = replace_once(
        src,
        """#elif defined(__aarch64__)
  _Static_assert(offsetof(struct Machine, attention) < 4096, "");
  u32 code[] = {
      0x39400000 | offsetof(struct Machine, attention) << 10 | kJitSav0 << 5 |
          16,                          // ldrb w16,[x19,#att]
      0x34000000 | (8 / 4) << 5 | 16,  // cbz  w16,+8
  };
#endif
  AppendJit(m->path.jb, code, sizeof(code));
  AppendJitJump(m->path.jb, (void *)m->system->ender);
#endif
}""",
        f"""/* {MARKER} */
#elif defined(__aarch64__)
  _Static_assert(offsetof(struct Machine, jit_budget) < 4096, "");
  _Static_assert((offsetof(struct Machine, jit_budget) & 3) == 0, "");
  _Static_assert(offsetof(struct Machine, attention) < 4096, "");
  u32 budget_check[] = {{
      0xb9400000u | (u32)(offsetof(struct Machine, jit_budget) / 4) << 10 |
          kJitSav0 << 5 | 16,                    // ldr  w16, [x19, #jit_budget]
      0x35000000u | (8 / 4) << 5 | 16,           // cbnz w16, +8
  }};
  AppendJit(m->path.jb, budget_check, sizeof(budget_check));
  AppendJitJump(m->path.jb, (void *)m->system->ender);
  u32 budget_dec_and_att[] = {{
      0x51000610u,                               // sub  w16, w16, #1
      0xb9000000u | (u32)(offsetof(struct Machine, jit_budget) / 4) << 10 |
          kJitSav0 << 5 | 16,                    // str  w16, [x19, #jit_budget]
      0x39400000u | offsetof(struct Machine, attention) << 10 | kJitSav0 << 5 |
          16,                                    // ldrb w16, [x19, #att]
      0x34000000u | (8 / 4) << 5 | 16,           // cbz  w16, +8
  }};
  AppendJit(m->path.jb, budget_dec_and_att, sizeof(budget_dec_and_att));
  AppendJitJump(m->path.jb, (void *)m->system->ender);
#endif
#endif
}}""",
        "path.c AppendAttentionCheck with jit_budget",
    )

    # Note: for x86_64 we left the AppendJit(code)+AppendJitJump inside the #if defined(__x86_64__) branch?
    # Let's make sure x86_64 branch inside AppendAttentionCheck stays valid too:
    src = replace_once(
        src,
        """#if defined(__x86_64__)
  _Static_assert(offsetof(struct Machine, attention) < 128, "");
  u8 code[] = {
      0x80, 0173, offsetof(struct Machine, attention), 0,  // cmpb $0,att(%rbx)
      0x74, 0x05,                                          // je   +5
  };""",
        """#if defined(__x86_64__)
  _Static_assert(offsetof(struct Machine, attention) < 128, "");
  u8 code[] = {
      0x80, 0173, offsetof(struct Machine, attention), 0,  // cmpb $0,att(%rbx)
      0x74, 0x05,                                          // je   +5
  };
  AppendJit(m->path.jb, code, sizeof(code));
  AppendJitJump(m->path.jb, (void *)m->system->ender);""",
        "path.c x86_64 AppendAttentionCheck",
    )

    src = replace_once(
        src,
        """  if (FinishJit(&m->system->jit, m->path.jb)) {
    JitdumpPath(m, m->path.start, code, size);
    STATISTIC(++path_count);""",
        """  if (FinishJit(&m->system->jit, m->path.jb)) {
    ++m->system->jit_paths_built;
    JitdumpPath(m, m->path.start, code, size);
    STATISTIC(++path_count);""",
        "path.c FinishPath jit_paths_built",
    )

    src = replace_once(
        src,
        """#elif !LOG_JIX && defined(__aarch64__)
  if (m->reserving) {
    AppendJitMovReg(m->path.jb, kJitArg0, kJitSav0);
    u32 sa = offsetof(struct Machine, stashaddr);
    u32 code[] = {
        0xf9400001 | (sa / 8) << 10,  // ldr x1, [x0, #stashaddr]
        0xb4000001 | 2 << 5,          // cbz x1, +2
    };
    AppendJit(m->path.jb, code, sizeof(code));
    AppendJitCall(m->path.jb, (void *)(uintptr_t)CommitStash);
  }""",
        """#elif !LOG_JIX && defined(__aarch64__)
  if (m->reserving) {
    AppendJitMovReg(m->path.jb, kJitArg0, kJitSav0);
    u32 sa = offsetof(struct Machine, stashaddr);
    u32 ldr_ins = 0xf9400001u | (sa / 8) << 10;
    u32 cbz_placeholder = 0xb4000001u;
    AppendJit(m->path.jb, &ldr_ins, sizeof(ldr_ins));
    long cbz_idx = m->path.jb->index;
    AppendJit(m->path.jb, &cbz_placeholder, sizeof(cbz_placeholder));
    AppendJitCall(m->path.jb, (void *)(uintptr_t)CommitStash);
    if (m->path.jb->index <= kJitBlockSize && cbz_idx >= 0) {
      long disp_ins = (m->path.jb->index - cbz_idx) >> 2;
      if (disp_ins > 0 && disp_ins < 262144) {
        u32 patched = 0xb4000001u | (((u32)disp_ins & 0x7ffffu) << 5);
        memcpy(m->path.jb->addr + cbz_idx, &patched, sizeof(patched));
      }
    }
  }""",
        "path.c AddPath_EndOp backpatch cbz",
    )

    p.write_text(src, encoding="utf-8")


def patch_throw_c(blink_dir: Path) -> None:
    p = blink_dir / "throw.c"
    src = p.read_text(encoding="utf-8")
    if MARKER in src:
        return

    src = replace_once(
        src,
        """void HaltMachine(struct Machine *m, int code) {
  SIG_LOGF("HaltMachine(%d) at %#" PRIx64, code, m->ip);
  switch ((m->trapno = code)) {
    case kMachineDivideError:
      RestoreIp(m);
      m->faultaddr = m->ip;
      DeliverSignalToUser(m, SIGFPE_LINUX, FPE_INTDIV_LINUX);
      break;
    case kMachineFpuException:
      RestoreIp(m);
      m->faultaddr = m->ip;
      DeliverSignalToUser(m, SIGFPE_LINUX, GetFpuExceptionCode(m));
      break;
    case kMachineSimdException:
      RestoreIp(m);
      m->faultaddr = m->ip;
      DeliverSignalToUser(m, SIGFPE_LINUX, FPE_FLTINV_LINUX);
      break;
    case kMachineHalt:
    case kMachineDecodeError:
    case kMachineUndefinedInstruction:
      RestoreIp(m);
      m->faultaddr = m->ip;
      DeliverSignalToUser(m, SIGILL_LINUX, ILL_ILLOPC_LINUX);
      break;
    case kMachineProtectionFault:
      RestoreIp(m);
      m->faultaddr = m->ip;
      DeliverSignalToUser(m, SIGILL_LINUX, ILL_PRVOPC_LINUX);
      break;
    case kMachineSegmentationFault:
      RestoreIp(m);
      DeliverSignalToUser(m, SIGSEGV_LINUX,
                          m->segvcode ? m->segvcode : SEGV_MAPERR_LINUX);
      break;
    case 1:
    case 3:
      m->faultaddr = m->ip - m->oplen;
      DeliverSignalToUser(m, SIGTRAP_LINUX, SI_KERNEL_LINUX);
      break;
    case 4:
      m->faultaddr = 0;
      DeliverSignalToUser(m, SIGSEGV_LINUX, SI_KERNEL_LINUX);
      break;
    case kMachineExitTrap:
      RestoreIp(m);
      break;
    default:
      if (code >= 0) {
        if (!m->metal) {
          RestoreIp(m);
          m->faultaddr = 0;
          DeliverSignalToUser(m, SIGSEGV_LINUX, SI_KERNEL_LINUX);
        }
      } else {
        unassert(!"not possible");
      }
  }
  unassert(m->canhalt);
  siglongjmp(m->onhalt, code);
}""",
        f"""/* {MARKER} */
void HaltMachine(struct Machine *m, int code) {{
  SIG_LOGF("HaltMachine(%d) at %#" PRIx64, code, m->ip);
  switch ((m->trapno = code)) {{
    case kMachineSysenter:
    case kMachineMagicReturn:
    case kMachineBudgetYield:
      break;
    case kMachineDivideError:
      RestoreIp(m);
      m->faultaddr = m->ip;
      if (!m->metal) DeliverSignalToUser(m, SIGFPE_LINUX, FPE_INTDIV_LINUX);
      break;
    case kMachineFpuException:
      RestoreIp(m);
      m->faultaddr = m->ip;
      if (!m->metal) DeliverSignalToUser(m, SIGFPE_LINUX, GetFpuExceptionCode(m));
      break;
    case kMachineSimdException:
      RestoreIp(m);
      m->faultaddr = m->ip;
      if (!m->metal) DeliverSignalToUser(m, SIGFPE_LINUX, FPE_FLTINV_LINUX);
      break;
    case kMachineHalt:
    case kMachineDecodeError:
    case kMachineUndefinedInstruction:
      RestoreIp(m);
      m->faultaddr = m->ip;
      if (!m->metal) DeliverSignalToUser(m, SIGILL_LINUX, ILL_ILLOPC_LINUX);
      break;
    case kMachineProtectionFault:
      RestoreIp(m);
      m->faultaddr = m->ip;
      if (!m->metal) DeliverSignalToUser(m, SIGILL_LINUX, ILL_PRVOPC_LINUX);
      break;
    case kMachineSegmentationFault:
      RestoreIp(m);
      if (!m->metal) {{
        DeliverSignalToUser(m, SIGSEGV_LINUX,
                            m->segvcode ? m->segvcode : SEGV_MAPERR_LINUX);
      }}
      break;
    case 1:
    case 3:
      m->faultaddr = m->ip - m->oplen;
      if (!m->metal) DeliverSignalToUser(m, SIGTRAP_LINUX, SI_KERNEL_LINUX);
      break;
    case 4:
      m->faultaddr = 0;
      if (!m->metal) DeliverSignalToUser(m, SIGSEGV_LINUX, SI_KERNEL_LINUX);
      break;
    case kMachineExitTrap:
      RestoreIp(m);
      break;
    default:
      if (code >= 0) {{
        if (!m->metal) {{
          RestoreIp(m);
          m->faultaddr = 0;
          DeliverSignalToUser(m, SIGSEGV_LINUX, SI_KERNEL_LINUX);
        }}
      }} else {{
        unassert(!"not possible");
      }}
  }}
  unassert(m->canhalt);
  siglongjmp(m->onhalt, code);
}}""",
        "throw.c HaltMachine metal safety",
    )

    p.write_text(src, encoding="utf-8")


def write_gal_ios_shims(blink_dir: Path) -> None:
    shims = f"""/* {MARKER}: OS-free embedded shims for GalNexus iOS host. */
#include <stdlib.h>
#include <string.h>
#include "assert.h"
#include "fds.h"
#include "log.h"
#include "machine.h"
#include "signal.h"
#include "stats.h"
#include "syscall.h"
#include "thread.h"
#include "util.h"

void OpSyscall(P) {{
  (void)rde;
  (void)disp;
  (void)uimm0;
  HaltMachine(m, kMachineUndefinedInstruction);
}}

_Noreturn void SysExit(struct Machine *m, int rc) {{
  (void)rc;
  if (m && m->canhalt) {{
    HaltMachine(m, kMachineHalt);
  }}
  abort();
}}

void UnlockRobustFutexes(struct Machine *m) {{
  (void)m;
}}

void DeliverSignal(struct Machine *m, int sig, int code) {{
  (void)sig;
  (void)code;
  if (m && m->canhalt) {{
    siglongjmp(m->onhalt, kMachineHalt);
  }}
}}

void TerminateSignal(struct Machine *m, int sig, int code) {{
  (void)sig;
  (void)code;
  if (m && m->canhalt) {{
    siglongjmp(m->onhalt, kMachineHalt);
  }}
}}

int ConsumeSignal(struct Machine *m, int *delivered, bool *restart) {{
  (void)m;
  (void)delivered;
  (void)restart;
  return 0;
}}

void CheckForSignals(struct Machine *m) {{
  if (!m) return;
#ifdef HAVE_JIT
  if (m->selfmodifying) {{
    FlushSmcQueue(m);
    m->selfmodifying = false;
  }}
#endif
  atomic_store_explicit(&m->attention, false, memory_order_relaxed);
}}

void AssertFailed(const char *file, int line, const char *msg) {{
  (void)file;
  (void)line;
  (void)msg;
  if (g_machine && g_machine->canhalt) {{
    RestoreIp(g_machine);
    siglongjmp(g_machine->onhalt, kMachineHalt);
  }}
  abort();
}}

void AtAbort(aborthook_f *hook) {{
  (void)hook;
}}

void Abort(void) {{
  if (g_machine && g_machine->canhalt) {{
    RestoreIp(g_machine);
    siglongjmp(g_machine->onhalt, kMachineHalt);
  }}
  abort();
}}

const char *DescribeHostErrno(int x) {{
  const char *s = strerror(x);
  return s ? s : "unknown";
}}

u64 OpIn(struct Machine *m, u16 p) {{
  (void)m;
  (void)p;
  return 0;
}}

int OpOut(struct Machine *m, u16 p, u32 x) {{
  (void)m;
  (void)p;
  (void)x;
  return 0;
}}

const char *DescribeOp(struct Machine *m, i64 pc) {{
  (void)m;
  (void)pc;
  return "x86";
}}

const struct FdCb kFdCbHost = {{0}};
"""
    (blink_dir / "gal_ios_shims.c").write_text(shims, encoding="utf-8")


def patch_random_c(blink_dir: Path) -> None:
    p = blink_dir / "random.c"
    src = p.read_text(encoding="utf-8")
    if MARKER in src:
        return
    src = replace_once(
        src,
        "#include <unistd.h>",
        f"/* {MARKER} */\n#include <stdlib.h>\n#include <unistd.h>\n#ifdef __APPLE__\n#undef HAVE_GETENTROPY\n#endif",
        "random.c apple arc4random_buf",
    )
    src = replace_once(
        src,
        "ssize_t GetRandom(void *p, size_t n, int flags) {",
        """ssize_t GetRandom(void *p, size_t n, int flags) {
#ifdef __APPLE__
  (void)flags;
  if (p && n > 0) {
    arc4random_buf(p, n);
  }
  return (ssize_t)n;
#endif""",
        "random.c GetRandom apple",
    )
    p.write_text(src, encoding="utf-8")


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <blink_root>", file=sys.stderr)
        return 1
    root = Path(sys.argv[1]).resolve()
    blink_dir = root / "blink"
    if not (blink_dir / "jit.c").is_file():
        raise RuntimeError(f"Blink source not found at {root}")

    write_config_h(root)
    patch_jit_h(blink_dir)
    patch_jit_c(blink_dir)
    patch_map_c(blink_dir)
    patch_machine_h(blink_dir)
    patch_memory_c(blink_dir)
    patch_memorymalloc_c(blink_dir)
    patch_machine_and_deps(blink_dir)
    patch_path_c(blink_dir)
    patch_throw_c(blink_dir)
    patch_random_c(blink_dir)
    write_gal_ios_shims(blink_dir)

    print(f"Successfully patched jart/blink for iOS ARM64 JIT in {root}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
