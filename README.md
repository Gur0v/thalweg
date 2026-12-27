# thalweg

A window manager for the [river](https://codeberg.org/river/river) Wayland compositor that behaves like sway, without tabs, stacks and a bar. Written in Ada, for one user and one screen.

- Rows, columns, floating windows, scratchpad and workspaces follow sway's rules, down to where a dragged window lands and the rectangle that shows it.
- The layout core (`src/space`, `src/tree`) is SPARK. It is proven free of runtime errors, and tiles are proven to fill their row without holes or overlap.
- Settings are Ada too: `src/settings.ads`. There is no config file.

## Build

```sh
nix-build -E '(import <nixpkgs> { }).callPackage ./package.nix { }'
```

This also runs the layout tests and the proofs. To use your own settings, pass their text as `settings`.

Without Nix, `build.sh` says what it needs.

## Run

River has to start thalweg again when it stops, which is also what Super+Shift+c relies on:

```sh
river -c 'while [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]; do thalweg; sleep 0.2; done'
```

Windows return to their workspace after a restart.

## Test

Both run in a private headless session and never touch yours.

```sh
tests/on_river.py obj/thalweg obj/core/tree_test   # the real thing, compared with sway pixel by pixel
tests/like_sway.py obj/core/tree_test              # random commands, compared with sway
```

The layout rules are ported from [sway](https://github.com/swaywm/sway), copyright Drew DeVault and contributors, under the MIT licence in `LICENSE.sway`.
