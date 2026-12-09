# ai-server — Qwen4-35B-A3B on a 32 GB mini PC

Docker Compose stack that serves **Qwen4-35B-A3B (UD-IQ4_XS)** with llama.cpp on
Vulkan, plus **Open WebUI** as the front end.

Target hardware: MINISFORUM UM780 XTX — Ryzen 7 7840HS, Radeon 780M (gfx1103),
32 GB DDR5-5600 (~90 GB/s), Ubuntu 26.04 LTS.

## Why this model fits on 32 GB

Qwen4-35B-A3B is not a 35B model on disk. It stores three things:

| Component | Parameters |
| --- | --- |
| Backbone (3B active per token) | ~35B |
| Per-layer n-gram embedding ("engram" / PLE) | ~20B |
| MTP draft head | ~2B |
| **Total stored** | **~57B** |

`UD-IQ4_XS` ships as two files totalling **32.04 GB** — more than the 26.7 GB the
OS can see. It runs anyway because **the engram table is a lookup structure, not
per-token weights**. Only the bigram/trigram entries a given token actually hits
are read. So:

```
-ot per_layer_token_embd=CPU     # keep the table off the GPU buffer
--load-mode mmap --lazy-mode on  # demand-page it from NVMe instead of loading it
```

That is the whole trick. Backbone resident in RAM, 11.5 GB of engram table living
on disk and paged in on demand.

**Expect 8–14 tokens/sec** for generation. It is not fast. It is a 35B-class model
on a 90 GB/s memory bus that is also serving the page cache.

## Host prep (once)

### 1. BIOS — shrink the UMA frame buffer

Path: **Advanced → AMD CBS → NBIO Common Options → GFX Configuration**, then set
`iGPU Configuration` to `UMA_Specified` and **UMA Frame Buffer Size** to 512 MB or
2 GB.

If `AMD CBS` is not visible, it is hidden by default on many Minisforum/Beelink
firmware revisions. Press **Ctrl+F1** on the main BIOS page to reveal it.

The shipped default is often 4 GB, which is carved out of RAM before Linux boots.
Every gigabyte the iGPU reserves is a gigabyte unavailable to the engram page
cache. This model needs the opposite of what a discrete-GPU setup wants.

### Linux alternative (firmware-dependent)

Kernel 7.0 added a writable sysfs interface for the carveout. Check for it:

```sh
ls /sys/class/drm/card*/device/uma/
cat /sys/class/drm/card0/device/uma/carveout_options
cat /sys/class/drm/card0/device/uma/carveout
```

If the directory exists you can pick an index and reboot, no BIOS trip needed:

```sh
echo 0 | sudo tee /sys/class/drm/card0/device/uma/carveout   # 0 = Minimum (512 MB)
```

It only appears when the firmware's ATOM VBIOS exposes ATCS function code 0xA.
**The UM780 XTX does not**, so on this board the BIOS is the only route.
`amdgpu.vramlimit=` does not help either — it caps what the driver uses, it does
not return the reserved carveout to the OS.

### 2. Kernel — raise the GTT

The GPU can only address RAM that the driver hands it through the Graphics
Translation Table, and the default cap is roughly half of RAM. On this box that
is 13.3 GiB — not enough for a 20.5 GB backbone.

Add to `GRUB_CMDLINE_LINUX` in `/etc/default/grub`:

```
amdgpu.gttsize=22528 ttm.pages_limit=5767168
```

`22528` is MiB of GTT (22 GiB); `5767168` is that in 4 KiB pages.

Why 22 and not more: the IQ4_XS backbone is 20.5 GiB, so 22 GiB clears it with
~1.5 GiB of slack, and with a 1 GB carveout it leaves about **7.6 GiB** of the
29.6 GiB `MemTotal` for the OS plus the engram page cache. Pushing GTT to 24 GiB
spends 2 GiB of that cache on slack you do not need. If llama.cpp reports a
Vulkan allocation failure, raise it to `24576` / `6291456`.

Then:

```sh
sudo update-grub
sudo reboot
```

Verify with:

```sh
for d in /sys/class/drm/card*/device; do
  [ -e "$d/mem_info_vram_total" ] && cat "$d"/mem_info_{vram,gtt}_total
done
grep MemTotal /proc/meminfo
```

Card numbering is not stable across reboots — on the reference machine changing
the carveout moved the device from `card0` to `card1` — so glob rather than
hardcoding it.

You are aiming for roughly 29–30 GiB of MemTotal, 1 GiB of VRAM and 22 GiB of GTT.

**Note on ReBAR:** it is irrelevant here. Resizable BAR widens the PCIe window a
discrete card maps its VRAM through. On an APU there is no PCIe link to VRAM —
it is the same physical DRAM. `gttsize` is the knob that matters.

### 3. Docker

Install Docker Engine and the Compose plugin, then add yourself to the `docker`
group if you want to run compose without `sudo`:

- https://docs.docker.com/engine/install/ubuntu/
- https://docs.docker.com/engine/install/linux-postinstall/

