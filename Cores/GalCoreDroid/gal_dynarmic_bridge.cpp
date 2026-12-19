#include "gal_dynarmic_bridge.h"

#include <algorithm>
#include <array>
#include <cstdio>
#include <cstring>
#include <exception>
#include <memory>
#include <mutex>
#include <optional>
#include <vector>

#include <dynarmic/interface/A32/a32.h>
#include <dynarmic/interface/A32/arch_version.h>
#include <dynarmic/interface/A32/config.h>
#include <dynarmic/interface/exclusive_monitor.h>
#include <dynarmic/interface/halt_reason.h>

namespace {

constexpr size_t kMinCacheBytes = 8u * 1024u * 1024u;
constexpr size_t kDefaultCacheBytes = 32u * 1024u * 1024u;
constexpr size_t kMaxCacheBytes = 48u * 1024u * 1024u;
constexpr uint64_t kMaxTicksPerCall = 200'000'000ull;

size_t ClampCacheLimit(size_t bytes) {
    if (bytes == 0) {
        return kDefaultCacheBytes;
    }
    return std::clamp(bytes, kMinCacheBytes, kMaxCacheBytes);
}

class BridgeCallbacks final : public Dynarmic::A32::UserCallbacks {
public:
    Dynarmic::A32::Jit *jit = nullptr;
    GalDynarmicCallbacks cb{};
    uint32_t sentinel_va = 0x0FFF0000u;
    uint64_t ticks_remaining = kMaxTicksPerCall;
    bool halted_at_sentinel = false;

    void ResetForRun(const GalDynarmicCallbacks &in_cb, uint32_t in_sentinel) {
        cb = in_cb;
        sentinel_va = in_sentinel;
        ticks_remaining = kMaxTicksPerCall;
        halted_at_sentinel = false;
    }

    template <typename T>
    T ReadMem(Dynarmic::A32::VAddr vaddr) const {
        if (!cb.gmem || vaddr > cb.gcap || sizeof(T) > cb.gcap - vaddr) {
            return T{};
        }
        T val{};
        std::memcpy(&val, cb.gmem + vaddr, sizeof(T));
        return val;
    }

    template <typename T>
    void WriteMem(Dynarmic::A32::VAddr vaddr, T value) const {
        if (!cb.gmem || vaddr > cb.gcap || sizeof(T) > cb.gcap - vaddr) {
            return;
        }
        std::memcpy(cb.gmem + vaddr, &value, sizeof(T));
    }

    template <typename T>
    bool WriteMemExclusive(Dynarmic::A32::VAddr vaddr, T value, T expected) const {
        if (!cb.gmem || vaddr > cb.gcap || sizeof(T) > cb.gcap - vaddr) {
            return false;
        }
        T cur{};
        std::memcpy(&cur, cb.gmem + vaddr, sizeof(T));
        if (cur != expected) {
            return false;
        }
        std::memcpy(cb.gmem + vaddr, &value, sizeof(T));
        return true;
    }

    std::optional<std::uint32_t> MemoryReadCode(Dynarmic::A32::VAddr vaddr) override {
        if (!cb.gmem || vaddr > cb.gcap || sizeof(std::uint32_t) > cb.gcap - vaddr) {
            return std::nullopt;
        }
        std::uint32_t val = 0;
        std::memcpy(&val, cb.gmem + vaddr, sizeof(val));
        return val;
    }

    std::uint8_t MemoryRead8(Dynarmic::A32::VAddr vaddr) override { return ReadMem<std::uint8_t>(vaddr); }
    std::uint16_t MemoryRead16(Dynarmic::A32::VAddr vaddr) override { return ReadMem<std::uint16_t>(vaddr); }
    std::uint32_t MemoryRead32(Dynarmic::A32::VAddr vaddr) override { return ReadMem<std::uint32_t>(vaddr); }
    std::uint64_t MemoryRead64(Dynarmic::A32::VAddr vaddr) override { return ReadMem<std::uint64_t>(vaddr); }

    void MemoryWrite8(Dynarmic::A32::VAddr vaddr, std::uint8_t value) override { WriteMem(vaddr, value); }
    void MemoryWrite16(Dynarmic::A32::VAddr vaddr, std::uint16_t value) override { WriteMem(vaddr, value); }
    void MemoryWrite32(Dynarmic::A32::VAddr vaddr, std::uint32_t value) override { WriteMem(vaddr, value); }
    void MemoryWrite64(Dynarmic::A32::VAddr vaddr, std::uint64_t value) override { WriteMem(vaddr, value); }

