#!/usr/bin/env bash
# Builds MacDualMiner.app with both mining engines bundled inside.
#
#   scripts/build-app.sh            → build/MacDualMiner.app (+ build/MacDualMiner-<version>.zip)
#   INSTALL=1 scripts/build-app.sh  → also copies the app to /Applications
#
# Requirements: Apple Silicon Mac, macOS 15+, Xcode or Xcode Command Line Tools (swift, clang, git, python3),
#               and Rust (https://rustup.rs) for the Quantus and XELIS miners.
set -euo pipefail

XMRIG_VERSION="${XMRIG_VERSION:-6.26.0}"
KAWPOW_REPO="${KAWPOW_REPO:-https://github.com/imperatormk/kawpow-metal.git}"
KAWPOW_COMMIT="${KAWPOW_COMMIT:-e9f504773b8613188d0b303b4533504d866be47e}"
# ethminer-m1 (GPL-3) publishes no checksums, so we pin the SHA-256 of the release binary.
ETHMINER_TAG="${ETHMINER_TAG:-v0.19.0-alpha.0-m1}"
ETHMINER_URL="${ETHMINER_URL:-https://github.com/gyf304/ethminer-m1/releases/download/$ETHMINER_TAG/ethminer-m1}"
ETHMINER_SHA256="${ETHMINER_SHA256:-f110b385931ea4a3d594e660b3f0db2c08705fe94bc3a2280be218cd08f43c6f}"
# ErgoMetal (GPL-3.0, github.com/giffeler/ergometal): the author's notarized 2026-11-21 release, built from
# commit 63c2cf9 (Releases/2026-11-21.md lists this archive SHA-256; same Developer ID, team W4KKT72RUX).
# The author's site only serves the current release, so a newer upload changes the checksum; the verified
# ZIP is kept in the build cache, and a mismatch stops the build rather than bundling an unchecked binary.
ERGOMETAL_URL="${ERGOMETAL_URL:-https://ios.gekko.de/apps/ergometal/download}"
ERGOMETAL_SHA256="${ERGOMETAL_SHA256:-cc7c40bb8ea38509d0372488d2e7446e912ffc7f4ef1eb20717115687b509455}"
ERGOMETAL_COMMIT="${ERGOMETAL_COMMIT:-63c2cf92e8bfee600398fc34b5d9bc8fecc79691}"
# The official Quantus miner (Apache-2.0), pinned, with MacDualMiner's pool (stratum) patch applied.
QUANTUS_REPO="${QUANTUS_REPO:-https://github.com/Quantus-Network/quantus-miner.git}"
QUANTUS_COMMIT="${QUANTUS_COMMIT:-8e2d27219c93567fca67bf049f52882f6c87df35}"
# The official XELIS miner (BSD-3), pinned, with MacDualMiner's pool (stratum) patch applied.
XELIS_REPO="${XELIS_REPO:-https://github.com/xelis-project/xelis-blockchain.git}"
XELIS_COMMIT="${XELIS_COMMIT:-db59b5c246ab0e40386d6c241dcd77f0aea84b10}"
# ccminer (GPL-3.0), Monkins1010's Verus CPU miner, ARM branch (NEON, VerusHash 2.2 and 2.3), pinned, with
# MacDualMiner's macOS build patch: a hand-written config header and CommonCrypto in place of OpenSSL, so it
# builds with the Command Line Tools alone.
VERUS_REPO="${VERUS_REPO:-https://github.com/monkins1010/ccminer.git}"
VERUS_COMMIT="${VERUS_COMMIT:-68ba26261385f3b4a579d33fbcde551b0d90c079}"
# The Walled Garden Hasher (GPL-3.0-or-later), a VerusHash engine written for Apple silicon, pinned at its
# v1.3.0 release. Its own program (vh22-top) is a full-screen terminal interface, so the engine and its pool
# client are compiled with MacDualMiner's command-line front end (scripts/verus-vh22-headless.cpp) instead.
VH22_REPO="${VH22_REPO:-https://github.com/aelder/walled-garden-hasher.git}"
VH22_COMMIT="${VH22_COMMIT:-180fc903f152cddbb6ee4e678e62870cb9aa8c86}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
CACHE="$BUILD/cache"
APP="$BUILD/MacDualMiner.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"

