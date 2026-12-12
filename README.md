# ai-server — Qwen4-35B-A3B on a 32 GB APU

Docker Compose stack serving **one** model, **Qwen4-35B-A3B (UD-IQ4_XS)**, through
llama.cpp on Vulkan, plus **Open WebUI** for browsers and phones.

Target hardware: MINISFORUM UM780 XTX — Ryzen 7 7840HS, Radeon 780M (gfx1103),
32 GB DDR5-5600 (~90 GB/s), Ubuntu 26.04 LTS, headless.

Intended clients: **Pi** (`pi.dev`), which has a built-in `llama.cpp` provider, and
**Open WebUI** at `http://<host>:3000`. The web UI holds the API key server-side,
so people using it never handle credentials.

## Why one model and not a router

This used to run llama-server in router mode with three GGUFs. Two things changed:

1. **Qwen4 covers nearly everything on its own** — chat, coding, agent work and
   translation — at 19.5 GB resident. Gemma 4 needs 17 GB, so it
   cannot be resident alongside it on a 29.64 GiB box. There is nothing left to
   route between.
2. **Router mode hangs on Qwen4.** Pointed at a directory holding its two split
   GGUFs, the load stalls at 0% CPU with GTT full, the request dies with
   `request cancelled while waiting for model`, and the container then refuses to
   stop — SIGKILL cannot reap the child, which sits in `D` state — until reboot.
   With `-m` on part 1 only, the same model loads in **21 s**.

## The model

| File | Size | Role |
| --- | --- | --- |
| `qwen4/Qwen4-35B-A3B-UD-IQ4_XS-00001-of-00002.gguf` | 20.5 GB | Backbone, ~3B active per token |
| `qwen4/Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf` | 11.5 GB | N-gram table ("engram"), stays on NVMe |
| `qwen4/mmproj-F16.gguf` | 0.9 GB | Vision projector — downloaded but NOT loaded; see below |

Stored total is ~57B parameters — a ~35B MoE backbone, a **~20B per-layer n-gram
embedding table**, and a ~2B MTP head — in 32.0 GB on disk, more than this box can
address at once.

It runs because the engram is a **lookup structure, not per-token weights**: only
the bigram/trigram entries a token hits are ever read. `--load-mode mmap`,
`--lazy-mode on` and `-ot per_layer_token_embd=CPU` keep it on NVMe and page it in
on demand.

**Vision is off.** Adding `--mmproj` on top of the 19.5 GB backbone overruns the
24 GiB GTT — `device lost on Vulkan0`, `vk::Queue::submit: ErrorDeviceLost`, ~22 s
into the load. Text-only leaves ~4.5 GB of headroom. Either retry vision at a
smaller `-c`, or bring Gemma 4 back from `~/models-parked` if vision matters more
than context.

**`-ot per_layer_token_embd=CPU` is mandatory.** Without it llama.cpp tries to
place the whole 11.5 GB table in the GPU buffer and OOMs.

**Those three flags are for this model only.** Applied to an ordinary model on
RADV/APU they make the weights resident twice — page cache plus Vulkan device
memory — so a 21.7 GiB model demands ~43 GiB of a 29.6 GiB machine:

```
radv/amdgpu: Not enough memory for command submission.
E ggml_vulkan: device lost on Vulkan0
terminate called after throwing an instance of 'vk::DeviceLostError'
```

## Host prep (once)

### 1. BIOS — shrink the UMA frame buffer

**Advanced → AMD CBS → NBIO Common Options → GFX Configuration**, then
`iGPU Configuration` = `UMA_Specified` and **UMA Frame Buffer Size** = 1 GB (or
512 MB if offered).

If `AMD CBS` is not visible, press **Ctrl+F1** on the main BIOS page — it is
hidden by default on much Minisforum firmware.

Linux cannot do this: kernel 7.0 exposes `/sys/class/drm/cardX/device/uma/carveout`
only when the ATOM VBIOS implements ATCS 0xA, and this board does not. Nor does
`amdgpu.vramlimit` help — it caps driver usage without returning the reserved
carveout to the OS.

Effect on this box: VRAM 4.0 → 1.0 GiB, `MemTotal` 26.68 → **29.64 GiB**.

### 2. Kernel — raise the GTT

Add to `GRUB_CMDLINE_LINUX` in `/etc/default/grub`:

```
amdgpu.gttsize=24576 ttm.pages_limit=6291456
```

`24576` is MiB of GTT (24 GiB); `6291456` is that in 4 KiB pages.

Qwen4's backbone is 20.5 GB and it ran with 19.5 GB of GTT resident plus ~9 GB of
page cache for the engram at 32k context, so 24 GiB is comfortable. Then:

```sh
sudo update-grub
sudo reboot
```

Verify:

```sh
for d in /sys/class/drm/card*/device; do
  [ -e "$d/mem_info_vram_total" ] && cat "$d"/mem_info_{vram,gtt}_total
done
grep MemTotal /proc/meminfo
```

Card numbering is not stable across reboots — changing the carveout moved the
device from `card0` to `card1` on the reference machine — so glob, never hardcode.

**ReBAR is irrelevant.** Resizable BAR widens the PCIe window a discrete card maps
VRAM through; on an APU there is no PCIe link to VRAM. `gttsize` is the knob.

### 3. Headless

```sh
sudo systemctl set-default multi-user.target
sudo reboot
```

