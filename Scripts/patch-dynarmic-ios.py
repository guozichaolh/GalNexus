#!/usr/bin/env python3
"""
Idempotently patch azahar-emu/dynarmic (commit a4660158) + oaknut (94c726ce)
for GalNexus Phase 8B iOS ARM64 execution:
1. externals/oaknut/include/oaknut/code_block.hpp:
   - Replace __API_UNAVAILABLE(ios) direct pthread_jit_write_protect_np calls with
     runtime dlsym(RTLD_DEFAULT, ...) lookups.
   - Support 3 Apple allocation/W^X modes:
       * Mode::MapJIT   : mmap(..., MAP_JIT) + pthread_jit_write_protect_np toggle
       * Mode::DualView : mmap RW- + vm_remap + mprotect R-X (zero per-emit syscalls)
       * Mode::Mprotect : mmap RW- + mprotect RW- <-> R-X
     Verified with a 2-instruction ARM64 self-test (mov w0, #42; ret).
   - Provide wptr() distinct from executable ptr(), and cleanly munmap both mirrors on ~CodeBlock().
2. src/dynarmic/backend/arm64/address_space.cpp:
   - Pass (mem.wptr(), mem.ptr()) to oaknut::CodeGenerator (wmem first, xmem second).
3. src/dynarmic/CMakeLists.txt:
   - Force backend/exception_handler_generic.cpp on iOS so host /usr/bin/mig is not invoked
     for macOS Mach fastmem stubs and XCTest/TXM never sees fastmem SIGSEGV handlers.
"""

from pathlib import Path
import sys

MARKER = "GALNEXUS_DYNARMIC_IOS_PATCHED_V1"


def replace_once(src: str, target: str, replacement: str, label: str) -> str:
    count = src.count(target)
    if count != 1:
        raise RuntimeError(f"Expected 1 occurrence of [{label}], found {count}")
    return src.replace(target, replacement, 1)


