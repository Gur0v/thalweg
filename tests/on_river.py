#!/usr/bin/env python3
"""Run thalweg on a private headless river and check the screen against the tree.

usage: on_river.py THALWEG TREE_TEST     needs river, foot, grim, wtype and wlr-randr on PATH

Every window is one flat colour, so a screenshot shows where each of them ended up.
Keys and mouse are virtual devices, as close to the real thing as a test gets.
"""
import os, re, shutil, signal, subprocess, sys, tempfile, time

from pointer import Pointer

thalweg, tree_test = (os.path.abspath(a) for a in sys.argv[1:3])
WIDTH, HEIGHT = 1920, 1080
COLOURS = {n: 0x010101 * (0x40 + 0x18 * i) for i, n in enumerate("ABCDEF")}  # greys look the same at any byte offset
BORDER = 2
LOOKS = {"FOCUSED": 0x285577, "FOCUSED_INACTIVE": 0x5F676A, "UNFOCUSED": 0x222222}

runtime = tempfile.mkdtemp(prefix="on-river-")
os.chmod(runtime, 0o700)
env = {
    "PATH": os.environ["PATH"], "HOME": runtime, "XDG_RUNTIME_DIR": runtime, "SHELL": "/bin/sh", "LC_ALL": "C.UTF-8",
    "LD_LIBRARY_PATH": os.environ.get("LD_LIBRARY_PATH", ""),
    "WLR_BACKENDS": "headless", "WLR_RENDERER": "pixman", "WLR_LIBINPUT_NO_DEVICES": "1",
}
log = open(os.path.join(runtime, "log"), "w+")
children, opened = [], {}


def start(*command):
    children.append(subprocess.Popen(command, env=env, stdout=log, stderr=log))
    return children[-1]


def wait(ready, what):
    limit = time.monotonic() + 4
    while time.monotonic() < limit:
        found = ready()
        if found:
            return found
        time.sleep(0.02)
    raise AssertionError(f"timed out: {what}")


