{
  cvc5,
  gnat15,
  gnat15Packages,
  lib,
  river,
  stdenv,
  wayland,
  wayland-protocols,
  wayland-scanner,
  writeText,
  z3,
  # The text of an Ada package like src/settings.ads, which it replaces
  settings ? null,
}:
let
  inherit (gnat15Packages) gnatprove gprbuild;

  only =
    files:
    lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions files;
    };

  # On its own, so that new settings do not need new proofs
  checkedCore = stdenv.mkDerivation {
    name = "thalweg-core-checks";
    src = only [
      ./src/space.adb
      ./src/space.ads
      ./src/tree.adb
      ./src/tree.ads
      ./tests/core.gpr
      ./tests/tree_test.adb
    ];
    nativeBuildInputs = [
      cvc5
      gnat15
      gnatprove
      gprbuild
      z3
    ];
    buildPhase = ''
      export OBJ=$PWD/obj
      gprbuild -q -p -P tests/core.gpr
      obj/core/tree_test
      # gnatprove also succeeds when it finds no solver to ask
      command -v z3 cvc5
      gnatprove -P tests/core.gpr -u space.adb -u tree.adb -j$NIX_BUILD_CORES
    '';
    installPhase = "cp obj/core/gnatprove/gnatprove.out $out";
  };
in
stdenv.mkDerivation {
  pname = "thalweg";
  version = "0.1.0";
  src = only [
    ./build.sh
    ./src
    ./thalweg.gpr
    ./tools
  ];
  nativeBuildInputs = [
    gnat15
    gprbuild
  ];
  buildInputs = [ wayland ];

  RIVER_PROTOCOLS = "${river}/share/river-protocols/stable";
  WAYLAND_PROTOCOLS = "${wayland-protocols}/share/wayland-protocols";
  WAYLAND_XML = "${lib.getOutput "out" wayland-scanner}/share/wayland/wayland.xml";

  postPatch = lib.optionalString (settings != null) ''
    cp ${writeText "settings.ads" settings} src/settings.ads
  '';
  buildPhase = "sh build.sh";
  installPhase = ''
    install -D -t $out/bin obj/thalweg obj/thalwegmsg
    ln -s ${checkedCore} $out/proofs
  '';

  passthru = {
    inherit checkedCore;
    river = river.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./river-ssd.patch ];
    });
  };
  meta.mainProgram = "thalweg";
}
