#!/bin/sh
# The gate: every test app twice through the native reference and once in
# the sandbox, frame by frame; states in the sandbox, against the native run;
# the frame's input, sound and save data against oracles that predict them
# independently; and the negative controls that prove the comparisons can
# fail.
#
#   run-gate.sh [-n]    -n: do not build (use build/native and build/testapps)
#
# A leg prints PASS, FAIL or SKIP and one line of evidence; the exit status
# is the number of failed legs. Games and firmware are nobody's to put in a
# repository: the legs that need them look in build/content (or
# VITA3K_CONTENT) and SKIP, saying what they lacked, when it is not there.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
run="$root/build/native/bin/vita3k-run-native"
wbx="$root/build/wbx/run-wbx"
core="$root/build/wbx/core.wbx"
apps="$root/build/testapps"
work="$root/build/gate"
# A game runs only in a project (Chimera, 2026-10-26): crun_game <package>
# <game> <movie> [chimera-run's options] makes one of the game and the movie,
# with any --settings and --firmware given, and runs it with the rest
# (each run under CRUN_TIMEOUT seconds when it is set).
crun_quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
crun_game() {
	cg_pkg="$1" cg_game="$2" cg_movie="$3" cg_made=""
	shift 3
	cg_n=$#
	while [ "$cg_n" -gt 0 ]; do
		case "$1" in
			--settings) cg_made="$cg_made --settings $(crun_quote "$2")"; shift 2; cg_n=$((cg_n - 2)); continue ;;
			--settings=*) cg_made="$cg_made --settings $(crun_quote "${1#--settings=}")"; shift; cg_n=$((cg_n - 1)); continue ;;
			--firmware) cg_made="$cg_made --firmware $(crun_quote "$2")"; set -- "$@" "$1" "$2"; shift 2; cg_n=$((cg_n - 2)); continue ;;
			--firmware=*) cg_made="$cg_made --firmware $(crun_quote "${1#--firmware=}")"; set -- "$@" "$1"; shift; cg_n=$((cg_n - 1)); continue ;;
		esac
		set -- "$@" "$1"; shift; cg_n=$((cg_n - 1))
	done
	cg_dir="$(mktemp -d "$work/project.XXXXXX")"
	eval "timeout \"\${CRUN_TIMEOUT:-0}\" \"\$engine\" --new-project \"\$cg_dir/game.chimeraProject\" \"\$cg_pkg\" \"\$cg_game\" \"\$cg_movie\" $cg_made" \
		> "$cg_dir/make.log" 2>&1 || { echo "chimera-run: no project made: $(tail -1 "$cg_dir/make.log")" >&2; return 2; }
	timeout "${CRUN_TIMEOUT:-0}" "$engine" --project "$cg_dir/game.chimeraProject" "$cg_pkg" --files "$(dirname "$cg_game")" "$@"
}
chimera_root="${CHIMERA_ROOT:-$HOME/chimera}"
engine="$chimera_root/build/meson-linux/chimera-run"
pkg="$root/build/package/vita3k.chimeraCore"
content="${VITA3K_CONTENT:-$root/build/content}"

# <what> <log> <command...>: a build step; on failure its log's end is said
step() {
	what="$1"; log="$2"; shift 2
	mkdir -p "$root/build"
	"$@" >"$log" 2>&1 && return 0
	echo "FAIL $what (${log#$root/})"
	tail -40 "$log" | sed 's/^/  | /'
	exit 1
}
if [ "${1:-}" != "-n" ]; then
	step "the test apps did not build" "$root/build/testapps-build.log" sh "$here/build-testapps.sh"
	step "the native reference did not build" "$root/build/native-build.log" sh "$here/build-native.sh"
	step "the guest did not build" "$root/build/guest-build.log" sh "$here/build-guest.sh"
	step "core.wbx did not link" "$root/build/core-link.log" sh "$here/build-core.sh"
	step "the package did not build" "$root/build/package.log" sh "$here/build-package.sh" -n -r "$chimera_root"
	echo "PASS the package builds: $(grep -o 'package sha1 [0-9a-f]*' "$root/build/package.log")"
fi
mkdir -p "$work"
unset DISPLAY

fails=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; fails=$((fails + 1)); }
skip() { echo "SKIP $*"; }