    bool MemoryWriteExclusive8(Dynarmic::A32::VAddr vaddr, std::uint8_t value, std::uint8_t expected) override {
        return WriteMemExclusive(vaddr, value, expected);
    }
    bool MemoryWriteExclusive16(Dynarmic::A32::VAddr vaddr, std::uint16_t value, std::uint16_t expected) override {
        return WriteMemExclusive(vaddr, value, expected);
    }
    bool MemoryWriteExclusive32(Dynarmic::A32::VAddr vaddr, std::uint32_t value, std::uint32_t expected) override {
        return WriteMemExclusive(vaddr, value, expected);
    }
    bool MemoryWriteExclusive64(Dynarmic::A32::VAddr vaddr, std::uint64_t value, std::uint64_t expected) override {
        return WriteMemExclusive(vaddr, value, expected);
    }

    void InterpreterFallback(Dynarmic::A32::VAddr pc, size_t num_instructions) override {
        if (!jit || !cb.on_interp_fallback) {
            if (jit) {
                jit->HaltExecution(Dynarmic::HaltReason::UserDefined1);
            }
            return;
        }
        uint32_t regs[16]{};
        std::memcpy(regs, jit->Regs().data(), sizeof(regs));
        regs[15] = pc;
        uint32_t cpsr = jit->Cpsr();
        uint32_t fpscr = jit->Fpscr();
        uint64_t d[16]{};
        std::memcpy(d, jit->ExtRegs().data(), sizeof(d));
        if (!cb.on_interp_fallback(cb.user_ctx, pc, num_instructions, regs, &cpsr, &fpscr, d)) {
            halted_at_sentinel = true;
            jit->HaltExecution(Dynarmic::HaltReason::UserDefined1);
        }
        std::memcpy(jit->Regs().data(), regs, sizeof(regs));
        jit->SetCpsr(cpsr);
        jit->SetFpscr(fpscr);
        std::memcpy(jit->ExtRegs().data(), d, sizeof(d));
    }

    void CallSVC(std::uint32_t swi) override {
        if (!jit) {
            return;
        }
        if (swi == 0x8FFFFFu) {
            halted_at_sentinel = true;
            jit->Regs()[15] = sentinel_va;
            jit->HaltExecution(Dynarmic::HaltReason::UserDefined1);
            return;
        }
        uint32_t regs[16]{};
        std::memcpy(regs, jit->Regs().data(), sizeof(regs));
        uint32_t cpsr = jit->Cpsr();

        if (swi >= 0x800000u && swi < 0x810000u) {
            const int idx = static_cast<int>(swi - 0x800000u);
            if (cb.on_import) {
                cb.on_import(cb.user_ctx, idx, regs, &cpsr);
                jit->Regs()[0] = regs[0];
                jit->Regs()[1] = regs[1];
                jit->Regs()[2] = regs[2];
                jit->Regs()[3] = regs[3];
                jit->Regs()[13] = regs[13];
                jit->Regs()[14] = regs[14];
                // Stub slot has `BX LR` right after `SVC`; halt immediately if import forced PC=sentinel (e.g. abort).
                if (regs[15] == sentinel_va) {
                    jit->Regs()[15] = sentinel_va;
                    halted_at_sentinel = true;
                    jit->HaltExecution(Dynarmic::HaltReason::UserDefined1);
                }
            }
            return;
        }

        if (swi == 0u && cb.on_linux_svc) {
            const bool keep_running = cb.on_linux_svc(cb.user_ctx, regs, &cpsr);
            std::memcpy(jit->Regs().data(), regs, sizeof(uint32_t) * 15);
            jit->SetCpsr(cpsr);
            if (!keep_running) {
                jit->Regs()[15] = sentinel_va;
                halted_at_sentinel = true;
                jit->HaltExecution(Dynarmic::HaltReason::UserDefined1);
            }
            return;
        }

        jit->HaltExecution(Dynarmic::HaltReason::UserDefined1);
    }

    void ExceptionRaised(Dynarmic::A32::VAddr pc, Dynarmic::A32::Exception exception) override {
        (void)pc;
        if (exception == Dynarmic::A32::Exception::PreloadData ||
            exception == Dynarmic::A32::Exception::PreloadDataWithIntentToWrite ||
            exception == Dynarmic::A32::Exception::PreloadInstruction) {
            return;
        }
        if (jit) {
            halted_at_sentinel = true;
            jit->HaltExecution(Dynarmic::HaltReason::UserDefined1);
        }
    }

    void AddTicks(std::uint64_t ticks) override {
        if (ticks >= ticks_remaining) {
            ticks_remaining = 0;
        } else {
            ticks_remaining -= ticks;
        }
    }

