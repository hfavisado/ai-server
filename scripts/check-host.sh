#!/bin/sh
# Preflight for the UM780 XTX (7840HS / Radeon 780M / 32 GB) running
# llama.cpp in router mode. Read-only: changes nothing.
set -eu

cd "$(dirname "$0")/.."
fail=0
warn=0

ok()   { printf '  OK    %s\n' "$1"; }
bad()  { printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); }
note() { printf '  WARN  %s\n' "$1"; warn=$((warn+1)); }

echo "== devices =="
if [ -d /dev/dri ]; then ok "/dev/dri present: $(ls /dev/dri | tr '\n' ' ')"; else bad "/dev/dri missing"; fi
if [ -e /dev/dri/renderD128 ]; then ok "/dev/dri/renderD128 present"; else bad "/dev/dri/renderD128 missing"; fi
if getent group render >/dev/null 2>&1; then
  ok "render group GID $(getent group render | cut -d: -f3)"
else
  bad "render group not found"
fi

echo
echo "== memory =="
mem_kb=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
mem_gib=$((mem_kb / 1048576))
echo "  INFO  MemTotal ${mem_gib} GiB"
if [ "$mem_gib" -lt 28 ]; then
  note "less than 28 GiB visible to the OS; lower the BIOS UMA frame buffer"
else
  ok "at least 28 GiB visible to the OS"
fi

# card numbering (card0/card1) is not stable across reboots, so find the device
gpu_dir=""
for d in /sys/class/drm/card*/device; do
  if [ -e "$d/mem_info_vram_total" ]; then gpu_dir="$d"; break; fi
done
if [ -n "$gpu_dir" ]; then
  vram_bytes=$(cat "$gpu_dir/mem_info_vram_total")
  gtt_bytes=$(cat "$gpu_dir/mem_info_gtt_total")
  echo "  INFO  GPU device: ${gpu_dir%/device}"
else
  vram_bytes=0; gtt_bytes=0
  bad "no amdgpu device exposing mem_info_vram_total"
fi
vram_gib=$((vram_bytes / 1073741824))
gtt_gib=$((gtt_bytes / 1073741824))
echo "  INFO  UMA VRAM ${vram_gib} GiB, GTT ${gtt_gib} GiB"

if [ "$vram_gib" -gt 2 ]; then
  note "UMA frame buffer is ${vram_gib} GiB; 0.5-1 GiB is better for this workload"
else
  ok "UMA frame buffer is small (${vram_gib} GiB)"
fi
if [ "$gtt_gib" -lt 23 ]; then
  note "GTT is ${gtt_gib} GiB; add amdgpu.gttsize=24576 ttm.pages_limit=6291456 to the kernel command line"
else
  ok "GTT is ${gtt_gib} GiB (enough for a 22 GB model plus KV)"
fi

echo
echo "== config =="
if [ -f .env ]; then
  ok ".env present"
  if grep -q '^LLAMA_API_KEY=.\+' .env; then ok "LLAMA_API_KEY is set"; else bad "LLAMA_API_KEY is empty in .env"; fi
  if grep -q '^RENDER_GID=[0-9]\+' .env; then ok "RENDER_GID is set"; else bad "RENDER_GID missing from .env"; fi
else
  bad "no .env (run ./setup.sh)"
fi

echo
echo "== models =="
# Qwen4 needs 3 files: both split parts plus the vision projector.
q4_backbone=$(find qwen4 -name '*-00001-of-00002.gguf' 2>/dev/null | head -1)
if [ -n "$q4_backbone" ]; then
  parts=$(find qwen4 -name '*-of-00002.gguf' 2>/dev/null | wc -l)
  sz=$(find qwen4 -name '*.gguf' -printf '%s\n' 2>/dev/null | awk '{s+=$1} END{printf "%d", s}')
  ok "qwen4: $parts/2 split parts, $(numfmt --to=iec --suffix=B "${sz:-0}" 2>/dev/null || echo "${sz} bytes")"
  [ "$parts" -ge 2 ] || bad "qwen4 split is incomplete (run scripts/fetch-model.sh)"
  if [ -f qwen4/mmproj-F16.gguf ]; then ok "vision projector present"; else warn "no mmproj — vision disabled"; fi
else
  bad "no Qwen4 backbone in ./qwen4 (run scripts/fetch-model.sh)"
fi
if [ -d models ] && [ -n "$(ls -A models 2>/dev/null)" ]; then
  warn "./models is not empty but compose.yml only serves ./qwen4"
fi

echo
echo "== docker =="
if command -v docker >/dev/null 2>&1; then
  ok "docker $(docker --version 2>/dev/null | awk '{print $3}' | tr -d ,)"
  if docker compose version >/dev/null 2>&1; then ok "compose plugin present"; else bad "docker compose plugin missing"; fi
else
  bad "docker not installed"
fi

echo
if [ "$fail" -gt 0 ]; then
  echo "Preflight: $fail failure(s), $warn warning(s)."
  exit 1
fi
echo "Preflight: no failures, $warn warning(s)."
