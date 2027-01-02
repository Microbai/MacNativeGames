// Synthetic 2x SDR input. Exercise the same Metal 4 pass as the app, including
// a light spanning two tiles, nonzero motion and a translucent UI pixel.
#import <Foundation/Foundation.h>
#include <assert.h>
#include "../app/oot_mfx.m"

static int vr;
int vr_enabled(void) { return vr; }
id<MTLLibrary> mtl_counted_library(id<MTLDevice> d, NSString *s, MTLCompileOptions *o, NSError **e) {
    return [d newLibraryWithSource:s options:o error:e];
}
id<MTLComputePipelineState> mtl_counted_compute(id<MTLDevice> d, id<MTLFunction> f, NSError **e) {
    return [d newComputePipelineStateWithFunction:f error:e];
}

static void check_turn(void) {
    g.in_w = 1920; g.in_h = 1080; g.out_w = 3840; g.out_h = 2160;
    g.scene_fmt = MTLPixelFormatRG11B10Float; g.out_fmt = MTLPixelFormatRGBA8Unorm_sRGB;
    g.cam[56] = .1; g.prev_cam[8] = 1; g.cam[8] = cos(.04); g.cam[9] = sin(.04);
    assert(oot_halo_supported() && !oot_halo_turn());
    g.hist_ok = 1; assert(oot_halo_turn());
    g.out_fmt = MTLPixelFormatRGBA16Float; assert(!oot_halo_supported());
    g.out_fmt = MTLPixelFormatRGBA8Unorm_sRGB;
    g.in_w = 1280; assert(!oot_halo_supported()); g.in_w = 1920;
    g.out_h = 1440; assert(!oot_halo_supported()); g.out_h = 2160;
    g.cam[56] = .2; assert(!oot_halo_supported()); g.cam[56] = .1;
    vr = 1; assert(!oot_halo_supported()); vr = 0;
    g.cam[8] = cos(.005); g.cam[9] = sin(.005); assert(!oot_halo_turn());
    g.cam[8] = 1; g.cam[9] = 0; assert(!oot_halo_turn());
}

enum { W = 512, H = 272, X = 256, Y = 128 };
static id<MTLTexture> texture(MTLPixelFormat format, int w, int h) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageShaderRead | (format == MTLPixelFormatRGBA8Unorm_sRGB ? MTLTextureUsageShaderWrite : 0);
    id<MTLTexture> t = [g.dev newTextureWithDescriptor:d];
    assert(t);
    [g.rs addAllocation:t];
    return t;
}

static void put(id<MTLTexture> t, const void *data, size_t bpp) {
    [t replaceRegion:MTLRegionMake2D(0, 0, t.width, t.height) mipmapLevel:0 withBytes:data bytesPerRow:t.width * bpp];
}

static uint32_t a[H][W], b[H][W], initial[H][W], result[H][W];
static __fp16 ui[H][W][4], motion[H/2][W/2][2];
static float depth[H/2][W/2];

static void run(id<MTL4CommandQueue> queue, int s) {
    put(g.mv, motion, 4);
    put(g.scene[g.cur ^ 1], a, 4); put(g.scene[g.cur], b, 4);
    put(g.out[s], initial, 4);
    id<MTL4CommandAllocator> allocator = [g.dev newCommandAllocator];
    id<MTL4CommandBuffer> cb = [g.dev newCommandBuffer];
    [cb beginCommandBufferWithAllocator:allocator];
    oot_halo_encode(cb, s, g.enc_depth);
    [cb endCommandBuffer];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    MTL4CommitOptions *options = [MTL4CommitOptions new];
    [options addFeedbackHandler:^(id<MTL4CommitFeedback> f) {
        assert(!f.error);
        dispatch_semaphore_signal(done);
    }];
    const id<MTL4CommandBuffer> list[] = {cb};
    [queue commit:list count:1 options:options];
    assert(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)));
    [g.out[s] getBytes:result bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
}