    std::uint64_t GetTicksRemaining() override {
        return ticks_remaining;
    }
};

struct BridgeState {
    std::mutex mutex;
    bool enabled = false;
    size_t code_cache_limit = kDefaultCacheBytes;
    size_t active_mapped_bytes = 0;
    const uint8_t *active_gmem = nullptr;
    size_t active_gcap = 0;
    std::unique_ptr<Dynarmic::ExclusiveMonitor> monitor;
    std::unique_ptr<BridgeCallbacks> callbacks;
    std::unique_ptr<Dynarmic::A32::Jit> jit;
};

BridgeState &GetState() {
    static BridgeState state;
    return state;
}

thread_local bool tl_in_jit_run = false;

std::unique_ptr<Dynarmic::A32::Jit> CreateJitInstance(BridgeState &state, BridgeCallbacks *cb, size_t cache_bytes) {
    if (!state.monitor) {
        state.monitor = std::make_unique<Dynarmic::ExclusiveMonitor>(1);
    }
    Dynarmic::A32::UserConfig conf{};
    conf.callbacks = cb;
    conf.processor_id = 0;
    conf.global_monitor = state.monitor.get();
    conf.arch_version = Dynarmic::A32::ArchVersion::v7;
    conf.enable_cycle_counting = true;
    conf.always_little_endian = true;
    conf.fastmem_pointer = std::nullopt;
    conf.page_table = nullptr;
    conf.code_cache_size = ClampCacheLimit(cache_bytes);
    return std::make_unique<Dynarmic::A32::Jit>(conf);
}

void DestroyActiveJitLocked(BridgeState &state) {
    if (state.callbacks) {
        state.callbacks->jit = nullptr;
    }
    state.jit.reset();
    state.callbacks.reset();
    state.active_mapped_bytes = 0;
    state.active_gmem = nullptr;
    state.active_gcap = 0;
}

}  // namespace

