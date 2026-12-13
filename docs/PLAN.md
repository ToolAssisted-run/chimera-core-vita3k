# Vita3K core: plan and design log

The PS Vita as a Chimera core (chimera#154): Vita3K, GPL-2.0-or-later,
pinned at c7a3caf5 (2026-11-29; a366df6 of 2026-10-02 until then), patched into a machine that runs a frame at a
time inside miniBox.

## Why it fits, and what it costs (feasibility, 2026-10-03)

Vita3K has the same shape as the RPCS3 port: every guest thread is a host
thread, and the picture is drawn by an OpenGL renderer. It is a fraction of the
size: about 150k lines without the Qt GUI and Android, 45 blocking wait sites,
13 `thread_local`s, and host-clock reads in about 25 files.

- CPU: dynarmic only, already proven in miniBox by Azahar, EKA2L1 and touchHLE.
  Cycle counting is off upstream and comes on for the virtual clock.
- Threads and time: the RPCS3 core's virtual-time scheduler (vsched) is the
  model. The vblank thread on the host clock becomes the frame.
- GPU: the GL 4.3 core backend, loaded through `FrameHost::get_proc_address`
  (the bridge's seam). `disable-surface-sync` defaults to true, so the machine
  never reads GPU results. (M3 turns surface sync on: it is what lets a state
  hold the pictures.)
- Firmware: libc, libSceFt2, libpvf and libfiber are loaded from
  `PSVUPDAT.PUP`, so commercial games need it as project firmware. Homebrew
  built with vitasdk links newlib and needs none.
- Upstream #4145 (games at 80% speed) is host frame pacing, which a virtual
  clock replaces.

Risks: the GL rebuild after a state load (RPCS3 #43, #128, #152, #153), speed
with every guest thread on one host core, and the GL backend falling behind
Vulkan upstream.
(2026-10-11: the Vulkan renderer is a second choice of the Renderer setting;
"The Vulkan renderer", below.)

## Milestones

- [x] M0 headless native build (2026-10-03): Vita3K's libraries under our
  own driver, no Qt, no window. All six samples boot and draw through the GL
  renderer on llvmpipe (GL 4.5 core): hello_world's text, the debug screen
  showcase in colour, ctrl's pad readout, rtc's dates, audio's tone, touch.
  The only errors logged are the two firmware kernel modules
  (os0:kd/bootimage.skprx, sysmodule.skprx) homebrew does without.
- [x] M1 virtual clock + scheduler (2026-10-03): two native runs are
  identical frame by frame for all eight test apps, ThreadTest's 77,087
  thread switches in 300 frames included, and with every host core busy.
  Negative controls: 1 MHz less CPU changes every ThreadTest picture, another
  start date every rtc picture.
- [x] M2 the sandbox build (2026-10-03): core.wbx runs all eight test apps
  in miniBox and its lines equal the native reference's in every frame -
  pictures, machine time and thread switches (ThreadTest's 77,087 included).
  Speed on homebrew: ThreadTest's 600 frames in 12.6 s native, 13.0 s
  sandboxed (3.5% apart). Speed on a real game still decides whether to go on
  (no game here yet).
- [x] M3 GL through the bridge, rebuilt after a state load (2026-10-03):
  ThreadTest with a state saved and loaded before every frame, and ThreadTest
  saved at frame 150 and carried on in another process, both print what one
  native run printed, pictures included. A state is 315 MiB (homebrew, no
  game yet). Negative control: without surface sync a load loses the
  pictures.
- [x] M4 sound a frame at a time, input (buttons, two sticks, front and rear
  touch, motion), save data in and out (2026-10-03): InputTest reads exactly
  the input an independent oracle predicts from its script, in all 299
  frames (both kinds of pad read, both sticks, both panels with their touch
  ids, the accelerometer, the gyroscope); AudioTest's two ports come out as
  played (left: 1000 Hz at 8000.0 and 250 Hz at 3998.8; right: 250 Hz at
  1999.4, at half volume), 800 pairs a frame; save data exports and comes
  back in. All of it native == sandbox, and under a load every frame.
  Negative controls: the script one frame late, and one sample taken out of
  the sound, both fail their oracles.
- [x] M5 package, gate, CI (2026-10-03): vita3k.chimeraCore builds
  deterministically (26 licence components), declares what the core reads (a
  gate leg checks it, and sees a swap), and runs in Chimera's own engine:
  InputTest driven by a movie through chimera-run reads exactly the input
  the oracle predicts. Turbo leaves the machine untouched. The CI workflow
  is written and untested (there is no GitHub repository yet).
- [ ] M6 games. Begun 2026-10-03: Alien Shooter (PCSE00445, Playable on
  Vita3K's list) runs with the font package alone - its publishers' logos,
  its music - and is the same native and sandboxed in every digest line of
  900 frames, once miniBox's thread-local storage was fixed (below). About
  2.5 frames a second on llvmpipe; a real GPU is unmeasured. Alien Breed
  (PCSE00210, Ingame) asks for the network at boot and threads heavily
  (about 1500 switches a frame); with no network (patch 0008) and miniBox's
  fault handler fixed (below) it reaches its developer's logo and is the
  same native and sandboxed in 600 frames (36 s sandboxed).
  2026-10-04: a system call costs machine time (patch 0009, below), and
  Alien Shooter went from 3 frames a second to about 30 on its logos and 18
  on its main menu (llvmpipe), which it now reaches in 45 s.

## Decisions

### The build: Vita3K's own CMake with a headless seam (2026-10-03)

Patch 0001 adds `CHIMERA_HEADLESS`: no Qt (`qt6.cmake`, `gui-qt`), no
Discord, and no Vita3K program. In its place Vita3K's CMake adds
`CHIMERA_DRIVER_DIR`, this repository's `waterbox/native`, so the driver is
built by upstream's own target graph and links exactly the libraries
upstream's program links. `waterbox/build-native.sh` drives it with GCC (clang 20
cannot compile libstdc++ 14's `std::ranges::to`, which Vita3K uses). SDL is
a console build: no X11, Wayland or KMS (the picture is an EGL framebuffer
object).

### The driver: the session controller with a headless frame (2026-10-03)

`run-native` does what upstream's `main` does without Qt: the paths, the
config (the program's own option parser, fixed to OpenGL and never rewriting
the file), `app::init`, the libraries, the users, `install_archive` for the
`.vpk`, then `AppSessionController` - `begin_launch`, `initialize_renderer`,
`initialize_runtime`, `load_and_run`.

The window is `HeadlessFrame`: an EGL surfaceless GL 4.3 core context whose
default framebuffer is a framebuffer object of the Vita's screen size
(960x544), read back at every `swap_buffers`. The render thread takes the
context over through `make_current`; the thread that made it gives it up in
`prepare_for_render_thread`.

Everything the emulator keeps lives in a work directory made fresh for each
run (only a directory carrying run-native's mark is ever emptied), its log
included (`vita3k.log`); stdout carries only run-native's own lines.

A frame is one of the machine's vblanks (`display.vblank_count`), not a
present: the render loop presents on every pass, about every half
millisecond, picture or not, so the first measurement counted 120 "frames"
before hello_world had drawn anything. At each vblank the newest presented
picture is the frame's. Until M1 the vblank thread keeps the host clock.

### Test content: vitasdk's samples (2026-10-03)

No firmware and no game is needed to run the gate. vitasdk's prebuilt
toolchain (pinned by SHA-256) builds vitasdk's samples (CC0, pinned by
commit) into `.vpk` files: hello_world, debugscreen, ctrl, touch, rtc, audio,
SDL2's redrectangle (GXM), and our ThreadTest (`waterbox/build-testapps.sh`).

### The machine's scheduler and clock (2026-10-03)

Patch 0002. Every thread of the machine is a vsched thread (the RPCS3
core's scheduler, `vita3k/chimera`): one runs at a time, the running one
hands the machine on explicitly, and time is what the machine charges.
Upstream's sites keep their shape through `util/machine.h`: under CHIMERA
`machine::condition_variable`, `machine::thread`, `machine::clock` and
`machine::sleep_for` are the scheduler's, otherwise the standard library's.
`chimera::condition_variable` takes only virtual-time deadlines, so a host
clock left behind in a wait is a compile error; the whole conversion built
with none left.

- Threads: guest threads (no SDL thread, no semaphore hand-over: each holds
  its own copy of its parameters), the render, vblank, GXM display and
  overlay input threads.
- The CPU: dynarmic's cycle counting is on. `AddTicks` charges the
  instructions run at 1332 MHz - three cores' worth of a 444 MHz Cortex-A9
  at one instruction a cycle, one timeline for every thread - with the
  fraction of a nanosecond carried, and `GetTicksRemaining` is the thread's
  slice (100,000 instructions). A JIT out of slice gives way and carries on.
- The vblank: vblank k comes at exactly k/60 s of machine time. The
  hardware's rate is 59.94 Hz (sceDisplayGetRefreshRate says so); upstream's
  vblank thread runs at 60, and so does this one, until a game says
  otherwise.
- The render thread no longer polls (upstream waits 3 us for a command list,
  in a loop): it runs each command list as soon as it is ready and presents
  once a vblank, or at once when the game flips, waiting for a command
  list, its sync object, or 1 us past the next vblank (so the vblank thread,
  due at the same moment, always runs first).
- Time: the RTC (`rtc_ticks_since_epoch`, `rtc_base_ticks`) and every clock
  read in the modules and overlays are the machine's. The calendar starts
  at 2013-01-01 00:00:00 UTC (a setting later) and runs with machine time;
  the driver pins TZ to UTC, since Vita3K formats some dates in local time.
- Randomness: sceKernelGetRandomNumber and SceSblRng are a fixed-seed
  sequence.
- Sound: a "Chimera" audio adapter with no host device. A port keeps the
  moment its queued sound runs out, an output waits until no more than one
  buffer is queued (the hardware double-buffers), and the samples are kept
  for the frontend to take a frame at a time (M4). (Found in M4: the adapter
  never set a port's buffer length, so until then an output neither waited
  nor kept anything. See the M4 entry.)
- The picture: no shader-compile notices (they depend on what is cached),
  no asynchronous compiling, no shader cache, no swap interval.
- Frame f ends 2 us after vblank f (the render thread presents 1 us after
  it), and the driver is the scheduler's thread 0.

Found on the way: Vita3K ignored sceDisplaySetFrameBuf(NULL), so the display
kept reading a frame buffer the app then freed (vitasdk's debug screen does,
at exit) and the render thread crashed. A NULL frame buffer now blanks the
display, as the hardware's does. An app that exits stops the machine where
it stands (`exited=` in run-native's last line).

### The machine's filesystem (2026-10-03, M2)

The sandbox has a flat list of mounted files and lets a guest create none,
and a host disk hands the machine the host's timestamps and directory order.
So everything Vita3K keeps lives in an in-memory tree under /chimera
(`waterbox/driver/memfs.cpp`), in BOTH flavours: the Vita's partitions,
config, cache, log. It sits under the C library - open, stat, opendir,
fopen and the rest are defined there and serve every /chimera path from the
tree, passing any other path to the host - because Vita3K reaches files
through boost::filesystem, file streams, stdio, miniz and spdlog, with no
one layer of its own. A file's time is the machine's calendar, a listing is
in name order, an inode is the order files were made in. The app and the
static assets are grafted in read-only.

- libstdc++'s file streams fopen a file and then read its descriptor, so a
  stream over the tree is a fopencookie stream whose fileno is the tree's
  descriptor; natively the overrides are exported (`native/memfs.list`) so
  the shared libstdc++ reaches them.
- Trap: a distribution's GCC fortifies by default, so Boost (built by its
  own b2) calls `__open_2` and `__read_chk`, not open and read; the native
  side defines those too.

### Both builds (2026-10-03, M2)

Release with `-O2 -g` in both (Tracy only switches on in Debug and
RelWithDebInfo builds), no LTO, and FFmpeg 7.1.2 built from source for both
by `build-deps.sh` - no assembly, no threads, only the decoders Vita3K opens
(H.264, AAC, MP3, MJPEG) - in place of upstream's prebuilt download. The
guest also gets OpenSSL 3.0.15 and Boost.Filesystem from that script. Patch
0003 gates curl, nfd and X11 off and takes `CHIMERA_FFMPEG_DIR`; the one
FFmpeg-internal header Vita3K uses (codec_internal.h) still comes from
upstream's include directory. The guest toolchain disables the host's
pkg-config (SDL found dbus and ibus through it). All of Vita3K compiles for
the guest.

### One core, two runners (2026-10-03, M2)

`waterbox/driver` is the core, the same objects in both flavours:
`vita3k_driver` (boot and the frame, moved out of run-native), `bridge_frame`
(the FrameHost), `wbx-entry` (the exports), the machine's filesystem and the
built-in assets. run-native calls the exports directly and run-wbx through
miniBox, both through `gate-harness.h`, so they print the same lines from the
same loop. The app comes in as the file `rom.name` names, the settings as the
JSON in `settings`: mounted files in the sandbox, files in the work directory
natively.

- GL goes through the GPU bridge in BOTH flavours (miniBox's generated
  wrappers; natively the host half's dispatcher in-process), so both issue
  the same GL stream. The frame host's get_proc_address is the bridge's
  lookup, and `gen-gl.sh` takes the install step's assignments to glad's
  pointers out: Vita3K's glad (1) and the host half's (2) define the same
  glad_gl* globals, so natively the host half is one relocatable object with
  only chimera_gl_host_* left global.
- Natively the GL context is a real EGL context held by one thread at a
  time: the frame host releases it in prepare_for_render_thread and the
  render thread binds it in make_current (SetGlThreadHooks). In the sandbox
  every guest thread is one host thread.
- Vita3K's static assets (data/, shaders-builtin/, 165 KB) are built into the
  core (`gen-assets.py`) and grafted into memfs.

### The sandbox, case by case (2026-10-03, M2)

Patch 0004 and the guest-only `guest-libc.cpp`:
- dynarmic's POSIX exception handler installs a signal stack (sigaltstack,
  which miniBox does not provide) for fastmem: both flavours build its
  generic handler instead, swapped into the target from Vita3K's CMake, and
  the page table does the guest's addressing in both (late_init).
- Vita3K's write tracking (add_protect) still faults: in the sandbox
  register_access_violation_handler only keeps the handler, and the
  GuestFaultHandler export (miniBox calls it on the faulting thread) runs it.
- The 4 GiB reservation's address hint (16 GiB) is outside miniBox's arena,
  which refuses it: no hint in the guest.
- The log is synchronous, with no duplicate filter: spdlog's async worker is
  a thread outside the machine's scheduler (in the sandbox it never ran) and
  the filter drops repeats by host seconds - both would make the machine's
  filesystem depend on the host.
- uname (Boost.Filesystem asks at start-up): a fixed answer.
- libstdc++'s file streams write with writev: memfs serves writev and readv.
- zlib for the guest from psvpfstools' copy: its zRIF code calls zlib
  without linking it (natively the system's libz fills in).
- Boost for the guest is built without statx, sendfile and copy_file_range
  (system calls memfs would never see).

### The gate (2026-10-03)

`waterbox/run-gate.sh`: every test app twice natively and once in the
sandbox, compared frame by frame (picture, machine time, each frame's sound
and whether it read input); ThreadTest's two state legs (M3) against the
native run; InputTest and AudioTest against oracles that predict what they
read and play, plain and under a load every frame, and the save data round
trip (M4); and five negative controls. InputTest (CC0) writes down what it
reads into ux0:data, which the save data export brings out; AudioTest (CC0)
plays a known tone on each of two ports. ThreadTest (`tests/apps/ThreadTest`, ours, CC0)
is the scheduler made visible: three workers take turns at a kernel mutex,
and the picture shows each one's share, the last 96 turns' owners, a square
on the process clock and a frame-counted background, drawn through GXM with
vita2d. vitasdk's packages (SDL2, vita2d, zlib, libpng) are a rolling
release, pinned here by SHA-256.

Trap: a dot in the work directory's name (`x.work`) makes one of Vita3K's
path checks throw (boost create_directories, "Invalid argument"); the gate
names them `<run>-work`.

### States: the GL rebuild, and the pictures in memory (2026-10-03, M3)

run-wbx seals the machine after Init and takes `--rerecord` (a state saved
and loaded before every frame, one process), `--save-state F` and `--state F`
(another process carries on). After every load it mints a new GL context id,
as Chimera's session does (`ce_gl_state_loaded`).

Patch 0005: the GL renderer compares the frame host's context id with the
one its objects were made in and, when it moved, rebuilds. First every GL
object it remembers is dropped - the program and shader caches, the texture
and surface caches, the screen and overlay renderers, each context's vertex
array and six ring buffers, each render target's attachments, and the frame
host's framebuffer - deleting only names this machine remembers, before a
single new name is made, so a delete never lands on a name a new object was
given (the RPCS3 core's #43 trap). Sync objects are forgotten, not deleted:
in another process a remembered GLsync is a pointer that driver never made.
Then everything is made again, in the order the machine's own allocator
decides. Contexts and render targets are found through live sets their
constructors and destructors keep.

- Where it asks: the render thread blocks only waiting for a command list,
  for a sync object, or for the next vblank, and those waits are where a
  state is saved - so a load wakes it inside its loop. It asks before every
  command list and before every present. The first version asked at the top
  of the loop: after a load in another process the thread first finished the
  present it was waiting to make, with the old context's names, and frame 61
  read back black.
- The pictures: Vita3K keeps what the GPU draws on the GPU (surface sync is
  off upstream), so after a load the surfaces were gone and the display,
  falling back to memory, showed memory the GPU never wrote. A double-
  buffered app draws in one frame and flips in the next, so a load before
  every frame froze ThreadTest's picture for good (101 of 120 frames wrong).
  With surface sync on, every scene the GPU finishes is written back to the
  machine's memory, as the Vita's GPU writes to its own: a state then holds
  every picture, the rebuilt renderer finds them there, and both state legs
  match native exactly. It costs nothing measurable on homebrew (ThreadTest
  120 frames in 3.5 s either way) and changes no picture of an unbroken run.
  The core turned it on for every game, and a hidden setting turned it off
  for the test script only. Since 2026-11-30 it is a setting the user has, still
  on unless turned off ("Surface Sync is a setting", at the end).
- What it does not cover: Vita3K's GL backend refuses surface sync at a
  non-integer resolution multiplier, and the core runs at 1x. Speed with
  surface sync on a real game is unmeasured (M6).

### The frame's input, sound and save data (2026-10-03, M4)

Patch 0006 and `waterbox/driver` (`set_input`, `savedata.cpp`).

- The controls: Up, Down, Left, Right, Cross, Circle, Square, Triangle, L,
  R, Start, Select, Front Touch and Rear Touch as buttons; both sticks
  (-128..127, up and right positive, as the PSP and 3DS cores have them),
  each touch panel's point (0..65535 across it), the accelerometer
  (thousandths of a g; lying face up reads -1000 on Z) and the gyroscope
  (tenths of a degree a second, to +-18000: Vita3K's limit is 5 revolutions
  a second) as axes. The core turns them into the Vita's units: sticks
  0..255 centred on 128 (Y down), the front panel 1920x1088 points, the rear
  1920 across and 108..889 down, L/R as L1/R1 to the 2/Ext2 reads.
- One place holds the frame's input (`chimera/input.h`). The pad reads it
  live; the touch panels and motion sensors are sampled as the frame
  STARTS, by the core, instead of at the vblank inside it - otherwise a
  frame's touches would reach the game a frame late. The system dialogs
  Vita3K draws itself (save data, messages) read the same pad and the front
  panel. No host keyboard, gamepad or sensor reaches the machine.
- Motion: Vita3K makes gyro readings up from the accelerometer until a
  device reports a non-zero gyro (for host devices that have none). The
  machine always has one: at rest it reads zero, so nothing is made up.
- InputWasRead: set by any read of the pad, a panel, the sensors or a
  dialog's input.
- Sound: every port is mixed into one 48 kHz stereo stream, each buffer
  placed at the machine time it plays. A port keeps an exact clock of the
  samples queued on it (a run starts again where a port that ran dry is fed),
  BGM and voice ports at other rates are resampled linearly, and the port's
  left and right volumes apply; Vita3K's global volume does not (the
  frontend owns the volume). All integer arithmetic, so both flavours agree
  to the sample. The core takes the mix up to each frame's end: 800 pairs.
- Save data lives where the Vita keeps it, in the machine's filesystem:
  ux0:user/<id>/savedata (the save data system's) and ux0:data (where
  homebrew keeps its). It goes out as savedata/<TITLE ID>/... and data/...
  (the frontend's Export Save Data) and comes back in under the same names,
  from a zip mounted as "savedata", unpacked before the app starts and so
  before the machine is sealed. A leading ux0:/ and user/<id>/ are taken
  off, and a bare <TITLE ID>/ folder is a title's save; anything else
  refuses the zip. The user the save belongs to is made first, as the
  launch would a moment later.
- Not covered: the PS TV's controls (L2/R2/L3/R3 and more pads), the PS
  button, a second finger on a panel, the microphone and the camera.

### The package (2026-10-03, M5)

- systemId PSV. The controls, sound and states as M3/M4 made them;
  `gpuStatesSurviveTheContext` (the fresh-process state leg proves it). Not
  `drawEveryFrame`: with surface sync the drawing is machine state, so turbo
  (`SetRenderingEnabled`) skips only the readback of each present and the
  GPU goes on drawing; the gate's turbo leg leaves the machine identical in
  every frame and the pictures outside the window.
- Settings: System Software (full / fonts / none), System Language (the
  Vita's twenty), Enter Button (cross / circle), Clock at Power-On, CPU
  Clock, NGS Audio (on / off). Language and enter button are the system parameters games read
  (sceAppUtilSystemParamGetInt); InputTest prints them, and a leg sees them
  arrive.
- Firmware: the system software (PSVUPDAT.PUP) and the font package
  (PSP2UPDAT.PUP), required as System Software says, installed with Vita3K's
  own install_pup into the machine's filesystem before the game, so before
  the seal. The two are easy to swap by name, so each must install its own
  partition (vs0, sa0) or the load says which it looks like.
- Slots: the game (.vpk, or a NoNpDRM .zip, which Vita3K decrypts with its
  zRIF) and the save data. The core reads the project's slot map, as
  touchHLE's does, and takes a slot's file under either spelling of its
  mount ("name" or "/name").
- Memory: no domain (the game allocates its own as it runs); one bus over
  the Vita's 4 GiB, a page at a time, with ReadBus for runs.
- Found on the way, all in the core's own filesystem or log: boost's
  remove_all opens a directory and hands the descriptor to fdopendir, which
  must keep it (it closed it); libstdc++'s copy_file copies through
  sendfile/copy_file_range and advises with posix_fadvise, which the sandbox
  does not have; the log carried the host's time natively; and the PFS
  decryption talks on stdout, which now goes to the log.

### miniBox: thread locals had no room (2026-10-03, M6)

Alien Shooter's start-up picture came out upside down in the sandbox and
upright natively: stb_image keeps its flip-on-load switch in thread locals,
and on the render thread a zeroed thread_local read garbage. The waterbox
musl starts with an empty auxiliary vector, so __init_tls never saw the
program's PT_TLS and reserved no room for thread locals: on a new thread
they lay on the top of its own stack, on the main thread on the static data
before musl's builtin TLS. Fixed in miniBox (a1c7a42, branch guest-tls-phdr,
local): its start-up hands musl the PT_TLS header, found through
__ehdr_start, and nothing else; a test in miniBox's threads suite, negative-
controlled. Every core that uses thread locals changes when rebuilt against
it.

### The machine has no network (2026-10-03, M6)

Patch 0008. Alien Breed died at boot asking the sandbox for a socket: Vita3K
reached the host's network from several places - every game socket was a
host socket, the connection state said "IP obtained", the interface list
was the host's (getifaddrs, over a netlink socket), the resolver asked the
host's name servers, HTTP opened host sockets, and the system's user name
was the host's name. Under CHIMERA: a game socket is made, as a Vita out of
range makes one, with nothing behind it (sends, receives and connects say
the network is down or unreachable); the state is disconnected and the
connection info "not connected"; the interfaces are the loopback alone; the
resolver times out; HTTP finds no name server; the MAC address is a fixed,
locally administered one; the user name is the machine's user.

### miniBox: the guest's fault handler ran on the host's %fs (2026-10-03, M6)

Vita3K's write tracking unprotects pages from GuestFaultHandler, which
miniBox calls on the faulting thread after putting the host's %fs back:
with thread locals real (above), Alien Breed's first watched write ran the
handler on the host's thread pointer and its mprotect was refused
("something outside a fault took it"). miniBox 4852e35 (same local branch)
runs the handler under the base the guest faulted on; a test in the threads
suite, negative-controlled.

### A system call costs machine time (2026-10-04, M6)

Patch 0009, `vsched_hle_call` (user-decided, 2026-10-04).

- What was slow: Alien Shooter ran at 3 frames a second, on llvmpipe and on
  the 1060 alike. One of its threads polls a system function in a loop,
  `while (flag) sceNpCheckCallback();` (ARM code at 0x81006cb4), waiting for
  a sign-in its callback never reports. Machine time moved only with the
  instructions the JIT ran, and an HLE call cost none, so one second of
  machine time took 48 million calls of about 27 instructions each: the CPU
  was 100% busy in that loop, at a microsecond or more of host time a call.
  Upstream never sees it: there the poller only keeps a host core busy.
- The rule: every HLE call (`call_import`) costs 1332 instructions, one
  microsecond at the machine's rate, about what a system call costs the
  console. It is charged as instructions, so it counts against the thread's
  slice too. Charged as time alone (tried), the poller kept 3.7 ms turns and
  starved the loading thread: the game stopped at its first picture.
- Measured on llvmpipe: the publishers' logos went from 3 to about 30 frames
  a second, and the main menu (frame 1290) runs at about 18. Five
  microseconds a call was faster again (85 and 50), but loading then took
  longer in machine time; the pictures come in the same order either way.
- What it costs: every call pays it, a lightweight mutex too, which the
  console takes in userland in tens of nanoseconds. Alien Shooter's boot
  makes about 90,000 of those a second, so 18% of its machine time goes to
  them. Exempting the userland fast paths is open.
- Found on the way, in the same patch: a thread handed the machine back to
  itself (no other thread could run) kept an empty slice, so it was stopped
  after every block to look for another thread - about seven times per HLE
  call, a quarter of the host's time. A thread handed the machine now gets a
  fresh slice, cut short at the next timed waiter's deadline; without the
  cut, a thread sleeping while another spins woke up to 53 us late.
- And a thread whose deadline passes runs next (the earliest deadline,
  then the longest wait), as a timer interrupt would have it, not when round
  robin reaches it. With wake-ups on time this mattered at once: a frame ends
  2 us after its vblank, and round robin let other threads, then the frame's
  end, run before the render thread woken at vblank, so about one in seven
  of ThreadTest's frames had no present of their own and repeated the last
  picture. The gate's turbo leg caught it: after a turbo window that frame
  shows the picture from before the window. Now every frame has its
  vblank's present (ThreadTest: one or two in each of 300 frames; the seven
  repeated pictures are frames where it did not flip).
- Gate: HleTest (CHMR00004, tests/apps) times 10000 calls with the
  machine's own clock: 10038 us, and 37 us with `--free-hle-calls` (the
  control); the two differ by exactly the 10000 calls and the closing clock
  read, a microsecond each. Its sleeper, 50 sleeps of 100 us while the main
  thread spins, ends each at most 2 us late (its own two calls), and the run
  gives way 234 times. Negative controls: the old slice gives way 306,817
  times; a fresh slice without the deadline cut wakes the sleeper 53 us late.
- A machine change: every game's timing moves, so a movie made on an earlier
  build does not replay on this one (a project pins its core).

### Internal Resolution (chimera#200, 2026-10-07)

A setting, `internal_resolution`: 1x, 2x, 3x, 4x. Vita3K's renderer has the
multiplier already (its OpenGL one takes whole numbers) and its surface sync
knows about it; what was missing was this side. The driver sets
`resolution_multiplier` and makes the frame's framebuffer N times 960x544,
the readback and `GetVideoWidth/Height` follow, and the declaration's
`video.width/height` are now the most the picture can be (3840x2176) with
the shape left at 960x544. Touch is in panel units and does not change.

What it does, measured:

- The picture is DRAWN bigger. ResTest (CHMR00005, tests/apps) is slopes -
  eight lines, a disc, a tilted triangle, four colours, no antialiasing -
  and a slope's steps are the grid's. At 2x, 3815 of the 2x2 blocks of the
  picture are more than one colour (finer steps), every other block is the
  1x picture's colour there, and no colour is new. `tests/check-resolution.py`
  holds a picture to that, and three stretched pictures fail it: the 1x one
  with pixels repeated (no finer steps - the control the script runs itself),
  a bilinear stretch (1187 new colours), another app's picture.
- The machine, on what is here, does not change: Alien Breed for 1500 frames
  and Alien Shooter for 300 give the same time, thread switches and sound at
  2x as at 1x. Both draw sprites; a picture made for 960x544 is only
  enlarged.
- It is still a setting of the MACHINE and not of the display (chimera's
  docs/graphics-settings.md, bin C). Surface sync writes what the GPU
  finishes back into the Vita's memory at the Vita's size, and at 2x that is
  every second pixel of the bigger picture, not what a 1x render leaves.
  Those bytes differ and a game that reads its picture back can tell. Not
  measured: the harness digests no memory. So it is chosen with the project.
- States hold the machine, and not the bigger picture. What a state has of
  a picture is what the machine has: the Vita's 960x544, written to its
  memory by surface sync. ThreadTest at 2x with a state saved and loaded
  before every frame is the native 2x run's machine in every frame (time,
  sound, input), and every picture it shows is 1920x1088 - but not the
  native run's picture: the frame after a load shows the buffer that was
  finished BEFORE it, rebuilt from memory and enlarged, where the unbroken
  run shows the drawn one. The first version of the gate's leg expected the
  pictures to match and failed; the leg now holds what is true. In use: a
  seek shows a soft picture for the frame after its load and drawn ones
  from then on, and a movie played from power-on is drawn throughout. The
  same cost Dolphin's Internal Resolution has, said in the setting's text.
  Native == sandbox at 2x in every frame.
- Cost: the GPU's, with the pixels.

### A game as a package (chimera#203, 2026-10-07)

The Game slot takes a `.pkg`, the form the PlayStation Store sends a game
in, and a new Licence slot (shown when the game is a `.pkg`) takes the
game's `work.bin` or `.rif`, or (chimera#267, 2026-10-14) a `.txt` holding
the licence as a zRIF, which is handed to `install_pkg` as it is. A file is
a package by its two headers, not its name. Vita3K's `install_pkg` wants the licence as a zRIF string and its
`find_pkg_zrif` looks for the `.rif` in the machine, at
`ux0:license/<TITLE ID>/<content id>.rif`; the driver puts the project's
file there, under the package's own content id whatever it was called, and
asks. Converting it prints the licence as text on stdout: that output is
thrown away, not logged.

Refused by name: a package with no licence; a licence that is not one; a
package that does not install (damaged, or another game's licence); a
package that is not a game (add-on content, a patch, a theme - these belong
to a game, and nothing here installs them yet).

Proof, and its limit. There is no bought package here. A NoNpDRM dump is
what a package unpacks to, still encrypted as the console keeps it, plus the
licence; `tests/make-pkg.py` puts a dump back into the container
`install_pkg` reads (outer headers, three info blocks, the item table, names
and data under AES-128-CTR with Vita3K's own key, read from its header) and
takes the licence out. Alien Shooter packed that way and given its licence
starts the machine the dump starts: every line of 300 frames, native and
sandbox. With Alien Breed's licence it installs nothing. What this does NOT
show is a package as Sony made it - the container here is ours, checked
only by Vita3K's reader. The reporter has real ones.

### Two waits that never ended (2026-10-08, chimera#201, chimera#205)

Two games stopped for good, each in a wait nothing could end (patch 0010).

Geometry Wars 3 (PCSB00625) hung at "creating save data". Vita3K's overlay
stops its input loop with `std::atomic::wait`; under our scheduler the
threads take turns, the waiter never gave its turn away, and the loop it
waited for never ran again. The wait is now a sleep on machine time until
the flag is set. Any host-level blocking wait in Vita3K is this bug again.

Fruit Ninja (PCSB00077) froze a few seconds into a round, and only with
sound - the reporter saw the same in Vita3K itself. The game releases a
rack from inside the sound system's own update; `sceNgsRackRelease` then
waits for the update to finish, on the thread that is running it. A release
with no callback, asked by the updating thread, is now queued like a
release with one, and done when the update ends. This one is upstream's,
not ours: the same patch would fix it there.

Gate legs: each game from a zip, to the place it used to stop and past it,
the same native and sandboxed in every digest line (3000 and 4200 frames).

### A rack released from its own update goes at once (2026-10-09, chimera#222)

The cure for Fruit Ninja above was wrong, and a movie of an arcade round
killed the core with it: a `free()` of a pointer that was two of the game's
own addresses, in the release at the end of the update.

A rack is an object IN the memory the game gave for it - Vita3K builds it
there, its list of voices and the voices too - and a game that has released a
rack has that memory back. Fruit Ninja frees the block before the callback
returns, and its allocator writes the free list's links through it. Put off
to the end of the update, the release read a rack the game had already
written over. One rack released in an update happened to survive; in the
reported movie three sounds end in one update near frame 575, freeing the
second and third blocks rewrote the first one's list of voices, and the
release freed that.

So the rack goes inside the call (patch 0010), and the update is told which
voices went with it: `VoiceScheduler::strike` empties their places in the
update's copy of the queue, and the update does not read a voice it was half
way through, take its lock, or deliver sound to it. The two modules that call
a game back from inside their decoding (Atrac9, Player) leave when the
callback released their rack, letting go of the voice's lock without taking
it - which is also how the update knows (patch 0011). A release with a
callback is still done when the update ends, as upstream has it: there the
game is waiting to be told. Like the wait it replaces this is upstream's
bug as much as ours - its synchronous release deadlocks where ours died.

Found by running the movie's touches on the native runner with the release
traced: three "release" lines in a row for three listed racks, then the first
pending one destroyed, then the trap. The harness counts frames from 1 and a
movie from 0, and one frame early the round does not have three sounds
ending together - the first attempt ran 4000 frames clean.

Gate legs: the movie's touches (tests/fruit-ninja-three-racks.txt) for 800
frames, the same native and sandboxed, the round still drawing at the end;
the published core dies on it between frames 500 and 600, at the address in
the report.

### NGS can be turned off (user-decided, 2026-10-09, chimera#222)

The reporter asked for Vita3K's "Enable NGS Support" as a setting, and the
owner said to add it as well as fixing the crash. `ngs` (on / off, on by
default) is `ngs_enable`: off, every NGS call answers at once having done
nothing, and a game that mixes with NGS has no sound. It is a setting of the
machine - what a game hears back from the library shapes its timing - so a
project carries it. The gate runs the same script with it off: the same
frames, one audio digest in the whole run, native and sandbox alike.

### The Vulkan renderer (user-decided, 2026-10-11, chimera#248)

The owner decided that every core whose emulator has a Vulkan renderer
offers it, beside what it already offers. Here that is a second value of the
Renderer setting, `vulkan-hw`; `opengl-hw` stayed the default until
2026-10-12, when the owner decided that a core whose emulator prefers Vulkan
defaults to it (Vita3K's own default is Vulkan). Chimera hands a
core that exports `SetVulkanBridge` miniBox's Vulkan bridge as well as the GL
one whenever the setting's value ends in `-hw`, and the core uses the one the
setting names.

Vita3K's Vulkan renderer was already compiled into the guest. Three things
kept it from running in a core.

**It expects a window** (patch 0012). There is no surface and no swapchain
through the bridge. The screen renderer draws into an image of its own,
copies it to a mapped buffer when the frame is presented, and hands the
bytes to the frame host (`FrameHost::present_pixels`), which is where the
frontend's picture comes from. The loader is whatever the frame host says it
is (`vulkan_get_instance_proc_addr`): the bridge's wrappers in the sandbox,
the same wrappers over the computer's own loader natively. FSR is off (it
needs the swapchain image as a storage image). `State::should_display` is
given a value: it had none, and the core's render loop reads it.

**It expects mapped memory to follow the GPU by itself.** Through the bridge
no memory type does: what is written through a mapping reaches the device
when it is flushed, and what the device wrote is seen after an invalidate.
`vkutil::Buffer::wrote()` and `will_read()` say so at each place the
renderer writes or reads a mapping. The mapped buffers also ask for cached
memory instead of the write-combined kind upstream prefers: a mapping is a
copy on the guest's side, read once when it is made and again at every
invalidate, and from write-combined memory that read took 25 ms a picture on
a GTX 1060 (ten frames a second on ThreadTest; with cached memory, 300 frames
in 3.7 s). Vita3K's memory mapping setting is "disabled": every method it
has imports the machine's memory into the GPU by address, which nothing in a
sandbox can offer.

**It keeps everything on the GPU, and a load takes the GPU away** (patch
0013). A loaded state is a new Vulkan device: the host destroyed the old one
with everything made on it.

- The rebuild. The renderer compares the bridge's context id with the one
  its objects were made in, where the GL renderer does (before every command
  list, before every present), and also after the wait for a sync object,
  which is in the middle of a command list, and before the loading picture a
  game with a background shows. When the id moved it tells the frame host
  (`vulkan_context_lost`), lets go of every object with its ordinary cleanup
  code, and then runs `create` and `late_init` again and makes each
  context's and render target's objects again. While it lets go, the driver's
  side stops calls crossing (`wbx-entry.cpp`: every command answers "done" at
  once), so the cleanup frees what each object kept on this side and nothing
  is asked of a device that is gone.
- Upstream's cleanup followed by its init was not a clean start in four
  places, each found by a crash or a wrong picture: the image a picture read
  from memory is copied into (made again only when its size changed, and a
  new image has no size of its own), the texture staging buffers (their
  size outlived them, so the next texture was copied to where the old
  buffer had been), the shared texture cache's two lookups (they kept
  pointers into queues that init makes again - a write through one landed on
  the allocator's own lock, and the machine stopped with every thread
  waiting), and the physical device (`create` asks "is there one yet").
- The pictures. Upstream's Vulkan renderer writes a finished scene to the
  machine's memory only with memory mapping. In a core every scene is waited
  for when it is submitted, its surface copied to a buffer of its own and
  written to memory (`chimera_scene_to_memory`) - the same bytes upstream's
  surface sync leaves there. So a state holds every picture, as it does with
  OpenGL.
- Because every scene is finished before the next is recorded, the six ring
  buffers hold one scene and not three frames: 62 MiB in all against
  upstream's 304. That matters because a mapping is guest memory: in every
  state, and read at every load. A scene that asked for more than a buffer
  holds would draw from data it had overwritten itself, so the most a scene
  asks for is measured and logged, and past the buffer's size it is an error
  in the log. The most seen: 766 KiB of vertices (Alien Breed's logos).

Measured on Mesa's lavapipe (Vulkan on the processor), 2026-10-11:

- The six apps that draw are the same native and sandboxed in every frame,
  and the machine (time, thread switches, sound) is the same as with OpenGL.
  The pictures match OpenGL's but for edges: ThreadTest exactly, ResTest in
  all but 296 of 522,240 pixels.
- ThreadTest with a state saved and loaded before every frame prints what
  one native run prints (100 rebuilds in 100 frames; 67 s, OpenGL 75 s);
  saved at frame 150 and carried on in another process likewise. Without the
  write to memory 9 of 10 pictures differ.
- Fruit Ninja, 3000 frames played from the gate's script: native equals
  sandbox, the machine equals the OpenGL run's, a state saved at frame 1500
  and loaded in a new process gives the same 150 lines to the end, and 900
  frames with a load before each give the same 90 lines as one run. A state
  is 673 MiB against 463 with OpenGL (below). Geometry Wars 3 (4200 frames)
  and Alien Breed (600) keep the same time, switches and sound as with
  OpenGL; their pictures were not compared.
- Internal Resolution works as with OpenGL: 2x and 4x are drawn finer, and
  after a load the next picture comes from memory at 1x.

Measured on a GeForce GTX 1060 (Windows, driver 581.42, Vulkan 1.4.312)
through chimera-run.exe, 2026-10-12:

- ResTest: Vulkan and OpenGL differ in 303 pixels, as on the processor.
- Fruit Ninja, 1500 frames on its menu: 17.2 s with Vulkan, 17.1 s with
  OpenGL; the pictures at frames 900 and 1450 are the same in every pixel.
  A state saved at frame 1000 and loaded in a new process shows, 450 frames
  on, the picture the unbroken run shows, byte for byte.
- ThreadTest with a state loaded before each of 300 frames: frames 100 and
  290 are the unbroken run's pictures. It took 178 s against OpenGL's 68 s:
  0.6 s a load. A third of that is the driver making a new device
  (185 ms each time) and a tenth is the bridge copying freshly mapped
  memory to the guest; both are the bridge's to improve (said to its
  author), not this core's.

What it does not cover:

- A load is slower with Vulkan than with OpenGL on a real card (above),
  and a state is bigger (Fruit Ninja at frame 1500: 673 MiB against 463).
  The allocator Vita3K uses maps memory a whole block at a time, and every
  mapped byte is a byte of the machine through the bridge, whether a buffer
  uses it or not. Smaller blocks would shrink both; not tried.
- Visibility tests. Without memory mapping Vita3K's GXM passes none on to
  the renderer, with either renderer; a game that culls by them draws
  everything.
- The two renderers do not round every edge alike, so a movie's pictures
  match only with the renderer it was made with. The machine is the same
  with both.
- No game was played to its end with Vulkan, and only Fruit Ninja was
  compared picture by picture.

## The system's dialogs under Vulkan (chimera issue 255, 2026-10-13)

Reported with Dead or Alive 5 Plus and WipEout 2048: under Vulkan the
system's message dialog ("This game saves data automatically...") was not
drawn, only the outline of its OK button over the game's picture. OpenGL
drew it, and so does Vita3K by itself.

The Vita draws these dialogs, not the game, and Vita3K draws them with an
overlay renderer of its own for each graphics API. A dialog fades in. The
OpenGL overlay times the fade by the machine's clock (patch 0002 put it
there); the Vulkan overlay still read the host's clock, which stands still
in the sandbox. So under Vulkan the fade never moved: the dialog stayed at
nothing, and its borders, which do not fade, were all that showed. Patch
0014 gives the Vulkan overlay the machine's clock.

**The test** is a program of our own, `tests/apps/DialogTest` (CC0): a plain
picture, and on its 30th frame a message dialog that nobody answers. The
test script runs it through Chimera's headless runner with every frame
drawn, under both renderers: frame 150 under Vulkan must show the dialog and
be OpenGL's picture. Run by hand on the package published before the fix,
the same steps fail (999.99 pixels in a thousand differ: OpenGL has dimmed
the picture and drawn the box, Vulkan has drawn outlines).

**Measured**: Mesa's software drivers and a GeForce GTX 1060 give the same
result - the whole dialog with its text, and 2,741 of 522,240 pixels (5.25 in
a thousand) apart from OpenGL's.

**What is left, and is Vita3K's own.** Those 2,741 pixels are a thin line
across the OK button with a small arrow shape at each end. Vita3K's Vulkan
shader smooths the edges of its rounded boxes by how fast the distance to
the edge changes from pixel to pixel (`fwidth`); along the middle of a box
that is exactly zero when the box sits symmetrically on the pixel grid, the
smoothing divides by it, and the border colour comes out. Its OpenGL shader
uses a fixed width and has no such line. Not changed here: it is upstream's
shader, shipped compiled, and the owner's rule is that upstream's faults
are not fixed at this stage.

**A thing to know when testing**: the fade moves when a frame is drawn. A
headless run that draws only the frames it takes pictures of shows a dialog
at the start of its fade, which is nothing. `--render-every-frame` draws them
all, as Chimera's window does.

## Rendering Accuracy (chimera issue 256, 2026-10-13)

A new setting, `rendering_accuracy`: `standard` (the default, as in Vita3K)
or `high`. It is Vita3K's "High Accuracy" option, which only its Vulkan
renderer reads: with it the renderer reads the framebuffer back inside a
shader the exact way (it needs the driver's fragment shader interlock) and
samples textures without the viewport shortcut. Slower, and some games'
pictures need it.

**Measured on a GeForce GTX 1060**, Vulkan, Geometry Wars 3 and Alien
Shooter, 1,500 frames each: both values run; the pictures at frame 1,400 are
the same pixel for pixel, so neither game needs it; with `high`, two rewinds
from frame 1,000 end on the same picture. That `high` takes another path on
the card is seen in the count of Vulkan calls (45,496 against 46,388 over 600
frames of Alien Shooter). A wrong value is refused with a message.

**Not proved**: the picture the request shows. Its game is not one we have,
so the difference between `standard` and `high` was not seen with our own
eyes in any game.

## Open questions

- SDL stays linked (threads in the kernel, pads, audio): M4 decides whether
  input and sound still need it.
- A game's speed with every guest thread on one host core, and with surface
  sync on, on a real GPU (M6).
- psvpfstools states no licence (Vita3K ships it in every release); it is
  what decrypts NoNpDRM dumps. Publishing the package is the owner's call.
- Publishing also needs miniBox's thread-local fix pushed, or the package CI
  builds has the bug.


## A run with a rewind against a straight run (2026-10-13)

Asked by the owner after the question found faults in two other cores. On
Windows on a GeForce GTX 1060 with Vulkan, the whole 4 GiB of the console's
address space was compared at the end of a run (`chimera-run --dump
Memory=<file>` writes a fingerprint of every 64 KiB of it), for a movie
played straight, straight again, with a savestate taken every 300 or 400
frames and none loaded, and with one rewind:

| game | frames | straight again | states taken | one rewind |
| --- | --- | --- | --- | --- |
| Alien Shooter | 1,500 | the same | the same | 8 of 65,536 fingerprints differ |
| Geometry Wars 3 | 2,400 | the same | the same | 2 of 65,536 differ |

The picture at the last frame is the same in every run.

What differs after a rewind was read byte by byte: 3,074 bytes in one game
and 397 in the other, every one of them inside an address of the emulator's
own. Vita3K keeps some of its own objects in the console's memory, and they
point at things the renderer makes; after a load the renderer is made again
and those things are at other addresses. A game does not read them. Nothing
of the machine itself differed, so nothing was changed.

So a comparison of this core's memory across a rewind must leave those
addresses out, or compare the picture and the sound instead. Not measured:
a game in play rather than its opening, and any other card.

## A refused application is refused with Vita3K's reason (chimera issue 267, 2026-10-13)

A copy of a game made with the tool Vitamin is one Vita3K does not install:
it looks for `sce_module/steroid.suprx` in the archive, writes "A Vitamin
dump was detected, aborting installation..." to its log, and installs
nothing. The core then said only "<file> installed no application", and the
log is not something a person is shown.

The core now adds the last error Vita3K wrote to its log, whatever it is,
and for this one a sentence saying what kind of copy is needed. The check in
the test script makes such a copy from the input test and reads the message.

Issue 267 itself (Dead or Alive 5 Plus: a smeared model at 1x, the Vulkan
device lost at 2x) is NOT reproduced: the only copy at hand is one of these.
Geometry Wars 3 and Alien Shooter at 2x with the Vulkan renderer run to the
end of their movies on a GeForce GTX 1060 (2,400 and 1,500 frames).

## The renderer gives way when a vblank is overdue (2026-10-14, chimera#267)

Dead or Alive 5 Plus stopped for good between frames 1,400 and 1,500 at the
end of its opening, on Windows and Linux alike, with one host thread busy.
Sampled: the renderer's loop (batch.cpp) waiting for the command queue
until just past the next vblank, finding nothing, seeing the vblank count
unchanged, and going round again. A processor thread had spent its slice
past the vblank and handed the machine to the renderer before the vblank
thread could run; the renderer's deadline was then already past, and a
wait whose deadline has passed returns at once without giving way
(vsched_wait_until), so the vblank thread never ran and the machine's clock
never moved. Patch 0015: when the vblank is due and has not come, the
renderer yields, and the thread whose time has come runs. Only a run that
would have stopped schedules differently.

Test (needs the game, so it is skipped without it): Dead or Alive 5 Plus
through Chimera's engine to frame 2,400 (`$content/doa5plus.zip`, the
NoNpDRM dump packed as a stored zip). Before the patch it stopped after
frame 1,400; with it, frame 2,400 shows the title screen and the game's
auto-save notice.

Also seen and not chased: the core's own runners (run-native, run-wbx)
never reach DOA5's first frame, where Chimera's engine does. The engine is
what a user runs.

## A surface's sync copies go with the surface (2026-10-14, chimera#267)

At Internal Resolution 2x with Vulkan, Dead or Alive 5 Plus lost the device
just after PRESS START (`vk::Queue::submit: ErrorDeviceLost`), on the
reporter's RTX 4060 Ti and on the GTX 1060. Under Khronos' validation
layers (lavapipe) the run showed 1,860 each of `vkCmdBlitImage` and
`vkCmdCopyImageToBuffer` writing past their image or buffer: a 960x544
region into a 720x408 image, then 960x544 out of it into a buffer made for
the smaller size. At 2x a surface written back to memory is first scaled
down into `blit_image`, then copied into `copy_buffer`, both made once at
the surface's size and kept. A surface's record is used again - for a
bigger surface at the same address, or taken from the least recently used
end for a new one - and those two stayed with it at the old size. Patch
0016: `destroy_surface` sends them to the destroy queue (freed once the GPU
is done) with the rest of the surface.

With the patch: no blit or copy past an end in the same validation run;
on the 1060 at 2x the game runs 7,000 frames into Story mode, the same
scenes as at 1x. The validation messages that remain (vertex reads past a
buffer's end, a view type, an image layout) appear before the patch too
and were not chased. The OpenGL renderer keeps no such copies.

Test (needs the game and the validation layers): the game at 2x with
Vulkan, Cross and Start pressed from frame 2,400, to frame 3,000; the
layers must find no blit or copy past an image or buffer.

## The GL names a state holds (chimera#367, 2026-10-24)

Built against miniBox 96762cf and later, whose generated GL wrappers keep
the highest name of each kind the driver has given the guest in the guest's
own memory, so every state holds it. After a load Chimera keeps every number
up to those marks from new objects, which covers a state taken by another
process too, such as a project opened again with its greenzone read back
from disk. Before, a rebuild deleting an object by its old number could
delete one it had just made (Dolphin's vertex arrays drew a grey screen
black). Nothing in this core's own code changed: its build generates the
wrappers from miniBox, so this note is the commit that rebuilds it. A test
runner's host half answers the new opcode with nothing (miniBox b7bc1a2).

## Vita3K moved to c7a3caf5 (user-decided, 2026-11-28, Chimera issue 662)

The core built Vita3K a366df6 (2026-10-02). A report of Gravity Rush drawing
wrongly could not be compared with standalone Vita3K of that version (no build
of it is kept), so the owner chose to move the core to current Vita3K first.
c7a3caf5 (2026-11-29) is 352 commits later. The 16 patches were rebased onto
it as commits and written back.

Upstream had rewritten what three of them hook into: the thread lifecycle and
the waits (a thread is now a reference, waits go through one condition
variable per thread), the timers (now one timer service thread) and the
vblank loop. Patch 0002 was ported onto the new code rather than merged:
upstream's new condition variables, threads, deadlines and timer clock are the
machine's (util/machine.h), and a delay's deadline too. New upstream code that
would have made a run depend on the host, each now held under CHIMERA:

- the vblank rate now follows the settings and the host screen's refresh
  rate: under Chimera it is the console's 60 Hz, each vblank at k/60 s of
  machine time as before (display.cpp);
- OpenGL surface readbacks became asynchronous, finishing when the card is
  done and only then signalling the GPU's notifications to the game: under
  Chimera each finishes as it is queued (patch 0005), so the machine's memory
  and the notifications are the same at every frame on every computer, and a
  state never misses a readback still pending;
- the new cheat engine peeks at the pad every vblank: the peek no longer marks
  the frame's input as read (patch 0006), or no frame would ever be a lag frame;
- the touch panel and the motion sensor are sampled in a new place in the
  vblank: under Chimera the core samples them as each frame starts, as before.

The rebuild after a state load covers upstream's new objects: the GL readback
buffers and downscale targets (patch 0005), and the Vulkan render target's
mask image and framebuffer (0013). Upstream's render target constructor now
doubles the depth buffer for 4x multisampling; that stays in the part made
once, so a rebuild does not double it again. Upstream's ring buffers now grow;
the core's smaller first sizes are kept.

Other changes the new version needed:

- cheat codes (upstream's new cheat engine, on by default) are turned off by
  the driver: they rewrite the game's memory from a file beside the emulator,
  so a movie would play differently wherever such a file is;
- Vulkan's visibility queries now live in pools made per scene and freed once
  the results are read: after a state load the core forgets the scene's
  queries, the pools and the reduction pipeline (made again when next
  needed), not each buffer's pool as before (0013); a ring buffer's destroy
  resets its new head, tail and base and frees the buffers a grow retired;
- `vector_utils.h` used `std::vector::append_range` and `assign_range`,
  which libstdc++ 14 does not have (GCC 15 does): written as `insert` and
  `assign` (0003). `std::ranges::to` is in libstdc++ 14, so GCC 14 stays
  the compiler;
- upstream dropped the CppCommon library: no longer linked; the new `cheat`
  library is;
- Boost now keeps its engine's `build.sh` without the executable bit:
  build-deps.sh sets it on its copy before bootstrapping;
- musl's `<limits.h>` defines `PAGE_SIZE`, and psvpfstools' new
  `PfsSaveData.cpp` names a constant so: that library's guest build reads
  `waterbox/guest/no-page-size.h` first, which drops the macro.
- upstream's zip install now clears a game's folder before unpacking it
  (`std::filesystem::remove_all`), and libstdc++ removes each file with
  `remove()`. musl's `remove()` makes the unlink system call itself instead
  of calling `unlink()`, so the sandbox refused it and every game died while
  starting: the machine's filesystem (driver/memfs.cpp) now has its own
  `remove()`;
- Vulkan's rings now remember each submission's fence until it signals
  (`pending_submissions`): a state loaded in another process kept fences of
  the old device, the bridge refused the wait and the device was lost (Fruit
  Ninja under Vulkan). The list is cleared with the rest of the context after
  a load (0013).

Two tests had to change with upstream, not with the port:

- Vita3K now makes a delay shorter than 200 us last 200 us, as the Vita does
  (upstream f0e72e3c). HleTest slept 100 us and so woke 102 us "late"; it
  sleeps 300 us now.
- The two tests that turn surface sync off (OpenGL, and Vulkan's write of
  every scene to memory) and expect a state load to lose a picture used
  ThreadTest. ThreadTest draws every frame anew, and Vita3K now shows each
  frame's picture in the frame it is drawn, so none of its pictures lives
  across a load: measured with a state saved at frame 150 and loaded in a new
  process, without surface sync the old core lost 1 of the next 10 pictures
  and the new one 0. A new test app, StillTest, draws one picture and only
  waits for vblanks after it. With a load before every frame its picture
  stays in 10 of 10 frames with surface sync and is lost in 10 of 10 without,
  on both renderers.

Left as they were, as in a366df6: the trophy notice's and the camera's SDL
clocks (no test reaches them).

Tested on jaffanator01 (GCC 14.2, llvmpipe and lavapipe, Chimera main of
2026-11-28) with the games and both firmware files in build/content: the
core's test script, 71 passed, 1 failed, 1 skipped. The failure is Dead or
Alive 5 Plus, whose 2.7 GB zip Vita3K reads as corrupted; the published core
of 2026-11-19 (the old Vita3K) fails the same way, so it is not from this
move and is followed apart. The skip is its 2x Vulkan run, which needs the
Vulkan validation layers. Without the games (as on CI): 60 passed, 0 failed,
9 skipped. Not tried: Gravity Rush, the game of the report.

## Surface Sync is a setting (user-decided, 2026-11-30, chimera#662)

Gravity Rush draws wrongly in the core (OpenGL flickers between colours,
Vulkan is too dark). The reporter's standalone Vita3K draws it right with
"Disable Surface Sync" set to Off. The owner decided to add Vita3K's
surface sync setting to the core. That is all that was decided: the default
below was not.

**What the core did.** It set `disable_surface_sync` to false for every game,
so surface sync was always on. Vita3K's default at c7a3caf5 is the opposite
(`disable-surface-sync` is true in config.h). But the reporter's standalone,
with the option set to Off, also had surface sync on. So the core already had
the value that draws the game right there, and surface sync being off cannot
be what is wrong in the core. The setting is not shown to fix the report.

**What else differs.** Under Vulkan, standalone Vita3K maps the game's memory
to the graphics card (`memory-mapping`, "double-buffer" by default), and its
surface sync works only with that. The core has no memory mapping: it writes
each finished scene back by code of its own (patch 0013). Read in the code,
not seen in a game, two things differ without the mapping:

- a game's visibility tests are off, whatever this setting says;
- a transfer (a copy the game asks the graphics chip for) reads the Vita's
  memory. Standalone can read the card's picture instead, when its surface
  sync is on. In the core the memory holds that picture only with `on`; with
  `off` the copy is of older bytes.

Whether the first one makes Gravity Rush dark was not tested. Neither explains
the flicker under OpenGL, which has no such mapping.

**The setting.** `surface_sync`, `on` (the default) or `off`, is the opposite
of Vita3K's option. Its effect:

- on, every scene is written to the Vita's memory, so a state holds the
  pictures;
- off, a picture drawn once and not drawn again is lost when a state is
  loaded, which includes rewinding, seeking and loading a branch. StillTest,
  with a load before every frame, loses it in 10 of 10 frames. The renderer
  is still rebuilt after a load, which is what
  `video.gpuStatesSurviveTheContext` declares.

**The default stays `on`**, although Vita3K's own is off. `off` would change
every existing project, none of which names the setting, and would lose
pictures on state loads. So a project that does not name the setting runs as
it did before.

The engine gives the core the package's default when a project does not name
the setting. The core's own runners name it only for `--no-surface-sync`, so
their other runs use the core's own value for "not named", which is also on.

**Measured** on jaffanator01 (llvmpipe and lavapipe, which draw on the
processor, not a real card), `on` against `off` in the sandbox, every frame:
Alien Shooter 600 frames, Alien Breed 1,500, Fruit Ninja 3,000 and Geometry
Wars 3 4,200. With each renderer the time, sound, input reads and pictures
are the same in every frame. Alien Shooter with a state saved and loaded
before every frame is also the same as a straight run, with `on` and with
`off`, on both renderers. These runs named the value each time. They were
made on 2026-11-30 with the build whose package is 942d59aa, from before the
default was settled; what a named value does has not changed since. The Vita's memory was not compared in the games;
in StillTest it differs, which is how the test below sees the setting.

**Tests.** Three, because "not named" is decided in two places:

- `check-declaration.py` checks that the declared default is on and that the
  core turns it on when it is not named. The script also gives it a package
  that declares `off`, then a core that takes "not named" as off, and expects
  a refusal of each.
- StillTest through `chimera-run` with `on`, `off` and nothing named compares
  the Vita's memory: `on` must differ from `off`, and nothing named must equal
  `on` and differ from `off`. Whole states are not compared, because a state
  also holds the settings' text. This sees the package's default only.
- StillTest with a load before every frame, not naming the setting, must keep
  its picture (OpenGL and Vulkan). This sees the core's own value.

Broken on purpose, one at a time, with the core or package built each time:

- the driver always leaves surface sync on: the `chimera-run` test fails
  ("the Vita's memory is the same with it on and off"), and so do both
  StillTest state tests, whose `off` run no longer loses the picture;
- the core takes "not named" as off: `check-declaration.py` fails, and both
  StillTest state tests lose the picture in 10 of 10 frames. The
  `chimera-run` test passes, because the engine names the setting;
- the package declares `off`: `check-declaration.py` and the `chimera-run`
  test fail. The state tests pass, because they do not use the package.

All of them pass on the right code, and every file under `waterbox` had its
sha1 from before the breaks when the last run started. An early version of
the `chimera-run` test asked for a state after frame 60 of a 60-frame run.
Frames are counted from 0, so none was written and the test failed.

The whole test script, builds included, with four games and both firmware
files: 74 passed, 0 failed, 2 skipped (both Dead or Alive 5 Plus, whose game
was not given). Chimera's package tests: 25 passed, 0 failed. Before that
they had refused the Norwegian text, which had an ending on the name Vita3K;
it was reworded. The guest was built with GCC 14.2, except for its FFmpeg,
OpenSSL and zlib, which were built against a miniBox toolchain folder made
with GCC 13.3. The `chimera-run` used (sha1 76731b83) is dated 2026-11-22.
Its checkout says a0b446f8, but 179 files there differ from that commit, so
which Chimera it is built from is not known.

**Not proved**: anything about Gravity Rush, which is not among the games we
have. Neither value was tried with it, nor on a real graphics card. Dead or
Alive 5 Plus was not run, and a state load was compared in no game but Alien
Shooter.

## A pad's stick pushed up is up on the Vita (2026-12-02, Chimera issue 720)

Gravity Rush walked backwards when the left stick of a gamepad was pushed up,
and forwards when it was pulled down. The right stick was reversed the same
way. The owner's decision was "Investigate and fix" (user-decided,
2026-12-02); how it is fixed was chosen in this round.

**Why.** Chimera hands a core a gamepad's sticks as SDL reads them: a y axis
is negative upwards. This core declares its sticks with up and right
positive (waterbox.config), and the driver turns that into the Vita's
units, where 0 is up (`stick(-axes[1])`). The default bindings multiplied
both sticks' up and down by 1, so a pad pushed up recorded about -128, which
the core takes, as declared, as down. The machine was right; the bindings
were wrong.

**The change.** Both sticks' y bindings multiply by -1. The machine is not
changed:

- a movie made before plays exactly as it did: the core reads the same
  value the same way;
- the value a movie records keeps its meaning: up is positive, as the
  declaration says. A pad pushed up now records +127, and the Vita reads 1
  (the declared range ends at 127, so full up reads 1, not 0; full down
  reads 255);
- an earlier movie made with a pad holds what the pad sent then, reversed:
  it still plays as recorded, since the game moved the way the values say;
- a person who changed a stick's y binding keeps their own (Chimera keeps a
  binding that differs from the package's), so it stays reversed until they
  press Flip Axis;
- a key bound to a stick's "positive" side now pushes it down, since
  Chimera applies the multiplier to keys too. No key is bound by default.

The other way - declaring the sticks with down positive, as SDL has them -
would have turned every stick in every existing movie upside down.

**The test.** `tests/pad-sticks.py` works out, as Chimera does
(gamepads.cpp, bindings.cpp `analogValue`), what the package's own default
bindings make of a pad's two sticks pushed all the way up, down, left and
right, 20 frames each. The movie of that goes through `chimera-run` with
the package to InputTest, which writes down what the Vita read. Every push
must reach the Vita the way the pad was pushed, and the movie must record
up as positive.

**Measured** on jaffanator01 (GCC 14.2; Mesa's llvmpipe and lavapipe, which
draw on the processor, not a real card), with the games and both firmware
files in build/content:

- The package of origin/main (2ae35ea), before the change: a pad pushed up
  on either stick recorded -128 and InputTest read 255, down. The new test
  fails on it. ctrl_sample, the Vita SDK's pad readout, shows
  "Stick:[128:255]" with the left stick pushed up.
- With the change: every push reads the way the pad was pushed. Up
  records +127 and reads 1, down -128 and 255, left -128 and 0, right +127
  and 255, on both sticks. ctrl_sample shows "Stick:[128:  1]".
- Broken on purpose: a copy of the package with the left stick's y binding
  put back to 1.0 fails the test, and so does one with the right stick's.
- The test script: 75 passed, 0 failed, 2 skipped (both Dead or Alive 5
  Plus, whose game was not given). Before the change it was 74 passed, 0
  failed, 2 skipped. Chimera's package tests: 25 passed, 0 failed.

**Not proved**: Gravity Rush itself, which is not among our games; a real
gamepad (the values a pad gives are worked out as Chimera's code does it,
not read from a pad); Windows.

## 2026-12-11: the picture is in no savestate (Chimera's turbo states check)

Chimera's Turbo seek runs frames without drawing them
(`SetRenderingEnabled(0)`, which here stops a present from being read
back) and stores states on the way, and TAStudio's state history check
compares those states, byte for byte, with states stored on the same frames
played normally. Chimera's check for this (`chimera-run
--check-turbo-states`) found, on the published package (nightly
2026-12-03) and threadtest at frames 100, 200 and 300 (OpenGL, llvmpipe):
the drawing switch and the count of pictures (in `g_frame`), and 6,279,338
bytes of heap besides what two drawn runs also differ in - the picture read
back, the rows it is read through, the copy handed out, and every later
allocation, moved because the first two were made at the first present.

The picture is only output: a present read back writes all of it again from
the GPU, and nothing reads it back. It is now one buffer no state holds
(`ECL_INVISIBLE`, room for 4x), read into and turned over in place, and
handed out as it is; the switch and the count are `ECL_INVISIBLE` too. Not
`alloc_invisible`: the guest's C library says each such allocation on
standard output, where the test runners write the lines the tests compare.

One more thing differed: a present that reads back leaves its calls' bytes
on the render thread's stack below where it stands (a pointer to the name
"glBindFramebuffer" was left there), and that stack is in the state. Every
present, read back or not, now ends by clearing 16 KiB below it.

A state at frame 100 of threadtest: 333,577,248 bytes before, 327,306,228
after. A process that loads a state now hands out its own last picture
until the next frame is drawn, not the state's: the test of a state carried
into another process compares the line after the load without its picture.

What is left when Chimera's check compares the two runs is not the
picture. Every state load moves the GPU bridge's context id, and the
renderer makes its GL objects again, so two runs that each start from a
loaded state differ in the id and in object names (about 120 bytes in 50
places), drawn or not. Measured with a copy of chimera-run that also
compares two drawn runs: with this change, nothing differs between a drawn
and an undrawn run that does not also differ between two drawn runs, at
frames 100, 200 and 300. So the check is not yet in the test script: it
would fail on every run until Chimera's check tells the bridge's own
differences apart (put to Chimera).

## 2026-12-12: the GPU context id is in no savestate, and the gate checks Turbo states with Vulkan

After every load Chimera gives a core that draws on the card a new context
(a GL context, or a Vulkan device), with a new id. Both renderers kept that
id in their state object (`chimera_context`, patches 0005 and 0013), on the
heap, so two loads of one state stored different bytes, and Chimera's turbo
states check, which compares states stored after two loads, could not pass.
Chimera's owner decided (2026-12-11) that every core that draws on the card
keeps the id out of its states. Patch 0017 moves each renderer's id to a
variable of its own in invisible memory (miniBox's `ECL_INVISIBLE`, the
`.ldata.invis` section). After a load it still holds the id from before the
load, which is never the new one, so the renderer is still made again.

Whether the renderer's objects were made at all stays in the state
(`chimera_made`): the id alone used to say it (0: not yet), but in a fresh
process that loads a state the invisible id may be 0 or that process's own,
and the objects the state names must be made again either way.

Measured with Chimera 99aae0d5 (whose bridge gives the same GL names and
Vulkan handles after every load of one state) on llvmpipe and lavapipe
(Mesa 25.2.8, software; no real card), threadtest,
`chimera-run --gpu --check-turbo-states 20,40` (its picture changes every
10 frames):

- Vulkan, the package from main: differs, 11 bytes in 2 places, on the heap
  (no symbol). With patch 0017: the same at both frames; 4 runs of 40
  frames in 16 to 17 seconds.
- OpenGL, the package from main: differs, 22 bytes in 11 places. With patch
  0017: 14 bytes in 10 places. Those are all names of GL fences (sync
  objects): the bridge names a fence by its slot and a generation the
  process counts, so the names differ after every load. A copy of
  chimera-run that also compares two drawn runs finds the same places
  between them, and nothing else. That is Chimera's to settle, not the
  core's. 4 runs of 40 frames take 70 seconds.

A state at frame 20 is 333,757,412 bytes with Vulkan and 327,212,004 with
OpenGL, before and after.

So the gate has a new leg: that check with the Vulkan renderer on
threadtest through chimera-run, at frames 20 and 40 (the earlier check, at
100, 200 and 300 frames, took 460 to 510 seconds). It adds about 25
seconds here, the project included. With main's package it fails.

The rewind against a straight run (Chimera's docs/porting-a-core.md),
threadtest, 120 frames, both renderers: the Vita's memory (a fingerprint
of every 64 KiB) and the picture after frame 120 are the same with a state
every 50 frames. With one rewind to frame 60, and from the state after
frame 60 loaded in a fresh process, the picture is the same and two 64 KiB
blocks of memory at 0x70000000 differ; they differ in exactly the same way
with the package from main, so that is not this change. It was not looked
into further.

## 2026-12-13: OpenGL fence names no longer differ; the ring buffers' addresses still do

Chimera 414da0c9 (miniBox 133ea2c6) gives a GL fence the same name after
every load of one state: the guest side of its GPU bridge now marks fences
like the other names it keeps. This core makes its GL bridge files when it
is built (`waterbox/gen-gl.sh`), so a rebuild takes that in, and nothing in
this repository changes for it.

Measured with that Chimera on llvmpipe and lavapipe (Mesa 25.2.8, software;
no real card), the package built from 87007e2, threadtest,
`chimera-run --gpu --check-turbo-states 20,40`:

- Vulkan: the same at both frames. 4 runs of 40 frames in 6.9 seconds
  (16 to 17 seconds on 2026-12-12).
- OpenGL: no fence name differs any more (14 bytes in 10 places on
  2026-12-12). The check passed in 2 runs of 7; the other 5 differed by 3
  bytes in 1 place, or 6 bytes in 2 places. 4 runs of 40 frames in 9.3
  seconds (70 seconds on 2026-12-12).

Those bytes are `base_` of the OpenGL renderer's ring buffers (`RingBuffer`
in `renderer/src/gl/ring_buffer.cpp`): the address at which the GL driver
mapped the buffer. The six ring buffers are mapped persistent and coherent
(`GL_MAP_PERSISTENT_BIT | GL_MAP_COHERENT_BIT`), and for such a map
Chimera's GPU bridge gives the core the driver's own pointer, not a copy in
the guest's memory. After a load the core makes every GL object again
(`chimera_rebuild`) and maps its ring buffers again; the driver sometimes
gives the same addresses and sometimes others. Shown three ways:

- With Chimera's map trace (`CHIMERA_GL_POOL_TRACE=1`), each of the six
  addresses the driver gave is in the state at frame 20 once.
- The states at frame 20 of two fresh processes differ in 20 bytes, all in
  those six pointers.
- From one state at frame 10, fresh processes that draw every frame and
  fresh processes that draw none store states at frame 40 that differ only
  in those six pointers, as two that both draw do.

The core does not use these addresses after a load (it maps the buffers
again), so they make no desync. The check can pass with OpenGL only when
the core maps its ring buffers in a way the bridge copies (not persistent,
or flushed explicitly; what that costs per draw was not measured), or
when Chimera's bridge stops handing out the driver's pointer. Which one is
for Chimera's owner to decide; the gate's turbo test stays on Vulkan.

The rewind against a straight run (as on 2026-12-12), threadtest, 120
frames, both renderers: with a state every 50 frames, memory and picture
after frame 120 are the same. After one rewind to frame 60, and from the
state after frame 60 loaded in a fresh process, the picture is the same and
the two 64 KiB blocks at 0x70000000 and 0x70010000 still differ. Not looked
into.

Tested: only the runs above. Only a comment in `waterbox/run-gate.sh`
changed, so the gate was not run.

## 2026-12-13: the ring buffers' mappings are in no savestate, and the gate checks Turbo states with OpenGL

The OpenGL renderer's six ring buffers (`RingBuffer`) keep the address at
which the GL driver mapped each one (`base_`, a persistent and coherent
map). Through Chimera's GPU bridge that is the driver's own pointer, a
different address in every process, so states held it and the turbo states
check with OpenGL passed only when the driver happened to give the same
addresses again (above).

Two ways out were weighed:

- Not mapping persistently. Vita3K has no such path: on Android it maps the
  same way (`GL_MAP_PERSISTENT_BIT | GL_MAP_COHERENT_BIT`), only the
  buffer's storage is made differently. Writing one would mean mapping and
  unmapping around every draw, a change to how the renderer works.
- Keeping the pointer out of states. Taken: patch 0018. `base_` is now a
  small class (`InvisiblePointer`, `ring_buffer.h`) that holds nothing
  itself: the pointer lives in a table in memory no state holds (miniBox's
  `ECL_INVISIBLE`), found by the member's address, which is a guest
  address and the same in every run of the same frames.

The table has 1024 slots, open addressing with linear probing. A slot is
freed when the ring buffer goes away, by moving back the entries after it
(backward shift), so a lookup never stops at a hole. After a load the
renderer makes every GL object again (`chimera_rebuild`); it now empties
the table first, BEFORE it drops the ring buffers, so dropping the loaded
state's buffers unmaps nothing of the old context and finds nothing another
object left at the same address. The buffers are made again and map their
storage again when they are next used. A full table stops the emulator with
an error that names it. After each rebuild a line on standard error says how
many mappings were forgotten, how many there are now and the most there have
been (`chimera: GL ring buffer mappings: ...`); it is put together in
invisible memory and written with `write`, because `printf` leaves its
digits on the stack, which a state holds.

Measured on jaffanator01 with Chimera 414da0c9, llvmpipe and lavapipe
(Mesa 25.2.8, no real card), threadtest, a movie of 60 frames with nothing
pressed, `chimera-run --gpu --check-turbo-states 20,40` with OpenGL, five
times each:

- package from main (6b0c491): the same in 1 run of 5; the others differ by
  3 bytes in 1 place or 6 bytes in 2 places. Two processes, every frame
  drawn: the states at frames 20 and 40 are 22 bytes apart.
- with patch 0018: the same in 5 runs of 5, 3 rebuilds in each (6 mappings
  forgotten, 0 right after, as the buffers map when next used; 6 at most).
  Two processes: 0 bytes apart at frames 20 and 40.
- Speed, three rounds each, alternating: 60 frames played drawn in 4.0 to
  4.1 s before and 4.2 s after (the process's start included); the check's
  4 runs of 40 frames in 9.3 to 9.4 s before and 9.2 to 9.4 s after.

A stress run, with a copy of `chimera-run` that keeps a state every 10
frames and then loads 400 of them at random, each followed by two frames
drawn, then the earliest and the movie to the end (threadtest, 120 frames):
401 rebuilds, 6 mappings forgotten in each, 6 at most, and the whole state
at frame 120 the same, to the byte, as that of a run that loads the earliest
state once. The process's peak memory is 5,736,112 KiB against 5,706,592 KiB
(the kept states, 327 MB each, are most of both). The Vita's memory at frame
120 against a straight run: the same but for the two 64 KiB blocks at
0x70000000 and 0x70010000 that any run with a load differs in (2026-12-12,
above; the package from main too).

The same with a game kept outside the repository (Alien Shooter, with
`PSP2UPDAT.PUP`, 600 frames with nothing pressed, a state every 40 frames,
400 loads): 401 rebuilds, 5 mappings forgotten in 344 of them and none in
the other 57, 5 at most; the whole state at frame 600 the same as the
one-load run's. Against a straight run nine 64 KiB
blocks of the Vita's memory differ (0x70000000 to 0x70070000, and
0x82130000), and the package from main differs in the same nine, so that is
not this change. With the package from main, 50 loads instead of one leave
the state 21 bytes apart in 5 places: the ring buffers' pointers.

The gate has a new leg: the same check with OpenGL, beside the Vulkan one.
It fails when no GL context was given, and when the renderer did not make
its objects again after each of the check's three loads (fewer than three
`chimera: GL ring buffer mappings` lines): it never started on the
context, or stopped. Broken on purpose (the table in memory states hold),
the check differed in 1 run of 3 and the leg failed naming the table:
`FAIL Turbo seek's states in chimera-run (OpenGL, exit 2): frame 20:
differs: 3 bytes of memory in 1 place 0x36f04893fa9, 3 bytes: (anonymous
namespace)::chimera_mappings + 0x1b09`. Like the package from main, a
broken core can pass it when the driver hands out the same addresses
again. With `CHIMERA_NO_GPU=1` the leg fails as `no GL context was given`.
The branch for a renderer that stopped was not seen to fail.

Tested (jaffanator01, GCC 14.2, Chimera 414da0c9, llvmpipe and lavapipe),
with the games and both system software files in the content folder: the
test script 76 passed, 0 failed, 2 skipped (both Dead or Alive 5 Plus, whose
game was not given), the new leg among the passed, and the legs that load a
state before every frame with OpenGL (100 rebuilds in 100 frames). That was
its second run, with `-n`: the first, which built everything (the package
the same, sha1 4c35138), failed 10 legs whose native and sandbox runs
differed only in the game's file name, because the content folder held
links and the native reference names the file a link points to; with
copies the same legs pass. Chimera's package tests: 0 failed. Not proved:
no real card, only llvmpipe; not Windows or macOS; a full table was never
made on purpose (it would need another build).

## 2026-12-13: after a load the Vita's memory is a straight run's again

After any state load, a rewind in the same process or a state carried into
a fresh one, the Vita's memory at the end of a run was not that of a run
with no load: two 64 KiB blocks, at 0x70000000 and 0x70010000, with
threadtest, and up to nine with Alien Shooter (the sections above). The
picture was the same. This is what they were.

First the frame count. chimera-run counts frames from 0, so `--save-state
59=<file>` keeps the state after 60 frames, and a fresh process that loads
it and plays `--frames 60` ends after frame 120, as the straight run does.
Played one frame too many, 43 to 45 blocks differ, the picture among them;
with the right count, only the two. A rewind in the process (`--rewind-loop
60,1`) has no count to get wrong and differs in the same two blocks.

What the blocks are. Vita3K puts an app's first uncached memory block at
0x70000000 (`USER_UNCACHED_BASE` in `SceSysmemForDriver.h`). Threadtest
draws with vita2d, which asks first for its GXM VDM ring buffer: 128 KiB
(`SCE_GXM_DEFAULT_VDM_RING_BUFFER_SIZE`), the two blocks. On a Vita, libgxm
writes the GPU's commands there. Vita3K's immediate context kept its own
commands there instead (`renderer::Command`, 56 bytes each, 2,340 of them in
128 KiB), and the first command of a scene (`SetContext`) holds two
pointers to copies of the scene's colour and depth surfaces, which
`sceGxmBeginScene` makes on the emulator's heap. Every byte that differed
was in those pointers:

- threadtest, 120 frames, a load at frame 60: 19 bytes with OpenGL and 24
  with Vulkan, in the `SetContext` commands of the last 4 frames, which the
  ring still holds (about 516 commands a frame).
- Alien Shooter (a game kept outside the repository), 600 frames with
  nothing pressed, a load at frame 300: 1,428 bytes in 295 commands of its
  ring, from 0x70000000 to 0x7007ffff (OpenGL). With a load at frame 40
  or 100, some are in commands of other kinds (`SetState`,
  `SyncSurfaceData`) that were written over an older `SetContext` and left
  its pointers in the bytes they do not use.

Why a load changes them. After a load the renderer makes every GL or
Vulkan object again (patches 0005 and 0013). That frees and allocates on
the heap the surface copies come from, so copies made after the load are at
other addresses than in a run with no load. The whole state shows it as
well: at frame 120 of threadtest (OpenGL), a state stored after a load
differs from a straight run's in 11.6 million bytes in about 25,000 places
and is 135,168 bytes bigger, while two straight runs store the same state,
and so do two fresh processes that load the same state. Nothing kept in
invisible memory takes part.

Can the game read them. The ring is memory the app gave libgxm for the
GPU. The app can read it, but has no reason to, and on a Vita it holds the
GPU's commands, nothing like these. In the machine only the renderer reads
the pointers, to draw the scene. So they cause no desync, but RAM Search,
RAM Watch, Lua and any comparison of the Vita's memory saw them. The
package from main (5c2ddc6) and the published one (nightly 2026-12-12,
87007e24) both show them: with OpenGL, 19 bytes in the same 4 commands of
threadtest.

Patch 0019 puts an immediate context's commands on the emulator's heap, as
Vita3K already does when the ring is full (`FLAG_FROM_HOST`). The emulator
then writes nothing into the ring buffer. A deferred context already kept
its commands on the heap.

Measured on jaffanator01 with Chimera 414da0c9, llvmpipe and lavapipe (Mesa
25.2.8, software; no real card):

- threadtest, 120 frames, a load at frame 60, in the same process and in a
  fresh one: the Vita's memory is the same as a straight run's with both
  renderers (2 blocks before). A state at frame 120 of a straight run is
  327,265,276 bytes with OpenGL (327,216,124 before): the commands are on
  the heap now.
- Alien Shooter, 600 frames, OpenGL: the same as a straight run after a
  load at frame 40, 200, 300 or 500, and in a fresh process from frame 300
  (before: 8, 8, 6, 3 and 6 blocks); Vulkan: the same after a load at
  frame 300 and in a fresh process from it (not run before the change).
- After a load at frame 100, one block of Alien Shooter still differs, with
  both renderers: 0x82330000 (below).
- Speed, Alien Shooter, 600 frames with OpenGL, three rounds alternating,
  the process's start included: not drawn (as a Turbo seek plays them) 18.4
  to 19.1 s before and 19.0 to 19.1 s after, but for one run of 23.7 s on a
  machine other jobs were using; drawn, 19.8 to 20.1 s before and 19.9 to
  20.3 s after.

What still differs, not changed here:

- NGS, the Vita's sound library, keeps each voice in memory the app gave
  it, and a voice's `products` (four entries of 16 bytes) hold pointers to
  its sound buffers on the emulator's heap (`ngs/include/ngs/system.h`; set
  by the player, ATRAC9 and mixer modules at every update). A buffer made
  after a load is at another address. That is the block at 0x82330000:
  with the package from main and OpenGL, 16 bytes at 0x82332138, one
  pointer in all four entries, 0x36f07bcc2e0 in the straight run and
  0x36f06ba0bc0 after the load. As with GXM, the app has no reason to
  read it. Keeping it off the Vita's memory means moving `products` into a
  table on the heap, a change to Vita3K's NGS that no homebrew here can
  test (none of the test apps uses NGS).
- Other objects Vita3K builds in the app's memory hold heap pointers too:
  GXM programs, render targets and contexts, and a deferred context's
  command lists. One made after a load differs the same way. None did in
  these runs.
- A whole state stored after a load is not the one stored without (above).
  The difference is in the emulator's heap, not in the Vita's memory, and
  it comes from making the renderer again; a check that compares whole
  states (TAStudio's state history check) would see it. That is beyond
  this change and was not looked into for other cores.

The gate has a new leg, "a load against a straight run": threadtest played
for 60 frames straight, again with a rewind to frame 30 in the same
process, and from the state after frame 30 in a fresh process, with each
renderer. The Vita's memory after the last frame must be the same in all
three, and so must the last picture, which must not be frame 50's (the
renderer drew to the end). With OpenGL the renderer must also say that it
made its objects again after each of the two loads. With the package from
main it fails with both renderers: `FAIL a load against a straight run
(opengl): the Vita's memory differs after the load - rewound: 2 of 65536
blocks differ: 0x70000000 0x70010000; fresh process: 2 of 65536 blocks
differ: 0x70000000 0x70010000`, and the same with Vulkan. It takes about 85
seconds.

Tested on jaffanator01 (GCC 14.2, Chimera 414da0c9, llvmpipe and
lavapipe), with Alien Shooter, Alien Breed, Fruit Ninja, Geometry Wars 3
and both system software files copied into the content folder: the test
script 79 passed, 0 failed, 2 skipped (both Dead or Alive 5 Plus, whose
game was not given), the new legs among the passed, in 2,188 seconds with
the build. Chimera's package tests: 28 passed, 0 failed. Not proved: a real
card (only llvmpipe and lavapipe), Windows or macOS, and anything about NGS
or objects made after a load beyond what is said above.

## 2026-12-13: a load of the earliest state leaves the Vita's memory a straight run's too

Patch 0019 (the section above) fixed one case of this. A load before the app
had made its GPU and sound objects showed more of the same: after the load
the Vita's memory was not that of a run with no load, while the picture was
the same. TAStudio puts frame 0 back very often, so this is the load that
matters most.

How it was counted. chimera-run counts frames from 0: `--save-state 0=<f>`
keeps the machine after one frame, and a fresh process that loads it and
plays `--frames 199` ends where a straight run of 200 does. A fresh process
does not wind the movie forward with the state, so the fresh-process runs
of Alien Shooter use a movie with nothing pressed (with the test's movie of
presses, 26 to 40 blocks differed with either package, which is the input,
not this). A rewind in the process (`--rewind-loop 0,1`) has no count to get
wrong.

What differed, with the package from main (930307c), on threadtest (200
frames, System Software `none`) and Alien Shooter (600 frames, `fonts`). The
bytes were counted in rewinds played with the test's movie of presses; the
blocks with nothing pressed are the same but where the table says:

| run | OpenGL | Vulkan |
|---|---|---|
| threadtest, rewind to frame 0 or 1 | 100 bytes: 2 at 0x80149000, 98 from 0x88000820 to 0x88000b0a | 106 bytes: 3 at 0x80149000, 103 from 0x88000408 to 0x88000b0a |
| threadtest, fresh process from frame 0 or 1, or a load at 60 | none | none |
| Alien Shooter, rewind to frame 0 | 7 blocks, 2,137 bytes | 4 blocks, 2,676 bytes |
| Alien Shooter, fresh process from frame 0 | 7 blocks | 7 blocks |
| Alien Shooter, rewind to frame 100 | 1 block, 12 bytes from 0x82332138 | 2 blocks, 20 bytes (nothing pressed: 1 block) |
| Alien Shooter, fresh process from frame 100 (nothing pressed) | 1 block | 1 block |
| Alien Shooter, a load at frame 300 | none | none |

Every differing word is an address on the emulator's heap (0x36f0...). The
objects, found from their layout:

- 0x80149000: threadtest's GXM render target (960 by 544, one scene). Its
  first field is the emulator's own render target, a `unique_ptr`.
- 0x88000820 to 0x88000b0a: threadtest's GXM shader patcher (two `std::map`
  caches of programs) and the vertex and fragment programs it made (two
  `std::vector`s and a `unique_ptr` each). vita2d gives libgxm this memory
  from the app's own heap. The word at 0x88000408, which differs with Vulkan
  only, was not traced to its field; it is the same after the change.
- Alien Shooter's 0x801e0000, 0x82010000 and 0x82030000: the same GXM
  objects. 0x82130000: its NGS system (a `std::deque` of pending operations
  and `std::vector`s). 0x82330000, 0x833d0000 and 0x833e0000: its NGS racks
  and voices (each voice's modules, patches, inputs, lock and products). The
  products at 0x82332138 are the case the section above left open: the
  pointers to the sound a voice's modules made in the last update.

These are C++ objects Vita3K builds inside memory the app gave it. The
emulator's heap is in every savestate, so an object made before the state was
saved holds the same addresses in both runs. One made after the load does
not: the heap after a load is laid out differently from a straight run's.
At frame 0 or 1 none of these objects exists yet, so every one is made after
the load; by frame 300 Alien Shooter has made them all, and only the voices'
products, written at every sound update, still showed at frame 100. A fresh
process from threadtest's frame 0 lays its heap out as the straight run did
and shows nothing; why an in-process rewind does not was not looked into.

Can the game read them. The app gave this memory to libgxm and libngs, which
on a Vita keep their own opaque data there; an app has no reason to read it,
and in the machine only the emulator does. So nothing desynced, but RAM
Search, RAM Watch, Lua and any comparison of the Vita's memory saw it.

Patch 0020 keeps those members off the Vita's memory. `chimera/off_guest.h`
holds `OffGuest<T>`: the T lives on the emulator's heap, in a table keyed by
the member's own address, which is an address in the Vita's memory and the
same in every run. The heap is in every savestate, so a load brings the table
back with the machine; nothing is in invisible memory. The member keeps the
size and alignment of what it replaces, so every structure keeps its layout
and every size the app is told stays the same; its bytes in the Vita's memory
are always zero. It reads like the T, so the emulator's code is unchanged but
for three lines. Held this way:

- GXM: a context's renderer context, its command list ranges and current
  command list; a render target's renderer object; a shader patcher's two
  program caches; a vertex program's streams, attributes and renderer
  program; a fragment program's renderer program.
- NGS: a system's racks and its scheduler's queue and pending operations; a
  rack's voices and modules; a voice's modules' data, patches, inputs, lock
  and products; the block list of the memory a system or rack hands out.

Measured on jaffanator01 with Chimera 414da0c9, miniBox d675069, GCC 14.2,
llvmpipe and lavapipe (Mesa, software; no real card):

- threadtest, 200 frames: no block differs after a rewind to frame 0, 1 or
  60, or in a fresh process from them, with either renderer.
- Alien Shooter, 600 frames, nothing pressed: no block differs after a
  rewind to frame 0, 100 or 300, or in a fresh process from them, with either
  renderer. With the test's movie of presses the rewinds are the same too.
- Speed, Alien Shooter, 600 frames with OpenGL, three rounds alternating,
  the process's start included, on a shared machine whose load average rose
  from about 36 to 127 during them: drawn, 18.0, 17.9 and 21.0 s before and 18.1,
  20.5 and 21.4 s after; a seek over the same frames (not drawn, storing
  states on the way), 37.8, 41.4 and 43.3 s before and 37.4, 42.9 and 49.6 s
  after. The first round, on the quietest machine, is the same within 0.4 s.
- The gate's leg "a load against a straight run" now also rewinds to frame
  0. With the package from main it fails with both renderers: `FAIL a load
  against a straight run (opengl): the Vita's memory differs after the load
  - rewound to 30: 0 of 65536 blocks differ; fresh process: 0 of 65536 blocks
  differ; rewound to 0: 2 of 65536 blocks differ: 0x80140000 0x88000000`, and
  the same with Vulkan. With the change it passes. The leg takes 94 seconds.
- The test script, with Alien Shooter, Alien Breed, Fruit Ninja, Geometry
  Wars 3 and both system software files copied into the content folder: 79
  passed, 0 failed, 2 skipped (both Dead or Alive 5 Plus, whose game was not
  given), in 2,162 seconds. The test count is the same as before: the leg
  checks one more load.
- Chimera's package tests: 28 passed, 0 failed.

Not proved: a real card (only llvmpipe and lavapipe), Windows or macOS, and
loads in games other than Alien Shooter (the other three ran only in the
test script's legs).

A state saved by an older package does not carry these members over: it
holds them in the Vita's memory, and this package looks for them in its
table, where it finds none and starts them empty (no renderer objects, no
cached programs, no voices' data). What a game does after such a load was
not tried. A project names the core version it was made with, and
chimera-run refuses a package of another version unless told to
(`--allow-core-mismatch`). Patch 0018 changed what a state holds in the same
way.

What still differs, not changed here:

- A deferred GXM context's command lists: `sceGxmEndCommandList` writes a
  pointer to the emulator's list into the app's `SceGxmCommandList`, and the
  list itself is built in the app's memory with pointers to commands on the
  emulator's heap. A list made after a load would differ. Whether any of the
  content here uses deferred contexts was not checked.
- A GXM context holds a reference to the emulator's GXM lock, an address on
  the heap made when the emulator starts, so the same in every run.
- A whole state stored after a load is still not the one stored without:
  the emulator's heap differs, because the renderer makes its objects again.
  TAStudio's State History Integrity Check sees that. It waits on a decision
  of the owner's and is not changed here.
