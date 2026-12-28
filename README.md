# thalweg

A window manager for the [river](https://codeberg.org/river/river) Wayland compositor that behaves like sway, minus the tabs, stacking and bar. It's written in Ada, for one user with one screen.

- Splits, floating windows, the scratchpad and workspaces follow sway's rules. So does dragging a tiled window, including the see-through rectangle that shows where it will land.
- The layout core (`src/space`, `src/tree`) is written in SPARK, the provable subset of Ada. The proofs cover two things: the core has no runtime errors, and tiles fill their row without holes or overlap.
- There is no config file. Settings are compiled in from `src/settings.ads`.

## Build

```sh
nix-build -E '(import <nixpkgs> { }).callPackage ./package.nix { }'
```

This also runs the layout tests and the proofs. To use your own settings, pass the text of your `settings.ads` as `settings`.

Without Nix, run `build.sh`. The comment at the top lists what it needs.

## Run

Run thalweg in a loop, because Super+Shift+c restarts it by quitting:

```sh
river -c 'while [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]; do thalweg; sleep 0.2; done'
```

After a restart, windows go back to the workspace they were on.

GTK apps draw their own title bar on plain river. `river-ssd.patch` stops that, and the Nix package has a patched river as `river`.

## Test

Both tests run in their own headless session, so they won't touch yours.

```sh
tests/on_river.py obj/thalweg obj/core/tree_test   # thalweg on river; mouse screenshots must match sway's
tests/like_sway.py obj/core/tree_test              # random commands, same layout as sway
```

The layout rules are ported from [sway](https://github.com/swaywm/sway), copyright Drew DeVault and contributors, under the MIT licence in `LICENSE.sway`.