# <name> <vpk> <frames> [run-native options...]: the run's output in
# $work/<name>.out; a vpk is a test app's name, or a path from /
native() {
	name="$1"; vpk="$2"; frames="$3"; shift 3
	case "$vpk" in /*) ;; *) vpk="$apps/$vpk" ;; esac
	"$run" "$vpk" --work "$work/$name-work" --frames "$frames" --timeout 900 --digest-every 10 "$@" \
		>"$work/$name.out" 2>"$work/$name.err"
	echo $?
}

# the same, in the sandbox
sandboxed() {
	name="$1"; vpk="$2"; frames="$3"; shift 3
	case "$vpk" in /*) ;; *) vpk="$apps/$vpk" ;; esac
	"$wbx" "$core" "$vpk" --work "$work/$name-work" --frames "$frames" --timeout 900 --digest-every 10 "$@" \
		>"$work/$name.out" 2>"$work/$name.err"
	echo $?
}

pictures() { grep -o 'video=[0-9a-f]*' "$work/$1.out" | sort -u | wc -l; }

# <vpk> <frames> <what it shows> [options...]: two runs, the same in every frame
twice() {
	vpk="$1"; frames="$2"; what="$3"
	shift 3
	n="${vpk%.vpk}"
	ra=$(native "$n-a" "$vpk" "$frames" "$@")
	rb=$(native "$n-b" "$vpk" "$frames" "$@")
	if [ "$ra" != 0 ] || [ "$rb" != 0 ]; then
		fail "$n: a run failed (exit $ra, $rb; build/gate/$n-a.err)"
	elif ! cmp -s "$work/$n-a.out" "$work/$n-b.out"; then
		fail "$n: two runs differ - $(diff "$work/$n-a.out" "$work/$n-b.out" | sed -n 2p)"
	else
		pass "$n: two runs the same in every frame - $(pictures "$n-a") different pictures, $what; $(tail -1 "$work/$n-a.out" | grep -o 'exited=[0-9]* time_ns=[0-9]* switches=[0-9]*')"
	fi
	rw=$(sandboxed "$n-wbx" "$vpk" "$frames" "$@")
	if [ "$rw" != 0 ]; then
		fail "$n: the sandboxed run failed (exit $rw; build/gate/$n-wbx.err)"
	elif ! cmp -s "$work/$n-a.out" "$work/$n-wbx.out"; then
		fail "$n: native and sandbox differ - $(diff "$work/$n-a.out" "$work/$n-wbx.out" | sed -n 2p)"
	else
		pass "$n: native == sandbox in every frame"
	fi
}

twice hello_world.vpk 300 "its text, then it exits"
twice debugscreen.vpk 300 "the debug screen showcase"
twice ctrl_sample.vpk 300 "the pad readout"
twice touch_sample.vpk 300 "the touch readout"
twice rtc_sample.vpk 300 "the clock running in machine time"
twice audio_sample.vpk 300 "the tone, paced in machine time"
twice sdl2_redrectangle.vpk 300 "SDL2's GXM renderer, then it exits"
twice threadtest.vpk 300 "three threads' interleaving drawn through GXM"
script="$work/inputtest-script.txt"
python3 "$here/tests/input-oracle.py" gen "$script" 300
twice inputtest.vpk 300 "every control read once a frame (a black screen)" --input "$script"
twice audiotest.vpk 300 "two ports, two tones (a black screen)"
twice restest.vpk 120 "slopes through GXM: eight lines, a disc and a triangle"

# The frame's input: InputTest writes down everything it reads of the pad
# (both kinds of read), both touch panels and the motion sensors, once a
# frame, into ux0:data; it comes out through the save data export, and the
# oracle predicts every line from the script alone.
oracle="$here/tests/input-oracle.py"
rw=$(sandboxed inputtest-oracle inputtest.vpk 300 --input "$script" --savedata-out "$work/inputtest-oracle-sd")
rn=$(native inputtest-oracle-n inputtest.vpk 300 --input "$script" --savedata-out "$work/inputtest-oracle-n-sd")
verdict=$(python3 "$oracle" check "$script" "$work/inputtest-oracle-sd/data/inputtest/input.txt")
vr=$?
if [ "$rw" != 0 ] || [ "$rn" != 0 ]; then
	fail "inputtest with an export failed (exit $rw, $rn)"
elif [ "$vr" != 0 ]; then
	fail "inputtest did not read the input its script gives - $verdict"
elif ! diff -r "$work/inputtest-oracle-sd" "$work/inputtest-oracle-n-sd" >/dev/null; then
	fail "inputtest's save data export differs between native and sandbox"
else
	pass "inputtest read exactly the input predicted from its script: $verdict; the export is the same natively"
fi
# every digest line says whether the frame read input
if grep -q 'read=0' "$work/inputtest-a.out" || grep -q 'read=1' "$work/audiotest-a.out"; then
	fail "InputWasRead is wrong: inputtest reads every frame, audiotest none"
else
	pass "InputWasRead: inputtest read input in all $(grep -c 'read=1' "$work/inputtest-a.out") digest frames, audiotest in none"
fi

# The sound: AudioTest's two tones, measured.
r=$(sandboxed audiotest-sound audiotest.vpk 130 --audio-out "$work/audiotest.raw")
verdict=$(python3 "$here/tests/audio-oracle.py" "$work/audiotest.raw" 130)
vr=$?
if [ "$r" = 0 ] && [ "$vr" = 0 ]; then
	pass "audiotest's sound is the two tones it played, 800 pairs a frame: $verdict"
else
	fail "audiotest's sound is not what it played (exit $r): $verdict"
fi

# Save data back in: the export of the run above, zipped, starts another run,
# which finds its count and saves one more; a zip holding anything else is
# refused.
python3 -c "
import os, sys, zipfile
root, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, 'w') as z:
    for d, _, files in sorted(os.walk(root)):
        for f in sorted(files):
            p = os.path.join(d, f)
            z.write(p, os.path.relpath(p, root))
with zipfile.ZipFile(sys.argv[3], 'w') as z:
    z.writestr('readme.txt', 'not a save')
" "$work/inputtest-oracle-sd" "$work/inputtest-save.zip" "$work/not-a-save.zip"
rw=$(sandboxed inputtest-reload inputtest.vpk 40 --savedata-in "$work/inputtest-save.zip" --savedata-out "$work/inputtest-reload-sd")
rn=$(native inputtest-reload-n inputtest.vpk 40 --savedata-in "$work/inputtest-save.zip" --savedata-out "$work/inputtest-reload-n-sd")
log="$work/inputtest-reload-sd/data/inputtest/input.txt"
count=$(od -An -td4 "$work/inputtest-reload-sd/savedata/CHMR00002/count.bin" 2>/dev/null | tr -d ' ')
if [ "$rw" = 0 ] && [ "$rn" = 0 ] && [ "$(grep -m1 '^loaded' "$log")" = "loaded 1" ] && grep -qx "saved 2" "$log" && [ "$count" = 2 ] \
	&& diff -r "$work/inputtest-reload-sd" "$work/inputtest-reload-n-sd" >/dev/null; then
	pass "save data round trip: the export, zipped, starts a run that loads count 1 and saves 2 (native == sandbox)"
else
	fail "save data did not come back in (exit $rw, $rn; '$(grep -m1 '^loaded' "$log" 2>/dev/null)', count '$count')"
fi
r=$(sandboxed inputtest-refuse inputtest.vpk 5 --savedata-in "$work/not-a-save.zip")
if [ "$r" = 6 ] && grep -q "error.save_not_vita" "$work/inputtest-refuse.err"; then
	pass "a zip that is not a Vita save is refused: $(grep -o 'error.save_not_vita[^a-z]readme.txt' "$work/inputtest-refuse.err")"
else
	fail "a zip that is not a Vita save was taken (exit $r)"
fi

# An application Vita3K will not install is refused WITH Vita3K's reason: it
# writes that to its log and nowhere else, and "installed no application" on
# its own tells nobody what to do (chimera issue 267: a copy made with the
# tool Vitamin, which Vita3K has never run). The copy here is the input test
# with the one file Vita3K knows such a copy by.
python3 -c "
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as src, zipfile.ZipFile(sys.argv[2], 'w') as dst:
    for name in src.namelist():
        dst.writestr(name, src.read(name))
    dst.writestr('sce_module/steroid.suprx', 'not a module')
" "$apps/inputtest.vpk" "$work/vitamin.vpk"
r=$(sandboxed vitamin-refuse "$work/vitamin.vpk" 5)
if [ "$r" = 6 ] && grep -q "error.no_application_why.*A Vitamin dump was detected" "$work/vitamin-refuse.err" \
	&& grep -q "error.vitamin" "$work/vitamin-refuse.err"; then
	pass "an application Vita3K will not install is refused with Vita3K's own reason: $(grep -o 'A Vitamin dump[^.]*' "$work/vitamin-refuse.err" | head -1)"
else
	fail "a copy Vita3K refuses was not refused with its reason (exit $r) - $(tail -1 "$work/vitamin-refuse.err" | cut -c1-200)"
fi

# What a system call costs (2026-10-04): every HLE call is 1332 instructions,
# one microsecond, so a game polling one in a loop does not run it millions
# of times a second. HleTest times 10000 calls with the machine's own clock;
# the same run with calls free is the control, and the two differ by exactly
# the 10000 calls and the closing clock read, a microsecond each. Its second
# half: a thread sleeping 300 us (Vita3K, as the Vita, makes a shorter delay last
# 200 us: upstream f0e72e3c) while the main thread spins wakes on time
# (a fresh slice stops at the next deadline), and a thread running alone is
# not stopped after every block (the yield count).
hle_result() { tr '\n' ' ' <"$work/$1-sd/data/hletest/result.txt" 2>/dev/null; }
hle_field() { hle_result "$1" | tr ' ' '\n' | grep "^$2=" | cut -d= -f2; }
rw=$(sandboxed hletest hletest.vpk 120 --savedata-out "$work/hletest-sd")
rn=$(native hletest-n hletest.vpk 120 --savedata-out "$work/hletest-n-sd")
rf=$(sandboxed hletest-free hletest.vpk 120 --savedata-out "$work/hletest-free-sd" --free-hle-calls)
us=$(hle_field hletest us); free_us=$(hle_field hletest-free us); late=$(hle_field hletest max_late_us)
yields=$(grep -o 'yields=[0-9]*' "$work/hletest.err" | cut -d= -f2)
if [ "$rw" != 0 ] || [ "$rn" != 0 ] || [ "$rf" != 0 ] || [ -z "$us" ] || [ -z "$free_us" ]; then
	fail "hletest did not run (exit $rw, $rn, $rf; '$(hle_result hletest)')"
elif [ $((us - free_us)) != 10001 ]; then
	fail "an HLE call does not cost 1 us: 10000 calls took $us us, $free_us us free"
else
	pass "an HLE call costs the machine 1 us: 10000 calls took $us us, $free_us us when calls are free"
fi
if ! cmp -s "$work/hletest.out" "$work/hletest-n.out" || ! diff -r "$work/hletest-sd" "$work/hletest-n-sd" >/dev/null; then
	fail "hletest: native and sandbox differ"
elif [ -z "$late" ] || [ "$late" -gt 3 ]; then
	fail "a sleeping thread woke late while another spun: up to $late us after its 300 us"
elif [ -z "$yields" ] || [ "$yields" -gt 1000 ]; then
	fail "a thread running alone gave way $yields times in 120 frames (stopped after every block?)"
else
	pass "a 300 us sleep while another thread spins ends at most $late us late (its two calls), and the run gave way $yields times; native == sandbox"
fi

# States, on the app that draws through the GPU. A load puts the whole machine
# back, pictures included (surface sync writes them to its memory), and the
# renderer rebuilds every GL object in the context it finds after the load.
# Both legs must print what the native run printed, frame for frame.
grep '^frame' "$work/threadtest-a.out" | head -10 >"$work/threadtest-rerecord.want"
r=$(sandboxed threadtest-rerecord threadtest.vpk 100 --rerecord)
grep '^frame' "$work/threadtest-rerecord.out" >"$work/threadtest-rerecord.got"
if [ "$r" != 0 ]; then
	fail "threadtest with a state saved and loaded before every frame failed (exit $r; build/gate/threadtest-rerecord.err)"
elif ! cmp -s "$work/threadtest-rerecord.want" "$work/threadtest-rerecord.got"; then
	fail "threadtest, a state saved and loaded before every frame, differs from the native run - $(diff "$work/threadtest-rerecord.want" "$work/threadtest-rerecord.got" | sed -n 2p)"
else
	pass "threadtest with a state saved and loaded before every frame == the native run, $(grep -c 'rebuilding every GL object' "$work/threadtest-rerecord-work/vita3k.log") GL rebuilds in 100 frames"
fi
# The package declares what the core reads (controls in order, firmware ids,
# settings, language options, keybinds, slots) - and the check sees a swap.
if python3 "$here/tests/check-declaration.py" "$here" >"$work/declaration.txt"; then
	pass "$(tail -1 "$work/declaration.txt")"
else
	fail "the declaration and the core disagree - $(head -1 "$work/declaration.txt")"
fi
rm -rf "$work/decl-neg" && mkdir -p "$work/decl-neg/driver"
cp "$here/file_slots.json" "$here/default_keybinds.json" "$work/decl-neg/"
cp "$here/driver/vita3k_driver.h" "$here/driver/wbx-entry.cpp" "$work/decl-neg/driver/"
sed 's/"Cross",/"CROSS_",/; s/"Circle",/"Cross",/; s/"CROSS_",/"Circle",/' "$here/waterbox.config" >"$work/decl-neg/waterbox.config"
if ! python3 "$here/tests/check-declaration.py" "$work/decl-neg" >/dev/null; then
	pass "the declaration check sees Cross and Circle swapped"
else
	fail "the declaration check passes Cross and Circle swapped"
fi
# Surface Sync on when not named: a package that declares off is refused, and
# so is a core that takes "not named" as off.
cp "$here/driver/wbx-entry.cpp" "$work/decl-neg/driver/"
sed '/"name": "surface_sync"/,/"default"/ s/"default": "on"/"default": "off"/' "$here/waterbox.config" >"$work/decl-neg/waterbox.config"
python3 "$here/tests/check-declaration.py" "$work/decl-neg" >"$work/decl-neg-off.txt"; rd=$?
cp "$here/waterbox.config" "$work/decl-neg/"
sed 's/surface_sync = sync != "off"/surface_sync = sync == "on"/' "$here/driver/wbx-entry.cpp" >"$work/decl-neg/driver/wbx-entry.cpp"
python3 "$here/tests/check-declaration.py" "$work/decl-neg" >"$work/decl-neg-core.txt"; rc=$?
if [ "$rd" != 0 ] && grep -q "surface_sync: the declared default is off" "$work/decl-neg-off.txt" \
	&& [ "$rc" != 0 ] && grep -q "surface_sync: wbx-entry.cpp" "$work/decl-neg-core.txt"; then
	pass "the declaration check refuses Surface Sync off by default, in the package and in the core"
else
	fail "the declaration check passes Surface Sync off by default (exit $rd for the package, $rc for the core)"
fi

# Settings reach the machine: InputTest's first line is the language and
# enter button it was given (the Vita's own values).
r=$(sandboxed inputtest-ja inputtest.vpk 20 --language japanese --enter-button circle --savedata-out "$work/inputtest-ja-sd")
first=$(head -1 "$work/inputtest-ja-sd/data/inputtest/input.txt" 2>/dev/null)
default=$(head -1 "$work/inputtest-oracle-sd/data/inputtest/input.txt" 2>/dev/null)
if [ "$r" = 0 ] && [ "$first" = "system lang=0 enter=0" ] && [ "$default" = "system lang=1 enter=1" ]; then
	pass "settings reach the machine: Japanese and Circle read '$first', the defaults '$default'"
else
	fail "settings did not reach the machine (exit $r): '$first' and '$default'"
fi

# Turbo: rendering off for frames 100..199 leaves the machine exactly as it
# was - time, sound and input in every frame, the pictures outside the window.
r=$(sandboxed threadtest-turbo threadtest.vpk 300 --turbo 100:200)
sed 's/ video=[0-9a-f]*//' "$work/threadtest-a.out" >"$work/threadtest-machine.want"
sed 's/ video=[0-9a-f]*//' "$work/threadtest-turbo.out" >"$work/threadtest-machine.got"
outside=$(awk '/^frame/ && ($2 < 100 || $2 >= 200)' "$work/threadtest-a.out")
outside_turbo=$(awk '/^frame/ && ($2 < 100 || $2 >= 200)' "$work/threadtest-turbo.out")
if [ "$r" = 0 ] && cmp -s "$work/threadtest-machine.want" "$work/threadtest-machine.got" && [ "$outside" = "$outside_turbo" ]; then
	pass "turbo for frames 100..199: the machine the same in every frame, the pictures outside the window; $(diff "$work/threadtest-a.out" "$work/threadtest-turbo.out" | grep -c '^>') pictures in it stood still"
else
	fail "turbo changed the machine (exit $r) - $(diff "$work/threadtest-machine.want" "$work/threadtest-machine.got" | sed -n 2p)"
fi

# Internal Resolution (chimera#200): the GPU draws at N times the Vita's
# 960x544 and that picture is the one handed over. ResTest's is slopes, and a
# slope's steps are the grid's - so a picture DRAWN at 2x has finer steps than
# the 1x one, which the same picture stretched cannot have, whichever way it
# is stretched (tests/check-resolution.py, which runs that control on the 1x
# picture itself). Native and sandbox agree on it frame by frame; states hold
# through it; a value that is not one of the four is refused.
r1=$(native restest-1x restest.vpk 120 --screenshot 100="$work/restest-1x.tga")
r2=$(native restest-2x restest.vpk 120 --internal-resolution 2x --screenshot 100="$work/restest-2x.tga")
r4=$(native restest-4x restest.vpk 120 --internal-resolution 4x --screenshot 100="$work/restest-4x.tga")
rw=$(sandboxed restest-2x-wbx restest.vpk 120 --internal-resolution 2x)
verdict=$(python3 "$here/tests/check-resolution.py" "$work/restest-1x.tga" "$work/restest-2x.tga" 2 2>&1); v2=$?
verdict4=$(python3 "$here/tests/check-resolution.py" "$work/restest-1x.tga" "$work/restest-4x.tga" 4 2>&1); v4=$?
if [ "$r1" != 0 ] || [ "$r2" != 0 ] || [ "$r4" != 0 ] || [ "$rw" != 0 ]; then
	fail "Internal Resolution: a run failed (exit $r1, $r2, $r4, sandbox $rw; build/gate/restest-2x.err)"
elif [ "$v2" != 0 ] || [ "$v4" != 0 ]; then
	fail "Internal Resolution: $verdict; $verdict4"
elif ! tail -1 "$work/restest-2x.out" | grep -q ' 1920x1088$' || ! tail -1 "$work/restest-4x.out" | grep -q ' 3840x2176$'; then
	fail "Internal Resolution: the picture handed over is $(tail -1 "$work/restest-2x.out" | grep -o '[0-9]*x[0-9]*$') at 2x and $(tail -1 "$work/restest-4x.out" | grep -o '[0-9]*x[0-9]*$') at 4x"
elif ! cmp -s "$work/restest-2x.out" "$work/restest-2x-wbx.out"; then
	fail "Internal Resolution: native and sandbox differ at 2x - $(diff "$work/restest-2x.out" "$work/restest-2x-wbx.out" | sed -n 2p)"
else
	pass "Internal Resolution 2x is drawn, not stretched: $verdict; 4x: ${verdict4%%:*}; native == sandbox in every frame"
fi
# Through states, on the app whose picture moves. What a state holds of a
# picture is what the machine holds: the Vita's own 960x544, written to its
# memory by surface sync. So the MACHINE under a state saved and loaded before
# every frame is the native 2x run's, frame for frame - and the picture shown
# in the frame after a load may be that 960x544 one enlarged, where the run
# that never stopped shows the drawn one. Said in the setting's description;
# held here to what is true of it: the machine, and the picture's size.
rn=$(native threadtest-2x threadtest.vpk 100 --internal-resolution 2x)
r=$(sandboxed threadtest-2x-rerecord threadtest.vpk 100 --rerecord --internal-resolution 2x)
grep '^frame' "$work/threadtest-2x.out" | head -10 | sed 's/ video=[0-9a-f]*//' >"$work/threadtest-2x-rerecord.want"
grep '^frame' "$work/threadtest-2x-rerecord.out" | sed 's/ video=[0-9a-f]*//' >"$work/threadtest-2x-rerecord.got"
if [ "$rn" = 0 ] && [ "$r" = 0 ] && [ -s "$work/threadtest-2x-rerecord.want" ] && cmp -s "$work/threadtest-2x-rerecord.want" "$work/threadtest-2x-rerecord.got" \
	&& tail -1 "$work/threadtest-2x-rerecord.out" | grep -q ' 1920x1088$'; then
	pass "at 2x, threadtest with a state saved and loaded before every frame is the native 2x run's machine in every frame, its picture 1920x1088"
else
	fail "at 2x, threadtest under rerecord is not the native 2x run's machine (exit $rn, $r) - $(diff "$work/threadtest-2x-rerecord.want" "$work/threadtest-2x-rerecord.got" | sed -n 2p)"
fi
r=$(native restest-5x restest.vpk 5 --internal-resolution 5x)
if [ "$r" != 0 ] && grep -q "error.bad_resolution[^a-z]5x" "$work/restest-5x.err"; then
	pass "an internal resolution that is not one of the four is refused: $(grep -o 'error.bad_resolution[^a-z]5x' "$work/restest-5x.err")"
else
	fail "an internal resolution of 5x was not refused (exit $r)"
fi

# A package and its licence (chimera#203), the part that needs no game: a file
# that IS a package by its two headers, and nothing else. With no licence it
# is refused by name; with a licence slot holding something that is not one,
# that is what is said. (The install itself is the games' leg below.)
python3 - "$work/empty.pkg" "$work/not-a-licence.bin" <<'PKGSTUB'
import struct, sys
head = struct.pack(">IHHIIIIQQQ", 0x7F504B47, 0x8000, 2, 0x100, 0, 0x200, 0, 0x200, 0x200, 0)
head += b"UP0000-CHMR00009_00-0000000000000000".ljust(0x30, b"\0") + bytes(0x60)
ext = struct.pack(">IIIIIIQIIIIQQ", 0x7F657874, 1, 0x40, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0)
open(sys.argv[1], "wb").write((head + ext).ljust(0x200, b"\0"))
open(sys.argv[2], "wb").write(b"This is the wrong file: a licence is 512 bytes of the console's own.\n")
PKGSTUB
r=$(native pkg-nolicence "$work/empty.pkg" 5)
rj=$(native pkg-junklicence "$work/empty.pkg" 5 --licence "$work/not-a-licence.bin")
rjw=$(sandboxed pkg-junklicence-wbx "$work/empty.pkg" 5 --licence "$work/not-a-licence.bin")
if [ "$r" != 0 ] && grep -q "error.package_needs_licence" "$work/pkg-nolicence.err" \
	&& [ "$rj" != 0 ] && grep -q "error.not_[a-z_]*[^a-z]not-a-licence.bin" "$work/pkg-junklicence.err" \
	&& [ "$rjw" != 0 ] && grep -q "error.not_[a-z_]*[^a-z]not-a-licence.bin" "$work/pkg-junklicence-wbx.err"; then
	pass "a package with no licence is refused by name, and so is a licence that is not one (native and sandbox)"
else
	fail "a package without a usable licence was not refused cleanly (exit $r, $rj, sandbox $rjw) - $(tail -1 "$work/pkg-nolicence.err")"
fi

# The package through Chimera's own engine: InputTest driven by a movie of
# the oracle's script, its record out through the engine's save data export.
if [ -x "$engine" ] && [ -f "$pkg" ]; then
	python3 "$oracle" movie "$script" 300 "$work/engine.movie"
	rm -rf "$work/engine-sd"
	crun_game "$pkg" "$apps/inputtest.vpk" "$work/engine.movie" --gpu --settings '{"renderer":"opengl-hw"}' --export-savedata "$work/engine-sd" >"$work/engine.out" 2>&1
	r=$?
	verdict=$(python3 "$oracle" check "$script" "$work/engine-sd/data/inputtest/input.txt" 2>&1 | tail -1)
	if [ "$r" = 0 ] && grep -q '^frames=300' "$work/engine.out" && python3 "$oracle" check "$script" "$work/engine-sd/data/inputtest/input.txt" >/dev/null; then
		pass "the package in chimera-run: 300 frames of a movie, $verdict"
	else
		fail "the package in chimera-run (exit $r): $verdict; see build/gate/engine.out"
	fi
	# Without the GPU - what a frontend does for a core whose renderer is not
	# "-hw", and what crashed Chimera on Windows before the renderer setting
	# existed - the core refuses to start and says why, instead of calling GL
	# through nothing.
	crun_game "$pkg" "$apps/inputtest.vpk" "$work/engine.movie" --settings '{"renderer":"opengl-hw"}' >"$work/engine-nogpu.out" 2>&1
	r=$?
	if [ "$r" != 0 ] && grep -q "no GPU was handed over" "$work/engine-nogpu.out"; then
		pass "with no GPU the package refuses to start, and says so (chimera-run exit $r)"
	else
		fail "with no GPU the package did not refuse cleanly (exit $r) - $(tail -2 "$work/engine-nogpu.out" | head -1)"
	fi
	# A Turbo seek's states are those of frames drawn: Chimera's turbo states
	# check plays threadtest drawn and not drawn (as a Turbo seek runs it),
	# each from the same loaded state, and compares the states at frames 20
	# and 40 byte for byte (the picture changes every 10 frames). On the GPU
	# (lavapipe and llvmpipe on a runner): after every load Chimera gives the
	# renderer a new context, and the core keeps its id out of its states.
	# With the Vulkan renderer first, then with OpenGL, whose six ring buffers
	# keep the address at which the GL driver mapped each one out of states
	# (patch 0018; docs/PLAN.md, 2026-12-13).
	crun_game "$pkg" "$apps/threadtest.vpk" "$work/engine.movie" --gpu --settings '{"renderer":"vulkan-hw"}' \
		--check-turbo-states 20,40 >"$work/engine-turbo.out" 2>&1
	r=$?
	if [ "$r" = 0 ] && [ "$(grep -c ': the same' "$work/engine-turbo.out")" = 2 ]; then
		pass "Turbo seek's states in chimera-run (Vulkan): threadtest's states at frames 20 and 40 are the same bytes drawn and not drawn"
	else
		fail "Turbo seek's states in chimera-run (Vulkan, exit $r): $(grep -m1 ': differs' "$work/engine-turbo.out" | cut -c14-) $(grep -m1 '^turbo-states   ' "$work/engine-turbo.out" | cut -c16-120); see build/gate/engine-turbo.out"
	fi
	# The same with OpenGL. The check loads a state three times, and after
	# each load the GL renderer makes its objects again on the new context and
	# says so on standard error ("chimera: GL ring buffer mappings: ...",
	# patch 0018). Fewer than three such lines means the renderer never
	# started on a context Chimera gave it, or stopped during the check: that
	# fails, whatever the states say.
	crun_game "$pkg" "$apps/threadtest.vpk" "$work/engine.movie" --gpu --settings '{"renderer":"opengl-hw"}' \
		--check-turbo-states 20,40 >"$work/engine-turbo-gl.out" 2>&1
	r=$?
	gl_rebuilds=$(grep -ac 'chimera: GL ring buffer mappings: ' "$work/engine-turbo-gl.out")
	if ! grep -aq '^chimera gl: [0-9]' "$work/engine-turbo-gl.out"; then
		fail "Turbo seek's states in chimera-run (OpenGL, exit $r): no GL context was given: $(grep -a -m1 -E '^chimera gl: |no GPU' "$work/engine-turbo-gl.out" | cut -c1-120); see build/gate/engine-turbo-gl.out"
	elif [ "$gl_rebuilds" -lt 3 ]; then
		fail "Turbo seek's states in chimera-run (OpenGL, exit $r): the GL renderer made its objects again after $gl_rebuilds of the check's 3 loads: it never started on the context, or it stopped; see build/gate/engine-turbo-gl.out"
	elif [ "$r" = 0 ] && [ "$(grep -c ': the same' "$work/engine-turbo-gl.out")" = 2 ]; then
		pass "Turbo seek's states in chimera-run (OpenGL): threadtest's states at frames 20 and 40 are the same bytes drawn and not drawn"
	else
		fail "Turbo seek's states in chimera-run (OpenGL, exit $r): $(grep -m1 ': differs' "$work/engine-turbo-gl.out" | cut -c14-) $(grep -m1 '^turbo-states   ' "$work/engine-turbo-gl.out" | cut -c16-120); see build/gate/engine-turbo-gl.out"
	fi
	# A load against a straight run (Chimera's docs/porting-a-core.md): threadtest
	# played for 60 frames straight, again with one rewind to frame 30 in the
	# same process, from the state after frame 30 in a fresh process, and again
	# with one rewind to frame 0, the earliest state the state history keeps,
	# with each renderer. The Vita's memory after the last frame (a fingerprint
	# of every 64 KiB) must be the same in all four, and so must the last
	# picture, which must not be frame 50's (the renderer drew to the end).
	# Before patch 0019 the app's VDM ring buffer, the 128 KiB at 0x70000000,
	# differed after every load: the emulator kept its commands there, with
	# pointers to its own heap, which a load lays out differently. Before patch
	# 0020 the rewind to frame 0 differed at 0x80140000 and 0x88000000: the GXM
	# render target, shader patcher and programs the app makes after frame 0
	# are in its memory, and held pointers to the emulator's heap too
	# (docs/PLAN.md, 2026-12-13).
	for rw in opengl vulkan; do
		rws="{\"renderer\":\"$rw-hw\"}"
		rwo="$work/engine-load-$rw"
		rm -f "$rwo"-*.fp "$rwo"-*.tga "$rwo".state
		crun_game "$pkg" "$apps/threadtest.vpk" "$work/engine.movie" --gpu --settings "$rws" --frames 60 --save-state 29="$rwo.state" \
			--screenshot 49="$rwo-50.tga" --final-screenshot "$rwo-s.tga" --dump Memory="$rwo-s.fp" >"$rwo-s.out" 2>&1
		r1=$?
		crun_game "$pkg" "$apps/threadtest.vpk" "$work/engine.movie" --gpu --settings "$rws" --frames 60 --greenzone 32768 \
			--greenzone-period 10 --rewind-loop 30,1 --final-screenshot "$rwo-r.tga" --dump Memory="$rwo-r.fp" >"$rwo-r.out" 2>&1
		r2=$?
		crun_game "$pkg" "$apps/threadtest.vpk" "$work/engine.movie" --gpu --settings "$rws" --state "$rwo.state" --frames 30 \
			--final-screenshot "$rwo-f.tga" --dump Memory="$rwo-f.fp" >"$rwo-f.out" 2>&1
		r3=$?
		crun_game "$pkg" "$apps/threadtest.vpk" "$work/engine.movie" --gpu --settings "$rws" --frames 60 --greenzone 32768 \
			--greenzone-period 10 --rewind-loop 0,1 --final-screenshot "$rwo-0.tga" --dump Memory="$rwo-0.fp" >"$rwo-0.out" 2>&1
		r4=$?
		rebuilt="$(grep -ac 'chimera: GL ring buffer mappings: ' "$rwo-r.out") $(grep -ac 'chimera: GL ring buffer mappings: ' "$rwo-f.out") $(grep -ac 'chimera: GL ring buffer mappings: ' "$rwo-0.out")"
		if [ "$r1 $r2 $r3 $r4" != "0 0 0 0" ] || [ ! -s "$rwo-s.fp" ] || [ ! -s "$rwo-r.fp" ] || [ ! -s "$rwo-f.fp" ] || [ ! -s "$rwo-0.fp" ]; then
			fail "a load against a straight run ($rw): a run failed (exit $r1 $r2 $r3 $r4); see build/gate/engine-load-$rw-*.out"
		elif [ "$rw" = opengl ] && case " $rebuilt " in *" 0 "*) true ;; *) false ;; esac; then
			fail "a load against a straight run ($rw): the GL renderer did not make its objects again after a load (rewound to 30, fresh process, rewound to 0: $rebuilt times); see build/gate/engine-load-$rw-*.out"
		elif ! cmp -s "$rwo-s.fp" "$rwo-r.fp" || ! cmp -s "$rwo-s.fp" "$rwo-f.fp" || ! cmp -s "$rwo-s.fp" "$rwo-0.fp"; then
			fail "a load against a straight run ($rw): the Vita's memory differs after the load - rewound to 30: $(python3 "$here/tests/memory-blocks.py" "$rwo-s.fp" "$rwo-r.fp"); fresh process: $(python3 "$here/tests/memory-blocks.py" "$rwo-s.fp" "$rwo-f.fp"); rewound to 0: $(python3 "$here/tests/memory-blocks.py" "$rwo-s.fp" "$rwo-0.fp")"
		elif ! cmp -s "$rwo-s.tga" "$rwo-r.tga" || ! cmp -s "$rwo-s.tga" "$rwo-f.tga" || ! cmp -s "$rwo-s.tga" "$rwo-0.tga" || cmp -s "$rwo-s.tga" "$rwo-50.tga"; then
			fail "a load against a straight run ($rw): the last picture is not the straight run's, or is frame 50's; see build/gate/engine-load-$rw-*.tga"
		else
			pass "a load against a straight run ($rw): threadtest's memory and last picture after 60 frames are the same with a rewind to frame 30, in a fresh process from it, and with a rewind to frame 0"
		fi
	done
	# Internal Resolution through the engine: the setting as a project gives
	# it, the picture as the frontend takes it - bigger than the screen, which
	# the declaration has to leave room for (video.width and height are 4x).
	crun_game "$pkg" "$apps/restest.vpk" "$work/engine.movie" --gpu --settings '{"renderer":"opengl-hw","internal_resolution":"2x"}' \
		--screenshot 100="$work/engine-2x.tga" >"$work/engine-2x.out" 2>&1
	r=$?
	verdict=$(python3 "$here/tests/check-resolution.py" "$work/restest-1x.tga" "$work/engine-2x.tga" 2 2>&1); vr=$?
	if [ "$r" = 0 ] && [ "$vr" = 0 ]; then
		pass "Internal Resolution 2x in chimera-run: the frontend is handed the drawn picture - ${verdict%%:*}"
	else
		fail "Internal Resolution 2x in chimera-run (exit $r): $verdict; see build/gate/engine-2x.out"
	fi
	# The Surface Sync setting through the engine (chimera#662): on, StillTest's
	# picture is written into the Vita's memory, so that memory after 60 frames
	# is not what it is with the setting off; and a project that does not name
	# the setting gets on, the package's default (the engine fills it in, so
	# the core's own value for that is StillTest's test below). The Vita's own memory is
	# compared (a fingerprint of every 64 KiB), not a whole state: a state also
	# holds the settings' text, and differs even when nothing reads it.
	for v in on off default; do
		case "$v" in default) s='{"renderer":"opengl-hw"}' ;; *) s="{\"renderer\":\"opengl-hw\",\"surface_sync\":\"$v\"}" ;; esac
		rm -f "$work/sync-$v.mem"
		crun_game "$pkg" "$apps/stilltest.vpk" "$work/engine.movie" --gpu --settings "$s" --frames 60 \
			--dump Memory="$work/sync-$v.mem" >"$work/engine-sync-$v.out" 2>&1
		echo $? >"$work/engine-sync-$v.rc"
	done
	rcs="$(cat "$work/engine-sync-on.rc") $(cat "$work/engine-sync-off.rc") $(cat "$work/engine-sync-default.rc")"
	if [ "$rcs" != "0 0 0" ] || [ ! -s "$work/sync-on.mem" ] || [ ! -s "$work/sync-off.mem" ] || [ ! -s "$work/sync-default.mem" ]; then
		fail "Surface Sync in chimera-run: a run failed or gave no memory (exit $rcs); see build/gate/engine-sync-*.out"
	elif cmp -s "$work/sync-on.mem" "$work/sync-off.mem"; then
		fail "Surface Sync in chimera-run: the Vita's memory is the same with it on and off - the setting does not reach the machine"
	elif ! cmp -s "$work/sync-on.mem" "$work/sync-default.mem" || cmp -s "$work/sync-off.mem" "$work/sync-default.mem"; then
		fail "Surface Sync in chimera-run: a project that does not name it does not leave the memory that on leaves - $(cmp "$work/sync-on.mem" "$work/sync-default.mem" | head -1)"
	else
		pass "Surface Sync in chimera-run: StillTest's picture is in the Vita's memory with it on and not with it off ($(cmp -l "$work/sync-on.mem" "$work/sync-off.mem" | wc -l) bytes of the fingerprints differ), and a project that does not name it gets on"
	fi
	# A gamepad's sticks with the package's own bindings (chimera#720): each
	# stick pushed up, down, left and right in turn, made into the core's axes
	# the way Chimera does it with a pad (tests/pad-sticks.py), recorded as a
	# movie and played to InputTest, which writes down what the Vita reads.
	# Each push must reach the Vita the way the pad was pushed, and the movie
	# must hold up as positive, as every movie made before holds it.
	sticks="$work/sticks-script.txt"
	sframes=$(python3 "$here/tests/pad-sticks.py" gen "$pkg" "$sticks")
	python3 "$oracle" movie "$sticks" "$sframes" "$work/sticks.movie"
	rm -rf "$work/sticks-sd"
	crun_game "$pkg" "$apps/inputtest.vpk" "$work/sticks.movie" --gpu --settings '{"renderer":"opengl-hw"}' \
		--export-savedata "$work/sticks-sd" >"$work/engine-sticks.out" 2>&1
	r=$?
	verdict=$(python3 "$here/tests/pad-sticks.py" check "$sticks" "$work/sticks-sd/data/inputtest/input.txt" 2>&1 | tail -1)
	if [ "$r" = 0 ] && python3 "$here/tests/pad-sticks.py" check "$sticks" "$work/sticks-sd/data/inputtest/input.txt" >/dev/null 2>&1; then
		pass "a gamepad's sticks with the package's bindings in chimera-run: $verdict"
	else
		fail "a gamepad's sticks with the package's bindings in chimera-run (exit $r): $verdict; see build/gate/engine-sticks.out"
	fi
