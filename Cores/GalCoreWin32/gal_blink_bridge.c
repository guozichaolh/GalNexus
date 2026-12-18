#include "gal_blink_bridge.h"

#include <pthread.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "blink/endian.h"
#include "blink/flags.h"
#include "blink/fpu.h"
#include "blink/jit.h"
#include "blink/machine.h"
#include "blink/map.h"
#include "blink/thread.h"
#include "blink/x86.h"
#include "blink/x87.h"

void CheckForSignals(struct Machine *m);

struct gal_blink_ctx {
    struct System *sys;
    struct Machine *m;
    bool jit_requested;
};

static pthread_once_t g_blink_map_once = PTHREAD_ONCE_INIT;

static void gal_blink_global_init(void) {
    InitMap();
}

static void sync_state_to_machine(struct Machine *m, const gal_blink_cpu_state_t *s) {
    Put32(m->ax, s->eax);
    Put32(m->cx, s->ecx);
    Put32(m->dx, s->edx);
    Put32(m->bx, s->ebx);
    Put32(m->sp, s->esp);
    Put32(m->bp, s->ebp);
    Put32(m->si, s->esi);
    Put32(m->di, s->edi);
    m->ip = (u64)s->eip;
    ImportFlags(m, (u64)s->eflags);
    m->fs.base = (u64)s->fs_base;
    for (int i = 0; i < 8; ++i) {
        memcpy(m->xmm[i], s->xmm[i], 16);
    }

    if (s->fpu_sync_valid) {
        struct X87Env env;
        X87InitEnv(&env, s->fpu_cw ? s->fpu_cw : 0x037fu);
        m->fpu.cw = s->fpu_cw ? s->fpu_cw : 0x037fu;
        int top_logical = s->fpu_st_top;
        if (top_logical < 0) top_logical = 0;
        if (top_logical > 8) top_logical = 8;
        int count = 8 - top_logical;
        int blink_top = top_logical & 7;
        m->fpu.sw = (u16)((s->fpu_sw & ~kFpuSwSp) | ((blink_top & 7) << 11));
        m->fpu.tw = 0xFFFFu; /* mark all empty first */
        for (int k = 0; k < count; ++k) {
            u64 bits = 0;
            memcpy(&bits, &s->fpu_st[top_logical + k], sizeof(bits));
            int phys = (blink_top + k) & 7;
            m->fpu.st[phys] = X87FromF64(&env, bits);
            m->fpu.tw &= (u16)~(3u << (phys * 2));
        }
    }
}

static void sync_machine_to_state(const struct Machine *m, gal_blink_cpu_state_t *s) {
    s->eax = Get32(m->ax);
    s->ecx = Get32(m->cx);
    s->edx = Get32(m->dx);
    s->ebx = Get32(m->bx);
    s->esp = Get32(m->sp);
    s->ebp = Get32(m->bp);
    s->esi = Get32(m->si);
    s->edi = Get32(m->di);
    s->eip = (uint32_t)(m->ip & 0xFFFFFFFFull);
    s->eflags = (uint32_t)(ExportFlags(m->flags) & 0xFFFFFFFFull);
    for (int i = 0; i < 8; ++i) {
        memcpy(s->xmm[i], m->xmm[i], 16);
    }

    struct X87Env env;
    X87InitEnv(&env, m->fpu.cw ? m->fpu.cw : 0x037fu);
    s->fpu_cw = m->fpu.cw;
    s->fpu_sw = m->fpu.sw;
    int blink_top = (m->fpu.sw & kFpuSwSp) >> 11;
    int count = 0;
    for (int k = 0; k < 8; ++k) {
        int phys = (blink_top + k) & 7;
        if (((m->fpu.tw >> (phys * 2)) & 3u) == kFpuTagEmpty) {
            break;
        }
        count++;
    }
    s->fpu_st_top = 8 - count;
    memset(s->fpu_st, 0, sizeof(s->fpu_st));
    for (int k = 0; k < count; ++k) {
        int phys = (blink_top + k) & 7;
        u64 fbits = X87ToF64(&env, m->fpu.st[phys]);
        memcpy(&s->fpu_st[s->fpu_st_top + k], &fbits, sizeof(fbits));
    }
    s->fpu_sync_valid = true;
}

gal_blink_ctx_t *gal_blink_create(
    uint8_t *guest_mem,
    uint64_t guest_mem_len,
    bool jit_permitted,
    size_t jit_cache_bytes
) {
    if (!guest_mem || guest_mem_len < 0x10000ull) {
        return NULL;
    }

    pthread_once(&g_blink_map_once, gal_blink_global_init);
    GalBlinkConfigureJit(jit_permitted, jit_cache_bytes);

    struct XedMachineMode mode = {XED_MODE_LEGACY, XED_GEN_MODE_PROTECTED};
    struct System *sys = NewSystem(mode);
    if (!sys) {
        return NULL;
    }
    sys->real = guest_mem;
    sys->realsize = guest_mem_len;
    sys->real_external = true;
    sys->cr0 = 1u; /* CR0_PE flat 32-bit protected mode without paging */

    struct Machine *m = NewMachine(sys, NULL);
    if (!m) {
        FreeSystem(sys);
        return NULL;
    }

    m->metal = true;
    m->mode = mode;
    m->cs.sel = 0x1bu;
    m->cs.base = 0;
    m->ds.sel = 0x23u;
    m->ds.base = 0;
    m->es.sel = 0x23u;
    m->es.base = 0;
    m->ss.sel = 0x23u;
    m->ss.base = 0;
    m->gs.sel = 0x23u;
    m->gs.base = 0;
    m->fs.sel = 0x3bu;
    m->fs.base = 0;

    if (jit_permitted && GalBlinkIsJitMapped()) {
        EnableJit(&sys->jit);
        FixJitWriteProtection();
    } else {
        DisableJit(&sys->jit);
    }

    gal_blink_ctx_t *ctx = (gal_blink_ctx_t *)calloc(1, sizeof(*ctx));
    if (!ctx) {
        FreeMachine(m);
        return NULL;
    }
    ctx->sys = sys;
    ctx->m = m;
    ctx->jit_requested = jit_permitted;
    return ctx;
}

