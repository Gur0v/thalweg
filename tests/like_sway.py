#!/usr/bin/env python3
"""Run the same random commands in a private headless sway and in the tree, and compare.

usage: like_sway.py TREE_TEST [COMMANDS|-] [SEED]     needs sway, foot and wtype on PATH

The rules come from sway commit eef8ae5. Release 1.12 differs from it in a few places:
it reverses windows when it flattens a split and does not wrap focus between floating ones.
"""
import json, os, random, re, shutil, signal, socket, struct, subprocess, sys, tempfile, time

from pointer import Pointer

runtime = tempfile.mkdtemp(prefix="like-sway-")
os.chmod(runtime, 0o700)
env = {
    "PATH": os.environ["PATH"], "HOME": runtime, "XDG_RUNTIME_DIR": runtime, "SHELL": "/bin/sh",
    "WLR_BACKENDS": "headless", "WLR_RENDERER": "pixman", "WLR_LIBINPUT_NO_DEVICES": "1",
}
config = os.path.join(runtime, "config")
with open(config, "w") as f:
    f.write("""
xwayland disable
output HEADLESS-1 mode 1920x1080
default_border pixel 2
default_floating_border pixel 2
gaps inner 3
focus_wrapping yes
focus_follows_mouse no
floating_modifier Mod4 normal
workspace number 1
""")


def find(pattern):
    for _ in range(100):
        for name in os.listdir(runtime):
            if re.fullmatch(pattern, name):
                return os.path.join(runtime, name)
        time.sleep(0.05)
    sys.exit("sway did not start")


def msg(command, kind=0):
    """One request over sway's IPC socket"""
    data = command.encode()
    ipc.sendall(b"i3-ipc" + struct.pack("=II", len(data), kind) + data)
    size, _ = struct.unpack("=II", read(14)[6:])
    return json.loads(read(size))


def read(size):
    data = b""
    while len(data) < size:
        more = ipc.recv(size - len(data))
        if not more:
            raise RuntimeError("sway died")
        data += more
    return data


def tree():
    return msg("", 4)


def windows(node):
    return [n for n in every(node) if n.get("pid")]


def current(root):
    for output in root["nodes"]:
        if output["name"] == "HEADLESS-1":
            shown = output["current_workspace"]
            return next(w for w in output["nodes"] if w["name"] == shown)


def show(node, floating=False, sizes=False):
    mark = "*" if node["focused"] else ""
    r = node["rect"]
    if node.get("pid"):
        size = "" if floating and not sizes else f"({r['x']},{r['y']} {r['width']}x{r['height']})"
        return mark + node["app_id"] + size
    text = mark + ("V[" if node["layout"] == "splitv" else "H[")
    text += " ".join(show(c, floating, sizes) for c in node["nodes"]) + "]"
    return text + "".join(" +" + show(c, True, sizes) for c in node["floating_nodes"])


def same(a, b):
    """Equal but for floating sizes, split rectangles and a pixel of rounding"""
    b = re.sub(r"\](\([^)]*\))", "]", b)
    head, *floats = b.split(" +")
    b = " +".join([head] + [re.sub(r"\([^)]*\)", "", x) for x in floats])
    number = re.compile(r"\d+")
    return number.sub("#", a) == number.sub("#", b) and all(
        abs(int(x) - int(y)) <= 1 for x, y in zip(number.findall(a), number.findall(b)))


