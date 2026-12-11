// A FrameHost over the GPU bridge: see bridge_frame.h.
// SPDX-License-Identifier: MIT
#include "bridge_frame.h"

#include "gl-bridge.h"
#include "vk-bridge.h"

#include <cstring>

#ifdef CHIMERA_GUEST
#include <emulibc.h>
#else
#define ECL_INVISIBLE
#endif

namespace {

// Our few GL entry points, through the bridge's own lookup: the renderer
// loads glad through get_proc_address, and nothing here may depend on when.
typedef void (*PFN_GenFramebuffers)(int, unsigned int *);
typedef void (*PFN_BindFramebuffer)(unsigned int, unsigned int);
typedef void (*PFN_GenRenderbuffers)(int, unsigned int *);
typedef void (*PFN_BindRenderbuffer)(unsigned int, unsigned int);
typedef void (*PFN_RenderbufferStorage)(unsigned int, unsigned int, int, int);
typedef void (*PFN_FramebufferRenderbuffer)(unsigned int, unsigned int, unsigned int, unsigned int);
typedef void (*PFN_ReadPixels)(int, int, int, int, unsigned int, unsigned int, void *);
typedef void (*PFN_GetIntegerv)(unsigned int, int *);
typedef void (*PFN_PixelStorei)(unsigned int, int);
typedef void (*PFN_DeleteFramebuffers)(int, const unsigned int *);
typedef void (*PFN_DeleteRenderbuffers)(int, const unsigned int *);

constexpr unsigned int GL_FRAMEBUFFER_ = 0x8D40, GL_READ_FRAMEBUFFER_ = 0x8CA8,
                       GL_READ_FRAMEBUFFER_BINDING_ = 0x8CAA, GL_RENDERBUFFER_ = 0x8D41,
                       GL_RGBA8_ = 0x8058, GL_COLOR_ATTACHMENT0_ = 0x8CE0, GL_BGRA_ = 0x80E1,
                       GL_UNSIGNED_BYTE_ = 0x1401, GL_PACK_ALIGNMENT_ = 0x0D05;

template <typename F>
F gl(const char *name) {
    return reinterpret_cast<F>(chimera_gl_lookup(name));
}

// The picture handed out, the drawing switch and the count of pictures are
// in no savestate (ECL_INVISIBLE). Chimera's Turbo seek runs frames without
// drawing them and stores states on the way, and those must be the same
// bytes as states stored on the same frames drawn. All three are only
// output: a present read back writes the whole picture again from the GPU,
// whose objects are in no state either, and nothing reads it back. The
// picture has room for the largest Internal Resolution (4x) and is made with
// the core, not at the first present (a buffer made then would move every
// later allocation in the states of runs that drew).
constexpr int MAX_W = 960 * 4, MAX_H = 544 * 4;
ECL_INVISIBLE uint8_t s_picture[static_cast<size_t>(MAX_W) * MAX_H * 4];
ECL_INVISIBLE uint8_t s_row[MAX_W * 4];
ECL_INVISIBLE bool s_readback = true;
ECL_INVISIBLE uint64_t s_presented = 0;

// What a present leaves on the render thread's stack, below where it stands,
// is in a state like the rest of that stack: the calls of a picture read
// back (the names looked up, the bridge's arguments) leave other bytes there
// than a present that reads nothing. So every present, read back or not,
// ends by clearing the same stretch below it, and the stack is then the same
// whether the frame was drawn or not. (Measured: without this, a pointer to
// "glBindFramebuffer" stayed on that stack after frames drawn only.)
__attribute__((noinline)) void clear_below() {
    volatile uint8_t scratch[16384];
    for (size_t i = 0; i < sizeof scratch; i++)
        scratch[i] = 0;
}

} // namespace

extern "C" void chimera_vulkan_quiet(bool quiet);