else
	skip "the package in chimera-run: no $engine or package"
fi

# Games, where they are: the firmware installed into the machine before the
# game, the game the same native and sandboxed. Alien Shooter is Playable on
# Vita3K's list, and runs with the font package alone.
game="$content/alien-shooter.zip"
fonts="$content/PSP2UPDAT.PUP"
if [ -f "$game" ] && [ -f "$fonts" ]; then
	(native alien-shooter-n "$game" 300 --firmware PSP2UPDAT.PUP="$fonts" >"$work/alien-shooter-n.rc") &
	rw=$(sandboxed alien-shooter-w "$game" 300 --firmware PSP2UPDAT.PUP="$fonts")
	wait
	rn=$(cat "$work/alien-shooter-n.rc")
	pics=$(grep -o 'video=[0-9a-f]*' "$work/alien-shooter-w.out" | sort -u | wc -l)
	if [ "$rn" = 0 ] && [ "$rw" = 0 ] && cmp -s "$work/alien-shooter-n.out" "$work/alien-shooter-w.out" && [ "$pics" -ge 3 ]; then
		pass "Alien Shooter: native == sandbox in all 300 frames, $pics pictures; $(tail -1 "$work/alien-shooter-w.out" | grep -o 'switches=[0-9]*')"
	else
		fail "Alien Shooter: native and sandbox differ, or it drew $pics pictures (exit $rn, $rw) - $(diff "$work/alien-shooter-n.out" "$work/alien-shooter-w.out" | sed -n 2p)"
	fi
	r=$(sandboxed swapped-pup "$game" 2 --firmware PSVUPDAT.PUP="$fonts")
	if [ "$r" = 6 ] && grep -q "error.not_system_software" "$work/swapped-pup.err"; then
		pass "the font package handed over as the system software is refused: $(grep -o 'installed nothing in vs0[^(]*' "$work/swapped-pup.err")"
	else
		fail "the font package handed over as the system software was taken (exit $r)"
	fi
