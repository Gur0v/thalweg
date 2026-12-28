#!/bin/sh
# Generate the protocol bindings, then build. Needs gprbuild, GNAT, libwayland-client and
# these three paths, which package.nix shows how to find.
set -e
: "${RIVER_PROTOCOLS:?}" "${WAYLAND_PROTOCOLS:?}" "${WAYLAND_XML:?}"
export OBJ="${OBJ:-$PWD/obj}"
gprbuild -q -p -P tools/wlgen.gpr
mkdir -p "$OBJ/generated"
"$OBJ/wlgen/wlgen" "$OBJ/generated" "$WAYLAND_XML" "$RIVER_PROTOCOLS"/*.xml \
  "$WAYLAND_PROTOCOLS/stable/viewporter/viewporter.xml" \
  "$WAYLAND_PROTOCOLS/stable/tablet/tablet-v2.xml" \
  "$WAYLAND_PROTOCOLS/staging/single-pixel-buffer/single-pixel-buffer-v1.xml" \
  "$WAYLAND_PROTOCOLS/staging/cursor-shape/cursor-shape-v1.xml"
gprbuild -q -p -P thalweg.gpr
