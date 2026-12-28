#!/usr/bin/env bash
# Smoke-tests the llama.cpp engine compiled into a Jan aarch64 AppImage, for
# releases that bundle one: takes jan-llama-worker out of the AppImage, checks
# that it and its CPU variant modules resolve their libraries, then serves a
# small model with it the way the app does and generates tokens.
#
# Usage: smoke-engine.sh <appimage> <variants-file>
#   variants-file: the ARM CPU variants the build declared, one per line
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <appimage> <variants-file>" >&2
  exit 2
fi
APPIMAGE=$(realpath "$1")
VARIANTS_FILE=$(realpath "$2")

SMOKE=${RUNNER_TEMP:-$(mktemp -d)}/smoke-engine
rm -rf "$SMOKE"
mkdir -p "$SMOKE/home"
cd "$SMOKE"
export HOME="$SMOKE/home"
# Pinned to a commit and checked by hash. ggml-org/models redirects here.
MODEL_COMMIT=499bc8821c6b12b4e53c5bffcb21ec206f212d81
MODEL_URL=https://huggingface.co/ggml-org/models-moved/resolve/$MODEL_COMMIT/tinyllamas/stories15M-q4_0.gguf
MODEL_SHA256=66967fbece6dbe97886593fdbb73589584927e29119ec31f08090732d1861739

chmod +x "$APPIMAGE"
"$APPIMAGE" --appimage-extract >extract.log 2>&1 || {
  tail -n 50 extract.log
  echo "::error::--appimage-extract failed"
  exit 1
}
ROOT="$SMOKE/squashfs-root"
WORKER=$(find "$ROOT" -type f -name jan-llama-worker | sort | head -n 1)
[ -n "$WORKER" ] || {
  echo "::error::jan-llama-worker not found in the AppImage"
  exit 1
}
BIN_DIR=$(dirname "$WORKER")
# The AppImage's own library directory, as AppRun sets it for the app.
export LD_LIBRARY_PATH="$ROOT/usr/lib"

# 1. Exactly the declared CPU variants sit beside the worker, where ggml looks
#    for them. They are dlopen()ed, so check each one's libraries as well.
expected=$(sed 's/.*/libggml-cpu-&.so/' "$VARIANTS_FILE" | sort)
bundled=$(find "$BIN_DIR" -maxdepth 1 -name 'libggml-cpu*.so' -printf '%f\n' | sort)
if [ "$expected" != "$bundled" ]; then
  diff <(echo "$expected") <(echo "$bundled") || true
  echo "::error::the CPU variant modules beside jan-llama-worker do not match the declared ones"
  exit 1
fi
while IFS= read -r bin; do
  ldd_out=$(ldd "$BIN_DIR/$bin")
  printf '%s\n' "== ldd $bin" "$ldd_out" >>ldd.log
  if grep 'not found' <<<"$ldd_out"; then
    echo "::error::$bin has unresolved libraries"
    exit 1
  fi
done < <(printf '%s\n' jan-llama-worker "$bundled")

"$WORKER" --version

# 2. Real inference with a 19 MB model.
curl -fsSL --retry 3 -o stories15M-q4_0.gguf "$MODEL_URL"
echo "$MODEL_SHA256  stories15M-q4_0.gguf" | sha256sum -c - || {
  echo "::error::model checksum mismatch"
  exit 1
}
cat >preset.ini <<EOF
[stories]
model = $SMOKE/stories15M-q4_0.gguf
ctx-size = 256
EOF

# The worker shuts down when its stdin reaches EOF, and a background job's stdin
# is /dev/null. Hold a pipe open on fd 3 for as long as this script runs, as the
# app does; the worker must not inherit fd 3, or it would keep its own pipe open.
mkfifo worker.stdin
exec 3<>worker.stdin
"$WORKER" --preset preset.ini <worker.stdin >worker.json 2>worker.log 3>&- &
WORKER_PID=$!
trap 'kill "$WORKER_PID" 2>/dev/null || true' EXIT

# The worker prints one JSON line with its port once it is listening.
port=""
for _ in $(seq 60); do
  port=$(jq -r '.port // empty' worker.json 2>/dev/null || true)
  if [ -n "$port" ] || ! kill -0 "$WORKER_PID" 2>/dev/null; then
    break
  fi
  sleep 1
done
if ! [[ "$port" =~ ^[0-9]+$ ]]; then
  tail -n 50 worker.log
  echo "::error::jan-llama-worker did not start listening within 60s"
  exit 1
fi

# The first request that names a model loads it.
if ! curl -sS --fail-with-body --max-time 300 "http://127.0.0.1:$port/completion" \
  -H 'Content-Type: application/json' \
  -d '{"model":"stories","prompt":"Once upon a time","n_predict":16}' >completion.log; then
  tail -n 50 worker.log
  cat completion.log
  echo "::error::jan-llama-worker refused the completion request"
  exit 1
fi
content=$(jq -r '.content // empty' completion.log)
if [ -z "$content" ]; then
  tail -n 50 worker.log
  cat completion.log
  echo "::error::jan-llama-worker returned no completion"
  exit 1
fi
echo "completion: Once upon a time$content"
echo "engine smoke test passed"
