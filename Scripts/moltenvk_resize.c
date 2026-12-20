// SPDX-License-Identifier: GPL-3.0-or-later
// Lumino integration, 2026-12-21. Upstream mpv interface material retains
// its own terms. See THIRD_PARTY_NOTICES.md and LICENSES/mpv-*.txt.
// Small adapter for the pinned MPVKit 1.1.1 arm64 context (mpv 0.42.0).
// See video/out/gpu/context.h, video/out/vo.h and video/out/vo_gpu_next.c.
// The build verifies the exact archive before using this private interface.
#include <stdbool.h>
#include <stdint.h>

struct ra_ctx;
struct context_functions {
    const char *type, *name, *description;
    bool (*reconfig)(struct ra_ctx *);
    int (*control)(struct ra_ctx *, int *, int, void *);
    void (*wakeup)(struct ra_ctx *);
    void (*wait_events)(struct ra_ctx *, int64_t);
    void (*update_render_opts)(struct ra_ctx *);
    bool (*init)(struct ra_ctx *);
    void (*uninit)(struct ra_ctx *);
};
_Static_assert(sizeof(struct context_functions) == 80, "Unexpected context ABI");

extern const struct context_functions lumino_original_moltenvk;
struct context_functions ra_ctx_vulkan_moltenvk;

enum { VOCTRL_SET_UNFS_WINDOW_SIZE = 20, VO_EVENT_EXPOSE = 1, VO_EVENT_RESIZE = 2 };

static int control(struct ra_ctx *ctx, int *events, int request, void *arg)
{
    if (request != VOCTRL_SET_UNFS_WINDOW_SIZE)
        return lumino_original_moltenvk.control(ctx, events, request, arg);

    // Executed on mpv's video output thread. AppKit owns the window, so use
    // the actual drawable size via the backend, including Retina rounding.
    if (!lumino_original_moltenvk.reconfig(ctx))
        return 0;
    *events |= VO_EVENT_RESIZE | VO_EVENT_EXPOSE;
    return 1;
}

__attribute__((constructor))
static void install_resize_handler(void)
{
    ra_ctx_vulkan_moltenvk = lumino_original_moltenvk;
    ra_ctx_vulkan_moltenvk.control = control;
}