namespace chimera_vita3k {

BridgeFrame::BridgeFrame(int width_, int height_)
    : width(width_)
    , height(height_) {
}

bool BridgeFrame::resize(int width_, int height_) {
    if (fbo != 0 || s_presented != 0 || width_ > MAX_W || height_ > MAX_H)
        return false;
    width = width_;
    height = height_;
    return true;
}

void BridgeFrame::set_readback(bool on) {
    s_readback = on;
}

const uint8_t *BridgeFrame::picture() const {
    return s_picture;
}

uint64_t BridgeFrame::presented() const {
    return s_presented;
}

void *BridgeFrame::get_proc_address(const char *name) const {
    return chimera_gl_lookup(name);
}

// The bridge's own vkGetInstanceProcAddr: every Vulkan function the renderer
// then asks for by name is one of the bridge's wrappers, or null.
void *BridgeFrame::vulkan_get_instance_proc_addr() const {
    return vulkan ? chimera_vk_lookup("vkGetInstanceProcAddr") : nullptr;
}

// The Vulkan renderer's present: the picture as it read it back, top row
// first already.
void BridgeFrame::present_pixels(const uint8_t *bgra, int width_, int height_) {
    if (s_readback && bgra && width_ == width && height_ == height)
        take_pixels(bgra);
    clear_below();
}

__attribute__((noinline)) void BridgeFrame::take_pixels(const uint8_t *bgra) {
    const size_t size = static_cast<size_t>(width) * height * 4;
    std::memcpy(s_picture, bgra, size);
    // opaque, as the OpenGL renderer's picture is: the same picture is then
    // the same bytes whichever renderer drew it
    for (size_t i = 3; i < size; i += 4)
        s_picture[i] = 0xFF;
    s_presented++;
}

// Made on first use, on whichever thread holds the context then.
unsigned int BridgeFrame::default_fbo() const {
    if (fbo == 0) {
        gl<PFN_GenRenderbuffers>("glGenRenderbuffers")(1, &color_rb);
        gl<PFN_BindRenderbuffer>("glBindRenderbuffer")(GL_RENDERBUFFER_, color_rb);
        gl<PFN_RenderbufferStorage>("glRenderbufferStorage")(GL_RENDERBUFFER_, GL_RGBA8_, width, height);
        gl<PFN_GenFramebuffers>("glGenFramebuffers")(1, &fbo);
        gl<PFN_BindFramebuffer>("glBindFramebuffer")(GL_FRAMEBUFFER_, fbo);
        gl<PFN_FramebufferRenderbuffer>("glFramebufferRenderbuffer")(GL_FRAMEBUFFER_, GL_COLOR_ATTACHMENT0_, GL_RENDERBUFFER_, color_rb);
    }
    return fbo;
}

bool BridgeFrame::make_current() {
    if (bind_current)
        bind_current();
    return true;
}

void BridgeFrame::done_current() {
    if (release_current)
        release_current();
}

void BridgeFrame::prepare_for_render_thread() {
    done_current();
}

// the host says which context the calls land on: it moves when a state is
// loaded (a fresh one in another process, a new id in the same one)
uint64_t BridgeFrame::context_id() const {
    return vulkan ? chimera_vk_context_id() : chimera_gl_context_id();
}

// The renderer dropped everything it remembered: the framebuffer goes too,
// in the same breath, before any new name is made (renderer.cpp,
// chimera_rebuild), and default_fbo makes it again.
void BridgeFrame::lost_context() {
    if (vulkan)
        return;
    if (fbo)
        gl<PFN_DeleteFramebuffers>("glDeleteFramebuffers")(1, &fbo);
    if (color_rb)
        gl<PFN_DeleteRenderbuffers>("glDeleteRenderbuffers")(1, &color_rb);
    fbo = 0;
    color_rb = 0;
}

// Vulkan after a load. true: what the renderer remembers is a context that
// no longer exists, and until false is said its calls go nowhere (wbx-entry,
// chimera_vulkan_quiet). false: it has let go of everything; the copies of
// mapped memory that nothing will unmap now are given back, and the calls
// cross again.
void BridgeFrame::vulkan_context_lost(bool lost) {
    if (!vulkan)
        return;
    if (lost) {
        chimera_vulkan_quiet(true);
    } else {
        chimera_vk_forget_mappings();
        chimera_vulkan_quiet(false);
    }
}

void BridgeFrame::swap_buffers() {
    if (s_readback && !vulkan)
        read_back();
    clear_below();
}

__attribute__((noinline)) void BridgeFrame::read_back() {
    const size_t stride = static_cast<size_t>(width) * 4;
    int previous = 0;
    gl<PFN_GetIntegerv>("glGetIntegerv")(GL_READ_FRAMEBUFFER_BINDING_, &previous);
    gl<PFN_BindFramebuffer>("glBindFramebuffer")(GL_READ_FRAMEBUFFER_, default_fbo());
    gl<PFN_PixelStorei>("glPixelStorei")(GL_PACK_ALIGNMENT_, 1);
    gl<PFN_ReadPixels>("glReadPixels")(0, 0, width, height, GL_BGRA_, GL_UNSIGNED_BYTE_, s_picture);
    gl<PFN_BindFramebuffer>("glBindFramebuffer")(GL_READ_FRAMEBUFFER_, static_cast<unsigned int>(previous));
    // GL's first row is the bottom one: turned over in place
    for (int y = 0; y < height / 2; y++) {
        uint8_t *top = &s_picture[static_cast<size_t>(y) * stride];
        uint8_t *bottom = &s_picture[static_cast<size_t>(height - 1 - y) * stride];
        std::memcpy(s_row, top, stride);
        std::memcpy(top, bottom, stride);
        std::memcpy(bottom, s_row, stride);
    }
    s_presented++;
}

} // namespace chimera_vita3k