extern "C" {

void gal_dynarmic_set_enabled(bool enabled) {
    std::lock_guard<std::mutex> lock(GetState().mutex);
    GetState().enabled = enabled;
    if (!enabled) {
        DestroyActiveJitLocked(GetState());
    }
}

bool gal_dynarmic_is_enabled(void) {
    std::lock_guard<std::mutex> lock(GetState().mutex);
    return GetState().enabled;
}

void gal_dynarmic_set_code_cache_limit(size_t bytes) {
    std::lock_guard<std::mutex> lock(GetState().mutex);
    const size_t clamped = ClampCacheLimit(bytes);
    if (GetState().code_cache_limit != clamped) {
        GetState().code_cache_limit = clamped;
        if (GetState().jit && GetState().active_mapped_bytes > clamped) {
            DestroyActiveJitLocked(GetState());
        }
    }
}

size_t gal_dynarmic_get_code_cache_limit(void) {
    std::lock_guard<std::mutex> lock(GetState().mutex);
    return GetState().code_cache_limit;
}

size_t gal_dynarmic_get_mapped_bytes(void) {
    std::lock_guard<std::mutex> lock(GetState().mutex);
    return GetState().jit ? GetState().active_mapped_bytes : 0u;
}

bool gal_dynarmic_a32_run(const GalDynarmicCallbacks *cb,
                          uint32_t sentinel_va,
                          uint32_t regs[16],
                          uint32_t *cpsr,
                          uint32_t *fpscr,
                          uint64_t d[16]) {
    if (!cb || !cb->gmem || cb->gcap == 0 || !regs || !cpsr || !fpscr || !d) {
        return false;
    }
    if (tl_in_jit_run) {
        return false;
    }

    auto &state = GetState();
    std::unique_lock<std::mutex> lock(state.mutex, std::try_to_lock);
    if (!lock.owns_lock() || !state.enabled) {
        return false;
    }

    try {
        const size_t limit = ClampCacheLimit(state.code_cache_limit);
        if (!state.jit) {
            state.callbacks = std::make_unique<BridgeCallbacks>();
            state.jit = CreateJitInstance(state, state.callbacks.get(), limit);
            state.callbacks->jit = state.jit.get();
            state.active_mapped_bytes = limit;
            state.active_gmem = cb->gmem;
            state.active_gcap = cb->gcap;
        } else if (state.active_gmem != cb->gmem || state.active_gcap != cb->gcap) {
            state.jit->ClearCache();
            state.jit->ClearExclusiveState();
            state.active_gmem = cb->gmem;
            state.active_gcap = cb->gcap;
        }

        state.callbacks->ResetForRun(*cb, sentinel_va);
        state.jit->Reset();
        std::memcpy(state.jit->Regs().data(), regs, sizeof(uint32_t) * 16);
        const uint32_t entry_cpsr = (*cpsr & 0x1Fu) ? *cpsr : (*cpsr | 0x10u);
        state.jit->SetCpsr(entry_cpsr);
        state.jit->SetFpscr(*fpscr);
        std::memcpy(state.jit->ExtRegs().data(), d, sizeof(uint64_t) * 16);
        state.jit->ClearHalt(static_cast<Dynarmic::HaltReason>(~0u));

        tl_in_jit_run = true;
        Dynarmic::HaltReason hr = state.jit->Run();
        tl_in_jit_run = false;

        std::memcpy(regs, state.jit->Regs().data(), sizeof(uint32_t) * 16);
        *cpsr = state.jit->Cpsr();
        *fpscr = state.jit->Fpscr();
        std::memcpy(d, state.jit->ExtRegs().data(), sizeof(uint64_t) * 16);

        if (Dynarmic::Has(hr, Dynarmic::HaltReason::MemoryAbort)) {
            regs[15] = sentinel_va;
        }
        return true;
    } catch (const std::exception &) {
        tl_in_jit_run = false;
        DestroyActiveJitLocked(state);
        return false;
    } catch (...) {
        tl_in_jit_run = false;
        DestroyActiveJitLocked(state);
        return false;
    }
}

bool gal_dynarmic_selftest(char *detail_buf, size_t detail_cap) {
    auto &state = GetState();
    std::lock_guard<std::mutex> lock(state.mutex);
    const size_t limit = ClampCacheLimit(state.code_cache_limit);

    if (!state.enabled) {
        if (detail_buf && detail_cap > 0) {
            std::snprintf(detail_buf, detail_cap, "Dynarmic=off(Pure-C A32 fallback cap=%zuMB)",
                          limit / (1024u * 1024u));
        }
        return true;
    }

    try {
        // Build an isolated 64 KiB ARM32 guest scratch image:
        // 0x1000: mov r0, #20      (0xE3A00014)
        // 0x1004: add r0, r0, #1   (0xE2800001) -> r0 = 21
        // 0x1008: svc #0           (0xEF000000) -> with r7=20 checks r0==21 & sets r0=42
        // 0x100C: bx lr            (0xE12FFF1E) -> returns to sentinel 0x4000 (svc #0x8FFFFF)
        std::vector<uint8_t> mem(64u * 1024u, 0);
        auto write32 = [&](uint32_t addr, uint32_t val) {
            std::memcpy(mem.data() + addr, &val, sizeof(val));
        };
        write32(0x1000u, 0xE3A00014u);
        write32(0x1004u, 0xE2800001u);
        write32(0x1008u, 0xEF000000u);
        write32(0x100Cu, 0xE12FFF1Eu);
        write32(0x4000u, 0xEF8FFFFFu);
        write32(0x4004u, 0xE12FFF1Eu);

        auto on_linux_svc = [](void *, uint32_t regs[16], uint32_t *) -> bool {
            if (regs[7] == 20u && regs[0] == 21u) {
                regs[0] = 42u;
            } else {
                regs[0] = 99u;
            }
            return true;
        };

        auto cb = std::make_unique<BridgeCallbacks>();
        GalDynarmicCallbacks c_cb{};
        c_cb.gmem = mem.data();
        c_cb.gcap = mem.size();
        c_cb.on_linux_svc = on_linux_svc;
        cb->ResetForRun(c_cb, 0x4000u);

        auto jit = CreateJitInstance(state, cb.get(), kMinCacheBytes);
        cb->jit = jit.get();
        jit->Regs().fill(0);
        jit->Regs()[7] = 20u;
        jit->Regs()[13] = 0x8000u;
        jit->Regs()[14] = 0x4000u;
        jit->Regs()[15] = 0x1000u;
        jit->SetCpsr(0x00000010u);

        (void)jit->Run();
        const uint32_t r0 = jit->Regs()[0];
        cb->jit = nullptr;
        jit.reset();
        cb.reset();

        if (r0 != 42u) {
            if (detail_buf && detail_cap > 0) {
                std::snprintf(detail_buf, detail_cap, "Dynarmic=selftest-mismatch(%u)", r0);
            }
            return false;
        }
        if (detail_buf && detail_cap > 0) {
            std::snprintf(detail_buf, detail_cap, "Dynarmic=JIT(%zuMB)", limit / (1024u * 1024u));
        }
        return true;
    } catch (const std::exception &e) {
        if (detail_buf && detail_cap > 0) {
            std::snprintf(detail_buf, detail_cap, "Dynarmic=fallback(%s)", e.what());
        }
        return true;
    } catch (...) {
        if (detail_buf && detail_cap > 0) {
            std::snprintf(detail_buf, detail_cap, "Dynarmic=fallback(unknown)");
        }
        return true;
    }
}

void gal_dynarmic_invalidate_cache(void) {
    std::lock_guard<std::mutex> lock(GetState().mutex);
    if (GetState().jit) {
        GetState().jit->ClearCache();
        GetState().jit->ClearExclusiveState();
    }
}

void gal_dynarmic_release(void) {
    std::lock_guard<std::mutex> lock(GetState().mutex);
    DestroyActiveJitLocked(GetState());
}

}  // extern "C"