else
	skip "Alien Shooter: no $game and $fonts"
fi

# Two games that stopped, each on a wait that could not end (chimera issues
# #201 and #205), driven by the input scripts in tests/. They need the games:
# build/content/fruit-ninja.zip and geometry-wars-3.zip, and both .PUP files.
sysw_two="$content/PSVUPDAT.PUP"
both_pups="--firmware PSP2UPDAT.PUP=$fonts --firmware PSVUPDAT.PUP=$sysw_two"
# <name> <first frame>: how many different pictures the run drew from there on
pictures_from() {
	awk -v from="$2" '$1 == "frame" && $2 + 0 >= from { for (i = 3; i <= NF; i++) if ($i ~ /^video=/) print $i }' "$work/$1.out" | sort -u | wc -l
}
game="$content/fruit-ninja.zip"
if [ -f "$game" ] && [ -f "$fonts" ] && [ -f "$sysw_two" ]; then
	# A voice's callback - the end of a stream - releases its rack, and Vita3K
	# waited there for the sound update to finish: the update that was making
	# that very call. The round began with "SAVING..." and stayed on it, one
	# picture for ever, in Vita3K itself as here.
	(native fruit-n "$game" 3000 $both_pups --input "$here/tests/fruit-ninja-arcade.txt" >"$work/fruit-n.rc") &
	rw=$(sandboxed fruit-w "$game" 3000 $both_pups --input "$here/tests/fruit-ninja-arcade.txt")
	wait
	rn=$(cat "$work/fruit-n.rc")
	moving=$(pictures_from fruit-w 2500)
	if [ "$rn" != 0 ] || [ "$rw" != 0 ] || ! cmp -s "$work/fruit-n.out" "$work/fruit-w.out"; then
		fail "Fruit Ninja: native and sandbox differ (exit $rn, $rw) - $(diff "$work/fruit-n.out" "$work/fruit-w.out" | sed -n 2p | cut -c1-100)"
	elif [ "$moving" -lt 10 ]; then
		fail "Fruit Ninja: the arcade round is not running - $moving pictures in its last 500 frames (stuck on SAVING is 1)"
	else
		pass "Fruit Ninja: the arcade round runs past its first save, $moving pictures in the last 500 frames, native == sandbox in all 3000"
	fi
	# The cure for that was first to put the release off to the end of the
	# update, and it was wrong: a rack is an object IN the memory the game
	# gave for it, and Fruit Ninja frees that memory before the callback
	# returns. With one rack released in an update nothing showed; in the
	# movie attached to chimera#222 three sounds end in one update near frame
	# 575, the game's allocator writes its free list through the first rack
	# while the other two are released, and the deferred release then freed a
	# list of voices that was two of the game's pointers - the core died in
	# free(). The rack goes inside the call now. The script is that movie's
	# touches; the round must still be drawing 200 frames after.
	(native fruit3-n "$game" 800 $both_pups --input "$here/tests/fruit-ninja-three-racks.txt" >"$work/fruit3-n.rc") &
	rw=$(sandboxed fruit3-w "$game" 800 $both_pups --input "$here/tests/fruit-ninja-three-racks.txt")
	wait
	rn=$(cat "$work/fruit3-n.rc")
	moving=$(pictures_from fruit3-w 600)
	heard=$(awk '$1 == "frame" { for (i = 3; i <= NF; i++) if ($i ~ /^audio=/) print $i }' "$work/fruit3-w.out" | sort -u | wc -l)
	if [ "$rn" != 0 ] || [ "$rw" != 0 ] || ! cmp -s "$work/fruit3-n.out" "$work/fruit3-w.out"; then
		fail "Fruit Ninja: three racks released in one update - the core died or the flavours differ (exit $rn, $rw) - $(tail -1 "$work/fruit3-w.err" | cut -c1-100)"
	elif [ "$moving" -lt 10 ]; then
		fail "Fruit Ninja: three racks released in one update - the round stopped, $moving pictures in its last 200 frames"
	else
		pass "Fruit Ninja: three racks released in one sound update and the round goes on, $moving pictures in the last 200 frames, native == sandbox in all 800"
	fi
	# The NGS setting (Vita3K's Enable NGS Support): off, every NGS call
	# answers having done nothing. The same script then runs with no sound at
	# all - one audio digest in the whole run, where on has many - and it is
	# the same in both flavours.
	(native fruitoff-n "$game" 800 $both_pups --input "$here/tests/fruit-ninja-three-racks.txt" --ngs off >"$work/fruitoff-n.rc") &
	rw=$(sandboxed fruitoff-w "$game" 800 $both_pups --input "$here/tests/fruit-ninja-three-racks.txt" --ngs off)
	wait
	rn=$(cat "$work/fruitoff-n.rc")
	silent=$(awk '$1 == "frame" { for (i = 3; i <= NF; i++) if ($i ~ /^audio=/) print $i }' "$work/fruitoff-w.out" | sort -u | wc -l)
	if [ "$rn" != 0 ] || [ "$rw" != 0 ] || ! cmp -s "$work/fruitoff-n.out" "$work/fruitoff-w.out"; then
		fail "NGS off: the run died or the flavours differ (exit $rn, $rw)"
	elif [ "$silent" != 1 ] || [ "$heard" -lt 10 ]; then
		fail "NGS off: $silent different sounds in the run with it off (silence is 1), $heard with it on"
	else
		pass "NGS off: Fruit Ninja runs the same 800 frames without a sound ($heard different sounds with it on, 1 with it off), native == sandbox"
	fi
