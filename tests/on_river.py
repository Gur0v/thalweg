#!/usr/bin/env python3
"""Run thalweg on a private headless river and check the screen.

usage: on_river.py THALWEG TREE_TEST [CASE...]
needs river, foot, fuzzel, grim, wtype, wlr-randr, swaylock and sway on PATH

Every window is one flat colour, so a screenshot shows where each of them ended up.
Keys and mouse movements come from virtual devices.
A case is a list of commands to compare with the tree, or a special_ function.
"""
import concurrent.futures, os, re, shutil, signal, socket, struct, subprocess, sys, tempfile, time

from pointer import LEFT, RIGHT, App, Client, Dialog, Pointer

thalweg, tree_test = (os.path.abspath(a) for a in sys.argv[1:3])  # or "sway", see special_mouse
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


def start_window(name):
    opened[name] = start("foot", "-c", "/dev/null", "-o", f"colors-dark.background={COLOURS[name]:06x}", "-o",
                         "initial-window-size-pixels=700x500", "-o", "resize-by-cells=no", "-o", "cursor.blink=no",
                         "-a", name, "sh", "-c", "printf '\\033[?25l'; exec sleep 1000")


def open_window(name):
    start_window(name)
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
    elif verb == "next":
        key("alt", name="Tab")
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


def windows(count):
    for name in "ABCDEF"[:count]:
        open_window(name)


def special_mouse(out):
    """Screenshots of every kind of mouse operation. Main takes them on sway too, and compares."""
    def snap(name):
        time.sleep(0.05)
        open(os.path.join(out, name), "wb").write(settle().data)

    def press(x, y, button=LEFT):
        pointer.move(x, y)
        with_mod(lambda: pointer.button(button, True))

    windows(2)
    key("logo", name="v")
    open_window("C")
    snap("tiled")
    press(400, 300)
    snap("pressed")
    #  Not right beside where a title bar would be: on that bit of border sway makes tabs
    for x in (2, 60, 300, 480, 700, 940, 1000, 1200, 1440, 1700, 1915):
        for y in (2, 50, 200, 270, 400, 520, 580, 700, 900, 1075):
            pointer.move(x, y)
            snap(f"over {x},{y}")
    pointer.move(1440, 270)
    pointer.button(LEFT, False)
    snap("swapped")
    for n, (start, stop) in enumerate([((1100, 200), (900, 300)), ((1700, 900), (1500, 500)), ((300, 900), (500, 100))]):
        press(*start, button=RIGHT)
        pointer.move(*stop)
        snap(f"resizing {n}")
        pointer.button(RIGHT, False)
        snap(f"resized {n}")
    key("logo", "shift", name="space")
    snap("floating")
    press(960, 540)
    for stop in ((700, 300), (10, 10), (1900, 1000), (1000, 600)):
        pointer.move(*stop)
        snap(f"moving {stop}")
    pointer.button(LEFT, False)
    for n, (start, by) in enumerate([((-100, -100), (-60, -80)), ((100, 100), (70, 30)), ((-100, 100), (300, -200))]):
        x, y = 1000 + start[0], 600 + start[1]
        press(x, y, button=RIGHT)
        pointer.move(x + by[0], y + by[1])
        snap(f"resizing floating {n}")
        pointer.button(RIGHT, False)
        snap(f"resized floating {n}")


def state_lines():
    return open(state).read().splitlines() if os.path.exists(state) else []


def thalweg_pid():
    out = subprocess.run(["pgrep", "-P", str(shell_pid()), "-x", "thalweg"], capture_output=True, text=True).stdout
    return int(out) if out.strip() else 0


def shell_pid():
    return int(open(ready).read().split()[1])


def replaced(old):
    wait(lambda: thalweg_pid() not in (0, old), "a new thalweg")


def display():
    return os.path.join(runtime, env["WAYLAND_DISPLAY"])


def keep_keyboard():
    """An App may only ask for a keyboard if there is one"""
    start("wtype", "-s", "60000")
    time.sleep(0.3)


