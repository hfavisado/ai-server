#!/bin/sh
# Download Qwen4-35B-A3B into ./qwen4.
#
# Two files carry the model: part 1 is the ~20.5 GB backbone, part 2 is the
# ~11.5 GB n-gram table that stays on NVMe and is read on demand. mmproj adds
# vision. ~32 GB total.
#
# QUANT selects the backbone. UD-IQ4_XS (20.5 GB) is the balance point for a
# 32 GB APU and the only one measured working here. UD-Q4_K_M (~23.7 GB) pushes
# past what this box can hold alongside page cache.
set -eu

cd "$(dirname "$0")/.."
mkdir -p qwen4

BASE="https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main"
QUANT="${QUANT:-UD-IQ4_XS}"
NAME="Qwen4-35B-A3B-${QUANT}"

FILES="
qwen4/${NAME}-00001-of-00002.gguf|${BASE}/${QUANT}/${NAME}-00001-of-00002.gguf
qwen4/${NAME}-00002-of-00002.gguf|${BASE}/${QUANT}/${NAME}-00002-of-00002.gguf
qwen4/mmproj-F16.gguf|${BASE}/mmproj-F16.gguf
"

download() {
  dest=$1
  url=$2
  mkdir -p "$(dirname "$dest")"
  echo "== $(basename "$dest")"
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 5 --retry-delay 5 -C - -o "$dest" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -c -O "$dest" "$url"
  else
    echo "Error: neither curl nor wget is available." >&2
    exit 1
  fi
}

printf '%s\n' "$FILES" | while IFS='|' read -r dest url; do
  [ -n "$dest" ] || continue
  download "$dest" "$url"
done

echo
echo "== result =="
find qwen4 -name '*.gguf' -printf '%10s  %p\n' 2>/dev/null | sort -k2 || ls -R qwen4
echo
echo "compose.yml expects qwen4/${NAME}-00001-of-00002.gguf — update it if QUANT changed."
