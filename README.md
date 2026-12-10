# ai-server — llama.cpp router for local coding and chat

Docker Compose stack running **llama.cpp in router mode** on Vulkan: one process,
one OpenAI-compatible endpoint, several GGUF models loaded on demand.

Target hardware: MINISFORUM UM780 XTX — Ryzen 7 7840HS, Radeon 780M (gfx1103),
32 GB DDR5-5600 (~90 GB/s), Ubuntu 26.04 LTS, headless.

Intended clients: **Pi** (`pi.dev`), which has a built-in `llama.cpp` provider and a
`/llama` model manager, and **Open WebUI** at `http://<host>:3000` for browsers and
phones. The web UI holds the API key server-side, so people using it never handle
credentials.

## Models

| Directory | Model | Size | Character |
| --- | --- | --- | --- |
| `qwen3.6-35b-a3b/` | Qwen3.6-35B-A3B UD-Q4_K_M | 22.1 GB | Coding default. SWE-bench Verified 73.4, LiveCodeBench 80.4, 3B active → ~25 tok/s |
| `gemma-4-26b-a4b/` | Gemma 4 26B-A4B-it UD-Q4_K_M + mmproj | 17.0 + 1.2 GB | Chat and vision. Good conversation, weak at repo-level work |
| `qwen4-35b-a3b/` | Qwen4-35B-A3B UD-IQ4_XS (2 shards) | 20.5 + 11.5 GB | Optional. Newest, 1M context, ~10 tok/s |

Only one model is resident at a time — `--models-max 1` enforces it. Swapping
costs 20–60 seconds while the new weights mmap in.

### Why Qwen4 needs special treatment

Qwen4 stores three things: a ~35B backbone, a **~20B per-layer n-gram embedding
table** ("engram"), and a ~2B MTP head — ~57B parameters, 32.0 GB on disk, more
than the 26.7–29.6 GB this box can address.

It runs because the engram is a **lookup structure, not per-token weights**: only
the bigram/trigram entries a token hits are read. So `load-mode = mmap`,
`lazy-mode = on` and `override-tensor = per_layer_token_embd=CPU` keep it on NVMe
and page it in on demand.

**Those flags are per-model, not global.** They live in `models.ini`, which is not
wired in by default. Applying them to every model is what breaks the stack: on
RADV/APU the weights then occupy both the page cache and Vulkan device memory, and
a 21.7 GiB model demands ~43 GiB of a 29.6 GiB machine. Measured failure:

```
radv/amdgpu: Not enough memory for command submission.
E ggml_vulkan: device lost on Vulkan0
terminate called after throwing an instance of 'vk::DeviceLostError'
```

To enable Qwen4, add `--models-preset /models.ini` to the command and mount
`./models.ini:/models.ini:ro`. **Untested on this box** — Qwen4 is not in the
default download, so treat the preset as a starting point rather than a proven
configuration.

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

24 GiB is sized for the 22.1 GB coding model plus KV and compute buffers, leaving
~5.6 GiB of OS RAM for page cache. 22 GiB is not enough — the Q4_K_M build alone
is 22.13 GB. If you later make Qwen4 the daily driver instead, drop this to
`22528` / `5767168` and reboot; its backbone is 20.5 GB and it wants more cache.

Then:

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
group if you want `docker compose` without `sudo`:

- https://docs.docker.com/engine/install/ubuntu/
- https://docs.docker.com/engine/install/linux-postinstall/

### 5. Filesystem

Keep `./models` on fast random-read storage and **do not enable compression**
(btrfs `compress=zstd`, ZFS) on it — the engram table is read in small random
chunks and transparent compression makes that measurably worse.

## Setup

```sh
./setup.sh                      # writes .env: render GID + generated API key
scripts/check-host.sh           # preflight: RAM, GTT, UMA, models, docker
scripts/fetch-model.sh          # ~40 GB: coding + chat models
scripts/fetch-model.sh --with-qwen4   # adds Qwen4, another 32 GB
docker compose up -d
```

`fetch-model.sh` is resumable — re-run it if the connection drops.

## Connecting Pi

```sh
export LLAMA_BASE_URL=http://<host>:9931
export LLAMA_API_KEY=<the key from .env>
pi
```

Then `/login llama.cpp` (one-time; it accepts the URL and key), `/llama` to load a
model, and `/model` to select it for the session.

**Both models default to thinking on.** They emit `reasoning_content` and can burn
a small `max_tokens` budget entirely on reasoning, returning an empty `content`
with `finish_reason: length`. Either raise the budget, or disable it:

```sh
curl ... -d '{"chat_template_kwargs":{"enable_thinking":false}, ...}'
```