Verify with `docker compose version`.

### 4. Filesystem

Put `./models` on a filesystem with fast random reads. **Do not enable
compression** (btrfs `compress=zstd`, ZFS compression) on it — the engram table
is read in small random chunks, and transparent compression makes that
measurably worse.

## Setup

```sh
./setup.sh                      # writes .env with the render GID, creates dirs
scripts/check-host.sh           # preflight: RAM, GTT, UMA, model files, docker
scripts/fetch-model.sh          # downloads UD-IQ4_XS, ~32 GB
docker compose up -d
```

`fetch-model.sh` is resumable — re-run it if the connection drops. Both parts are
required; a truncated part 2 fails at model load.

Open WebUI is at `http://<host>:3000`. The first account you create is admin.

## Verifying it is actually on the GPU

```sh
docker logs llama-server 2>&1 | grep -Ei 'vulkan|device|offload|tensor'
docker stats --no-stream llama-server
```

You want a `ggml_vulkan: Found 1 Vulkan devices` line naming the Radeon 780M, and
`type = CPU` appearing only for `per_layer_token_embd` tensors. If every tensor is
on CPU, the container cannot see the render node — check `RENDER_GID` in `.env`.

Quick API test:

```sh
curl -s http://127.0.0.1:8080/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"x","messages":[{"role":"user","content":"hello"}],"max_tokens":32}' \
  | head -c 400
```

## Tuning

| Variable | Default | Notes |
| --- | --- | --- |
| `CTX_SIZE` | 32768 | KV cache grows linearly. 64k needs ~0.7 GB extra here, but the engram page cache is what you are really stealing from. |
| `MODEL_FILE` | `...IQ4_XS-00001-of-00002.gguf` | Point at part 1 only; llama.cpp finds the rest. |
| `LLAMA_BIND` | `127.0.0.1` | Set `0.0.0.0` to expose the API on the LAN. |
| `LLAMA_IMAGE` | `server-vulkan` | Pin a digest once you have a build that works. |

### Quant trade-off

`UD-Q4_K_M` is 23.66 + 11.52 GB and would push the backbone past what fits
comfortably. `UD-IQ4_XS` (20.52 GB backbone) is the right balance on 26–30 GiB.
A smaller backbone (`IQ1_M` at 10.8 GB) fits in far less RAM but degrades quality
noticeably — it is what people run on 16 GB machines.

### Optional: MTP speculative decoding

The model carries a small draft head that can speed decoding by 1.2–1.6×.
Download it with `scripts/fetch-model.sh --with-mtp`, then add to the
`llama-server` command:

```
--spec-type draft-mtp --spec-draft-n-max 1
```

**Use depth 1.** Depth 3 is faster in benchmarks but was measured at 2/8 exact
responses versus 8/8 — it silently degrades output. Start at 1 and measure.

## Expected performance

Measured points on comparable hardware, scaled by memory bandwidth:

| Hardware | Bandwidth | Quant | Generation |
| --- | --- | --- | --- |
| M4 Max, 64 GB | 546 GB/s | UD-Q4_K_M | 71.8 tok/s |
| RX 7900 XTX, engram in DDR4 | 960 GB/s | Q4 | 86–147 tok/s |
| RTX 5080 16 GB | 960 GB/s | IQ1_M | ~89 tok/s |
| 16-thread EPYC, 8 GB RAM, SSD-backed | — | 24 GB file | 8.26 tok/s |
| **UM780 XTX, 32 GB** | **~90 GB/s** | **UD-IQ4_XS** | **8–14 tok/s (est.)** |

Prefill is the other half of the story: expect a few hundred tokens/sec on short
prompts, degrading with context depth. A 30k-token prompt is tens of seconds
before the first output token.

## Backups

`data/open-webui` holds the database and conversations. `models/` is a 32 GB
download — re-fetch it rather than backing it up.

```sh
docker compose stop
sudo tar -czf "../ai-server-data-$(date +%Y%m%d-%H%M%S).tar.gz" data/
docker compose up -d
```

## If it is slow or fails to load

1. **`MemTotal` under 26 GiB** — the BIOS UMA setting did not take. Reboot into
   BIOS and check.
2. **OOM at load** — `gttsize` was not raised, or `RENDER_GID` is wrong so the
   container cannot use the render node and everything lands in host memory.
3. **Extremely slow, disk thrashing** — the engram table is being re-read
   constantly. Confirm `-ot per_layer_token_embd=CPU` and `--lazy-mode on`
   survived into the running process: `docker inspect llama-server | grep -A2 Cmd`.
4. **CPU-only** — `/dev/dri` not passed through, or the `video`/render groups
   missing. Run `scripts/check-host.sh`.
5. **`unknown argument`** — the image predates a flag. `server-vulkan` tracks
   llama.cpp master; re-pull it, or pin `full-vulkan-b####` to a known build.

## Licence

Model: Apache 2.0 (Qwen4-35B-A3B). This repository: see LICENSE if present.