else
	skip "Fruit Ninja: no $game (and both .PUP files)"
fi
game="$content/geometry-wars-3.zip"
if [ -f "$game" ] && [ -f "$fonts" ] && [ -f "$sysw_two" ]; then
	# The dialog overlay waited for its input loop with an atomic's wait, which
	# parks the HOST thread: the machine's threads take turns, the one waited
	# for never got its turn, and every thread waited for ever. Natively the
	# run hung; in the sandbox miniBox called it a deadlock and ended it.
	(native gw3-n "$game" 4200 $both_pups --input "$here/tests/geometry-wars-cross.txt" >"$work/gw3-n.rc") &
	rw=$(sandboxed gw3-w "$game" 4200 $both_pups --input "$here/tests/geometry-wars-cross.txt")
	wait
	rn=$(cat "$work/gw3-n.rc")
	after=$(pictures_from gw3-w 3600)
	if [ "$rn" != 0 ] || [ "$rw" != 0 ] || ! cmp -s "$work/gw3-n.out" "$work/gw3-w.out"; then
		fail "Geometry Wars 3: the run ended or the flavours differ (exit $rn, $rw) - $(tail -1 "$work/gw3-w.err" | cut -c1-100)"
	elif [ "$after" -lt 5 ]; then
		fail "Geometry Wars 3: nothing moves after the save data is made - $after pictures in the last 600 frames"
	else
		pass "Geometry Wars 3: Cross at the title, the save data is made and the menu runs ($after pictures in the last 600 frames), native == sandbox in all 4200"
	fi
else
	skip "Geometry Wars 3: no $game (and both .PUP files)"
fi
# The system software as well (System Software "full"): Alien Shooter loads
# the system's own libraries from it, and none is missing.
sysw="$content/PSVUPDAT.PUP"
game="$content/alien-shooter.zip"
if [ -f "$game" ] && [ -f "$fonts" ] && [ -f "$sysw" ]; then
	(native alien-shooter-full-n "$game" 300 --firmware PSVUPDAT.PUP="$sysw" --firmware PSP2UPDAT.PUP="$fonts" --digest-every 30 >"$work/alien-shooter-full-n.rc") &
	rw=$(sandboxed alien-shooter-full-w "$game" 300 --firmware PSVUPDAT.PUP="$sysw" --firmware PSP2UPDAT.PUP="$fonts" --digest-every 30)
	wait
	rn=$(cat "$work/alien-shooter-full-n.rc")
	log="$work/alien-shooter-full-w-work/vita3k.log"
	missing=$(grep -ac 'target path: \(vs0\|os0\):' "$log" 2>/dev/null)
	version=$(grep -ao 'installed PSVUPDAT.PUP: system software [0-9.]*' "$log" | grep -o '[0-9.]*$')
	if [ "$rn" = 0 ] && [ "$rw" = 0 ] && cmp -s "$work/alien-shooter-full-n.out" "$work/alien-shooter-full-w.out" && [ -n "$version" ] && [ "$missing" = 0 ]; then
		pass "Alien Shooter on system software $version: native == sandbox in all 300 frames, no system module missing"
	else
		fail "Alien Shooter on the system software (exit $rn, $rw; version '$version', $missing missing system files)"
	fi
	# The same game as a PACKAGE (chimera#203): the form the PlayStation Store
	# sends a game in, a .pkg, with the licence in its own slot. There is no
	# bought package here to install, and there is a dump - which is what a
	# package unpacks to, still encrypted, plus its licence. tests/make-pkg.py
	# puts the dump back into the container Vita3K's installer reads and takes
	# the licence out, so the core does with it what it does with a bought
	# one: finds the licence in its slot, unpacks, decrypts, starts. The
	# machine that starts must be the one the dump starts - every line of the
	# run above. And the wrong licence, another game's, installs nothing.
	if python3 "$here/tests/make-pkg.py" "$game" "$root/extern/vita3k/vita3k/packages/include/packages/pkg.h" \
		"$work/alien-shooter.pkg" "$work/alien-shooter-work.bin" >"$work/make-pkg.txt" 2>&1; then
		(native alien-shooter-pkg-n "$work/alien-shooter.pkg" 300 --licence "$work/alien-shooter-work.bin" --firmware PSVUPDAT.PUP="$sysw" --firmware PSP2UPDAT.PUP="$fonts" --digest-every 30 >"$work/alien-shooter-pkg-n.rc") &
		rw=$(sandboxed alien-shooter-pkg-w "$work/alien-shooter.pkg" 300 --licence "$work/alien-shooter-work.bin" --firmware PSVUPDAT.PUP="$sysw" --firmware PSP2UPDAT.PUP="$fonts" --digest-every 30)
		wait
		rn=$(cat "$work/alien-shooter-pkg-n.rc")
		sed 's/^app=[^ ]*//' "$work/alien-shooter-full-n.out" >"$work/alien-shooter-dump.lines"
		sed 's/^app=[^ ]*//' "$work/alien-shooter-pkg-n.out" >"$work/alien-shooter-pkg-n.lines"
		sed 's/^app=[^ ]*//' "$work/alien-shooter-pkg-w.out" >"$work/alien-shooter-pkg-w.lines"
		if [ "$rn" = 0 ] && [ "$rw" = 0 ] && cmp -s "$work/alien-shooter-dump.lines" "$work/alien-shooter-pkg-n.lines" \
			&& cmp -s "$work/alien-shooter-dump.lines" "$work/alien-shooter-pkg-w.lines" \
			&& ! grep -q "sanity check" "$work/alien-shooter-pkg-n.out" "$work/alien-shooter-pkg-n.err" "$work/alien-shooter-pkg-w.out" "$work/alien-shooter-pkg-w.err"; then
			pass "Alien Shooter as a package with its licence: the machine the dump starts, in all 300 frames, native and sandbox ($(sed 's/^[^:]*: //' "$work/make-pkg.txt"))"
		else
			fail "Alien Shooter as a package (exit $rn, $rw) - $(diff "$work/alien-shooter-dump.lines" "$work/alien-shooter-pkg-w.lines" | sed -n 2p)$(tail -1 "$work/alien-shooter-pkg-n.err")"
		fi
		# The licence as text, a zRIF (chimera#267: a package comes from
		# NoPayStation with one in a KEY.txt): the same machine again.
		if python3 "$here/tests/make-zrif.py" "$root/extern/vita3k/external/psvpfstools/libzrif/src/keyflate.c" \
			"$work/alien-shooter-work.bin" "$work/alien-shooter-zrif.txt" >"$work/make-zrif.txt" 2>&1; then
			rz=$(sandboxed alien-shooter-pkg-z "$work/alien-shooter.pkg" 300 --licence "$work/alien-shooter-zrif.txt" --firmware PSVUPDAT.PUP="$sysw" --firmware PSP2UPDAT.PUP="$fonts" --digest-every 30)
			sed 's/^app=[^ ]*//' "$work/alien-shooter-pkg-z.out" >"$work/alien-shooter-pkg-z.lines"
			if [ "$rz" = 0 ] && cmp -s "$work/alien-shooter-dump.lines" "$work/alien-shooter-pkg-z.lines"; then
				pass "Alien Shooter as a package with its licence as a zRIF text: the machine the dump starts, in all 300 frames (sandbox)"
			else
				fail "Alien Shooter as a package with a zRIF licence (exit $rz) - $(diff "$work/alien-shooter-dump.lines" "$work/alien-shooter-pkg-z.lines" | sed -n 2p)$(tail -1 "$work/alien-shooter-pkg-z.err")"
			fi
		else
			fail "the licence could not be written as a zRIF - $(tail -1 "$work/make-zrif.txt")"
		fi
		other="$content/alien-breed.zip"
		if [ -f "$other" ] && unzip -p "$other" '*/sce_sys/package/work.bin' >"$work/other-work.bin" 2>/dev/null && [ -s "$work/other-work.bin" ]; then
			r=$(native alien-shooter-pkg-wrong "$work/alien-shooter.pkg" 5 --licence "$work/other-work.bin" --firmware PSP2UPDAT.PUP="$fonts")
			if [ "$r" != 0 ] && grep -q "error.not_installed" "$work/alien-shooter-pkg-wrong.err"; then
				pass "the package with another game's licence installs nothing, and says so"
			else
				fail "the package with another game's licence was not refused (exit $r) - $(tail -1 "$work/alien-shooter-pkg-wrong.err")"
			fi
		else
			skip "the package with another game's licence: no second dump at $other"
		fi
	else
		fail "the dump could not be packed as a package - $(tail -1 "$work/make-pkg.txt")"
	fi
