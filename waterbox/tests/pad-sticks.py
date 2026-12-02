#!/usr/bin/env python3
"""A gamepad's sticks through the package's own bindings (chimera#720).

  pad-sticks.py gen PACKAGE SCRIPT       InputTest's script, in
                                         input-oracle.py's format: each stick
                                         of a pad pushed all the way up, down,
                                         left and right in turn, as Chimera
                                         turns that into the core's axes with
                                         the package's default bindings
  pad-sticks.py check SCRIPT INPUT_TXT   every push read by the Vita the way
                                         the pad was pushed, and recorded
                                         with up positive; exit 1 if not

What Chimera does with a pad, done here so the test needs none: it hands on
what SDL reads, a y axis negative upwards (source/ui/viewmodel/src/
gamepads.cpp), -32768..32767 made -10000..10000; a binding takes off its dead
zone, multiplies by its Mult and scales to the control's range around its
rest value (bindings.cpp, analogValue). That value is what a movie records.
The core declares its sticks with up and right positive (waterbox.config),
and every movie made so far holds them so. The Vita reads a stick as 0..255,
128 at rest, 0 to the left and up (SceCtrlData).
SPDX-License-Identifier: MIT
"""
import json
import re
import sys
import zipfile

CONTROLLER = "PlayStation Vita"
# a pad pushed all the way, as SDL reads it: the axis and its value
PUSHES = {"up": ("Y", -32768), "down": ("Y", 32767), "left": ("X", -32768), "right": ("X", 32767)}
STICKS = {"Left Stick": "X1 Left", "Right Stick": "X1 Right"}
SEGMENT = 20


def conv(v):
    # gamepads.cpp: static_cast<int>(v / (32768 / 10000.0f))
    return int(v / (32768 / 10000.0))


def analog(bind, host, lo, hi, neutral):
    # bindings.cpp analogValue, with no key held
    value = host / 10000.0
    dz = bind.get("Deadzone", 0.0)
    if value < -dz:
        value += dz
    elif value < dz:
        value = 0.0
    else:
        value -= dz
    if dz < 1.0:
        value /= 1.0 - dz
    value *= bind.get("Mult", 1.0)
    value *= max(neutral - lo, hi - neutral)
    value += neutral
    return int(max(min(lo, hi), min(max(lo, hi), round(value))))


def gen(package, out):
    with zipfile.ZipFile(package) as z:
        cfg = json.loads(z.read("waterbox.config"))
        binds = json.loads(z.read("default_keybinds.json"))["AllTrollersAnalog"][CONTROLLER]
    axes = cfg["input"]["axes"]
    rest = [a["neutral"] for a in axes]
    lines = ["# a pad's sticks pushed all the way, through %s's default bindings\n" % cfg["coreName"],
             "1 0x0 %s\n" % " ".join(map(str, rest))]
    frame = SEGMENT
    for stick, pad in STICKS.items():
        for direction, (letter, sdl) in PUSHES.items():
            pushed = pad + "Thumb" + letter + " Axis"
            values = []
            for a in axes:
                b = binds.get(a["name"])
                if b and b.get("Value", "").startswith("X1 "):
                    host = conv(sdl) if b["Value"] == pushed else 0
                    values.append(analog(b, host, a["min"], a["max"], a["neutral"]))
                else:
                    values.append(a["neutral"])
            moved = {a["name"]: v for a, v in zip(axes, values) if v != a["neutral"]}
            lines.append("# push %s %s %d %d %s\n" % (stick.replace(" ", "_"), direction, frame, frame + SEGMENT - 1,
                                                      json.dumps(moved, separators=(",", ":"))))
            lines.append("%d 0x0 %s\n" % (frame, " ".join(map(str, values))))
            frame += SEGMENT
    lines.append("%d 0x0 %s\n" % (frame, " ".join(map(str, rest))))
    open(out, "w").writelines(lines)
    print(frame + SEGMENT)


def check(script, input_txt):
    pushes = []
    for line in open(script):
        m = re.match(r"# push (\S+) (\S+) (\d+) (\d+) (.+)$", line.strip())
        if m:
            pushes.append((m.group(1).replace("_", " "), m.group(2), int(m.group(3)), int(m.group(4)), json.loads(m.group(5))))
    read = {}
    for line in open(input_txt):
        m = re.match(r"v(\d+) \S+ \S+ l(\d+),(\d+) r(\d+),(\d+) ", line)
        if m:
            read[int(m.group(1)) + 1] = tuple(int(x) for x in m.group(2, 3, 4, 5))
    if not pushes or not read:
        print("nothing to check: %d pushes, %d frames read" % (len(pushes), len(read)))
        return 1
    bad = []
    said = []
    for stick, direction, first, last, moved in pushes:
        axis = "%s %s" % (stick, "Y" if direction in ("up", "down") else "X")
        recorded = moved.get(axis)
        # what a movie holds for the push: up and right positive, as declared
        if recorded is None or (recorded > 0) != (direction in ("up", "right")) or set(moved) != {axis}:
            bad.append("%s %s recorded as %s" % (stick, direction, moved))
        # the Vita: the pushed axis at the end it was pushed to, the rest at 128
        i = {"Left Stick X": 0, "Left Stick Y": 1, "Right Stick X": 2, "Right Stick Y": 3}[axis]
        want_low = direction in ("up", "left")
        got = [read[f] for f in range(first + 2, last) if f in read]
        if not got:
            bad.append("%s %s: no frame read" % (stick, direction))
            continue
        for g in got:
            v = g[i]
            others = [x for j, x in enumerate(g) if j != i]
            if (v > 64 if want_low else v < 192) or any(x != 128 for x in others):
                bad.append("%s %s: the Vita read l%d,%d r%d,%d" % ((stick, direction) + g))
                break
        said.append("%s %s %+d -> %d" % (stick.split()[0].lower(), direction, recorded if recorded is not None else 0, got[0][i]))
    print("%s; %s" % ("; ".join(bad[:3]) if bad else "every push read as pushed", ", ".join(said)))
    return 1 if bad else 0


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "gen":
        gen(sys.argv[2], sys.argv[3])
    elif len(sys.argv) == 4 and sys.argv[1] == "check":
        sys.exit(check(sys.argv[2], sys.argv[3]))
    else:
        print(__doc__)
        sys.exit(2)