say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "build on macOS"
[[ "$(uname -m)" == "arm64" ]] || echo "note: building on $(uname -m) – cross-compiling the arm64 app (it runs on Apple Silicon only)"
command -v swift >/dev/null || die "swift not found – run: xcode-select --install"
command -v python3 >/dev/null || die "python3 not found – run: xcode-select --install"
[[ -f "$HOME/.cargo/env" ]] && source "$HOME/.cargo/env"
command -v cargo >/dev/null || die "cargo not found – install Rust: curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y"
mkdir -p "$CACHE"

# ---------------------------------------------------------------------------
say "1/11  Building MacDualMiner $VERSION (release)"
swift build --package-path "$ROOT" -c release --arch arm64 --product MacDualMiner
APP_BIN="$(swift build --package-path "$ROOT" -c release --arch arm64 --show-bin-path)/MacDualMiner"

# ---------------------------------------------------------------------------
say "2/11  Fetching XMRig $XMRIG_VERSION (macOS arm64) and verifying its checksum"
XMRIG_TGZ="xmrig-$XMRIG_VERSION-macos-arm64.tar.gz"
XMRIG_URL="https://github.com/xmrig/xmrig/releases/download/v$XMRIG_VERSION"
[[ -f "$CACHE/$XMRIG_TGZ" ]] || curl -fL --retry 3 -o "$CACHE/$XMRIG_TGZ" "$XMRIG_URL/$XMRIG_TGZ"
curl -fsSL --retry 3 -o "$CACHE/xmrig-SHA256SUMS-$XMRIG_VERSION" "$XMRIG_URL/SHA256SUMS"
# Lines look like "<sha256> *<file>" (the * marks binary mode) or "<sha256>  <file>".
EXPECTED="$(awk -v f="$XMRIG_TGZ" '{ n = $2; sub(/^\*/, "", n); if (n == f) print $1 }' "$CACHE/xmrig-SHA256SUMS-$XMRIG_VERSION")"
[[ -n "$EXPECTED" ]] || die "no checksum for $XMRIG_TGZ in XMRig's SHA256SUMS"
ACTUAL="$(shasum -a 256 "$CACHE/$XMRIG_TGZ" | awk '{print $1}')"
[[ "$EXPECTED" == "$ACTUAL" ]] || { rm -f "$CACHE/$XMRIG_TGZ"; die "XMRig checksum mismatch (expected $EXPECTED, got $ACTUAL)"; }
echo "checksum OK: $ACTUAL"
rm -rf "$BUILD/xmrig"; mkdir -p "$BUILD/xmrig"
tar -xzf "$CACHE/$XMRIG_TGZ" -C "$BUILD/xmrig"
XMRIG_BIN="$(find "$BUILD/xmrig" -type f -name xmrig -perm -u+x | head -1)"
[[ -n "$XMRIG_BIN" ]] || die "xmrig binary not found in archive"
# XMRig's macOS archive has no license file; ship the GPL text from the same release tag.
[[ -s "$CACHE/xmrig-LICENSE-$XMRIG_VERSION" ]] || \
  curl -fsSL --retry 3 -o "$CACHE/xmrig-LICENSE-$XMRIG_VERSION" \
    "https://raw.githubusercontent.com/xmrig/xmrig/v$XMRIG_VERSION/LICENSE" || die "couldn't fetch XMRig's license"

# ---------------------------------------------------------------------------
say "3/11  Building kawpow-metal @ ${KAWPOW_COMMIT:0:7} (Metal GPU miner)"
KP="$BUILD/kawpow-src"
if [[ ! -d "$KP/.git" ]]; then
  git clone --quiet "$KAWPOW_REPO" "$KP"
fi
git -C "$KP" fetch --quiet origin
git -C "$KP" checkout --quiet --force "$KAWPOW_COMMIT"
git -C "$KP" clean -fdq -e .build
python3 "$ROOT/scripts/patch_kawpow.py" "$KP"
swift build --package-path "$KP" -c release --arch arm64
KP_BIN="$(swift build --package-path "$KP" -c release --arch arm64 --show-bin-path)/kawpow-metal"
[[ -x "$KP_BIN" ]] || die "kawpow-metal build failed"