void gal_blink_destroy(gal_blink_ctx_t *ctx) {
    if (!ctx) return;
    if (ctx->m) {
        if (g_machine == ctx->m) {
            g_machine = NULL;
        }
        if (IsMakingPath(ctx->m)) {
            AbandonPath(ctx->m);
        }
        FreeMachine(ctx->m);
        ctx->m = NULL;
        ctx->sys = NULL;
    } else if (ctx->sys) {
        FreeSystem(ctx->sys);
        ctx->sys = NULL;
    }
    free(ctx);
}

void gal_blink_set_jit_enabled(gal_blink_ctx_t *ctx, bool enabled) {
    if (!ctx || !ctx->sys) return;
    if (enabled && GalBlinkIsJitMapped()) {
        EnableJit(&ctx->sys->jit);
        FixJitWriteProtection();
    } else {
        DisableJit(&ctx->sys->jit);
    }
}

gal_blink_step_result_t gal_blink_run_slice(
    gal_blink_ctx_t *ctx,
    gal_blink_cpu_state_t *state,
    uint32_t block_budget,
    char *err_buf,
    size_t err_cap
) {
    if (!ctx || !ctx->m || !ctx->sys || !state) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "invalid blink context or state");
        }
        return GAL_BLINK_STEP_ERROR;
    }

    struct Machine *m = ctx->m;
    sync_state_to_machine(m, state);

    if (!IsJitDisabled(&ctx->sys->jit)) {
        FixJitWriteProtection();
    }

    uint32_t budget = block_budget > 0 ? block_budget : 64u;
    m->jit_budget = budget;
    g_machine = m;

    gal_blink_step_result_t out = GAL_BLINK_STEP_BUDGET;
    volatile uint32_t outer = 0;
    const uint32_t max_outer = budget * 16u + 64u;

    int rc = sigsetjmp(m->onhalt, 1);
    if (rc == 0) {
        m->canhalt = true;
        while (m->jit_budget > 0 && outer < max_outer) {
            if ((uint32_t)(m->ip & 0xFFFFFFFFull) == 0xFFFFFFF0u) {
                out = GAL_BLINK_STEP_MAGIC_RETURN;
                break;
            }
            if (atomic_load_explicit(&m->attention, memory_order_acquire)) {
                CheckForSignals(m);
            }
            ExecuteInstruction(m);
            if (IsJitDisabled(&ctx->sys->jit) && m->jit_budget > 0) {
                --m->jit_budget;
            }
            ++outer;
        }
        m->canhalt = false;
    } else {
        m->canhalt = false;
        m->nofault = false;
        m->insyscall = false;
        CollectPageLocks(m);
        CollectGarbage(m, 0);
        UnmuteJit(m);
        if (IsMakingPath(m)) {
            AbandonPath(m);
        }
        if (rc == kMachineSysenter) {
            out = GAL_BLINK_STEP_SYSENTER;
        } else if (rc == kMachineMagicReturn) {
            out = GAL_BLINK_STEP_MAGIC_RETURN;
        } else if (rc == kMachineBudgetYield) {
            out = GAL_BLINK_STEP_BUDGET;
        } else {
            out = GAL_BLINK_STEP_ERROR;
            if (err_buf && err_cap > 0) {
                snprintf(
                    err_buf,
                    err_cap,
                    "blink fault rc=%d eip=0x%08x faultaddr=0x%08llx",
                    rc,
                    (unsigned)(m->ip & 0xFFFFFFFFull),
                    (unsigned long long)m->faultaddr
                );
            }
        }
    }

    sync_machine_to_state(m, state);
    return out;
}

void gal_blink_get_stats(
    const gal_blink_ctx_t *ctx,
    bool *out_jit_mapped,
    size_t *out_jit_bytes,
    uint64_t *out_paths_built,
    bool *out_jit_active
) {
    if (out_jit_mapped) *out_jit_mapped = GalBlinkIsJitMapped();
    if (out_jit_bytes) *out_jit_bytes = GalBlinkGetJitBufferBytes();
    if (out_paths_built) *out_paths_built = (ctx && ctx->sys) ? (uint64_t)ctx->sys->jit_paths_built : 0;
    if (out_jit_active) *out_jit_active = (ctx && ctx->sys) ? !IsJitDisabled(&ctx->sys->jit) : false;
}
