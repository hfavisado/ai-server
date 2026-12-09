#!/bin/sh
# Download Qwen4-35B-A3B (UD-IQ4_XS) into ./models.
#
# The model ships as two files and both are required: part 1 is the ~20.5 GB
# backbone, part 2 is the ~11.5 GB n-gram embedding table that llama.cpp keeps
# on disk and pages in on demand.
set -eu

cd "$(dirname "$0")/.."
mkdir -p models

REPO="unsloth/Qwen4-35B-A3B-GGUF"
BASE="https://huggingface.co/${REPO}/resolve/main"

FILES="
UD-IQ4_XS/Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf
UD-IQ4_XS/Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf
"

download() {
  src=$1
  name=$(basename "$src")
  dest="models/$name"

  if [ -f "$dest" ]; then
    echo "== $name already present, resuming if partial"
  else
    echo "== downloading $name"
  fi

  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 5 --retry-delay 5 -C - -o "$dest" "$BASE/$src"
  elif command -v wget >/dev/null 2>&1; then
    wget -c -O "$dest" "$BASE/$src"
  else
    echo "Error: neither curl nor wget is available." >&2
    exit 1
  fi
}

printf '%s\n' "$FILES" | while read -r src; do
  [ -n "$src" ] || continue
  download "$src"
done

if [ "${1:-}" = "--with-mtp" ]; then
  echo "== downloading MTP draft head (optional, speculative decoding)"
  curl -fL --retry 5 -C - -o models/dflash-Qwen4-35B-A3B-Q4_K_M.gguf \
    "$BASE/MTP/dflash-Qwen4-35B-A3B-Q4_K_M.gguf"
fi

echo
echo "== result =="
ls -lh models/
echo
echo "Both parts of UD-IQ4_XS must be present. Total is about 32 GB."
echo "Start the stack with: docker compose up -d"