class Shot:
    def __init__(self):
        data = subprocess.run(["grim", "-t", "ppm", "-"], env=env, capture_output=True, check=True).stdout
        head = re.match(rb"P6\s+(\d+)\s+(\d+)\s+255\s", data)
        self.width, self.height, self.data = int(head[1]), int(head[2]), data[head.end():]

    def at(self, x, y):
        i = 3 * (y * self.width + x)
        return int.from_bytes(self.data[i:i + 3], "big")

    def rect(self, colour):
        """The box around all pixels of a colour"""
        want, row = colour.to_bytes(3, "big"), 3 * self.width
        lines = [y for y in range(self.height) if want in self.data[y * row:(y + 1) * row]]
        xs = []
        for y in lines[:1] + lines[-1:] + lines[len(lines) // 2:][:1]:
            line = self.data[y * row:(y + 1) * row]
            xs += [x for x in range(self.width) if line[3 * x:3 * x + 3] == want]
        if not xs:
            return None
        return min(xs), lines[0], max(xs) - min(xs) + 1, lines[-1] - lines[0] + 1


def settle():
    """A screenshot once two in a row are the same"""
    last = None
    for _ in range(50):
        shot = Shot()
        if last and shot.data == last.data:
            return shot
        last = shot
        time.sleep(0.03)
    raise AssertionError("the screen keeps changing")


def key(*mods, name):
    held = [a for m in mods for a in ("-M", m)]
    subprocess.run(["wtype", *held, "-k", name], env=env, check=True)


def open_window(name):
    opened[name] = start("foot", "-c", "/dev/null", "-o", f"colors-dark.background={COLOURS[name]:06x}", "-o",
                         "initial-window-size-pixels=700x500", "-o", "resize-by-cells=no", "-o", "cursor.blink=no",
                         "-a", name, "sh", "-c", "printf '\\033[?25l'; exec sleep 1000")
    wait(lambda: Shot().rect(COLOURS[name]), f"window {name}")


ARROW = {"left": "Left", "right": "Right", "up": "Up", "down": "Down"}


def do(command):
    verb, *rest = command.split()
    if verb == "open":
        open_window(rest[0] if rest else "ABCDEF"[len(opened)])
    elif verb == "focus":
        key("logo", name=ARROW[rest[0]])
    elif verb == "move":
        key("logo", "shift", name=ARROW[rest[0]])
    elif verb in ("goto", "send"):
        key("logo", *(["shift"] if verb == "send" else []), name=rest[0])
    elif verb == "drag":
        x, y, *_ = settle().rect(COLOURS[rest[0]])
        with_mod(lambda: pointer.drag((x + 6, y + 6), (int(rest[1]), int(rest[2]))))
    else:
        mods, name = {"parent": ((), "a"), "splith": ((), "b"), "splitv": ((), "v"), "toggle": ((), "e"),
                      "close": ((), "q"), "full": ((), "f"), "float": (("shift",), "space"), "layer": ((), "space"),
                      "stash": (("shift",), "minus"), "show": ((), "minus")}[verb]
        key("logo", *mods, name=name)


def with_mod(action):
    holder = subprocess.Popen(["wtype", "-M", "logo", "-s", "600", "-m", "logo"], env=env)
    time.sleep(0.15)
    action()
    holder.wait()


def expect(commands):
    """What the tree says should be visible: the inside of each window, and its border colour"""
    out = subprocess.run([tree_test, "1080", "shown"], input="".join(c + "\n" for c in commands),
                         capture_output=True, text=True, check=True).stdout.splitlines()[-1]
    shown = {}
    for window in filter(None, out.split(";")):
        name, *box, look = window.split()
        x, y, w, h = map(int, box)
        b = 0 if look == "FULL" else BORDER
        shown[name] = (x + b, y + b, w - 2 * b, h - 2 * b), LOOKS.get(look)
    return shown


def on_screen(shot):
    shown = {}
    for name, colour in COLOURS.items():
        if rect := shot.rect(colour):
            x, y, w, h = rect
            full = (w, h) == (WIDTH, HEIGHT)
            corners = {shot.at(x + dx, y + dy) for dx in (-BORDER, w + BORDER - 1) for dy in (-BORDER, h + BORDER - 1)
                       } if not full else {None}
            shown[name] = rect, corners.pop() if len(corners) == 1 else corners
    return shown


done = []


def run(*commands):
    for command in commands:
        done.append(command)
        do(command)
        want = expect(done)

        try:
            wait(lambda: on_screen(settle()) == want, command)
        except AssertionError:
            raise AssertionError(f"{', '.join(done)}\n  expected {want}\n  on screen {on_screen(settle())}") from None


river, failed = None, False
try:
    river = subprocess.Popen(
        ["river", "-no-xwayland", "-log-level", "info", "-c",
         f"echo $WAYLAND_DISPLAY >{runtime}/ready; while [ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]; do {thalweg}; "
         "sleep 0.1; done"],
        env=env, stdout=log, stderr=log)
    ready = os.path.join(runtime, "ready")
    wait(lambda: os.path.exists(ready) and open(ready).read().strip(), "river")
    env["WAYLAND_DISPLAY"] = open(ready).read().strip()
    subprocess.run(["wlr-randr", "--output", "HEADLESS-1", "--custom-mode", f"{WIDTH}x{HEIGHT}"], env=env, check=True)
    pointer = Pointer(os.path.join(runtime, env["WAYLAND_DISPLAY"]), WIDTH, HEIGHT)
    pointer.move(WIDTH - 1, HEIGHT - 1)
    state = os.path.join(runtime, "thalweg-" + env["WAYLAND_DISPLAY"])
    wait(lambda: os.path.exists(state), "thalweg")

    for case in sys.argv[3:] or ["open, open, open, focus left, move left, move down"]:
        run(*case.split(", "))
    print("on river: ok")
except BaseException:
    failed = True
    if "WAYLAND_DISPLAY" in env:
        subprocess.run(["grim", os.path.join(runtime, "screen.png")], env=env)
    print("log and screenshot left in", runtime, file=sys.stderr)
    raise
finally:
    for child in children:
        child.kill()
    if river:
        river.terminate()
        river.wait()
    if not failed:
        shutil.rmtree(runtime, ignore_errors=True)
