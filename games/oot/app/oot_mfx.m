// Mac only. The interpolator owns the history, the scene pair, the separate
// UI and the motion texture. Keep the pass here so it can use those bindings
// without changing the shared renderer or depending on the order of the
// resources retained for GPU completion.
#define mfx_frame_encode oot_encode_base
#include "../third_party/d2r_gfx/gfx/nvn/totk_mfx.m"
#undef mfx_frame_encode

#include "../zeldaVR/gfx/totk_vr.h"
#include "oot_halo.h"

static int oot_halo_requested(void) {
    static int on = -1;
    if (on < 0) {
        const char *s = getenv("OOT_MFX_HALO");
        on = s && !strcmp(s, "1");
    }
    return on;
}

// The depth and motion tests below are calibrated for this 2x SDR path.
static int oot_halo_supported(void) {
    return g.in_w == 1920 && g.in_h == 1080 && g.out_w == 3840 && g.out_h == 2160 &&
           g.scene_fmt == MTLPixelFormatRG11B10Float && g.out_fmt == MTLPixelFormatRGBA8Unorm_sRGB &&
           fabs(g.cam[56] - .1) < .001 && !vr_enabled();
}

static int oot_halo_turn(void) {
    // prepare already excludes camera cuts. Check history before encode advances it.
    if (!g.hist_ok) return 0;
    double dot = g.cam[8] * g.prev_cam[8] + g.cam[9] * g.prev_cam[9] + g.cam[10] * g.prev_cam[10];
    return dot < cos(.5 * M_PI / 180.0);
}

static id<MTLComputePipelineState> halo_ps;
static id<MTL4ArgumentTable> halo_args[MFX_OUT];

static void oot_halo_setup(void) {
    static int tried;
    if (tried) return;
    tried = 1;
    if (g.dev.readWriteTextureSupport < MTLReadWriteTextureTier2) {
        MLOG("OOT_MFX_HALO unavailable (read/write texture support)");
        return;
    }
    NSError *error = nil;
    id<MTLLibrary> lib = mtl_counted_library(g.dev, @(oot_halo_msl), nil, &error);
    id<MTLFunction> fn = [lib newFunctionWithName:@"oot_halo"];
    id<MTLComputePipelineState> ps = fn ? mtl_counted_compute(g.dev, fn, &error) : nil;
    if (ps.threadExecutionWidth == 32 && ps.maxTotalThreadsPerThreadgroup >= 256) {
        MTL4ArgumentTableDescriptor *ad = [MTL4ArgumentTableDescriptor new];
        ad.maxTextureBindCount = 6;
        for (int i = 0; i < MFX_OUT; i++) {
            halo_args[i] = [g.dev newArgumentTableWithDescriptor:ad error:&error];
            if (!halo_args[i]) break;
        }
        if (halo_args[MFX_OUT - 1]) halo_ps = ps;
    }
    if (halo_ps) MLOG("OOT_MFX_HALO ready for 1080p to 4K SDR turns");
    else MLOG("OOT_MFX_HALO unavailable (%s)", error.localizedDescription.UTF8String ?: "compute pipeline");
}

static void oot_halo_encode(id<MTL4CommandBuffer> cb, int s, id<MTLTexture> depth) {
    id<MTL4ComputeCommandEncoder> enc = [cb computeCommandEncoder];
    if (!enc) return;
    // The base encoder has advanced cur and retained these textures for this slot.
    id<MTL4ArgumentTable> args = halo_args[s];
    [args setTexture:g.scene[g.cur ^ 1].gpuResourceID atIndex:0];
    [args setTexture:g.scene[g.cur].gpuResourceID atIndex:1];
    [args setTexture:depth.gpuResourceID atIndex:2];
    [args setTexture:g.mv.gpuResourceID atIndex:3];
    [args setTexture:g.ui.gpuResourceID atIndex:4];
    [args setTexture:g.out[s].gpuResourceID atIndex:5];
    [enc barrierAfterQueueStages:MTLStageAll beforeStages:MTLStageDispatch visibilityOptions:MTL4VisibilityOptionDevice];
    [enc setComputePipelineState:halo_ps];
    [enc setArgumentTable:args];
    [enc dispatchThreadgroups:MTLSizeMake((g.out_w + 127) / 128, (g.out_h + 127) / 128, 1)
        threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
    [enc endEncoding];
}

NSArray *mfx_frame_encode(id<MTL4CommandBuffer> cb, int s, id<MTL4CounterHeap> heap, NSUInteger stamp) {
    id<MTLTexture> depth = nil;
    if (oot_halo_requested() && oot_halo_supported()) {
        oot_halo_setup();  // build once, before the first turn
        if (halo_ps && oot_halo_turn()) depth = g.enc_depth;
    }
    NSArray *resources = oot_encode_base(cb, s, heap, stamp);
    if (depth) oot_halo_encode(cb, s, depth);
    return resources;
}