def apps(**first):
    """Two windows side by side, A and B"""
    keep_keyboard()
    found = []
    for name, options in ("A", first), ("B", {}):
        found.append(App(display(), COLOURS[name] & 0xFF, **options))
        wait(lambda: Shot().rect(COLOURS[name]), f"window {name}")
    settle()
    return found


def typed(*windows):
    """The keys that each of them gets when one is typed"""
    before = [w.keys for w in windows]
    key(name="a")
    time.sleep(0.3)
    return [w.keys - n for w, n in zip(windows, before)]


def without_thalweg(action):
    """River has to survive on its own until the next thalweg is there"""
    os.kill(shell_pid(), signal.SIGSTOP)
    os.kill(thalweg_pid(), signal.SIGKILL)
    time.sleep(0.2)
    action()
    time.sleep(0.2)
    os.kill(shell_pid(), signal.SIGCONT)
    settle()
    assert river.poll() is None, "river died"


def screen(state):
    subprocess.run(["wlr-randr", "--output", "HEADLESS-1", state], env=env, check=True)


def special_drag_and_drop():
    """The keyboard follows a drop to another window, and survives other buttons during the drag"""
    a, b = apps(drag=True)
    for other_button in False, True:
        pointer.move(300, 300)
        pointer.button(LEFT, True)
        time.sleep(0.2)
        pointer.move(500, 500)
        if other_button:
            with_mod(lambda: pointer.button(RIGHT, True))
        pointer.move(1500, 500)
        pointer.button(LEFT, False)
        if other_button:
            pointer.button(RIGHT, False)
        time.sleep(0.3)
        assert on_screen(settle())["B"][1] == LOOKS["FOCUSED"]
        got = typed(a, b)
        assert got[0] == 0 and got[1] > 0, f"keys after a drop on B: {got}"


def special_undrawn():
    """A window that never draws can go away at any time, and is not offered for screen sharing afterwards"""
    keep_keyboard()
    open_window("A")
    for _ in range(3):
        ghost = App(display(), 0, draws=False)
        time.sleep(0.2)
        ghost.close()
        time.sleep(0.1)
    viewer = Client(display(), "ext_foreign_toplevel_list_v1")
    viewer.send(1, 0, struct.pack("=I", 5))  # sync
    listed = 0
    for target, opcode, _ in viewer.events():
        if target == 5:
            break
        listed += (target, opcode) == (4, 0)
    assert listed == 1, f"{listed} windows listed"
    ghost = App(display(), 0, draws=False)
    wait(lambda: len(state_lines()) == 3, "thalweg to know the window")
    without_thalweg(ghost.close)
    open_window("B")


def special_stall():
    """River forgets no key while the mouse moves and thalweg takes its time"""
    a, b = apps()
    pointer.move(300, 300)
    settle()
    old = thalweg_pid()
    os.kill(old, signal.SIGSTOP)
    pointer.move(1500, 300)
    for i in range(3000):
        pointer.move(300 + i % 50, 300)
    os.kill(old, signal.SIGCONT)
    settle()
    assert "dropping" not in open(log.name).read(), "river dropped events"


def special_screen_off():
    """Apps can leave fullscreen and thalweg can start while there is no screen"""
    a, b = apps()
    before = on_screen(settle())
    b.full(True)
    wait(lambda: set(on_screen(settle())) == {"B"}, "B in fullscreen")
    screen("--off")
    time.sleep(0.3)
    b.full(False)
    time.sleep(0.3)
    screen("--on")
    wait(lambda: on_screen(settle()) == before, "B back in its place")
    key("logo", "shift", name="space")
    before = wait(lambda: on_screen(settle()) if state_lines()[1].split()[2] == "f" else None, "B floating")
    screen("--off")
    time.sleep(0.3)
    old = thalweg_pid()
    os.kill(old, signal.SIGKILL)
    replaced(old)
    time.sleep(0.3)
    screen("--on")
    wait(lambda: on_screen(settle())["B"][0][2:] == before["B"][0][2:], "B in its size")


def special_disk_full():
    """Thalweg goes on without saving where the windows are, and saves them once it can"""
    run("open")
    old = thalweg_pid()
    os.symlink("/dev/full", state + ".new")
    run("goto 2")
    time.sleep(0.5)
    assert thalweg_pid() == old, "thalweg restarted"
    os.unlink(state + ".new")
    run("goto 3")
    wait(lambda: state_lines()[0].startswith("3 "), "workspace 3 to be saved")