def patch_oaknut_code_block(root: Path) -> None:
    p = root / "externals" / "oaknut" / "include" / "oaknut" / "code_block.hpp"
    src = p.read_text(encoding="utf-8").replace("\r\n", "\n")
    if MARKER in src:
        return

    src = replace_once(
        src,
        """#elif defined(__APPLE__)
#    include <TargetConditionals.h>
#    include <libkern/OSCacheControl.h>
#    include <pthread.h>
#    include <sys/mman.h>
#    include <unistd.h>""",
        f"""/* {MARKER} */
#elif defined(__APPLE__)
#    include <TargetConditionals.h>
#    include <cstring>
#    include <dlfcn.h>
#    include <libkern/OSCacheControl.h>
#    include <mach/mach.h>
#    include <mach/vm_map.h>
#    include <pthread.h>
#    include <sys/mman.h>
#    include <unistd.h>""",
        "oaknut/code_block.hpp apple includes",
    )

    src = replace_once(
        src,
        """class CodeBlock {
public:
    explicit CodeBlock(std::size_t size)
        : m_size(size)
    {
#if defined(_WIN32)
        m_memory = (std::uint32_t*)VirtualAlloc(nullptr, size, MEM_COMMIT, PAGE_EXECUTE_READWRITE);
#elif defined(__APPLE__)
#    if TARGET_OS_IPHONE
        m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_READ | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0);
#    else
        m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_ANON | MAP_PRIVATE | MAP_JIT, -1, 0);
#    endif
#elif defined(__NetBSD__)
        m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_MPROTECT(PROT_READ | PROT_WRITE | PROT_EXEC), MAP_ANON | MAP_PRIVATE, -1, 0);
#elif defined(__OpenBSD__)
        m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_READ | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0);
#else
        m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0);
#endif

        if (m_memory == nullptr)
            throw std::bad_alloc{};
    }

    ~CodeBlock()
    {
        if (m_memory == nullptr)
            return;

#if defined(_WIN32)
        VirtualFree((void*)m_memory, 0, MEM_RELEASE);
#else
        munmap(m_memory, m_size);
#endif
    }

    CodeBlock(const CodeBlock&) = delete;
    CodeBlock& operator=(const CodeBlock&) = delete;
    CodeBlock(CodeBlock&&) = delete;
    CodeBlock& operator=(CodeBlock&&) = delete;

    std::uint32_t* ptr() const
    {
        return m_memory;
    }

    void protect()
    {
#if defined(__APPLE__) && !TARGET_OS_IPHONE
        pthread_jit_write_protect_np(1);
#elif defined(__APPLE__) || defined(__NetBSD__) || defined(__OpenBSD__)
        mprotect(m_memory, m_size, PROT_READ | PROT_EXEC);
#endif
    }

    void unprotect()
    {
#if defined(__APPLE__) && !TARGET_OS_IPHONE
        pthread_jit_write_protect_np(0);
#elif defined(__APPLE__) || defined(__NetBSD__) || defined(__OpenBSD__)
        mprotect(m_memory, m_size, PROT_READ | PROT_WRITE);
#endif
    }""",
        """class CodeBlock {
public:
    explicit CodeBlock(std::size_t size)
        : m_size(size)
    {
        if (m_size == 0)
            throw std::bad_alloc{};

#if defined(_WIN32)
        m_memory = (std::uint32_t*)VirtualAlloc(nullptr, size, MEM_COMMIT, PAGE_EXECUTE_READWRITE);
        m_wmemory = m_memory;
#elif defined(__APPLE__)
        if (!allocate_apple(size))
            throw std::bad_alloc{};
#elif defined(__NetBSD__)
        m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_MPROTECT(PROT_READ | PROT_WRITE | PROT_EXEC), MAP_ANON | MAP_PRIVATE, -1, 0);
        if (m_memory == MAP_FAILED)
            m_memory = nullptr;
        m_wmemory = m_memory;
#elif defined(__OpenBSD__)
        m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_READ | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0);
        if (m_memory == MAP_FAILED)
            m_memory = nullptr;
        m_wmemory = m_memory;
#else
        m_memory = (std::uint32_t*)mmap(nullptr, size, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_ANON | MAP_PRIVATE, -1, 0);
        if (m_memory == MAP_FAILED)
            m_memory = nullptr;
        m_wmemory = m_memory;
#endif

        if (m_memory == nullptr)
            throw std::bad_alloc{};
    }

    ~CodeBlock()
    {
#if defined(_WIN32)
        if (m_memory != nullptr)
            VirtualFree((void*)m_memory, 0, MEM_RELEASE);
#else
        if (m_wmemory != nullptr && m_wmemory != m_memory)
            munmap(m_wmemory, m_size);
        if (m_memory != nullptr)
            munmap(m_memory, m_size);
#endif
        m_wmemory = nullptr;
        m_memory = nullptr;
    }

    CodeBlock(const CodeBlock&) = delete;
    CodeBlock& operator=(const CodeBlock&) = delete;
    CodeBlock(CodeBlock&&) = delete;
    CodeBlock& operator=(CodeBlock&&) = delete;

    std::uint32_t* ptr() const
    {
        return m_memory;
    }

    std::uint32_t* wptr() const
    {
        return m_wmemory ? m_wmemory : m_memory;
    }

    void protect()
    {
#if defined(__APPLE__)
        switch (m_mode) {
        case Mode::MapJIT:
            apple_wx_protect(1);
            break;
        case Mode::DualView:
            break;
        case Mode::Mprotect:
            mprotect(m_memory, m_size, PROT_READ | PROT_EXEC);
            break;
        }
#elif defined(__NetBSD__) || defined(__OpenBSD__)
        mprotect(m_memory, m_size, PROT_READ | PROT_EXEC);
#endif
    }

    void unprotect()
    {
#if defined(__APPLE__)
        switch (m_mode) {
        case Mode::MapJIT:
            apple_wx_protect(0);
            break;
        case Mode::DualView:
            break;
        case Mode::Mprotect:
            mprotect(m_memory, m_size, PROT_READ | PROT_WRITE);
            break;
        }
#elif defined(__NetBSD__) || defined(__OpenBSD__)
        mprotect(m_memory, m_size, PROT_READ | PROT_WRITE);
#endif
    }""",
        "oaknut/code_block.hpp CodeBlock Apple 3-mode impl",
    )

    src = replace_once(
        src,
        """protected:
    std::uint32_t* m_memory;
    std::size_t m_size = 0;""",
        """protected:
#if defined(__APPLE__)
    enum class Mode {
        MapJIT,
        DualView,
        Mprotect,
    };

    using wx_protect_fn_t = void (*)(int);

    static wx_protect_fn_t resolve_apple_wx_protect()
    {
        static wx_protect_fn_t fn = nullptr;
        static bool resolved = false;
        if (!resolved) {
            void* sym = dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_np");
            if (sym) {
                std::memcpy(&fn, &sym, sizeof(fn));
            }
            resolved = true;
        }
        return fn;
    }

    static void apple_wx_protect(int enabled)
    {
        if (auto fn = resolve_apple_wx_protect()) {
            fn(enabled);
        }
    }

    static bool verify_arm64_exec(std::uint32_t* wmem, std::uint32_t* xmem, Mode mode, std::size_t total_size)
    {
        if (total_size < 8 || !wmem || !xmem)
            return false;

        const long sc_page = sysconf(_SC_PAGESIZE);
        const std::size_t page_sz = sc_page > 0 ? static_cast<std::size_t>(sc_page) : 16384u;
        const std::size_t test_sz = std::min<std::size_t>(total_size, page_sz);

        if (mode == Mode::MapJIT) {
            apple_wx_protect(0);
        } else if (mode == Mode::Mprotect) {
            if (mprotect(wmem, test_sz, PROT_READ | PROT_WRITE) != 0)
                return false;
        }

        // mov w0, #42 ; ret
        wmem[0] = 0x52800540u;
        wmem[1] = 0xD65F03C0u;
        sys_icache_invalidate(xmem, 8);

        if (mode == Mode::MapJIT) {
            apple_wx_protect(1);
        } else if (mode == Mode::Mprotect) {
            if (mprotect(xmem, test_sz, PROT_READ | PROT_EXEC) != 0)
                return false;
        }

        using probe_fn_t = int (*)(void);
        probe_fn_t fn = reinterpret_cast<probe_fn_t>(xmem);
        const int res = fn();

        if (mode == Mode::MapJIT) {
            apple_wx_protect(0);
            wmem[0] = 0;
            wmem[1] = 0;
            sys_icache_invalidate(xmem, 8);
            apple_wx_protect(1);
        } else if (mode == Mode::Mprotect) {
            if (mprotect(wmem, test_sz, PROT_READ | PROT_WRITE) == 0) {
                wmem[0] = 0;
                wmem[1] = 0;
                sys_icache_invalidate(xmem, 8);
            }
            mprotect(xmem, total_size, PROT_READ | PROT_EXEC);
        } else {
            wmem[0] = 0;
            wmem[1] = 0;
            sys_icache_invalidate(xmem, 8);
        }

        return res == 42;
    }

    bool allocate_apple(std::size_t size)
    {
#    ifdef MAP_JIT
        {
            void* mem = mmap(nullptr, size, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_ANON | MAP_PRIVATE | MAP_JIT, -1, 0);
            if (mem != MAP_FAILED && mem != nullptr) {
                auto* p = static_cast<std::uint32_t*>(mem);
                if (verify_arm64_exec(p, p, Mode::MapJIT, size)) {
                    m_memory = p;
                    m_wmemory = p;
                    m_mode = Mode::MapJIT;
                    return true;
                }
                munmap(mem, size);
            }
        }
#    endif
        // Mode 2: DualView (separate RW- and R-X mappings via vm_remap)
        {
            void* rw = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
            if (rw != MAP_FAILED && rw != nullptr) {
                vm_address_t rx_addr = 0;
                vm_prot_t cur_prot = 0;
                vm_prot_t max_prot = 0;
                kern_return_t kr = vm_remap(
                    mach_task_self(),
                    &rx_addr,
                    size,
                    0,
                    VM_FLAGS_ANYWHERE | VM_FLAGS_RANDOM_ADDR,
                    mach_task_self(),
                    reinterpret_cast<mach_vm_address_t>(rw),
                    FALSE,
                    &cur_prot,
                    &max_prot,
                    VM_INHERIT_NONE);
                if (kr == KERN_SUCCESS && rx_addr != 0) {
                    void* rx = reinterpret_cast<void*>(rx_addr);
                    if (mprotect(rx, size, PROT_READ | PROT_EXEC) == 0 &&
                        verify_arm64_exec(static_cast<std::uint32_t*>(rw), static_cast<std::uint32_t*>(rx), Mode::DualView, size)) {
                        m_memory = static_cast<std::uint32_t*>(rx);
                        m_wmemory = static_cast<std::uint32_t*>(rw);
                        m_mode = Mode::DualView;
                        return true;
                    }
                    munmap(rx, size);
                }
                munmap(rw, size);
            }
        }
        // Mode 3: Single-mapping RW- <-> R-X mprotect toggle
        {
            void* mem = mmap(nullptr, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
            if (mem != MAP_FAILED && mem != nullptr) {
                auto* p = static_cast<std::uint32_t*>(mem);
                if (verify_arm64_exec(p, p, Mode::Mprotect, size)) {
                    m_memory = p;
                    m_wmemory = p;
                    m_mode = Mode::Mprotect;
                    return true;
                }
                munmap(mem, size);
            }
        }
        return false;
    }

    Mode m_mode = Mode::MapJIT;
#endif
    std::uint32_t* m_memory = nullptr;
    std::uint32_t* m_wmemory = nullptr;
    std::size_t m_size = 0;""",
        "oaknut/code_block.hpp protected fields & Apple helpers",
    )

    p.write_text(src, encoding="utf-8")