# ---------------------------------------------------------------------------
say "4/11  Fetching ethminer-m1 (OpenCL Ethash miner) and verifying its checksum"
[[ -f "$CACHE/ethminer-m1" ]] || curl -fL --retry 3 -o "$CACHE/ethminer-m1" "$ETHMINER_URL"
ACTUAL="$(shasum -a 256 "$CACHE/ethminer-m1" | awk '{print $1}')"
[[ "$ACTUAL" == "$ETHMINER_SHA256" ]] || { rm -f "$CACHE/ethminer-m1"; die "ethminer-m1 checksum mismatch (expected $ETHMINER_SHA256, got $ACTUAL)"; }
echo "checksum OK: $ACTUAL"
[[ -s "$CACHE/ethminer-m1-LICENSE-$ETHMINER_TAG" ]] || \
  curl -fsSL --retry 3 -o "$CACHE/ethminer-m1-LICENSE-$ETHMINER_TAG" \
    "https://raw.githubusercontent.com/gyf304/ethminer-m1/$ETHMINER_TAG/LICENSE" || die "couldn't fetch ethminer-m1's license"

# ---------------------------------------------------------------------------
say "5/11  Building quantus-miner @ ${QUANTUS_COMMIT:0:7} with the pool patch (Quantus GPU miner)"
QM="$BUILD/quantus-src"
if [[ ! -d "$QM/.git" ]]; then
  git clone --quiet "$QUANTUS_REPO" "$QM"
fi
git -C "$QM" fetch --quiet origin
git -C "$QM" checkout --quiet --force "$QUANTUS_COMMIT"
git -C "$QM" clean -fdq -e target
git -C "$QM" apply "$ROOT/scripts/quantus-pool.patch"
cargo build --manifest-path "$QM/Cargo.toml" -p miner-cli --release --locked
QM_BIN="$QM/target/release/quantus-miner"
[[ -x "$QM_BIN" ]] || die "quantus-miner build failed"

# ---------------------------------------------------------------------------
say "6/11  Building xelis_miner @ ${XELIS_COMMIT:0:7} with the pool patch (XELIS CPU miner)"
XM="$BUILD/xelis-src"
if [[ ! -d "$XM/.git" ]]; then
  git init --quiet "$XM"
  git -C "$XM" remote add origin "$XELIS_REPO"
fi
git -C "$XM" fetch --quiet --depth 1 origin "$XELIS_COMMIT"
git -C "$XM" checkout --quiet --force FETCH_HEAD
git -C "$XM" clean -fdq -e target
git -C "$XM" apply "$ROOT/scripts/xelis-pool.patch"
cargo build --manifest-path "$XM/Cargo.toml" -p xelis_miner --release --locked
XM_BIN="$XM/target/release/xelis_miner"
[[ -x "$XM_BIN" ]] || die "xelis_miner build failed"

# ---------------------------------------------------------------------------
say "7/11  Building ccminer (Verus) @ ${VERUS_COMMIT:0:7} with the macOS patch (Verus CPU miner)"
VM="$BUILD/verus-src"
if [[ ! -d "$VM/.git" ]]; then
  git init --quiet "$VM"
  git -C "$VM" config core.autocrlf false   # the patch keeps the source's Windows line endings
  git -C "$VM" remote add origin "$VERUS_REPO"
fi
git -C "$VM" fetch --quiet --depth 1 origin "$VERUS_COMMIT"
git -C "$VM" checkout --quiet --force FETCH_HEAD
git -C "$VM" clean -fdqx
git -C "$VM" apply "$ROOT/scripts/verus-macos.patch"
VO="$BUILD/verus-obj"
rm -rf "$VO"; mkdir -p "$VO"
# The source list and flags of the project's Makefile.am (ARM), with clang and the macOS SDK's libcurl.
VFLAGS=(-O3 -mcpu=apple-m1 -mmacosx-version-min=13.0 -D_REENTRANT -flax-vector-conversions -fno-strict-aliasing -w
        -I"$VM/macos" -I"$VM" -I"$VM/compat/jansson")
VERUS_C=(crc32.c verus/haraka_portable.c verus/haraka.c
         compat/jansson/{dump,error,hashtable,load,memory,pack_unpack,strbuffer,strconv,utf,value}.c)
VERUS_CXX=(ccminer.cpp pools.cpp util.cpp bench.cpp api.cpp hashlog.cpp stats.cpp sysinfos.cpp bignum.cpp
           equi/equi-stratum.cpp verus/verusscan.cpp verus/verus_clhash_portable.cpp verus/verus_multi.cpp)