else
	skip "Alien Shooter on the system software: no $sysw"
	skip "Alien Shooter as a package: no $game with $sysw"
fi

# Alien Breed (PCSE00210; Ingame on Vita3K's list) asks for the network at
# boot and threads heavily (about 1500 switches a frame): the machine has no
# network, and the game carries on without one.
game="$content/alien-breed.zip"
if [ -f "$game" ] && [ -f "$fonts" ]; then
	(native alien-breed-n "$game" 600 --firmware PSP2UPDAT.PUP="$fonts" --digest-every 30 >"$work/alien-breed-n.rc") &
	rw=$(sandboxed alien-breed-w "$game" 600 --firmware PSP2UPDAT.PUP="$fonts" --digest-every 30)
	wait
	rn=$(cat "$work/alien-breed-n.rc")
	pics=$(grep -o 'video=[0-9a-f]*' "$work/alien-breed-w.out" | sort -u | wc -l)
	if [ "$rn" = 0 ] && [ "$rw" = 0 ] && cmp -s "$work/alien-breed-n.out" "$work/alien-breed-w.out" && [ "$pics" -ge 3 ]; then
		pass "Alien Breed: native == sandbox in all 600 frames, $pics pictures; $(tail -1 "$work/alien-breed-w.out" | grep -o 'switches=[0-9]*')"
	else
		fail "Alien Breed: native and sandbox differ, or it drew $pics pictures (exit $rn, $rw) - $(diff "$work/alien-breed-n.out" "$work/alien-breed-w.out" | sed -n 2p)"
	fi
else
	skip "Alien Breed: no $game and $fonts"
fi

# input and sound through states: rerecord legs on the two M4 apps
r=$(sandboxed inputtest-rerecord inputtest.vpk 60 --rerecord --input "$script" --savedata-out "$work/inputtest-rerecord-sd")
verdict=$(python3 "$oracle" check "$script" "$work/inputtest-rerecord-sd/data/inputtest/input.txt")
vr=$?
grep '^frame' "$work/inputtest-a.out" | head -6 >"$work/inputtest-rerecord.want"
grep '^frame' "$work/inputtest-rerecord.out" >"$work/inputtest-rerecord.got"
if [ "$r" = 0 ] && [ "$vr" = 0 ] && cmp -s "$work/inputtest-rerecord.want" "$work/inputtest-rerecord.got"; then
	pass "inputtest with a state saved and loaded before every frame reads the predicted input ($verdict) and matches the native run"
else
	fail "inputtest under rerecord differs (exit $r): $verdict"
fi
r=$(sandboxed audiotest-rerecord audiotest.vpk 60 --rerecord)
grep '^frame' "$work/audiotest-a.out" | head -6 >"$work/audiotest-rerecord.want"
grep '^frame' "$work/audiotest-rerecord.out" >"$work/audiotest-rerecord.got"
if [ "$r" = 0 ] && cmp -s "$work/audiotest-rerecord.want" "$work/audiotest-rerecord.got"; then
	pass "audiotest with a state saved and loaded before every frame sounds as the native run did, frame by frame"
else
	fail "audiotest under rerecord sounds different (exit $r) - $(diff "$work/audiotest-rerecord.want" "$work/audiotest-rerecord.got" | sed -n 2p)"
fi

state="$work/threadtest-150.state"
ra=$(sandboxed threadtest-save threadtest.vpk 150 --save-state "$state")
rb=$(sandboxed threadtest-load threadtest.vpk 150 --state "$state")
# the last line's audio= is the sound of the whole run, which the second
# process heard only half of: it goes (each frame's own sound stays)
whole='/^app=/s/ audio=[0-9a-f]*//'
{ grep '^frame' "$work/threadtest-save.out"; grep -v '^loaded' "$work/threadtest-load.out"; } | sed "$whole" >"$work/threadtest-joined.out"
sed "$whole" "$work/threadtest-a.out" >"$work/threadtest-one.out"
# the picture handed out is in no state (a Turbo seek's states must be the
# same drawn or not): until the next frame is drawn, a process that loaded
# one has its own picture, so the loaded line is compared without it
loaded=$(sed -n 's/^loaded //p' "$work/threadtest-load.out" | sed 's/ video=[0-9a-f]*//')
if [ "$ra" != 0 ] || [ "$rb" != 0 ]; then
	fail "threadtest saved at frame 150 and carried on in another process failed (exit $ra, $rb)"
elif [ "$loaded" != "$(grep '^frame 150 ' "$work/threadtest-a.out" | sed 's/ audio=.*//; s/ video=[0-9a-f]*//')" ] || ! cmp -s "$work/threadtest-one.out" "$work/threadtest-joined.out"; then
	fail "threadtest carried on from a state in another process differs from one run - $(diff "$work/threadtest-one.out" "$work/threadtest-joined.out" | sed -n 2p)"
else
	pass "threadtest saved at frame 150 and carried on in another process == one native run; the state is $(($(wc -c <"$state") >> 20)) MiB"
fi
rm -f "$state"

# Negative controls: what the machine is made of must show, or the legs above
# compare nothing.
r=$(native threadtest-1331 threadtest.vpk 300 --cpu-mhz 1331)
if [ "$r" = 0 ] && ! cmp -s "$work/threadtest-a.out" "$work/threadtest-1331.out"; then
	pass "the CPU clock is what buys time - 1 MHz less and $(diff "$work/threadtest-a.out" "$work/threadtest-1331.out" | grep -c '^>') of 31 lines differ"
else
	fail "threadtest at 1331 MHz draws what 1332 MHz did (exit $r): the gate cannot see timing"
fi
r=$(native rtc-1400000000 rtc_sample.vpk 300 --rtc-start 1400000000)
if [ "$r" = 0 ] && ! cmp -s "$work/rtc_sample-a.out" "$work/rtc-1400000000.out"; then
	pass "the calendar is the machine's - another start date and every picture differs"
else
	fail "rtc_sample draws the same date from another start (exit $r)"
fi
python3 "$oracle" gen "$work/inputtest-late.txt" 300 1
r=$(native inputtest-late inputtest.vpk 300 --input "$work/inputtest-late.txt" --savedata-out "$work/inputtest-late-sd")
verdict=$(python3 "$oracle" check "$script" "$work/inputtest-late-sd/data/inputtest/input.txt")
vr=$?
if [ "$r" = 0 ] && [ "$vr" != 0 ]; then
	pass "the input oracle sees a frame's lag - the script one frame late, and $(echo "$verdict" | tail -1 | grep -o '[0-9]* differ') from the prediction"
else
	fail "the input oracle passes a run fed its script one frame late (exit $r): it cannot see when input arrives"
fi
if ! python3 "$here/tests/audio-oracle.py" "$work/audiotest.raw" 130 --drop-one >/dev/null; then
	pass "the audio oracle sees one lost sample - $(python3 "$here/tests/audio-oracle.py" "$work/audiotest.raw" 130 --drop-one | grep -o 'L1000=[0-9.]*') with one pair taken out"
else
	fail "the audio oracle passes the sound with a sample taken out: it cannot see a glitch"
fi
# A state carries a picture only through surface sync, which writes every
# finished scene to the machine's memory. StillTest draws one picture and
# keeps it on screen without drawing again (ThreadTest draws every frame anew,
# and each frame's picture is shown in the frame it is drawn, so none of its
# pictures lives across a load). With a load before every frame the picture
# must stay with surface sync, and must be lost without it. The harness does
# not name the setting unless told off, so the first two runs also show that
# the core has it on when it is not named.
rs=$(sandboxed stilltest stilltest.vpk 100)
grep '^frame' "$work/stilltest.out" >"$work/stilltest.want"
r=$(sandboxed stilltest-rerecord stilltest.vpk 100 --rerecord)
grep '^frame' "$work/stilltest-rerecord.out" >"$work/stilltest-rerecord.got"
rn=$(sandboxed stilltest-nosync stilltest.vpk 100 --rerecord --no-surface-sync)
grep '^frame' "$work/stilltest-nosync.out" >"$work/stilltest-nosync.got"
if [ "$rs" != 0 ] || [ "$r" != 0 ] || [ "$rn" != 0 ]; then
	fail "stilltest did not run (exit $rs, $r, $rn)"
elif ! cmp -s "$work/stilltest.want" "$work/stilltest-rerecord.got"; then
	fail "a picture drawn once is lost by a load before every frame, with surface sync - $(diff "$work/stilltest.want" "$work/stilltest-rerecord.got" | grep -c '^>') of 10 pictures differ"
elif cmp -s "$work/stilltest.want" "$work/stilltest-nosync.got"; then
	fail "stilltest without surface sync survives a load before every frame: the state tests cannot see a lost picture"
