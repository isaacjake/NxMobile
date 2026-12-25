#!/usr/bin/env bash
# scripts/install-engine-from-ipa.sh [<ipa-path-or-url>] -- a stand-in for scripts/fetch-engine-inputs.sh when the pinned engine-inputs pre-release (sidestore/engine-inputs.env) is not
# published: it takes the prebuilt ENGINE half from the official iBuilder 0.2.6 IPA instead, and installs it where scripts/package-ipa.sh looks for it (IBUILDER_ENGINE_NEXT=1):
#   dist/host-next/{host-prebuilt-loadable-ios.dylib,HOST-MANIFEST.txt}, dist/frameworks/device/{RyujinxShaderBridge.framework,.bridge-stamp}, dist/font/, target/engine-inputs/engine
#
# Why this is the same engine half: the 0.2.6 IPA's HyperBuild.plist says shader chain 802d58183c87 and engine "next (nxnative c0c465fae981 + NX2Apple 65e00769)", the chain and the engine
# scripts/rust-shader-chain.txt and scripts/lib-engine-next.sh name, and this checkout's engine-patches-next/ is byte for byte the v0.2.6 tag's (pinned below as PATCHES_SHA256: a checkout
# whose patches changed is refused, since the IPA's host was not built from them).
#
# What it cannot give back, and how it is handled:
#   * dm/gfx/nvn/dmsh_chain.h and dm/gfx/tools/dmsh_xlate/Program.cs are not in an IPA. dmsh_chain.h is only ever read for its DMSH_CHAIN line, written here from the host's own chain.
#     Program.cs only enters the bridge's stamp (scripts/lib-bridge-stamp.sh counts a missing file as "-"): the stamp is computed here with the same function package-ipa.sh uses, so the
#     prebuilt bridge is kept, not rebuilt.
#   * HOST-MANIFEST.txt (the list of patches the host was built from) is not in an IPA. It is written here from this checkout's patches, which is true only because they are v0.2.6's (above).
#   * The IPA's host had its build paths scrubbed and was signed again after its HyperBuild.plist was written, so its sha256, and the framework id derived from it, differ from the official
#     IPA's: games built by the official 0.2.6 app are offered a rebuild once in this one. The engine code is the same.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IPA_NAME=iBuilder-0.2.6.ipa
IPA_SHA256=c2d4105a338a1bc3cdd1d042bd3346a7054ffce13980da4a5690c91e1c89a057
PATCHES_SHA256=a9db9eb4d3cec2aa7e5b08be297d0963136c5f85d3f937becfe9afcf6e3ad0bf
SRC="${1:-https://github.com/Absenti/iBuilder/releases/download/v0.2.6/$IPA_NAME}"
die() { echo "install-engine-from-ipa: FAIL: $*" >&2; [ -n "${GITHUB_ACTIONS:-}" ] && echo "::error::install-engine-from-ipa: $*"; exit 1; }

# the patches the IPA's host was built from must be this checkout's
GOT_PATCHES="$(cd "$ROOT" && find engine-patches-next -type f -name '*.patch' | LC_ALL=C sort | while IFS= read -r f; do printf '%s  %s\n' "$(shasum -a 256 < "$f" | cut -d' ' -f1)" "$f"; done | shasum -a 256 | cut -d' ' -f1)"
[ "$GOT_PATCHES" = "$PATCHES_SHA256" ] || die "engine-patches-next/ is not v0.2.6's (listing sha256 $GOT_PATCHES): the $IPA_NAME host was not built from it; build the engine half (docs/BUILDING.md)"

DL="$ROOT/target/deps/dl"; mkdir -p "$DL"
case "$SRC" in
  http://*|https://*)
    IPA="$DL/$IPA_NAME"
    if [ ! -f "$IPA" ]; then
      echo "install-engine-from-ipa: downloading $SRC" >&2
      curl -fsSL --retry 3 -o "$IPA.part" "$SRC" && mv "$IPA.part" "$IPA" || die "download failed: $SRC"
    fi ;;
  *) IPA="$SRC"; [ -f "$IPA" ] || die "no file $IPA" ;;
esac
GOT="$(shasum -a 256 "$IPA" | cut -d' ' -f1)"
[ "$GOT" = "$IPA_SHA256" ] || die "$IPA has sha256 $GOT, expected $IPA_SHA256 (the official $IPA_NAME)"

X="$ROOT/target/engine-inputs"
rm -rf "$X"; mkdir -p "$X/ipa"
unzip -q "$IPA" 'Payload/HyperCore.app/host-prebuilt.dylib' 'Payload/HyperCore.app/HyperBuild.plist' \
  'Payload/HyperCore.app/Frameworks/RyujinxShaderBridge.framework/*' 'Payload/HyperCore.app/dm/*' -d "$X/ipa"