def do(command):
    verb, *rest = command.split()
    count = len(windows(tree()))
    if verb == "open":
        name = chr(ord("A") + do.opened % 26)
        do.opened += 1
        do.children.append(subprocess.Popen(["foot", "-c", "/dev/null", "-o", "resize-by-cells=no",
                                             "-o", "initial-window-size-pixels=700x500", "-a", name, "sleep", "10000"], env=env,
                                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        wait(lambda: len(windows(tree())) == count + 1)
    elif verb == "close":
        focus = [n for n in every(tree()) if n["focused"]]
        gone = len(windows(focus[0])) if focus else 0
        if gone:
            msg("kill")
            wait(lambda: len(windows(tree())) == count - gone)
    elif verb == "move" and any(n["focused"] for n in current(tree())["floating_nodes"]):
        pass  # thalweg does not move floating windows with keys
    elif verb == "drag":
        name, x, y = rest
        source = next((w["rect"] for t in current(tree())["nodes"] for w in windows(t) if w["app_id"] == name), None)
        if source:
            time.sleep(0.15)  # until the windows are where sway says they are
            pointer.drag((source["x"] + 8, source["y"] + 8), (int(x), int(y)))
    elif verb == "send" and len(rest) == 2:
        msg(f'[app_id="^{rest[0]}$"] move container to workspace number {rest[1]}')
    else:
        msg({"focus": "focus " + "".join(rest), "move": "move " + "".join(rest), "parent": "focus parent",
             "splith": "splith", "splitv": "splitv", "toggle": "layout toggle split", "float": "floating toggle",
             "layer": "focus mode_toggle", "stash": "move scratchpad", "show": "scratchpad show",
             "goto": "workspace number " + "".join(rest),
             "send": "move container to workspace number " + "".join(rest)}[verb])


do.opened, do.children = 0, []


def every(node):
    yield node
    for child in node["nodes"] + node["floating_nodes"]:
        yield from every(child)


def wait(ready):
    for _ in range(200):
        if ready():
            return
        time.sleep(0.01)
    raise RuntimeError("sway did not get there")


def covers(r, x, y, slack=15):
    return (r["x"] - slack <= x < r["x"] + r["width"] + slack
            and r["y"] - slack <= y < r["y"] + r["height"] + slack)


def pick(rng):
    root = tree()
    here = current(root)
    tiled = [w for w in windows(here) if not any(w in windows(f) for f in here["floating_nodes"])]
    side = rng.choice(["left", "right", "up", "down"])
    choices = ["open"] * (12 if len(windows(root)) < 7 else 0) + ["close"] * (5 if tiled else 0)
    choices += [f"focus {side}"] * 8 + [f"move {side}"] * 18
    choices += ["parent"] * 6 + ["splith"] * 4 + ["splitv"] * 5 + ["toggle"] * 5
    choices += ["layer"] * 2 + [f"goto {rng.randint(1, 3)}"] * 2 + [f"send {rng.randint(1, 3)}"] * 3
    if windows(root):
        choices += ["float"] * 3 + ["stash"] * 2 + ["show"] * 3
    names = [w["app_id"] for w in windows(root)]
    to = str(rng.randint(1, 3))
    there = [w["app_id"] for space in every(root) if space["type"] == "workspace" and space["name"] == to for w in windows(space)]
    #  sway moves a window that is there already to the end, thalweg leaves it alone
    if once := [n for n in names if names.count(n) == 1 and n not in there]:
        choices += [f"send {rng.choice(once)} {to}"] * 4
    x, y = rng.randint(5, 1914), rng.randint(5, 1074)
    #  floating windows are not the same size in both, so keep off them
    free = [w for w in tiled if not any(
        covers(f["rect"], *at) for f in here["floating_nodes"]
        for at in ((x, y), (w["rect"]["x"] + 8, w["rect"]["y"] + 8)))]
    if free:
        choices += [f"drag {rng.choice(free)['app_id']} {x} {y}"] * 14
    return rng.choice(choices)


sway = subprocess.Popen(["sway", "-c", config], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                        start_new_session=True)
bad = 0
try:
    ipc = socket.socket(socket.AF_UNIX)
    ipc.connect(find(r"sway-ipc\..*\.sock"))
    env["WAYLAND_DISPLAY"] = os.path.basename(find(r"wayland-\d+"))
    #  Mod stays held for the whole run, so that every drag counts as Mod+drag
    do.children.append(subprocess.Popen(["wtype", "-M", "logo", "-s", "2000000"], env=env))
    time.sleep(0.5)
    pointer = Pointer(os.path.join(runtime, env["WAYLAND_DISPLAY"]), 1920, 1080)
    ours = subprocess.Popen([sys.argv[1], "1080"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    script = [l.strip() for l in sys.stdin] if sys.argv[2:3] == ["-"] else None
    count = len(script) if script else int(sys.argv[2]) if len(sys.argv) > 2 else 200
    rng = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1)
    before, done = "", []
    for i in range(count):
        command = script[i] if script else pick(rng)
        done.append(command)
        do(command)
        time.sleep(0.02)
        ours.stdin.write(command + "\n")
        ours.stdin.flush()
        mine = ours.stdout.readline().strip()
        theirs = show(current(tree()))
        if not same(theirs, mine):
            print(f"{', '.join(done)}\nstep {i}: {command}\n  before  {before}\n  sway    {show(current(tree()), sizes=True)}\n  thalweg {mine}")
            bad = 1
            break
        before = show(current(tree()), sizes=True)
    else:
        print(f"like sway: {count} commands, no difference")
except (OSError, RuntimeError) as error:
    if sway.poll() is None and "hung up" not in str(error) and "died" not in str(error):
        raise
    print(f"sway crashed on command {len(done)}, no difference before that: {done[-1]}")
finally:
    for child in do.children:
        child.kill()
    if sway.poll() is None:
        os.killpg(sway.pid, signal.SIGTERM)  # sway can be a wrapper that does not take the real one along
    sway.wait()
    shutil.rmtree(runtime, ignore_errors=True)
sys.exit(bad)