def special_restart_order():
    """A restart keeps the order of tiled windows in every workspace, and the focus"""
    run("goto 3", "open", "open", "open", "open", "goto 1", "open", "open", "focus left")
    for workspace in "1", "3":
        run("goto " + workspace)
        before = on_screen(settle())
        if workspace == "3":
            run("goto 2")
        old = thalweg_pid()
        os.kill(old, signal.SIGKILL)
        replaced(old)
        key("logo", name=workspace)
        wait(lambda: on_screen(settle()) == before, f"the same picture\n{before}\n{on_screen(settle())}")


def special_restart():
    run("open", "open", "float", "open", "open", "stash", "send 3", "goto 3", "open", "goto 1", "focus left")
    settle()
    before, seen = state_lines(), set(on_screen(settle()))
    old = thalweg_pid()
    os.kill(old, signal.SIGKILL)
    replaced(old)
    wait(lambda: sorted(state_lines()) == sorted(before), f"windows back in place\n{before}\n{state_lines()}")
    wait(lambda: set(on_screen(settle())) == seen, "the same windows in view")
    old = thalweg_pid()
    key("logo", "shift", name="c")
    replaced(old)
    wait(lambda: sorted(state_lines()) == sorted(before), "windows back in place after a clean restart")
    #  Without thalweg river shows every window, so the pointer is over one for a moment
    pointer.move(400, 300)
    run("goto 5")
    old = thalweg_pid()
    os.kill(old, signal.SIGKILL)
    replaced(old)
    settle()
    assert state_lines()[0].startswith("5 "), f"on another workspace after a restart: {state_lines()[0]}"


def special_restart_layout():
    """The restart key keeps splits, sizes, places and fullscreen, also when windows come and go meanwhile"""
    def restart(meanwhile):
        os.kill(shell_pid(), signal.SIGSTOP)
        old = thalweg_pid()
        key("logo", "shift", name="c")
        time.sleep(0.3)
        meanwhile()
        os.kill(shell_pid(), signal.SIGCONT)
        replaced(old)

    run("open", "open", "splitv", "open", "open")
    key("logo", "shift", name="space")
    settle()
    with_mod(lambda: pointer.drag((960, 540), (300, 700)))
    key("logo", name="space")
    with_mod(lambda: pointer.drag((1500, 200), (1300, 100), RIGHT))
    pointer.move(WIDTH - 1, HEIGHT - 1)
    before = on_screen(settle())
    restart(lambda: None)
    wait(lambda: on_screen(settle()) == before, "the same picture")
    key("logo", name="f")
    wait(lambda: len(on_screen(settle())) == 1, "fullscreen")
    full = on_screen(settle())
    key("logo", name="2")
    open_window("E")
    restart(lambda: start_window("F"))
    wait(lambda: set(on_screen(settle())) == {"E", "F"}, "the new window beside E")
    key("logo", name="1")
    wait(lambda: on_screen(settle()) == full, "fullscreen on workspace 1")
    key("logo", name="f")
    wait(lambda: on_screen(settle()) == before, "the same picture after fullscreen")

    #  A window that closed meanwhile leaves no hole
    restart(opened["A"].kill)
    wait(lambda: set(on_screen(settle())) == {"B", "C", "D"}, "A gone")
    assert on_screen(settle())["B"][0][0] == 3 + BORDER, on_screen(settle())

    #  Nonsense in place of the layout is ignored, and gone afterwards
    old = thalweg_pid()
    open(state + ".tree", "w").write("nonsense" * 999)
    os.kill(old, signal.SIGKILL)
    replaced(old)
    wait(lambda: not os.path.exists(state + ".tree"), "the bad layout to go")
    wait(lambda: set(on_screen(settle())) == {"B", "C", "D"}, "the windows after a bad layout")