In Pi, `/thinking off` (or a suitable level) is the equivalent.

Behaviour worth expecting:

- **Autoload is on.** Any request naming a model loads it if it is not resident, so
  the first call after a switch blocks for ~15 s. This is required for Open WebUI:
  a browser client lists `/v1/models` and posts to `/v1/chat/completions`, and has
  no way to call `POST /models/load`. With autoload off, non-Pi clients get
  `400 model is not loaded`.
- `/llama` still works and is the explicit way to load or unload.
- Loaded and sleeping models appear in `/model`; sleeping ones wake on selection.
- Pi never deletes model files.

## Open WebUI

`http://<host>:3000`. The first account created becomes admin.

It is configured with `OPENAI_API_BASE_URLS` pointing at the router and
`OPENAI_API_KEYS` carrying the same bearer token, both server-side — a browser user
never types a URL or a key, which is the point.

- **Hide the coder model from shared accounts.** Admin panel → Models lets you
  toggle visibility. A non-technical user tapping the 22 GB coder unloads their chat
  model and makes the next message take 15 s.
- **Thinking is visible.** Both models emit reasoning and Open WebUI shows it in a
  collapsible block. Suppress it per model in the admin settings if it confuses
  people.
- **Phone use:** open the URL in Safari/Chrome and "Add to Home Screen". It becomes
  a fullscreen PWA with no store install.
- **LAN only.** Reaching it from outside the house needs a VPN, not a config change.

## Verifying it is on the GPU

```sh
docker logs llama-server 2>&1 | grep -Ei 'vulkan|device|offload|ggml'
curl -s http://127.0.0.1:9931/health
curl -s -H "Authorization: Bearer $LLAMA_API_KEY" http://127.0.0.1:9931/v1/models
```

You want a `ggml_vulkan: Found 1 Vulkan devices` line naming the Radeon 780M. If
every tensor is CPU, the container cannot see the render node — check `RENDER_GID`.

## Tuning

| Variable | Default | Notes |
| --- | --- | --- |
| `CTX_SIZE` | 32768 | Shared across slots; KV grows linearly. |
| `LLAMA_PORT` | 9931 | The llama.cpp router default and what Pi assumes. |
| `LLAMA_IMAGE` | `server-vulkan` | Pin a digest or `full-vulkan-b####` once you have a build that works. |

Per-model flags, if you ever need different context sizes per model, can be added
with an INI file and `--models-preset` (keys are CLI args without leading dashes,
`[*]` sets defaults). The global flags in `compose.yml` are enough for now.

## Expected performance

| Hardware | Bandwidth | Model | Generation |
| --- | --- | --- | --- |
| M4 Max, 64 GB | 546 GB/s | Qwen4 UD-Q4_K_M | 71.8 tok/s |
| RX 7900 XTX | 960 GB/s | Qwen4 Q4 | 86–147 tok/s |
| **UM780 XTX, 32 GB** | **~90 GB/s** | **Qwen3.6-35B Q4_K_M** | **23.7 tok/s measured** |
| **UM780 XTX, 32 GB** | **~90 GB/s** | **Qwen4 UD-IQ4_XS** | **~8–14 tok/s (est.)** |

Measured on the reference box: 23.7 tok/s decode, 9 tokens, prompt 30 tokens with
24 served from the prompt cache. Load time for the 22.1 GB model: **15 seconds**.

Prefill is the other half: a few hundred tokens/sec on short prompts, falling with
depth. A 30k-token prompt is tens of seconds to first output.

## Troubleshooting

1. **`MemTotal` under 28 GiB** — the BIOS UMA setting did not take.
2. **OOM on load** — `gttsize` not raised, or `RENDER_GID` wrong so nothing is on
   the GPU and it all lands in host memory.
3. **"device lost on Vulkan0" / "Not enough memory for command submission"** —
   `--load-mode mmap` or `--lazy-mode on` leaked into the global args. They belong
   only to models with a per-layer embedding table, via `models.ini`. Without them
   the model is allocated once, not twice.
4. **Not enough room for a second model** — `--models-max 1` should prevent it;
   `--models-memory-margin 1024` unloads LRU models until the new one fits.
5. **Model missing from `/llama` or `/v1/models`** — check the `./models` layout:
   multi-file and multimodal models each need their own subdirectory, and the
   router must be restarted after files are added.
6. **`unknown argument`** — the image predates a flag. Re-pull `server-vulkan`, or
   pin a known build.

## Licence

Models: Apache 2.0 (Qwen3.6, Qwen4) and Gemma terms (Gemma 4). This repository:
see LICENSE if present.
