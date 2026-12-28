#!/usr/bin/env bash
# Fetches the llama.cpp source a Jan release compiles into its engine worker,
# and lists the ARM CPU variants the build must produce. For releases with the
# compiled-in engine only; run it before `make build`, which reuses the source.
#
# The engine builds every ARM variant ggml declares. The SME ones (armv9.2_*)
# need GCC 14 or newer; pick the compiler with CC/CXX. A host with no such
# compiler can leave named variants out with SKIP_ARM_VARIANTS (space-separated,
# e.g. "armv9.2_1 armv9.2_2").
#
# Usage: [SKIP_ARM_VARIANTS="..."] prepare-engine.sh <jan-dir> <variants-file>
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <jan-dir> <variants-file>" >&2
  exit 2
fi
JAN_DIR=$1
VARIANTS_FILE=$2
SKIP_ARM_VARIANTS=${SKIP_ARM_VARIANTS:-}

for v in $SKIP_ARM_VARIANTS; do
  if ! [[ "$v" =~ ^armv[0-9]+\.[0-9]+_[0-9]+$ ]]; then
    echo "error: SKIP_ARM_VARIANTS entries must look like armv9.2_1, got '$v'" >&2
    exit 2
  fi
done

# Upstream's own target: clones the pinned commit and checks it.
make -C "$JAN_DIR" engine-source

CMAKE_LISTS="$JAN_DIR/src-tauri/plugins/tauri-plugin-llamacpp/vendor/llama.cpp/ggml/src/CMakeLists.txt"
[ -f "$CMAKE_LISTS" ] || {
  echo "::error::$CMAKE_LISTS not found; upstream moved the engine source"
  exit 1
}

# Each name must match exactly one declaration, so a rename upstream stops the
# build here instead of skipping nothing.
for v in $SKIP_ARM_VARIANTS; do
  pattern="^[[:space:]]*ggml_add_cpu_backend_variant\\(${v//./\\.}[[:space:])]"
  hits=$(grep -cE "$pattern" "$CMAKE_LISTS" || true)
  if [ "$hits" != 1 ]; then
    echo "::error::expected one ggml_add_cpu_backend_variant($v ...) in $CMAKE_LISTS, found $hits"
    exit 1
  fi
  sed -i -E "/$pattern/d" "$CMAKE_LISTS"
  echo "::warning::leaving out the $v CPU variant (SKIP_ARM_VARIANTS)"
done

# Linux variants are named armvX.Y_N; Android's and Apple's carry a prefix.
sed -nE 's/^[[:space:]]*ggml_add_cpu_backend_variant\((armv[0-9]+\.[0-9]+_[0-9]+)[[:space:])].*/\1/p' \
  "$CMAKE_LISTS" | sort >"$VARIANTS_FILE"
[ -s "$VARIANTS_FILE" ] || {
  echo "::error::no Linux ARM CPU variants declared in $CMAKE_LISTS"
  exit 1
}
echo "engine CPU variants: $(paste -sd' ' "$VARIANTS_FILE")"
