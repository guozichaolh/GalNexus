#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif

#include "gal_jit_probe.h"

#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <unistd.h>

#ifdef __APPLE__
#include <TargetConditionals.h>
extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);
#endif

#define GAL_CS_OPS_STATUS 0u
#define GAL_CS_DEBUGGED 0x10000000u

static bool gal_check_wx_write_protect_supported(void) {
#ifdef __APPLE__
    void *sym = dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_supported_np");
    if (!sym) {
        return false;
    }
    typedef int (*wx_supported_fn)(void);
    wx_supported_fn fn = NULL;
    memcpy(&fn, &sym, sizeof(fn));
    return fn() != 0;
#else
    return false;
#endif
}

static gal_jit_txm_status_t gal_probe_txm_readonly(void) {
#if defined(__APPLE__) && TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
    DIR *dir = opendir("/private/preboot");
    if (!dir) {
        if (errno == EACCES || errno == EPERM) {
            return GAL_TXM_UNKNOWN;
        }
        return GAL_TXM_NOT_DETECTED;
    }

    gal_jit_txm_status_t status = GAL_TXM_NOT_DETECTED;
    struct dirent *entry = NULL;
    char candidate[PATH_MAX];

    while ((entry = readdir(dir)) != NULL) {
        if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) {
            continue;
        }
        int written = snprintf(
            candidate,
            sizeof(candidate),
            "/private/preboot/%s/usr/standalone/firmware/FUD/Ap,TrustedExecutionMonitor.img4",
            entry->d_name
        );
        if (written > 0 && (size_t)written < sizeof(candidate)) {
            if (access(candidate, F_OK) == 0) {
                status = GAL_TXM_DETECTED;
                break;
            }
        }
    }

    closedir(dir);
    return status;
#else
    return GAL_TXM_NOT_DETECTED;
#endif
}

static bool gal_check_p_traced(void) {
#ifdef __APPLE__
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    struct kinfo_proc kp;
    size_t len = sizeof(kp);
    memset(&kp, 0, sizeof(kp));
    if (sysctl(mib, 4, &kp, &len, NULL, 0) == 0 && len == sizeof(kp)) {
        return (kp.kp_proc.p_flag & P_TRACED) != 0;
    }
#endif
    return false;
}

GAL_API void gal_jit_probe(gal_jit_probe_result_t *out_result) {
    if (!out_result) {
        return;
    }
    memset(out_result, 0, sizeof(*out_result));

#ifdef __APPLE__
    uint32_t flags = 0;
    if (csops(getpid(), GAL_CS_OPS_STATUS, &flags, sizeof(flags)) == 0) {
        out_result->csops_succeeded = true;
        out_result->cs_flags = flags;
        out_result->cs_debugged = (flags & GAL_CS_DEBUGGED) != 0;
    }
#endif

    out_result->p_traced = gal_check_p_traced();
    out_result->wx_write_protect_supported = gal_check_wx_write_protect_supported();
    out_result->txm_status = gal_probe_txm_readonly();

#if defined(__APPLE__) && TARGET_OS_SIMULATOR
    /* Simulator inherits host execution privileges; never requires external device JIT. */
    out_result->jit_available_direct = true;
    out_result->txm_handshake_required = false;
#else
    if (out_result->cs_debugged) {
        if (out_result->txm_status == GAL_TXM_DETECTED) {
            out_result->jit_available_direct = true;
            out_result->txm_handshake_required = true;
        } else {
            out_result->jit_available_direct = true;
            out_result->txm_handshake_required = false;
        }
    } else {
        out_result->jit_available_direct = false;
        out_result->txm_handshake_required = (out_result->txm_status == GAL_TXM_DETECTED);
    }
#endif

    const char *txm_label = "no-txm";
    if (out_result->txm_status == GAL_TXM_DETECTED) {
        txm_label = "txm-detected";
    } else if (out_result->txm_status == GAL_TXM_UNKNOWN) {
        txm_label = "txm-unknown";
    }

    snprintf(
        out_result->diagnostic_summary,
        sizeof(out_result->diagnostic_summary),
        "csops=%s flags=0x%08x CS_DEBUGGED=%d P_TRACED=%d WX=%d TXM=%s",
        out_result->csops_succeeded ? "ok" : "err",
        out_result->cs_flags,
        out_result->cs_debugged ? 1 : 0,
        out_result->p_traced ? 1 : 0,
        out_result->wx_write_protect_supported ? 1 : 0,
        txm_label
    );
}