def patch_address_space(root: Path) -> None:
    p = root / "src" / "dynarmic" / "backend" / "arm64" / "address_space.cpp"
    src = p.read_text(encoding="utf-8").replace("\r\n", "\n")
    if MARKER in src:
        return

    src = replace_once(
        src,
        "namespace Dynarmic::Backend::Arm64 {",
        f"/* {MARKER} */\nnamespace Dynarmic::Backend::Arm64 {{",
        "address_space.cpp marker",
    )

    src = replace_once(
        src,
        ", code(mem.ptr(), mem.ptr())",
        ", code(mem.wptr(), mem.ptr())",
        "address_space.cpp ctor wptr/xptr",
    )

    src = replace_once(
        src,
        """    for (auto [ptr_offset, target] : block_info.relocations) {
        CodeGenerator c{mem.ptr(), mem.ptr()};""",
        """    for (auto [ptr_offset, target] : block_info.relocations) {
        CodeGenerator c{mem.wptr(), mem.ptr()};""",
        "address_space.cpp Link wptr/xptr",
    )

    src = replace_once(
        src,
        """    for (auto [ptr_offset, type] : block_relocations_list) {
        CodeGenerator c{mem.ptr(), mem.ptr()};""",
        """    for (auto [ptr_offset, type] : block_relocations_list) {
        CodeGenerator c{mem.wptr(), mem.ptr()};""",
        "address_space.cpp LinkBlockLinks wptr/xptr",
    )

    p.write_text(src, encoding="utf-8")