int main(void) { @autoreleasepool {
    assert(!oot_halo_requested());
    check_turn();
    g.dev = MTLCreateSystemDefaultDevice();
    if (!g.dev || ![g.dev supportsFamily:MTLGPUFamilyMetal4] || g.dev.readWriteTextureSupport < MTLReadWriteTextureTier2) return 77;
    oot_halo_setup();
    assert(halo_ps);
    id<MTL4CommandQueue> queue = [g.dev newMTL4CommandQueue];
    g.rs = [g.dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:NULL];
    assert(queue && g.rs);
    g.scene[0] = texture(MTLPixelFormatRG11B10Float, W, H);
    g.scene[1] = texture(MTLPixelFormatRG11B10Float, W, H);
    g.enc_depth = texture(MTLPixelFormatDepth32Float, W / 2, H / 2);
    g.mv = texture(MTLPixelFormatRG16Float, W / 2, H / 2);
    g.ui = texture(MTLPixelFormatRGBA16Float, W, H);
    g.out_w = W; g.out_h = H; g.cur = 0;
    for (int s = 0; s < MFX_OUT; s++) g.out[s] = texture(MTLPixelFormatRGBA8Unorm_sRGB, W, H);
    [g.rs commit]; [queue addResidencySet:g.rs];

    const uint32_t white = 960u | (960u << 11) | (480u << 22);  // RG11B10Float (1,1,1)
    for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) {
        depth[y/2][x/2] = .97f;
        motion[y/2][x/2][0] = 8;
        initial[y][x] = 0xff101010;
        if (abs(x - X) < 21 && abs(y - Y) < 21) a[y][x-8] = b[y][x+8] = white;
    }
    // The thin part has no depth of its own. Only the aligned inputs cover it.
    a[Y-60][X-8] = b[Y-60][X+8] = 768u | (768u << 11) | (480u << 22);  // blue fringe
    depth[(Y-60)/2][(X-8)/2] = .999f;
    a[Y-62][X-8] = b[Y-62][X+8] = white;  // no depth or blue fringe, leave it alone
    depth[(Y-62)/2][(X-8)/2] = .999f;
    // A wing changed shape. Erase the old pose in the generated frame,
    // keep its alpha, and draw the new pose halfway along the motion.
    b[Y-38][X+8] = white;
    initial[Y-38][X] = 0x80ffffff;
    a[Y-40][X-8] = white;
    ui[Y][X][3] = .25;
    put(g.ui, ui, 8); put(g.enc_depth, depth, 4);
    run(queue, 0);
    assert(result[Y][X-1] == 0xffffffff && result[Y][X+1] == 0xffffffff);
    assert(result[Y][X] == initial[Y][X] && result[Y][X-100] == initial[Y][X-100]);
    assert((result[Y-60][X] >> 16) == 0xffff && (result[Y-60][X] & 255) < 110);
    assert(result[Y-62][X] == initial[Y-62][X]);
    assert(result[Y-38][X] == 0x80000000 && result[Y-40][X] == 0xffffffff);
    // Missing previous match.
    memset(b, 0, sizeof(b));
    run(queue, 1);
    assert(!memcmp(result, initial, sizeof(initial)));

    // A single matching speck on the sampling lattice.
    memset(a, 0, sizeof(a));
    a[Y-8][X-8] = b[Y-8][X+8] = white;
    run(queue, 2);
    assert(!memcmp(result, initial, sizeof(initial)));

    // A second nearby match with opposing motion. Both project to x = X.
    a[Y+8][X+8] = b[Y+8][X-8] = white;
    motion[(Y+8)/2][(X+8)/2][0] = -8;
    run(queue, 0);
    assert(!memcmp(result, initial, sizeof(initial)));

    // The same two matches with consistent motion should pass.
    b[Y+8][X-8] = 0; b[Y+8][X+24] = white;
    motion[(Y+8)/2][(X+8)/2][0] = 8;
    g.cur ^= 1;
    run(queue, 1);
    assert(result[Y-8][X] == 0xffffffff && result[Y+8][X+16] == 0xffffffff);

    // A large bright surface.
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) a[y][x] = b[y][x] = white;
    run(queue, 2);
    assert(!memcmp(result, initial, sizeof(initial)));
    puts("oot halo ok");
    return 0;
}}