Frees roughly 1.2 GiB and stops a compositor competing for the GPU. Reversible
with `set-default graphical.target`; you can still get a console on a monitor for
BIOS work.

### 4. Docker

Install Docker Engine and the Compose plugin, then add yourself to the `docker`
group so `docker compose` works without `sudo`:

- https://docs.docker.com/engine/install/ubuntu/
- https://docs.docker.com/engine/install/linux-postinstall/

### 5. Filesystem

Keep `./qwen4` on fast random-read storage and **do not enable compression**
(btrfs `compress=zstd`, ZFS) on it — the engram table is read in small random
chunks and transparent compression makes that measurably worse.

## Setup

```sh
./setup.sh                      # writes .env: render GID + generated API key
scripts/check-host.sh           # preflight: RAM, GTT, UMA, model files, docker
scripts/fetch-model.sh          # ~32 GB: both split parts + vision projector
docker compose up -d
```

`fetch-model.sh` is resumable — re-run it if the connection drops. `QUANT=` selects
a different backbone, but `compose.yml` names `UD-IQ4_XS` explicitly.

## Connecting Pi

```sh
export LLAMA_BASE_URL=http://<host>:9931
export LLAMA_API_KEY=<the key from .env>
pi
```

Then `/login llama.cpp` (one-time; it accepts the URL and key) and `/model`.

**Qwen4 defaults to thinking on.** It emits `reasoning_content` and can burn a
small `max_tokens` budget entirely on reasoning, returning an empty `content` with
`finish_reason: length`. Either raise the budget or disable it:

```sh
curl ... -d '{"chat_template_kwargs":{"enable_thinking":false}, ...}'
```

In Pi, `/thinking off` is the equivalent.

## Open WebUI

`http://<host>:3000`. The first account created becomes admin.

It is configured with `OPENAI_API_BASE_URLS` pointing at the model server and
`OPENAI_API_KEYS` carrying the same bearer token, both server-side — a browser user
never types a URL or a key, which is the point.

- **Thinking is visible.** Open WebUI shows reasoning in a collapsible block.
  Suppress it per model in admin settings if it confuses people.
- **Phone use:** open the URL in Safari/Chrome and "Add to Home Screen". It becomes
  a fullscreen PWA with no store install.
- **LAN only.** Reaching it from outside the house needs a VPN, not a config change.

## Verifying it is on the GPU

```sh
docker logs qwen4 2>&1 | grep -Ei 'vulkan|device|offload|ggml'
curl -s http://127.0.0.1:9931/health
```

You want a `ggml_vulkan: Found 1 Vulkan devices` line naming the Radeon 780M. If
every tensor is CPU, the container cannot see the render node — check `RENDER_GID`.

## Tuning

| Variable | Default | Notes |
| --- | --- | --- |
| `CTX_SIZE` | 32768 | Qwen4's KV is tiny (~0.02 MB/token), so this is cheap to raise. |
| `LLAMA_PORT` | 9931 | Kept from the router era so existing Pi configs keep working. |
| `LLAMA_IMAGE` | `server-vulkan` | Pin a digest once you have a build that works. |

## Expected performance

Measured on the reference box, 32k context, Vulkan RADV, 2026-12-12:

| Metric | Result |
| --- | --- |
| Load | **21 s** |
| Decode | **19.1 / 21.8 tok/s** (two runs) |
| Prefill at 1.6k | 339 tok/s |
| Prefill at 4.8k | 483 tok/s |
| Prefill at 10.7k | **609 tok/s** — a 14k prompt answered in 17.6 s |
| Memory | 19.5 GB GTT + ~9 GB page cache, ~10 GB available |

Prefill *improves* with depth on this architecture (hybrid attention, only 10 of 40
layers keep a KV cache), which is the opposite of a classic dense model. For scale,
the retired Qwen3.6-35B-A3B ran 23.7 tok/s decode but only 131 tok/s prefill at 32k
— Qwen4 is ~8% slower to decode and roughly 5× faster to reach the first token on
long prompts.

## Troubleshooting

1. **`MemTotal` under 28 GiB** — the BIOS UMA setting did not take.
2. **OOM on load** — `gttsize` not raised, or `RENDER_GID` wrong so nothing is on
   the GPU and it all lands in host memory.
3. **"device lost on Vulkan0" / "Not enough memory for command submission"** —
   `--load-mode mmap` or `--lazy-mode on` reached a model that has no n-gram table,
   so it was allocated twice. Those flags belong only to Qwen4.
4. **Load hangs at 0% CPU, then the container will not stop** — you pointed a
   *router* at the split GGUFs. Serve with `-m` on part 1 only. Only a reboot
   clears the stuck child.
5. **`unknown argument`** — the image predates a flag. Re-pull `server-vulkan`, or
   pin a known build.
6. **Container reports "unhealthy" while `/health` returns 200** — the image's
   built-in healthcheck probes `:8080`. `compose.yml` overrides it to `:9931`.

## Bringing the old models back

Qwen3.6-35B-A3B and Gemma 4 are parked in `~/models-parked/`. To use one, revert
`compose.yml` to router mode (`git log --oneline` has the commit), move the
directory back into `./models`, and restart. They do not fit alongside Qwen4.

## Licence

Models: Apache 2.0 (Qwen4). This repository: see LICENSE if present.
