# GPU-accelerated local LLMs on Intel Macs (AMD GPU): Vulkan and Metal

This kit builds **llama.cpp**, the inference engine LM Studio wraps, with GPU
acceleration on an **Intel Mac with an AMD GPU**. You get two interchangeable
engine builds and **Llama Chat**, a double-click Mac app that runs the engine
and shows its chat interface with a model picker. It needs no Homebrew and no
admin rights.

It was built and tested on a 2019 16-inch MacBook Pro (8-core Core i9, Radeon
Pro 5600M 8 GB, macOS 15.7.3). Measured there with a small test model
(Qwen2.5-1.5B-Instruct Q4_K_M, `llama-bench`, tokens per second):

| Backend | Reading a prompt (pp512) | Generating (tg128) | |
|---|---:|---:|---|
| **Vulkan** (via MoltenVK) | 1022 | 115 | Recommended |
| **Metal** | 143 | 81 | Works, with two settings the launcher applies for you |
| CPU only | 208 | 26 | For comparison |

Larger models are slower on every backend. Run `./selftest.sh` to measure the
model you actually use.

> **Why not LM Studio itself?** LM Studio on macOS
> [requires Apple Silicon](https://lmstudio.ai/docs/app/system-requirements).
> The `lms` CLI and `lmstudio-js` (this repo and its sibling) are TypeScript
> *clients* for the closed-source desktop app. They contain no inference code,
> so there is nothing in them to compile for Intel. The engine has to come from
> llama.cpp directly, which is what this kit builds.

## Contents

```
macos-intel/
├── BUILD-macos-intel.md   this guide
├── get-cmake.sh           installs a private copy of CMake (skip if you have cmake)
├── get-vulkan-sdk.sh      installs the LunarG Vulkan SDK with MoltenVK
├── build-vulkan.sh        builds llama.cpp with the Vulkan backend
├── build-metal.sh         builds llama.cpp with the Metal backend
├── build-app.sh           builds Llama Chat.app, a double-click app around the chat
├── app/                   the app's source (Swift)
├── llama.sh               launcher: ./llama.sh vulkan|metal [server options]
├── selftest.sh            checks a backend's output is correct, and its speed
├── llamactl.py            local web panel to switch backends and models
└── common.sh              shared settings, including the tested llama.cpp release
```

Everything is built into a workspace at `~/llama-macos-intel/` (override with
`LLAMA_WORKSPACE`). Models go in `~/llama-macos-intel/models/`.

## Quick start

```bash
cd macos-intel
./get-cmake.sh            # skip if `cmake --version` already works
./get-vulkan-sdk.sh       # ~400 MB download, 2.6 GB installed
./build-vulkan.sh         # a few minutes

# put a .gguf model in ~/llama-macos-intel/models/  (see "Get a model")

./selftest.sh vulkan      # confirms correct output and prints the speed
./build-app.sh            # builds Llama Chat.app into ~/Applications
```

Then open **Llama Chat** from the Applications folder in your home folder, or
from Spotlight. To build the Metal variant as well, run `./build-metal.sh`.

## The Llama Chat app

`./build-app.sh` builds a small native Mac app, `~/Applications/Llama Chat.app`.
Opening it:

- starts the engine (Vulkan unless you choose otherwise) serving every `.gguf`
  in `~/llama-macos-intel/models/`;
- shows llama.cpp's chat interface in its own window, with a model picker in
  the message box. A model is loaded when you first use it, and one model is
  kept loaded at a time so that switching frees the card's memory;
- stops the engine when you quit or close the window.

The **Engine** menu switches between Vulkan and Metal, restarts the engine,
opens the models folder, and shows the engine log. After adding a model to the
folder, choose **Engine > Restart Engine** so it appears in the picker.

It is a window around the same server the rest of this guide describes, so
while it is open the OpenAI-compatible API is at `http://127.0.0.1:8080/v1`
for any other client. If a server is already running on that port (started
from Terminal or the switcher panel), the app uses it and leaves it running
when you quit.

The app keeps its own copy of the launcher, so rebuild it with `./build-app.sh`
after updating the kit. It is signed for this Mac only. To check it from
Terminal, run it with `--selftest`: it sends a test message through its own
window, saves pictures of the result in `~/llama-macos-intel/logs/`, and quits.

    ~/Applications/Llama\ Chat.app/Contents/MacOS/LlamaChat --selftest

It does not search for or download models. Put the files in the models folder
yourself (see "Get a model").

## 1. Prerequisites

- An Intel Mac with an AMD GPU. Tested on macOS 15.7.3 only.
- **Xcode** or the **Command Line Tools** (`xcode-select --install`).
- **CMake**: `./get-cmake.sh` downloads a checksum-verified copy into the
  workspace. If you use Homebrew, `brew install cmake` works too.
- Disk space: about 3.5 GB for the tools and builds, plus your models.

## 2. Build the Vulkan engine (recommended)

```bash
./get-vulkan-sdk.sh
./build-vulkan.sh
./llama.sh vulkan --list-devices
```

`get-vulkan-sdk.sh` installs the LunarG Vulkan SDK into `~/VulkanSDK/<version>/`:
only the core SDK and the MoltenVK driver, nothing system-wide. It verifies the
download against LunarG's published checksum, and it accepts the SDK licence
terms on your behalf (they are kept in the `Licenses` folder of the install).
If you prefer Homebrew, `brew install molten-vk vulkan-headers vulkan-loader
shaderc glslang` is detected instead.

macOS has no native Vulkan. MoltenVK translates Vulkan calls to Metal, and on
this hardware llama.cpp's Vulkan backend running through that translation is
considerably faster than its native Metal backend.

`--list-devices` should show your AMD card, for example
`Vulkan0: AMD Radeon Pro 5600M (8176 MiB, 8176 MiB free)`. It will also show
the Intel integrated GPU. llama.cpp spreads a model across every device it
finds, which is much slower than using the AMD card alone, so the launcher
selects the non-Intel device for you. Pass `--device <name>` to choose
yourself.

## 3. Build the Metal engine (optional)

```bash
./build-metal.sh
./llama.sh metal --list-devices
```

Metal needs no extra downloads. It is slower than Vulkan here, mainly at
reading prompts, because llama.cpp's fast Metal matrix kernels only exist for
Apple GPUs.

### What the launcher fixes for Metal on Intel Macs

llama.cpp's Metal backend has two problems on an Intel Mac with a discrete
GPU. Both were measured on the Radeon Pro 5600M, in the March 2026 release
`b8142` and in December 2026 master:

1. **The output is garbage.** The backend dispatches GPU work concurrently and
   AMD's Metal driver does not keep the required ordering. Setting
   `GGML_METAL_CONCURRENCY_DISABLE=1` gives output identical to the CPU's.
2. **It is slower than the CPU** (4.6 tokens/s generating, against 26 on the
   CPU). Model weights are memory-mapped by default, which is free on Apple
   Silicon's unified memory, but on a discrete card they stay in system RAM
   and are re-sent to the card on every step. Loading them into VRAM
   (`--load-mode none`; `--no-mmap` in older versions) gives over 80 tokens/s.

`llama.sh`, `selftest.sh` and `llamactl.py` apply both settings automatically
on Intel Macs. If you run a program from `src-metal/build/bin/` directly, set
them yourself:

```bash
GGML_METAL_CONCURRENCY_DISABLE=1 ~/llama-macos-intel/src-metal/build/bin/llama-cli \
  --load-mode none -m <model>.gguf
```

Set `LLAMA_INTEL_METAL_FIXES=0` to stop the launcher applying them.

## 4. Get a model

Put `.gguf` files in `~/llama-macos-intel/models/`. Two that are known to
download cleanly:

```bash
cd ~/llama-macos-intel/models

# Small test model, 1.1 GB (the one used for the numbers above)
curl -fL -O https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf

# A general-purpose 8B model, 4.9 GB
curl -fL -O https://huggingface.co/bartowski/Meta-Llama-3.1-8B-Instruct-GGUF/resolve/main/Meta-Llama-3.1-8B-Instruct-Q4_K_M.gguf
```

Any GGUF from Hugging Face works. With 8 GB of VRAM, a 7B to 8B model at Q4
quantization (about 4.5 to 5 GB) should fit entirely on the card with room for
the context. Larger models need some layers left on the CPU (`-ngl 30` instead
of the default 999) and will be slower. This sizing is arithmetic, not a
measurement: only the small test model has been benchmarked with this kit.

## 5. Run it from Terminal

The app above is the easy way. The launcher underneath it works on its own:

```bash
./llama.sh vulkan                                            # every model in the folder
./llama.sh vulkan -m ~/llama-macos-intel/models/<model>.gguf # one model, loaded at once
./llama.sh metal  -m ~/llama-macos-intel/models/<model>.gguf
```

Open **<http://127.0.0.1:8080>** in a browser for the same chat interface. The
server also speaks the OpenAI-compatible API on that port. With no model named
it serves every model in the folder and the chat page offers a picker.

The launcher adds these defaults unless you pass your own:
`--host 127.0.0.1 --port 8080 -ngl 999 -c 8192` (all layers on the GPU, an
8192-token context). Everything else you pass goes straight to `llama-server`,
for example `-c 16384` or `--port 9090`.

The first second or so after each start is slow while the GPU compiles its
shaders.

## 6. Switching between Vulkan and Metal

The backend is fixed when `llama-server` starts, so the chat WebUI cannot
switch it. The switch sits one level up.

**In the app:** choose **Engine > Vulkan** or **Engine > Metal**.

**In the browser:** run the control panel and open **<http://127.0.0.1:8090>**.

```bash
python3 llamactl.py
```

Pick a backend and a model, set GPU layers and context, and press
**Start / Switch**. It restarts `llama-server` on the chosen backend, links to
the chat WebUI, and shows the server log.

**On the command line:** stop the server with Ctrl-C and start it again with
the other backend name.

## 7. Check that it works

```bash
./selftest.sh vulkan
./selftest.sh metal
```

A GPU backend can fail silently: it runs, reports the GPU, and produces
fluent-looking garbage. The self-test runs a short deterministic generation
with the launcher's settings, checks the answer, and then prints `llama-bench`
speeds. Run it after every build, and whenever you change the llama.cpp
version, macOS, or the Vulkan SDK.

## 8. Versions and updating

Both builds default to llama.cpp release **`b13605`**, the last one tested with
this kit (with Vulkan SDK 1.4.370.0). The default lives in `common.sh`.

To build something newer, then confirm it still behaves:

```bash
LLAMA_REF=master ./build-vulkan.sh && ./selftest.sh vulkan
LLAMA_REF=master ./build-metal.sh  && ./selftest.sh metal
```

If a self-test fails, run the build script again without `LLAMA_REF` to go
back to the tested release. `LLAMA_REPO=<url>` builds from a fork.

Earlier versions of this kit pinned the Vulkan build to `b8142`, because later
builds produced gibberish through MoltenVK on Intel Macs with AMD GPUs
([#20029](https://github.com/ggml-org/llama.cpp/issues/20029),
[#20104](https://github.com/ggml-org/llama.cpp/issues/20104), both closed
upstream without a code fix). With the MoltenVK in Vulkan SDK 1.4.370.0 the
problem no longer reproduces on the Radeon Pro 5600M, and `b8142` no longer
compiles with that SDK's shader compiler, so the pin has been removed.

## 9. Troubleshooting

- **`selftest.sh metal` fails, or Metal output is nonsense.** You are running
  without the two settings in section 3. Start through `llama.sh`, and check
  `LLAMA_INTEL_METAL_FIXES` is not set to `0`.
- **`selftest.sh vulkan` fails with wrong output.** Update MoltenVK by running
  `./get-vulkan-sdk.sh` again, rebuild, and retest. The upstream reports also
  list turning flash attention off (`-fa off`) as a workaround.
- **Vulkan programs stop with "Library not loaded".** Rebuild with
  `./build-vulkan.sh`, which records the SDK's library folder in the programs.
- **`--list-devices` shows no Vulkan GPU.** The MoltenVK driver is not being
  found. Check that `~/llama-macos-intel/env-vulkan.sh` exists and points at a
  `MoltenVK_icd.json` that is still there, or run `./build-vulkan.sh` again.
- **Vulkan is much slower than the table above.** The model is probably being
  split across both GPUs. Check `./llama.sh vulkan --list-devices` and pass
  `--device <the AMD entry>`.
- **Generation is slow with a large model.** It did not fit in VRAM. Use a
  smaller quantization, a smaller context (`-c 4096`), or fewer GPU layers.
- **On Metal, the first reply after a while takes about 30 seconds.** Seen
  twice on the test machine on the first Metal model load of the day, then not
  again. The cause was not found. The chat shows "Processing…" meanwhile and
  the reply is correct. Vulkan did not show it.
- **Llama Chat shows "The engine has not been built yet".** Build that engine
  (`./build-vulkan.sh` or `./build-metal.sh`), then choose
  **Engine > Restart Engine**.
- **Llama Chat shows "The engine stopped" or "did not start".** Choose
  **Engine > Show Engine Log**. The same log is
  `~/llama-macos-intel/logs/app-engine.log`.
- **`lms` or LM Studio integration.** Not possible: `lms` and `lmstudio-js`
  speak LM Studio's own WebSocket protocol to the desktop app, which does not
  run on Intel Macs. Any OpenAI-compatible client works with `llama-server`.

## Uninstalling

Nothing is installed system-wide. Delete `~/llama-macos-intel/` (builds,
tools, models), `~/VulkanSDK/` (the Vulkan SDK), `~/Applications/Llama Chat.app`,
and this folder. The app's chat history and its engine preference go with
`defaults delete local.llama-macos-intel.chat` and by deleting the
`local.llama-macos-intel.chat` folders in `~/Library/WebKit`,
`~/Library/Caches` and `~/Library/HTTPStorages`.