pids=()
for f in "${VERUS_C[@]}"; do clang -std=gnu17 "${VFLAGS[@]}" -c "$VM/$f" -o "$VO/${f//\//_}.o" & pids+=($!); done
for f in "${VERUS_CXX[@]}"; do clang++ -std=gnu++17 "${VFLAGS[@]}" -c "$VM/$f" -o "$VO/${f//\//_}.o" & pids+=($!); done
for p in "${pids[@]}"; do wait "$p" || die "ccminer (Verus) didn't compile – see the error above"; done
clang++ -mmacosx-version-min=13.0 -o "$VO/ccminer" "$VO"/*.o -lcurl
VM_BIN="$VO/ccminer"
[[ -x "$VM_BIN" ]] || die "ccminer (Verus) build failed"
"$VM_BIN" --version >/dev/null || die "the ccminer (Verus) build doesn't start"

# ---------------------------------------------------------------------------
say "8/11  Building the Walled Garden Hasher engine @ ${VH22_COMMIT:0:7} with MacDualMiner's front end (second Verus CPU miner)"
WG="$BUILD/vh22-src"
if [[ ! -d "$WG/.git" ]]; then
  git init --quiet "$WG"
  git -C "$WG" remote add origin "$VH22_REPO"
fi
git -C "$WG" fetch --quiet --depth 1 origin "$VH22_COMMIT"
git -C "$WG" checkout --quiet --force FETCH_HEAD
git -C "$WG" clean -fdqx
cp "$ROOT/scripts/verus-vh22-headless.cpp" "$WG/tools/headless.cpp"
WO="$BUILD/vh22-obj"
rm -rf "$WO"; mkdir -p "$WO"
# The flags and engine settings of the project's Makefile (the configuration its release ships), with
# -mcpu=apple-m1 in place of -mcpu=native so the result runs on every Apple Silicon Mac.
WFLAGS=(-O3 -mcpu=apple-m1 -mmacosx-version-min=13.0 -std=c++17 -Wall -Wextra -Wno-unused-parameter
        -fno-stack-protector -fomit-frame-pointer
        -DVH22_STATIC_DISPATCH=1 -DM5_WIDE_COUNTS=1 -DVH22_CASE5_SLOTS=4 -DVH22_CASE6_SPLIT=1
        -DVH22_CASE5_SPLIT=1 -DVH22_FINAL_PAIRS=1 -DVH22_OVERLAY=2
        -I"$WG/include" -I"$WG/ref" -I"$WG/net")
pids=()
for f in src/verushash.cpp src/clhash_wave.cpp ref/ref.cpp net/stratum.cpp tools/selftest.cpp tools/headless.cpp; do
  clang++ "${WFLAGS[@]}" -c "$WG/$f" -o "$WO/$(basename "$f" .cpp).o" & pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || die "the Walled Garden Hasher engine didn't compile – see the error above"; done
clang++ -mmacosx-version-min=13.0 -o "$WO/vh22-selftest" "$WO/selftest.o" "$WO/verushash.o" "$WO/clhash_wave.o" "$WO/ref.o" -lpthread
clang++ -mmacosx-version-min=13.0 -o "$WO/vh22-headless" "$WO/headless.o" "$WO/stratum.o" "$WO/verushash.o" "$WO/clhash_wave.o" -lpthread
WG_BIN="$WO/vh22-headless"
[[ -x "$WG_BIN" ]] || die "vh22-headless build failed"
# The project's own self-test: the engine as built here against its reference implementation (VerusHash 2.2 and 2.3).
"$WO/vh22-selftest" > "$WO/selftest.log" 2>&1 || { tail -20 "$WO/selftest.log"; die "the Walled Garden Hasher engine failed its self-test"; }
tail -1 "$WO/selftest.log"
"$WG_BIN" --version >/dev/null || die "the vh22-headless build doesn't start"

# ---------------------------------------------------------------------------
say "9/11  Fetching ErgoMetal (Metal Ergo miner, notarized release) and verifying its checksum"
EM_ZIP="$CACHE/ergometal-$ERGOMETAL_SHA256.zip"
if [[ ! -f "$EM_ZIP" ]]; then
  curl -fL --retry 3 -o "$EM_ZIP.part" "$ERGOMETAL_URL"
  ACTUAL="$(shasum -a 256 "$EM_ZIP.part" | awk '{print $1}')"
  if [[ "$ACTUAL" != "$ERGOMETAL_SHA256" ]]; then
    rm -f "$EM_ZIP.part"
    die "ErgoMetal checksum mismatch (expected $ERGOMETAL_SHA256, got $ACTUAL). The ErgoMetal author has probably published a new release, so this MacDualMiner checkout can't verify it yet. Run 'git pull' and build again (MacDualMiner updates the checksum after checking each new ErgoMetal release); if it still fails, please open an issue. Advanced: check the release notes in github.com/giffeler/ergometal/tree/main/Releases and pass ERGOMETAL_SHA256=<archive SHA-256> ERGOMETAL_COMMIT=<matching commit> to this script."
  fi
  mv "$EM_ZIP.part" "$EM_ZIP"
fi
ACTUAL="$(shasum -a 256 "$EM_ZIP" | awk '{print $1}')"
[[ "$ACTUAL" == "$ERGOMETAL_SHA256" ]] || { rm -f "$EM_ZIP"; die "cached ErgoMetal ZIP is corrupt – run again"; }
rm -rf "$BUILD/ergometal"; mkdir -p "$BUILD/ergometal"
ditto -x -k "$EM_ZIP" "$BUILD/ergometal"
EM_BIN="$BUILD/ergometal/ergometal"
[[ -x "$EM_BIN" ]] || die "ergometal binary not found in its ZIP"
[[ -s "$CACHE/ergometal-LICENSE-$ERGOMETAL_COMMIT" ]] || \
  curl -fsSL --retry 3 -o "$CACHE/ergometal-LICENSE-$ERGOMETAL_COMMIT" \
    "https://raw.githubusercontent.com/giffeler/ergometal/$ERGOMETAL_COMMIT/LICENSE" || die "couldn't fetch ErgoMetal's license"
echo "checksum OK: $ACTUAL"

# ---------------------------------------------------------------------------
say "10/11  Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/engines/xmrig" "$APP/Contents/Resources/engines/kawpow" \
         "$APP/Contents/Resources/engines/ethminer" "$APP/Contents/Resources/engines/quantus" \
         "$APP/Contents/Resources/engines/xelis" "$APP/Contents/Resources/engines/ergometal" \
         "$APP/Contents/Resources/engines/verus" "$APP/Contents/Resources/engines/vh22" \
         "$APP/Contents/Resources/licenses"
cp "$APP_BIN" "$APP/Contents/MacOS/MacDualMiner"
sed "s/__VERSION__/$VERSION/g" "$ROOT/Resources/Info.plist" > "$APP/Contents/Info.plist"
if [[ -f "$ROOT/Resources/AppIcon.png" ]]; then
  ICONSET="$BUILD/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z $size $size "$ROOT/Resources/AppIcon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) "$ROOT/Resources/AppIcon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

cp "$XMRIG_BIN" "$APP/Contents/Resources/engines/xmrig/xmrig"
cp "$KP_BIN" "$APP/Contents/Resources/engines/kawpow/kawpow-metal"
cp "$KP/Sources/KawpowShader.metal.template" "$APP/Contents/Resources/engines/kawpow/"
cp "$CACHE/ethminer-m1" "$APP/Contents/Resources/engines/ethminer/ethminer-m1"
cp "$QM_BIN" "$APP/Contents/Resources/engines/quantus/quantus-miner"
cp "$XM_BIN" "$APP/Contents/Resources/engines/xelis/xelis_miner"
cp "$VM_BIN" "$APP/Contents/Resources/engines/verus/ccminer"
cp "$WG_BIN" "$APP/Contents/Resources/engines/vh22/vh22-headless"
# Keeps the author's Developer ID signature and notarization (not re-signed below).
ditto "$EM_BIN" "$APP/Contents/Resources/engines/ergometal/ergometal"
chmod +x "$APP/Contents/Resources/engines/xmrig/xmrig" "$APP/Contents/Resources/engines/kawpow/kawpow-metal" \
         "$APP/Contents/Resources/engines/ethminer/ethminer-m1" "$APP/Contents/Resources/engines/quantus/quantus-miner" \
         "$APP/Contents/Resources/engines/xelis/xelis_miner" "$APP/Contents/Resources/engines/verus/ccminer" \
         "$APP/Contents/Resources/engines/vh22/vh22-headless"

cp "$ROOT/LICENSE" "$APP/Contents/Resources/licenses/MacDualMiner-LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/licenses/"
cp "$CACHE/xmrig-LICENSE-$XMRIG_VERSION" "$APP/Contents/Resources/licenses/XMRig-LICENSE.txt"
cp "$ROOT/scripts/licenses/kawpow-metal-LICENSE.txt" "$APP/Contents/Resources/licenses/kawpow-metal-LICENSE.txt"
cp "$CACHE/ethminer-m1-LICENSE-$ETHMINER_TAG" "$APP/Contents/Resources/licenses/ethminer-m1-LICENSE.txt"
cp "$QM/LICENSE" "$APP/Contents/Resources/licenses/quantus-miner-LICENSE.txt"
cp "$XM/LICENSE" "$APP/Contents/Resources/licenses/xelis_miner-LICENSE.txt"
cp "$VM/LICENSE.txt" "$APP/Contents/Resources/licenses/ccminer-verus-LICENSE.txt"
cp "$ROOT/scripts/licenses/ccminer-verus-components.txt" "$APP/Contents/Resources/licenses/ccminer-verus-components.txt"
cp "$WG/LICENSE" "$APP/Contents/Resources/licenses/walled-garden-hasher-LICENSE.txt"
cp "$CACHE/ergometal-LICENSE-$ERGOMETAL_COMMIT" "$APP/Contents/Resources/licenses/ErgoMetal-LICENSE.txt"
# Every bundled engine ships with its license; stop rather than package without one.
for f in MacDualMiner-LICENSE.txt THIRD_PARTY_NOTICES.md XMRig-LICENSE.txt kawpow-metal-LICENSE.txt \
         ethminer-m1-LICENSE.txt quantus-miner-LICENSE.txt xelis_miner-LICENSE.txt ErgoMetal-LICENSE.txt \
         ccminer-verus-LICENSE.txt ccminer-verus-components.txt walled-garden-hasher-LICENSE.txt; do
  [[ -s "$APP/Contents/Resources/licenses/$f" ]] || die "missing license file: $f"
done

# Signing: inner executables first, then the bundle.
#  - Default: ad-hoc ("-"), as before – the app works but macOS asks people to right-click → Open once.
#  - With SIGN_IDENTITY="Developer ID Application: … (TEAMID)" (from `security find-identity -v -p codesigning`):
#    Developer ID + Hardened Runtime + secure timestamp, which notarization requires. Only XMRig gets the JIT
#    entitlements it needs; ErgoMetal keeps its author's own Developer ID signature and notarization.
ENT="$ROOT/scripts/entitlements"
ENGINES=("$APP/Contents/Resources/engines/kawpow/kawpow-metal" "$APP/Contents/Resources/engines/ethminer/ethminer-m1"
         "$APP/Contents/Resources/engines/quantus/quantus-miner" "$APP/Contents/Resources/engines/xelis/xelis_miner"
         "$APP/Contents/Resources/engines/verus/ccminer" "$APP/Contents/Resources/engines/vh22/vh22-headless")
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  SIGN=(codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY")
  "${SIGN[@]}" --entitlements "$ENT/miner-jit.entitlements" "$APP/Contents/Resources/engines/xmrig/xmrig"
  for e in "${ENGINES[@]}"; do "${SIGN[@]}" "$e"; done
  "${SIGN[@]}" --entitlements "$ENT/app.entitlements" "$APP"
else
  codesign --force --sign - "$APP/Contents/Resources/engines/xmrig/xmrig"
  for e in "${ENGINES[@]}"; do codesign --force --sign - "$e"; done
  codesign --force --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"

# ---------------------------------------------------------------------------
say "11/11  Packaging"
ZIP="$BUILD/MacDualMiner-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
# Notarization (needs SIGN_IDENTITY): NOTARY_PROFILE is a keychain profile created once with
#   xcrun notarytool store-credentials MacDualMiner --apple-id <id> --team-id <TEAMID>
# Apple checks the ZIP, then the ticket is stapled to the app so it opens offline too, and the ZIP is rebuilt.
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  [[ -n "${SIGN_IDENTITY:-}" ]] || die "NOTARY_PROFILE needs SIGN_IDENTITY (a Developer ID Application certificate)"
  say "     Notarizing with Apple (usually a few minutes)"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait || die "notarization failed – see: xcrun notarytool log <submission-id> --keychain-profile $NOTARY_PROFILE"
  xcrun stapler staple "$APP" || die "couldn't staple the notarization ticket"
  spctl --assess --type execute --verbose "$APP" || die "Gatekeeper still rejects the app after notarization"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
fi
echo "App: $APP"
echo "Zip: $ZIP"

if [[ "${INSTALL:-0}" == "1" ]]; then
  osascript -e 'tell application "MacDualMiner" to quit' >/dev/null 2>&1 || true
  rm -rf /Applications/MacDualMiner.app
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/MacDualMiner.app"
fi