else
	pass "a state holds a picture drawn once through surface sync - with it 10 of 10 pictures stay under a load before every frame, without it $(diff "$work/stilltest.want" "$work/stilltest-nosync.got" | grep -c '^>') of 10 differ"
fi

# The Vulkan renderer (the Renderer setting's "vulkan-hw"), drawing through
# miniBox's Vulkan bridge. It needs a Vulkan driver on this computer - one
# that draws on the processor will do (Mesa's lavapipe) - and these checks
# SKIP, saying so, on a computer that has none.
vk="--renderer vulkan-hw"
r=$(native vk-probe hello_world.vpk 5 $vk)
if [ "$r" != 0 ] && grep -q "error.no_vulkan_bridge" "$work/vk-probe.err"; then
	skip "the Vulkan renderer: this computer offers no Vulkan - $(grep -m1 '^vulkan bridge:' "$work/vk-probe.err" | cut -c16-)"
else
	# Every app that draws: the sandbox the same as the native run in every
	# frame, and the machine (time, thread switches, sound) the same as with
	# OpenGL - only the pictures are the renderer's to decide.
	bad=""; shown=0
	for app in hello_world debugscreen ctrl_sample sdl2_redrectangle threadtest restest; do
		frames=300; [ "$app" = restest ] && frames=120
		rn=$(native "$app-vk" "$app.vpk" "$frames" $vk)
		rw=$(sandboxed "$app-vk-wbx" "$app.vpk" "$frames" $vk)
		sed 's/ video=[0-9a-f]*//' "$work/$app-a.out" >"$work/$app-machine.gl"
		sed 's/ video=[0-9a-f]*//' "$work/$app-vk.out" >"$work/$app-machine.vk"
		if [ "$rn" != 0 ] || [ "$rw" != 0 ]; then bad="$bad $app(exit $rn, $rw)"
		elif ! cmp -s "$work/$app-vk.out" "$work/$app-vk-wbx.out"; then bad="$bad $app(native and sandbox differ)"
		elif ! cmp -s "$work/$app-machine.gl" "$work/$app-machine.vk"; then bad="$bad $app(the machine differs from the OpenGL run)"
		else shown=$((shown + $(pictures "$app-vk")))
		fi
	done
	if [ -n "$bad" ]; then
		fail "Vulkan:$bad (build/gate/<app>-vk.err)"
	else
		pass "Vulkan: six apps, native == sandbox in every frame and the same machine as with OpenGL; $shown different pictures"
	fi

	# The pictures themselves: the same as OpenGL's but for a few pixels on
	# the edges of what is drawn, which the two do not round alike. A
	# different picture is told apart (another frame of the same app).
	native restest-gl-shot restest.vpk 120 --screenshot 100="$work/restest-gl.tga" >/dev/null
	native restest-vk-shot restest.vpk 120 $vk --screenshot 100="$work/restest-vk.tga" >/dev/null
	native threadtest-gl-shot threadtest.vpk 200 --screenshot 100="$work/threadtest-gl.tga" >/dev/null
	native threadtest-vk-shot threadtest.vpk 200 $vk --screenshot 100="$work/threadtest-vk.tga" --screenshot 190="$work/threadtest-vk-later.tga" >/dev/null
	v1=$(python3 "$here/tests/check-same-picture.py" "$work/restest-gl.tga" "$work/restest-vk.tga" 2>&1); c1=$?
	v2=$(python3 "$here/tests/check-same-picture.py" "$work/threadtest-gl.tga" "$work/threadtest-vk.tga" 2>&1); c2=$?
	v3=$(python3 "$here/tests/check-same-picture.py" "$work/threadtest-gl.tga" "$work/threadtest-vk-later.tga" 2>&1); c3=$?
	if [ "$c1" = 0 ] && [ "$c2" = 0 ] && [ "$c3" = 1 ]; then
		pass "Vulkan draws what OpenGL draws: restest ${v1%% (*}, threadtest ${v2%% (*}; another frame is told apart (${v3%% (*})"
	else
		fail "Vulkan's pictures against OpenGL's: restest - $v1; threadtest - $v2; another frame (must differ) - $v3"
	fi

	# Internal Resolution with Vulkan: drawn finer, not stretched, and the
	# sandbox the same as the native run.
	r1=$(native restest-vk-1x restest.vpk 120 $vk --screenshot 100="$work/restest-vk-1x.tga")
	r2=$(native restest-vk-2x restest.vpk 120 $vk --internal-resolution 2x --screenshot 100="$work/restest-vk-2x.tga")
	rw=$(sandboxed restest-vk-2x-wbx restest.vpk 120 $vk --internal-resolution 2x)
	verdict=$(python3 "$here/tests/check-resolution.py" "$work/restest-vk-1x.tga" "$work/restest-vk-2x.tga" 2 2>&1); v2=$?
	if [ "$r1" != 0 ] || [ "$r2" != 0 ] || [ "$rw" != 0 ]; then
		fail "Vulkan: Internal Resolution - a run failed (exit $r1, $r2, sandbox $rw; build/gate/restest-vk-2x.err)"
	elif [ "$v2" != 0 ]; then
		fail "Vulkan: Internal Resolution 2x is not a finer picture - $verdict"
	elif ! cmp -s "$work/restest-vk-2x.out" "$work/restest-vk-2x-wbx.out"; then
		fail "Vulkan: Internal Resolution 2x, native and sandbox differ - $(diff "$work/restest-vk-2x.out" "$work/restest-vk-2x-wbx.out" | sed -n 2p)"
	else
		pass "Vulkan: Internal Resolution 2x draws finer - ${verdict%%:*}; native == sandbox"
	fi

	# States. A load is a new Vulkan device: the renderer lets go of every
	# object it had and makes them all again, and what the GPU had drawn is
	# in the machine's memory, where every finished scene is written.
	grep '^frame' "$work/threadtest-vk.out" | head -10 >"$work/threadtest-vk-rerecord.want"
	r=$(sandboxed threadtest-vk-rerecord threadtest.vpk 100 $vk --rerecord)
	grep '^frame' "$work/threadtest-vk-rerecord.out" >"$work/threadtest-vk-rerecord.got"
	rebuilds=$(grep -c 'rebuilding every Vulkan object' "$work/threadtest-vk-rerecord-work/vita3k.log" 2>/dev/null)
	if [ "$r" != 0 ]; then
		fail "Vulkan: threadtest with a state saved and loaded before every frame failed (exit $r; build/gate/threadtest-vk-rerecord.err)"
	elif ! cmp -s "$work/threadtest-vk-rerecord.want" "$work/threadtest-vk-rerecord.got"; then
		fail "Vulkan: threadtest, a state saved and loaded before every frame, differs from the native run - $(diff "$work/threadtest-vk-rerecord.want" "$work/threadtest-vk-rerecord.got" | sed -n 2p)"
	elif [ "${rebuilds:-0}" -lt 100 ]; then
		fail "Vulkan: 100 loads and the renderer was made again ${rebuilds:-0} times: the loads did not reach it"
	else
		pass "Vulkan: threadtest with a state saved and loaded before every frame == the native run, the renderer made again $rebuilds times in 100 frames"
	fi

	state="$work/threadtest-vk-150.state"
	ra=$(sandboxed threadtest-vk-save threadtest.vpk 150 $vk --save-state "$state")
	rb=$(sandboxed threadtest-vk-load threadtest.vpk 150 $vk --state "$state")
	{ grep '^frame' "$work/threadtest-vk-save.out"; grep -v '^loaded' "$work/threadtest-vk-load.out"; } | sed "$whole" >"$work/threadtest-vk-joined.out"
	sed "$whole" "$work/threadtest-vk.out" >"$work/threadtest-vk-one.out"
	if [ "$ra" != 0 ] || [ "$rb" != 0 ]; then
		fail "Vulkan: threadtest saved at frame 150 and carried on in another process failed (exit $ra, $rb)"
	elif ! cmp -s "$work/threadtest-vk-one.out" "$work/threadtest-vk-joined.out"; then
		fail "Vulkan: threadtest carried on from a state in another process differs from one run - $(diff "$work/threadtest-vk-one.out" "$work/threadtest-vk-joined.out" | sed -n 2p)"
	else
		pass "Vulkan: threadtest saved at frame 150 and carried on in another process == one native run; the state is $(($(wc -c <"$state") >> 20)) MiB"
	fi
	rm -f "$state"

	# the picture drawn once (StillTest, as with OpenGL above): kept by a load
	# before every frame when every scene is written to memory, lost without that
	rs=$(sandboxed stilltest-vk stilltest.vpk 100 $vk)
	grep '^frame' "$work/stilltest-vk.out" >"$work/stilltest-vk.want"
	r=$(sandboxed stilltest-vk-rerecord stilltest.vpk 100 $vk --rerecord)
	grep '^frame' "$work/stilltest-vk-rerecord.out" >"$work/stilltest-vk-rerecord.got"
	rn=$(sandboxed stilltest-vk-nosync stilltest.vpk 100 $vk --rerecord --no-surface-sync)
	grep '^frame' "$work/stilltest-vk-nosync.out" >"$work/stilltest-vk-nosync.got"
	if [ "$rs" != 0 ] || [ "$r" != 0 ] || [ "$rn" != 0 ]; then
		fail "Vulkan: stilltest did not run (exit $rs, $r, $rn)"
	elif ! cmp -s "$work/stilltest-vk.want" "$work/stilltest-vk-rerecord.got"; then
		fail "Vulkan: a picture drawn once is lost by a load before every frame - $(diff "$work/stilltest-vk.want" "$work/stilltest-vk-rerecord.got" | grep -c '^>') of 10 pictures differ"
	elif cmp -s "$work/stilltest-vk.want" "$work/stilltest-vk-nosync.got"; then
		fail "Vulkan: stilltest without the write to memory survives a load before every frame: the state checks cannot see a lost picture"
	else
		pass "Vulkan: a state holds a picture drawn once because every scene is written to memory - kept under a load before every frame, and without that $(diff "$work/stilltest-vk.want" "$work/stilltest-vk-nosync.got" | grep -c '^>') of 10 differ"
	fi

	# Nothing the core asked of the bridge was refused, in any run above: a
	# refused command is one sent with an object of a device that is gone.
	refused=$(grep -l 'calls were refused' "$work"/*-vk*.err 2>/dev/null | wc -l)
	if [ "$refused" = 0 ]; then
		pass "Vulkan: no command was refused by the bridge in any of these runs"
	else
		fail "Vulkan: the bridge refused commands in $refused runs - $(grep -h 'calls were refused' "$work"/*-vk*.err | head -1)"
	fi

	# The package through Chimera's own engine, with the setting as a project
	# gives it. An engine older than the Vulkan bridge hands none over.
	if [ -x "$engine" ] && [ -f "$pkg" ]; then
		rm -rf "$work/engine-vk-sd"
		crun_game "$pkg" "$apps/inputtest.vpk" "$work/engine.movie" --gpu --settings '{"renderer":"vulkan-hw"}' \
			--export-savedata "$work/engine-vk-sd" >"$work/engine-vk.out" 2>&1
		r=$?
		if [ "$r" != 0 ] && grep -q "no Vulkan was handed over" "$work/engine-vk.out"; then
			skip "Vulkan in chimera-run: this engine handed no Vulkan over"
		elif [ "$r" = 0 ] && grep -q '^frames=300' "$work/engine-vk.out" && python3 "$oracle" check "$script" "$work/engine-vk-sd/data/inputtest/input.txt" >/dev/null; then
			pass "Vulkan in chimera-run: 300 frames of a movie with the renderer setting vulkan-hw, the input read as predicted"
		else
			fail "Vulkan in chimera-run (exit $r); see build/gate/engine-vk.out"
		fi
	else
		skip "Vulkan in chimera-run: no $engine or package"
	fi

	# The system's message dialog (tests/apps/DialogTest). The Vita draws it,
	# not the program, and Vita3K draws it with a renderer of its own for
	# each graphics API. Under Vulkan that renderer timed the dialog's
	# fade-in by the host's clock, which stands still in the sandbox: the
	# dialog stayed at nothing, and only its outlines showed (chimera issue
	# 255). Held here: with nothing pressed, frame 150 under Vulkan shows the
	# dialog (it is not frame 20's picture) and is the picture OpenGL draws.
	# Ten pixels in a thousand may differ: Vita3K's Vulkan shader leaves a
	# thin line across the OK button that its OpenGL one does not, which is
	# 5 in a thousand here and is Vita3K's own. Every frame is drawn, as in
	# Chimera's window: the fade moves when a frame is drawn.
	if [ -x "$engine" ] && [ -f "$pkg" ] && [ -f "$apps/dialogtest.vpk" ]; then
		printf '[Input]\nLogKey:#\n' > "$work/none.movie"
		crun_game "$pkg" "$apps/dialogtest.vpk" "$work/none.movie" --gpu --settings '{"renderer":"opengl-hw"}' \
			--frames 200 --record "$work/blank.movie" >"$work/dialog-record.out" 2>&1
		for r in opengl-hw vulkan-hw; do
			crun_game "$pkg" "$apps/dialogtest.vpk" "$work/blank.movie" --gpu --render-every-frame \
				--settings "{\"renderer\":\"$r\"}" --screenshot 20="$work/dialog-$r-before.tga" \
				--screenshot 150="$work/dialog-$r.tga" >"$work/dialog-$r.out" 2>&1
		done
		same=$(python3 "$here/tests/check-same-picture.py" "$work/dialog-opengl-hw.tga" "$work/dialog-vulkan-hw.tga" 10 2>&1 | head -1); python3 "$here/tests/check-same-picture.py" "$work/dialog-opengl-hw.tga" "$work/dialog-vulkan-hw.tga" 10 >/dev/null 2>&1; same_rc=$?
		python3 "$here/tests/check-same-picture.py" "$work/dialog-vulkan-hw.tga" "$work/dialog-vulkan-hw-before.tga" >/dev/null 2>&1; shown_rc=$?
		if grep -q "no Vulkan was handed over" "$work/dialog-vulkan-hw.out"; then
			skip "Vulkan: the system's dialog - this engine handed no Vulkan over"
		elif [ "$same_rc" = 0 ] && [ "$shown_rc" = 1 ]; then
			pass "Vulkan: the system's message dialog is drawn, and as OpenGL draws it ($same)"
		else
			fail "Vulkan: the system's message dialog - against OpenGL: $same; against the frame before it opened, which must differ: exit $shown_rc (see build/gate/dialog-vulkan-hw.out)"
		fi
	else
		skip "Vulkan: the system's dialog - no $engine, package or dialogtest.vpk"
	fi

	# A game, where it is: the sandbox the same as the native run, the
	# machine the same as with OpenGL, and a state saved in one process and
	# carried on in another the same as one run.
	game="$content/fruit-ninja.zip"
	if [ -f "$game" ] && [ -f "$fonts" ] && [ -f "$sysw_two" ] && [ -f "$work/fruit-n.out" ]; then
		arcade="--input $here/tests/fruit-ninja-arcade.txt"
		(native fruit-vk-n "$game" 3000 $both_pups $arcade $vk >"$work/fruit-vk-n.rc") &
		rw=$(sandboxed fruit-vk-w "$game" 3000 $both_pups $arcade $vk)
		wait
		rn=$(cat "$work/fruit-vk-n.rc")
		sed 's/ video=[0-9a-f]*//' "$work/fruit-n.out" >"$work/fruit-machine.gl"
		sed 's/ video=[0-9a-f]*//' "$work/fruit-vk-n.out" >"$work/fruit-machine.vk"
		state="$work/fruit-vk-1500.state"
		ra=$(sandboxed fruit-vk-save "$game" 1500 $both_pups $arcade $vk --save-state "$state")
		rb=$(sandboxed fruit-vk-load "$game" 1500 $both_pups $arcade $vk --state "$state")
		{ grep '^frame' "$work/fruit-vk-save.out"; grep -v '^loaded' "$work/fruit-vk-load.out"; } | sed "$whole" >"$work/fruit-vk-joined.out"
		sed "$whole" "$work/fruit-vk-n.out" >"$work/fruit-vk-one.out"
		if [ "$rn" != 0 ] || [ "$rw" != 0 ] || [ "$ra" != 0 ] || [ "$rb" != 0 ]; then
			fail "Vulkan: Fruit Ninja failed (exit $rn native, $rw sandbox, $ra saving, $rb carrying on; build/gate/fruit-vk-*.err)"
		elif ! cmp -s "$work/fruit-vk-n.out" "$work/fruit-vk-w.out"; then
			fail "Vulkan: Fruit Ninja, native and sandbox differ - $(diff "$work/fruit-vk-n.out" "$work/fruit-vk-w.out" | sed -n 2p)"
		elif ! cmp -s "$work/fruit-machine.gl" "$work/fruit-machine.vk"; then
			fail "Vulkan: Fruit Ninja's machine differs from the OpenGL run - $(diff "$work/fruit-machine.gl" "$work/fruit-machine.vk" | sed -n 2p)"
		elif ! cmp -s "$work/fruit-vk-one.out" "$work/fruit-vk-joined.out"; then
			fail "Vulkan: Fruit Ninja carried on from a state in another process differs from one run - $(diff "$work/fruit-vk-one.out" "$work/fruit-vk-joined.out" | sed -n 2p)"
		elif grep -q 'calls were refused' "$work"/fruit-vk-*.err; then
			fail "Vulkan: the bridge refused commands in a Fruit Ninja run - $(grep -h 'calls were refused' "$work"/fruit-vk-*.err | head -1)"
		else
			pass "Vulkan: Fruit Ninja, 3000 frames played - native == sandbox, the same machine as with OpenGL, and saved at frame 1500 and carried on in another process == one run (the state is $(($(wc -c <"$state") >> 20)) MiB)"
		fi
		rm -f "$state"
	else
		skip "Vulkan: Fruit Ninja - not in $content, or its OpenGL run above did not happen"
	fi
fi

# Dead or Alive 5 Plus through Chimera's engine (chimera#267): at the end of
# its opening the machine stopped between frames 1,400 and 1,500 - the
# renderer's wait for a vblank that was already due returned at once, gave
# nothing away, and held the machine for ever (patch 0015). The game cannot
# be in this repository: give it as $content/doa5plus.zip (the NoNpDRM dump,
# PCSE00235, packed as a stored zip) with both firmware files beside it.
doa="$content/doa5plus.zip"
if [ -x "$engine" ] && [ -f "$pkg" ] && [ -f "$doa" ] && [ -f "$sysw" ] && [ -f "$fonts" ]; then
	: >"$work/doa.movie"
	CHIMERA_DATA_HOME="$work/doa-data" CRUN_TIMEOUT=3000 crun_game "$pkg" "$doa" "$work/doa.movie" --gpu --settings '{"renderer":"opengl-hw"}' \
		--firmware PSVUPDAT.PUP="$sysw" --firmware PSP2UPDAT.PUP="$fonts" --frames 2400 --record "$work/doa-rec.movie" >"$work/doa.out" 2>&1
	r=$?
	if [ "$r" = 0 ] && grep -q "^frames=2400" "$work/doa.out"; then
		pass "Dead or Alive 5 Plus: 2400 frames through Chimera's engine, past the end of its opening where the machine used to stop"
	else
		fail "Dead or Alive 5 Plus did not reach frame 2400 (exit $r) - $(tail -1 "$work/doa.out")"
	fi
else
	skip "Dead or Alive 5 Plus: give $doa (with PSVUPDAT.PUP and PSP2UPDAT.PUP beside it) and a Chimera checkout"
fi

# The same game at 2x with the Vulkan renderer, played past PRESS START
# (Cross and Start pressed from frame 2,400), under Khronos' validation
# layers. At 2x a surface written back to memory is first scaled down into
# a copy kept with the surface; a surface's record is used again for
# another, bigger surface, and the old copy and its buffer stayed - blits
# and copies past their ends, which a real card answered with "device lost"
# (chimera#267, patch 0016). The layers must find no such blit or copy.
# Needs the validation layers: VK_LAYER_PATH naming a folder with
# VkLayer_khronos_validation.json.
if [ -x "$engine" ] && [ -f "$pkg" ] && [ -f "$doa" ] && [ -f "$sysw" ] && [ -f "$fonts" ] &&
	ls "${VK_LAYER_PATH:-/nonexistent}"/VkLayer_khronos_validation.json >/dev/null 2>&1; then
	python3 - "$work/doa-play.movie" <<'DOAMOVIE'
import sys
# 14 axes (sticks, both touch points, motion) and 14 buttons UDLRXOQTlrSsFB
axes = "|    0,    0,    0,    0,32768,32768,32768,32768,    0,    0,-1000,    0,    0,    0,"
rows = []
for f in range(3000):
    b = ["."] * 14
    if f >= 2400:
        k = f - 2400
        if k % 90 < 6: b[4] = "X"
        if 45 <= k % 300 < 51: b[10] = "S"
    rows.append(axes + "".join(b) + "|")
open(sys.argv[1], "w").write("\n".join(rows) + "\n")
DOAMOVIE
	VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation CHIMERA_DATA_HOME="$work/doa2x-data" CRUN_TIMEOUT=5000 crun_game "$pkg" "$doa" "$work/doa-play.movie" --gpu \
		--settings '{"renderer":"vulkan-hw","internal_resolution":"2x"}' --firmware PSVUPDAT.PUP="$sysw" --firmware PSP2UPDAT.PUP="$fonts" \
		--frames 3000 >"$work/doa2x.out" 2>&1
	r=$?
	past=$(grep -ac "VUID-vkCmdBlitImage\|VUID-vkCmdCopyImageToBuffer" "$work/doa2x.out")
	if [ "$r" = 0 ] && grep -q "^frames=3000" "$work/doa2x.out" && [ "$past" = 0 ]; then
		pass "Dead or Alive 5 Plus at 2x with Vulkan, past PRESS START to frame 3000: the validation layers find no blit or copy past an image or buffer"
	else
		fail "Dead or Alive 5 Plus at 2x with Vulkan (exit $r): $past blits or copies past an image or buffer - $(grep -a -m1 'VUID-vkCmdBlitImage\|VUID-vkCmdCopyImageToBuffer' "$work/doa2x.out" | cut -c1-200)"
	fi
else
	skip "Dead or Alive 5 Plus at 2x with Vulkan: needs $doa and the Vulkan validation layers (VK_LAYER_PATH)"
fi

exit "$fails"