def patch_dynarmic_cmake(root: Path) -> None:
    p = root / "src" / "dynarmic" / "CMakeLists.txt"
    src = p.read_text(encoding="utf-8").replace("\r\n", "\n")
    if MARKER in src:
        return

    src = replace_once(
        src,
        """if (WIN32)
    target_sources(dynarmic PRIVATE backend/exception_handler_windows.cpp)
elseif (APPLE)""",
        f"""# {MARKER}
if (WIN32)
    target_sources(dynarmic PRIVATE backend/exception_handler_windows.cpp)
elseif (APPLE AND (IOS OR CMAKE_SYSTEM_NAME STREQUAL "iOS"))
    target_sources(dynarmic PRIVATE backend/exception_handler_generic.cpp)
elseif (APPLE)""",
        "src/dynarmic/CMakeLists.txt iOS generic exception handler",
    )

    p.write_text(src, encoding="utf-8")


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <dynarmic-src-dir>", file=sys.stderr)
        return 1
    root = Path(sys.argv[1]).resolve()
    if not (root / "src" / "dynarmic" / "CMakeLists.txt").exists():
        print(f"Not a dynarmic root directory: {root}", file=sys.stderr)
        return 1

    patch_oaknut_code_block(root)
    patch_address_space(root)
    patch_dynarmic_cmake(root)
    print(f"[patch-dynarmic-ios] Applied {MARKER} cleanly in {root}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