APP="$X/ipa/Payload/HyperCore.app"
[ -f "$APP/host-prebuilt.dylib" ] && [ -d "$APP/dm/games" ] && [ -d "$APP/Frameworks/RyujinxShaderBridge.framework" ] || die "$IPA_NAME lacks the host, dm/games or the shader bridge"

# the chain: the IPA's, the host's own strings, and the one the Rust stage 3 implements must agree
CHAIN="$(sed -n 's:.*<key>shader_chain</key><string>\([0-9a-f]*\)</string>.*:\1:p' "$APP/HyperBuild.plist" | head -1)"
RUST_CHAIN="$(grep -v '^#' "$ROOT/scripts/rust-shader-chain.txt" | head -1 | tr -d '[:space:]')"
[ "$CHAIN" = "$RUST_CHAIN" ] || die "$IPA_NAME carries the shader chain $CHAIN, scripts/rust-shader-chain.txt says $RUST_CHAIN"
# grep -q stops reading at the first match and strings then dies of SIGPIPE: under pipefail that would read as a failure, hence the || true (as in package-ipa.sh)
{ strings -a "$APP/host-prebuilt.dylib" 2>/dev/null || true; } | grep -qxF "$CHAIN" || die "the host of $IPA_NAME does not carry its chain $CHAIN"

# the engine tree scripts/bundle-data.sh reads: the IPA's dm/ (game tables, host and gfx sources), plus dmsh_chain.h
mkdir -p "$X/engine"
cp -R "$APP/dm" "$X/engine/dm"
rm -rf "$X/engine/dm/font"
mkdir -p "$X/engine/dm/gfx/nvn"
printf '/* written by scripts/install-engine-from-ipa.sh from %s (the file is not in an IPA; only its chain is read) */\n#define DMSH_CHAIN "%s"\n' "$IPA_NAME" "$CHAIN" \
  > "$X/engine/dm/gfx/nvn/dmsh_chain.h"

# the host and its manifest
mkdir -p "$ROOT/dist/host-next"
cp "$APP/host-prebuilt.dylib" "$ROOT/dist/host-next/host-prebuilt-loadable-ios.dylib"
HOST_SHA="$(shasum -a 256 "$ROOT/dist/host-next/host-prebuilt-loadable-ios.dylib" | cut -d' ' -f1)"
{
  echo "# host manifest written by scripts/install-engine-from-ipa.sh: the host is the official $IPA_NAME's (sha256 $IPA_SHA256),"
  echo "# built by its maintainer from engine-patches-next/ of the v0.2.6 tag, which this checkout's is (listing sha256 $PATCHES_SHA256)"
  echo "host:"
  echo "  device  $HOST_SHA  host-prebuilt-loadable-ios.dylib (from $IPA_NAME)"
  echo "patches:"
  for p in "$ROOT"/engine-patches-next/0[456]*.patch; do [ -f "$p" ] && echo "  engine-patches/$(basename "$p")  $(shasum -a 256 "$p" | cut -d' ' -f1)"; done
  for p in "$ROOT"/engine-patches-next/host/00[0-9][0-9]-*.patch; do [ -f "$p" ] && echo "  paches/$(basename "$p")  $(shasum -a 256 "$p" | cut -d' ' -f1)"; done
  for sub in load base; do
    for p in "$ROOT/engine-patches-next/$sub"/*.patch; do [ -f "$p" ] && echo "  $sub/$(basename "$p")  $(shasum -a 256 "$p" | cut -d' ' -f1)"; done
  done
} > "$ROOT/dist/host-next/HOST-MANIFEST.txt"

# the shader bridge, with the stamp package-ipa.sh will compute for this checkout and this tree
mkdir -p "$ROOT/dist/frameworks/device"
rm -rf "$ROOT/dist/frameworks/device/RyujinxShaderBridge.framework"
cp -R "$APP/Frameworks/RyujinxShaderBridge.framework" "$ROOT/dist/frameworks/device/"
rm -rf "$ROOT/dist/frameworks/device/RyujinxShaderBridge.framework/_CodeSignature"
. "$ROOT/scripts/lib-bridge-stamp.sh"
bridge_stamp "$ROOT" "$X/engine" 1 > "$ROOT/dist/frameworks/device/.bridge-stamp"

# the shared-font stand-ins and their licence
mkdir -p "$ROOT/dist/font"
cp "$APP/dm/font/"*.ttf "$ROOT/dist/font/"
for lic in "$APP/dm/font/"LICENSE*; do [ -f "$lic" ] && cp "$lic" "$ROOT/dist/font/"; done

rm -rf "$X/ipa"
echo "install-engine-from-ipa: shader chain $CHAIN, $(ls "$X/engine/dm/games" | wc -l | tr -d ' ') game folders, host $HOST_SHA; export IBUILDER_ENGINE_NEXT_DM=$X/engine" >&2
