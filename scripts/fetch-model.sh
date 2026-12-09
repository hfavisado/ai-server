#!/bin/sh
# Download GGUF models into ./models.
#
# Default set is ~40 GB: the coding model and the chat model.
# Pass --with-qwen4 to add Qwen4-35B-A3B UD-IQ4_XS (+32 GB, runs at ~10 tok/s).
#
# Layout matters: multi-file and multimodal models must live in their own
# subdirectory. llama.cpp's router treats each subdirectory as one model.
set -eu

cd "$(dirname "$0")/.."
mkdir -p models

BASE="https://huggingface.co"

# dest-path : full URL
FILES="
qwen3.6-35b-a3b/Qwen3.6-35B-A3B-UD-Q4_K_M.gguf|$BASE/unsloth/Qwen3.6-35B-A3B-GGUF/resolve/main/Qwen3.6-35B-A3B-UD-Q4_K_M.gguf
gemma-4-26b-a4b/gemma-4-26B-A4B-it-UD-Q4_K_M.gguf|$BASE/unsloth/gemma-4-26B-A4B-it-GGUF/resolve/main/gemma-4-26B-A4B-it-UD-Q4_K_M.gguf
gemma-4-26b-a4b/mmproj-F16.gguf|$BASE/unsloth/gemma-4-26B-A4B-it-GGUF/resolve/main/mmproj-F16.gguf
"

QWEN4_FILES="
qwen4-35b-a3b/Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf|$BASE/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/UD-IQ4_XS/Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf
qwen4-35b-a3b/Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf|$BASE/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/UD-IQ4_XS/Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf
"

download() {
  dest="models/$1"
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

fetch_list() {
  printf '%s\n' "$1" | while IFS='|' read -r dest url; do
    [ -n "$dest" ] || continue
    download "$dest" "$url"
  done
}

fetch_list "$FILES"

case "${1:-}" in
  --with-qwen4) fetch_list "$QWEN4_FILES" ;;
  "") ;;
  *) echo "Unknown option: $1" >&2; exit 2 ;;
esac

echo
echo "== result =="
find models -name '*.gguf' -printf '%10s  %p\n' 2>/dev/null | sort -k2 || ls -R models
echo
echo "Model names the router will expose are the subdirectory names:"
ls -1 models 2>/dev/null | sed 's/^/  /'
echo
echo "Start the router with: docker compose up -d"
echo "Then in Pi: /llama  (load a model), /model  (select it)"
