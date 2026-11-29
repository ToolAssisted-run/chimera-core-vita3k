// StillTest: one picture, drawn once and kept on screen (CC0).
//
// The app draws a single frame through GXM (vita2d), shows it, and from then
// on only waits for the vertical blank: nothing is drawn again, so every later
// picture is the one the GPU drew at the start. A run that loses that picture
// - a state that does not carry it, a renderer that comes back without it -
// shows something else from then on. ThreadTest cannot show this: it draws
// every frame anew, and Vita3K shows each frame's picture in the frame it is
// drawn, so no picture of its lives across a frame boundary.
#include <psp2/display.h>
#include <psp2/kernel/threadmgr.h>
#include <vita2d.h>

int main(int argc, char *argv[]) {
    vita2d_init();
    vita2d_set_clear_color(RGBA8(20, 40, 90, 255));
    vita2d_start_drawing();
    vita2d_clear_screen();
    for (int i = 0; i < 8; i++)
        vita2d_draw_rectangle(40 + i * 110, 60 + (i % 3) * 40, 90, 200, RGBA8(30 * i, 255 - 30 * i, 128, 255));
    vita2d_draw_fill_circle(480, 420, 80, RGBA8(250, 200, 40, 255));
    vita2d_end_drawing();
    vita2d_swap_buffers();
    for (;;)
        sceDisplayWaitVblankStart();
    return 0;
}
