#!/bin/sh
# Preflight check for the UM780 XTX (7840HS / Radeon 780M / 32 GB) running
# Qwen4-35B-A3B UD-IQ4_XS. Read-only: changes nothing.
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
if [ "$mem_gib" -lt 26 ]; then
  note "less than 26 GiB visible to the OS; lower the BIOS UMA frame buffer to free RAM"
else
  ok "at least 26 GiB visible to the OS"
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
  note "UMA frame buffer is ${vram_gib} GiB; 0.5-2 GiB is better for this model"
else
  ok "UMA frame buffer is small (${vram_gib} GiB)"
fi
if [ "$gtt_gib" -lt 20 ]; then
  note "GTT is ${gtt_gib} GiB; add amdgpu.gttsize=22528 ttm.pages_limit=5767168 to the kernel command line"
else
  ok "GTT is ${gtt_gib} GiB"
fi

echo
echo "== model files =="
need_total=32000000000
have_total=0
for f in models/*.gguf; do
  [ -e "$f" ] || continue
  sz=$(stat -c %s "$f")
  have_total=$((have_total + sz))
  printf '  INFO  %-55s %s\n' "$(basename "$f")" "$(numfmt --to=iec --suffix=B "$sz" 2>/dev/null || echo "$sz bytes")"
done
if [ "$have_total" -eq 0 ]; then
  bad "no .gguf files in ./models (run scripts/fetch-model.sh)"
else
  printf '  INFO  total %s\n' "$(numfmt --to=iec --suffix=B "$have_total" 2>/dev/null || echo "$have_total bytes")"
  if [ "$have_total" -lt "$need_total" ]; then
    note "total is below the ~32 GB expected for UD-IQ4_XS; both parts are required"
  else
    ok "both parts appear present"
  fi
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