def special_restart_unnoticed():
    """Apps stay in fullscreen while thalweg restarts, and get no title bars"""
    a, b = apps()
    before = on_screen(settle())
    b.full(True)
    wait(lambda: set(on_screen(settle())) == {"B"}, "B in fullscreen")
    for i in range(5):
        a.states.clear()
        b.states.clear()
        old = thalweg_pid()
        key("logo", "shift", name="c")
        replaced(old)
        settle()
        assert set(on_screen(settle())) == {"B"}, "out of fullscreen"
        assert all(2 in s for s in b.states), f"B was told to leave fullscreen: {b.states}"
        assert all({5, 6, 7, 8} <= s for s in a.states), f"A was told that it is not tiled: {a.states}"
    #  After a crash fullscreen ends, also for the app
    old = thalweg_pid()
    os.kill(old, signal.SIGKILL)
    replaced(old)
    wait(lambda: on_screen(settle()) == before, "both windows after a crash")
    assert 2 not in b.states[-1], b.states


def special_launch():
    """The first window of a program opens where the program was started, even from a sandbox without its variables"""
    script = os.path.join(runtime, "bin")
    os.mkdir(script)
    foot = shutil.which("foot")
    with open(os.path.join(script, "foot"), "w") as out:
        out.write(f"""#!/bin/sh
[ -e {runtime}/second ] || {{ touch {runtime}/second; sleep 1; }}
env -i PATH="$PATH" WAYLAND_DISPLAY="$WAYLAND_DISPLAY" XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" HOME="$HOME" {foot} -c /dev/null -a first sleep 1
{foot} -c /dev/null -a second
:
""")
    os.chmod(os.path.join(script, "foot"), 0o755)
    keep_keyboard()
    key("logo", name="Return")
    key("logo", name="3")
    first = wait(lambda: [l for l in state_lines() if l.endswith(" first")], "the first window")
    assert first[0].split()[1:3] == ["1", "t"], first
    assert state_lines()[0].startswith("3 "), "the workspace changed"
    second = wait(lambda: [l for l in state_lines() if l.endswith(" second")], "the second window")
    assert second[0].split()[1] == "3", second


def special_first_frame():
    """A window that was about to draw its only frame when thalweg restarted does show up"""
    keep_keyboard()
    ghost = App(display(), COLOURS["A"] & 0xFF, once=2)
    wait(lambda: ghost.heard, "the first size")
    without_thalweg(lambda: None)
    if len(ghost.heard) == 1:  # river sent no second size, on which it would have drawn
        ghost.once = 1
        ghost.frame(ghost.heard[0])
    wait(lambda: len(state_lines()) == 2 and Shot().rect(COLOURS["A"]), "the window")


def special_lock():
    run("open", "open")
    lock = start("swaylock", "-c", "123456")
    wait(lambda: Shot().at(5, 5) == 0x123456, "the lock screen")
    without_thalweg(lambda: time.sleep(0.3))  # the next one has to hear of the lock too
    key("logo", name="q")
    key("logo", name="5")
    with_mod(lambda: pointer.drag((100, 100), (1500, 500)))
    lock.send_signal(signal.SIGUSR1)
    wait(lambda: Shot().at(5, 5) != 0x123456, "the end of the lock screen")
    pointer.move(WIDTH - 1, HEIGHT - 1)
    run("focus left", "focus right", "close")

    #  The lock key replaces a locker that crashed, by one in its default grey
    lock = start("swaylock", "-c", "123456")
    wait(lambda: Shot().at(5, 5) == 0x123456, "the lock screen")
    lock.kill()
    wait(lambda: Shot().at(5, 5) != 0x123456, "the crash")
    key("logo", name="Escape")
    wait(lambda: Shot().at(5, 5) == 0xA3A3A3, "another lock screen")


def special_repeat():
    run("open", "open", "open", "open", "focus right")
    subprocess.run(["wtype", "-M", "logo", "-M", "shift", "-P", "Right", "-s", "1000", "-p", "Right"], env=env, check=True)
    done.extend(["move right"] * 3)
    run("focus left")


def special_short_lived():
    """River 0.5.2 can crash when a window closes right after opening; thalweg has to prevent that"""
    run("open")
    for i in range(60):
        child = subprocess.Popen(["foot", "-c", "/dev/null", "true"], env=env, stdout=log, stderr=log)
        time.sleep(0.002 * i)
        child.kill()
        child.wait()
    assert river.poll() is None, "river died"
    run("open", "focus left")


