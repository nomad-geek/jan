#!/usr/bin/env bash
# Checks the bundle a Jan arm64 build produced, then gives the AppImage a
# stable name with a checksum beside it, ready to upload.
#
# Fails fast on: no AppImage or more than one, an AppImage or app binary that is
# not aarch64, a missing aarch64 uv sidecar, a version in the source that is not
# the expected one and, for builds with the compiled-in engine, a missing engine
# worker or CPU variant module.
#
# Usage: verify-bundle.sh <jan-dir> <version> <layout> <out-dir> [<variants-file>]
#   layout: runtime-backend | engine
#   variants-file: engine layout only, the ARM CPU variants the build declared;
#     copied to <out-dir>/engine-variants.txt
# Prints the AppImage's path in <out-dir> as the last line of output.
set -euo pipefail

if [ "$#" -lt 4 ] || [ "$#" -gt 5 ]; then
  echo "usage: $0 <jan-dir> <version> <layout> <out-dir> [<variants-file>]" >&2
  exit 2
fi
JAN_DIR=$1
VERSION=$2
LAYOUT=$3
OUT_DIR=$4
VARIANTS_FILE=${5:-}

RELEASE="$JAN_DIR/src-tauri/target/release"
BUNDLE="$RELEASE/bundle/appimage"

mapfile -t images < <(find "$BUNDLE" -maxdepth 1 -type f -name '*.AppImage')
if [ "${#images[@]}" -ne 1 ]; then
  echo "::error::expected exactly one AppImage in $BUNDLE, found ${#images[@]}: ${images[*]}"
  exit 1
fi
IMAGE=${images[0]}

# expect_arm64 <path>
expect_arm64() {
  local desc
  desc=$(file -L "$1")
  echo "$desc"
  grep -q 'ARM aarch64' <<<"$desc" || {
    echo "::error::$1 is not an aarch64 ELF"
    exit 1
  }
}
expect_arm64 "$IMAGE"

CONF="$JAN_DIR/src-tauri/tauri.conf.json"
built_version=$(jq -r .version "$CONF")
if [ "$built_version" != "$VERSION" ]; then
  echo "::error::the source was built as version '$built_version', expected $VERSION"
  exit 1
fi
# Releases without a mainBinaryName use the Cargo package's name.
expect_arm64 "$RELEASE/$(jq -r '.mainBinaryName // "Jan"' "$CONF")"

UV="$JAN_DIR/src-tauri/resources/bin/uv-aarch64-unknown-linux-gnu"
[ -f "$UV" ] || {
  echo "::error::$UV missing; the sidecar was not retargeted"
  exit 1
}
expect_arm64 "$UV"

case "$LAYOUT" in
  engine)
    worker=$(find "$BUNDLE" -path '*.AppDir/*' -name jan-llama-worker -type f | head -n 1)
    [ -n "$worker" ] || {
      echo "::error::no jan-llama-worker in the AppDir"
      exit 1
    }
    expect_arm64 "$worker"
    if ! [ -s "$VARIANTS_FILE" ]; then
      echo "::error::the engine layout needs the list of declared CPU variants"
      exit 1
    fi
    # ggml looks for its CPU variant modules beside the worker.
    while IFS= read -r variant; do
      module="$(dirname "$worker")/libggml-cpu-$variant.so"
      [ -f "$module" ] || {
        echo "::error::$module missing from the AppDir"
        exit 1
      }
      expect_arm64 "$module"
    done <"$VARIANTS_FILE"
    ;;
  runtime-backend) ;;
  *)
    echo "::error::unknown layout '$LAYOUT'"
    exit 1
    ;;
esac

NAME="Jan_${VERSION}_aarch64.AppImage"
mkdir -p "$OUT_DIR"
if [ "$LAYOUT" = engine ]; then cp "$VARIANTS_FILE" "$OUT_DIR/engine-variants.txt"; fi
cp "$IMAGE" "$OUT_DIR/$NAME"
(cd "$OUT_DIR" && sha256sum "$NAME" >"$NAME.sha256" && cat "$NAME.sha256")
if [ "$(basename "$IMAGE")" != "$NAME" ]; then
  echo "renamed $(basename "$IMAGE") to $NAME"
fi
echo "$OUT_DIR/$NAME"
