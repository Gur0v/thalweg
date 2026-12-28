# thalweg

A tiling window manager for the [river](https://codeberg.org/river/river) Wayland compositor, written in Ada. If you know sway, you already know how it works. It has no tabs or stacking.

You split windows by hand, float them, spread them over ten workspaces or hide them in a scratchpad. You can also drag a tiled window with the mouse, and a see-through rectangle shows where it will land.

## Try it

```sh
nix-build -E '(import <nixpkgs> { }).callPackage ./package.nix { }' -A river -A out
```

Then, from a TTY:

```sh
PATH=$PWD/result/bin:$PWD/result-2/bin:$PATH
river -c 'while kill -0 $PPID; do thalweg || sleep 0.2; done'
```

The loop starts thalweg again when you restart it. Your windows stay open and where they were. After a crash they only keep their workspaces.

The first window of a program opens on the workspace where you started it, even if you have moved on.

This builds river with a small patch, `river-ssd.patch`. It stops GTK apps from drawing their own title bars, and a slow app no longer holds up a focus change. Plain river works too.

Without Nix, run `build.sh`. The comment at the top lists what it needs.

## Keys

| Keys | Action |
| --- | --- |
| Super + Return | open a terminal (foot) |
| Super + d | open the launcher (fuzzel) |
| Super + arrows | move focus |
| Alt + Tab | focus the next window on the workspace |
| Super + Shift + arrows | move the window |
| Super + 1 to 0 | go to a workspace |
| Super + Shift + 1 to 0 | send the window to a workspace |
| Super + b, Super + v | put the next window beside or below |
| Super + e | switch between beside and below |
| Super + a | focus the parent |
| Super + f | fullscreen |
| Super + q | close |
| Super + Shift + Space | float or tile the window |
| Super + Space | move focus between floating and tiled windows |
| Super + Shift + - | hide the window in the scratchpad |
| Super + - | show the scratchpad |
| Super + left drag | move a window |
| Super + right drag | resize a window |
| Super + Escape | lock the screen (swaylock) |
| Super + Shift + c | restart thalweg |
| Super + Shift + e | end the session |

## Scripts

`thalwegmsg` does from a script what the keys do:

```sh
thalwegmsg focus left
thalwegmsg send 3        # the focused window
thalwegmsg go-to 3
```

Without arguments it lists the windows, the focused one first: ID, workspace, kind (`t` tiled, `f` floating, `s` scratchpad) and app. A window hidden in the scratchpad is on workspace 0. With an ID you can send any window somewhere, and your focus stays where it is. This moves everything from workspace 2 to 5:

```sh
thalwegmsg | awk '$2 == 2 { print $1 }' | while read -r id; do thalwegmsg send "$id" 5; done
```

`thalwegmsg help` lists all commands. It cannot start programs or end the session, and it does nothing while the screen is locked.

## Settings

There is no config file. Edit `src/settings.ads` and rebuild, or pass your own version of its text to `package.nix` as `settings`.

## Limits

thalweg is made for one screen. It has no touch gestures and no bar of its own.

## Development

The layout code is written in SPARK, the provable subset of Ada. The Nix build proves that it has no runtime errors and that tiles fill their row without holes or overlap.

Two tests compare thalweg with sway. They run in their own headless sessions, so they won't touch yours.

```sh
tests/on_river.py obj/thalweg obj/core/tree_test   # mouse screenshots must match sway's
tests/like_sway.py obj/core/tree_test              # random commands must give sway's layout
```

## Licence

See `LICENSE`. The layout rules are ported from [sway](https://github.com/swaywm/sway), copyright Drew DeVault and contributors, under the MIT licence in `LICENSE.sway`.