def special_dialog():
    """A window of a fixed size floats in the middle, even if it only tells its size when it draws,
    and has a border unless it draws its own frame"""
    run("open", "open")
    before = on_screen(settle())
    for own_frame in False, True:
        dialog = Dialog(display(), 400, 200, COLOURS["F"] & 0xFF, own_frame)
        wait(lambda: Shot().rect(COLOURS["F"]), "the dialog")
        after = on_screen(settle())
        rect, look = after.pop("F")
        assert rect == ((WIDTH - 400) // 2, (HEIGHT - 200) // 2, 400, 200), rect
        assert (look == LOOKS["FOCUSED"]) != own_frame, f"own frame: {own_frame}, border: {look}"
        assert after["A"] == before["A"], "the dialog moved another window"
        dialog.sock.shutdown(socket.SHUT_RDWR)
        wait(lambda: not Shot().rect(COLOURS["F"]), "the end of the dialog")


def special_slow_app():
    """A window that takes its time does not hold up the focus"""
    run("open")
    x, y, *_ = settle().rect(COLOURS["A"])
    dialog = Dialog(display(), 400, 200, COLOURS["F"] & 0xFF, False)
    wait(lambda: Shot().rect(COLOURS["F"]), "the dialog")
    settle()
    dialog.stuck = True
    before = open(log.name).read().count("timeout occurred")
    for spot, focused in ((x + 6, y + 6), "A"), ((WIDTH // 2, HEIGHT // 2), "F"):
        pointer.move(*spot)
        wait(lambda: on_screen(settle())[focused][1] == LOOKS["FOCUSED"], f"focus on {focused}")
    assert open(log.name).read().count("timeout occurred") == before, "river waited for the window"

    #  It misses a new size, which river waits for, but only once
    key("logo", "shift", name="space")
    wait(lambda: open(log.name).read().count("timeout occurred") > before, "river to wait for the new size")
    settle()
    before = open(log.name).read().count("timeout occurred")
    for i in range(20):
        pointer.move(WIDTH - 100, HEIGHT // 2)
        pointer.move(100, HEIGHT // 2)
    wait(lambda: on_screen(settle())["A"][1] == LOOKS["FOCUSED"], "focus on the last window crossed")
    assert open(log.name).read().count("timeout occurred") == before, "river waited again"


def special_stubborn_app():
    """A floating window that keeps its size is not cropped or moved by dragging its corners"""
    run("open")
    Dialog(display(), 400, 200, COLOURS["F"] & 0xFF, False)
    x, y, w, h = place = wait(lambda: Shot().rect(COLOURS["F"]), "the dialog")
    for start, by in ((x + w - 5, y + h - 5), -90), ((x + 5, y + 5), 90):
        with_mod(lambda: pointer.drag(start, (start[0] + by, start[1] + by), RIGHT))
        now = settle().rect(COLOURS["F"])
        assert now == place, f"was at {place}, is at {now}"


def special_request():
    """thalwegmsg does what the keys do and sends any window anywhere; nonsense does nothing"""
    msg = os.path.join(os.path.dirname(thalweg), "thalwegmsg")

    def tell(*words, code=0):
        got = subprocess.run([msg, *words], env=env, capture_output=True, text=True)
        assert got.returncode == code, (words, got)
        return got.stdout

    def windows():
        return {app: (id, place, kind) for id, place, kind, app in (l.split(" ", 3) for l in tell().splitlines())}

    run("open", "open")
    old = thalweg_pid()
    junk = b"", b"0", b"11", b"999999", b"-3", b"x", b"send", b"send 0", b"send x 3", b"focus centre", b"close all", \
        b"run foot", b"exit-session", b"\0", b"send " + b"x" * 200 + b" 3"
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as out:
        for text in junk:
            out.sendto(text, state + ".sock")
    for words in ("nonsense",), ("focus", "centre"), ("send", "11"), ("run", "foot"), ("exit-session",):
        tell(*words, code=2)
    tell("focus", "left")
    done.append("focus left")
    run("open")
    assert windows()["C"][1:] == ("1", "t"), windows()
    tell("send", windows()["B"][0], "3")
    wait(lambda: windows()["B"][1] == "3", "B on workspace 3")
    done.append("send B 3")
    tell("split", "vertical")
    tell("send", "4")
    done.extend(["splitv", "send 4"])
    wait(lambda: windows()["C"][1] == "4", "C on workspace 4")
    tell("3")
    done.append("goto 3")
    wait(lambda: state_lines()[0].startswith("3 "), "workspace 3")
    tell("stash")
    done.append("stash")
    wait(lambda: windows()["B"][1:] == ("0", "s"), "B in the scratchpad")
    tell("send", windows()["B"][0], "4")
    done.append("send B 4")
    wait(lambda: windows()["B"][1] == "4", "B on workspace 4")
    tell("go-to", "4")
    tell("toggle-floating")
    done.extend(["goto 4", "float"])
    run("open", "goto 1", "goto 4", "focus left")
    assert thalweg_pid() == old, "thalweg restarted"
    assert os.sched_getscheduler(old) & os.SCHED_RESET_ON_FORK, "programs inherit thalweg's priority"
    second = subprocess.run([thalweg], env=env, capture_output=True, timeout=4)
    assert second.returncode, "two at once"
    tell("5")
    wait(lambda: state_lines()[0].startswith("5 "), "commands after starting another thalweg")


def special_hang():
    """Stuck writing to a pipe nobody reads, thalweg has to kill itself"""
    run("open", "open")
    old = thalweg_pid()
    os.mkfifo(state + ".new")
    key("logo", name="2")
    time.sleep(4)
    assert thalweg_pid() == old, "gave up too early"
    os.unlink(state + ".new")
    wait(lambda: thalweg_pid() not in (0, old), "thalweg to give up")
    wait(lambda: len(state_lines()) == 3, "windows back in place")


def special_exit():
    """Ask and answer in one wtype call: the prompt closes when its keyboard is unplugged"""
    run("open")
    ask = "-M logo -M shift -k e -m shift -m logo -s 1000".split()
    for answer in ("-k Escape", "-k Return", "no -s 300 -k Return"):
        subprocess.run(["wtype", *ask, *answer.split()], env=env, check=True)
        time.sleep(0.5)
        assert river.poll() is None, f"{answer} ended the session"
    run("open", "focus left")
    subprocess.run(["wtype", *ask, "yes", "-s", "300", "-k", "Return"], env=env, check=True)
    wait(lambda: river.poll() is not None, "the end of the session")


SWAY = """
default_border pixel 2
default_floating_border pixel 2
gaps inner 3
floating_modifier Mod4 normal
client.focused #285577 #285577 #ffffff #285577 #285577
client.focused_inactive #5f676a #5f676a #ffffff #5f676a #5f676a
client.unfocused #222222 #222222 #ffffff #222222 #222222
output * resolution 1920x1080
output * bg #000000 solid_color
bindsym Mod4+v splitv
bindsym Mod4+Shift+space floating toggle
exec echo $WAYLAND_DISPLAY >READY
"""

CASES = [
    "special_hang", "special_exit", "special_restart", "special_lock", "special_repeat", "special_short_lived",
    "special_dialog", "special_slow_app", "special_stubborn_app", "special_request",
    "special_drag_and_drop", "special_undrawn", "special_stall", "special_screen_off", "special_disk_full",
    "special_restart_order", "special_restart_layout", "special_restart_unnoticed", "special_launch",
    "special_first_frame",
    "open, open, open, focus left, move left, move down",
    "open, open, splitv, open, parent, move left, splith, open",
    "open, open, toggle, open, focus up, close, toggle",
    "open, open, open, drag A 1440 540, drag B 960 1070",
    "open, open, splitv, open, drag A 1440 1070, drag C 5 540",
    "open, open, open, full, focus left, full, full",
    "open, open, float, layer, layer, float",
    "open, float, open, open, next, next, next, next",
    "open, open, open, stash, stash, show, show, show",
    "open, open, send 3, goto 3, open, goto 1, goto 3, move left",
    "open, float, open, open, focus left, drag B 1900 540",
]


def main():
    """Run each case on its own river, a few at a time"""
    shots = [tempfile.mkdtemp(prefix="shots-") for _ in range(2)]
    #  The slowest first
    jobs = [(thalweg, "special_mouse " + shots[0]), ("sway", "special_mouse " + shots[1])] + [(thalweg, c) for c in CASES]

    def one(job):
        done = subprocess.run([sys.executable, __file__, job[0], tree_test, job[1]], capture_output=True, text=True)
        print("ok  " if done.returncode == 0 else "FAIL", job[1], flush=True)
        if done.returncode:
            print(done.stderr[-1500:], flush=True)
        return done.returncode == 0

    with concurrent.futures.ThreadPoolExecutor(5) as pool:
        good = all(list(pool.map(one, jobs)))
    names = sorted(set(os.listdir(shots[0])) | set(os.listdir(shots[1])))
    different = 0
    for name in names:
        ours, theirs = (open(p, "rb").read() if os.path.exists(p) else b""
                        for p in (os.path.join(d, name) for d in shots))
        if ours != theirs:
            off = [i // 3 for i, (a, b) in enumerate(zip(ours, theirs)) if abs(a - b) > 1]
            if off or len(ours) != len(theirs):
                different += 1
                xs, ys = [i % WIDTH for i in off], [i // WIDTH for i in off]
                print(f"unlike sway: {name}: {len(off)} bytes" + (
                    f" within {min(xs)},{min(ys)} to {max(xs)},{max(ys)}" if off else ", one is missing"))
    print(f"mouse: {len(names) - different} of {len(names)} screenshots are the same as sway's")
    if good and names and not different:
        for d in shots:
            shutil.rmtree(d)
        print("on river: ok")
    else:
        print("screenshots left in", *shots)
        sys.exit(1)


if len(sys.argv) < 4:
    shutil.rmtree(runtime)
    main()
    sys.exit()

river, failed = None, False
try:
    ready = os.path.join(runtime, "ready")
    if sys.argv[1] == "sway":
        config = os.path.join(runtime, "config")
        open(config, "w").write(SWAY.replace("READY", ready))
        river = subprocess.Popen(["sway", "-c", config], env=env, stdout=log, stderr=log, start_new_session=True)
    else:
        river = subprocess.Popen(
            ["river", "-no-xwayland", "-log-level", "info", "-c",
             f"export PATH={runtime}/bin:$PATH; echo $WAYLAND_DISPLAY $$ >{ready}; while kill -0 $PPID; do {thalweg} || sleep 0.1; done"],
            env=env, stdout=log, stderr=log, start_new_session=True)
    env["WAYLAND_DISPLAY"] = wait(lambda: os.path.exists(ready) and open(ready).read().split(), "river")[0]
    state = os.path.join(runtime, "thalweg-" + env["WAYLAND_DISPLAY"])
    if sys.argv[1] != "sway":
        subprocess.run(["wlr-randr", "--output", "HEADLESS-1", "--custom-mode", f"{WIDTH}x{HEIGHT}"], env=env, check=True)
        wait(lambda: os.path.exists(state), "thalweg")
    pointer = Pointer(os.path.join(runtime, env["WAYLAND_DISPLAY"]), WIDTH, HEIGHT)
    pointer.move(WIDTH - 1, HEIGHT - 1)

    for case in sys.argv[3:]:
        if case.startswith("special_"):
            name, *rest = case.split()
            globals()[name](*rest)
        else:
            run(*case.split(", "))
except BaseException:
    failed = True
    if "WAYLAND_DISPLAY" in env:
        subprocess.run(["grim", os.path.join(runtime, "screen.png")], env=env)
    print("log and screenshot left in", runtime, file=sys.stderr)
    raise
finally:
    for child in children:
        child.kill()
    if river and river.poll() is None:
        os.killpg(river.pid, signal.SIGTERM)  # sway can be a wrapper that does not take the real one along
        river.wait()
    if not failed:
        shutil.rmtree(runtime, ignore_errors=True)
