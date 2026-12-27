# Local inference

One llama.cpp server on `127.0.0.1:8080` loads any of three vision-capable models on request, one at a
time. It is tuned for a 32 GB RTX 5090 and serves Claude Code, OpenAI-compatible clients and OpenClaw.

| Model id | Model | Context | GPU memory |
|---|---|---|---|
| `qwen3.8-27b` | Qwen3.8-27B Q4_K_M, BF16 vision projector, DFlash2 drafter | 128K (q8_0 KV) | 26.9 GB |
| `glimmer-1.5` | Muse Glimmer 1.5 30B INT4 (Meta's GGUF), vision projector, DFlash-2 drafter | 256K | 24.7 GB |
| `qwen4-35b-a3b` | Qwen4-35B-A3B UD-Q4_K_M (Unsloth's GGUF), BF16 vision projector, built-in MTP drafter | 256K (q8_0 KV) | 29.6 GB |

## Set up

    git clone https://github.com/Derivative-Work/llm.git ~/llm && cd ~/llm
    ./setup.sh                 # or: ./setup.sh --models qwen3.8-27b --check

`setup.sh` is safe to re-run. It:

1. checks for the tools it needs and the disk space (about 78 GB for all three models: 21 GB Qwen3.8,
   19 GB Glimmer, 36 GB Qwen4);
2. downloads llama.cpp b13722's prebuilt CUDA 13.5 build and its CUDA libraries into `llama-b13722/`,
   linked as `bin/` (`--cuda 12.8` for drivers older than CUDA 13);
3. downloads the models into `models/` (resumable), pinned to Hugging Face commits in `manifest.tsv`, and
   verifies every file's sha256;
4. creates `api-keys` (one random key, mode 600) if it is missing;
5. installs the `llama-server` systemd user unit from `systemd/llama-server.service.in`, without enabling it
   (`--no-service` to skip);
6. with `--check`, starts the server and runs `tools/check.py` on each model.

Needs: an NVIDIA GPU and driver, `curl`, `tar`, `sha256sum`, `python3`, a systemd user session. No sudo,
CUDA toolkit or Docker. Nothing is written outside this directory except the unit file in
`~/.config/systemd/user/`.

## Use

    systemctl --user start llama-server     # not enabled at boot
    systemctl --user stop llama-server      # before YuE2 / ComfyUI / Blender jobs on this GPU
    journalctl --user -u llama-server -f

- A model loads on the first request that names it (about 14 s from disk, 2 s if the files are still in the
  page cache) and unloads after 15 idle minutes, which frees the GPU. Asking for another model swaps them.
- Unload now and keep the server up:
  `curl -X POST -H "Authorization: Bearer $(grep -v '^#' api-keys | head -1)" -d '{"model":"qwen3.8-27b"}' 'http://127.0.0.1:8080/models/unload?wait=1'`
- Chat: http://127.0.0.1:8080, the built-in web UI (it asks for the key).
- Claude Code: `source ~/llm/claude-local.sh`, then `claude-local`, or `LLM_MODEL=glimmer-1.5 claude-local`,
  or `LLM_MODEL=qwen4-35b-a3b claude-local`.
- OpenAI-compatible: `http://127.0.0.1:8080/v1`. Anthropic-compatible: `http://127.0.0.1:8080` (`/v1/messages`).
- Test a model: `python3 -I tools/check.py qwen3.8-27b [image.jpg ...]` (`--unload` to free the GPU after).

## Files

- `manifest.tsv`: every download, with size, sha256 and pinned URL.
- `models.ini`: the server's model presets (paths relative to this directory). The server reads it only at
  startup: `systemctl --user restart llama-server` after editing.
- `templates/qwen3.8-27b.jinja`: Qwen3.8's chat template with one change, noted at its top.
  `qwen3.8-27b.gguf.jinja` is the original as embedded in the GGUF. `setup.sh` warns if the GGUF's
  template stops matching it.
- `claude-local.sh`: the `claude-local` shell function.
- `tools/check.py`: smoke test. `tools/gguf_template.py`: prints a GGUF's embedded chat template.

## Why the settings are what they are

- **Qwen's template patch.** Claude Code sends system messages in the middle of the conversation; Qwen's
  template refuses any system message that isn't first (HTTP 500). The patched copy renders them in place.
  Glimmer's template already accepts them.
- **`--effort xhigh` in `claude-local`.** Claude Code asks for reasoning effort "high", which Qwen3.8's
  template rejects (it takes low, medium, xhigh); Qwen4's rejects "medium" (it takes low, high, xhigh).
  xhigh is the one level all three accept. Override with `LLM_EFFORT`.
- **Every Claude Code model slot points at one model**, so background calls don't make the server swap models.
- **Drafter lengths.** Qwen's DFlash2 drafter has a block of 8; raising `spec-draft-n-max` from the default 3
  to 7 took code generation from 195 to 301 tok/s. Glimmer uses Meta's 15. The per-request
  `speculative.n_max` field is ignored by the server.
- **`cram = 4096`** halves the host-RAM prompt cache, because this machine has 38 GiB of RAM shared with ComfyUI.
- **Qwen4's n-gram table stays off the GPU** (`ot = per_layer_token_embd=CPU`). It is the second GGUF part,
  11.5 GB; the 23.7 GB model plus KV cache fills the GPU without it. llama.cpp's default `--lazy-mode auto`
  reads its rows from disk as needed instead of holding it in memory: the loaded server used 1.1 GB of RAM.
  Reads go through the page cache, which the kernel gives back under memory pressure.
- **Qwen4's MTP draft length is 3.** Without drafting it decodes at 200 tok/s. On code, 1, 2, 3, 4 and 6
  draft tokens gave 264, 328, 359, 349 and 340 tok/s; on prose 218, 223, 209, 188 and 151. 3 is best for
  code, which is the main use.
- **Qwen4 without thinking:** send `chat_template_kwargs: {"enable_thinking": false}`. Its
  `reasoning_effort: "off"` returns HTTP 500 here, because the server already sets `enable_thinking=true`.
  Glimmer has no off; its lowest is `reasoning_effort: "low"`.
- **Qwen4's images are capped at 2,116 tokens** (llama.cpp's default; the model takes up to 4,096). Raising
  it with `image-max-tokens` costs GPU memory, and only 2.4 GB is left at 256K context.

## Measured on the RTX 5090 (2026-12-26)

- Qwen3.8-27B: 77.5 tok/s alone, 301 tok/s with the drafter on code. Prompts 4,580 tok/s.
- Glimmer 1.5: 94 tok/s alone, 160 to 245 tok/s with the drafter. Prompts 4,700 tok/s.
- Qwen4-35B-A3B: 200 tok/s alone, 360 tok/s with MTP on code and about 220 on prose. Its thinking length
  varies a lot: the poem in `tools/check.py` took 720 to 6,870 tokens at the default effort (high).
- Long prompts (Python source with one planted fact a third of the way in; every model found it):

  | Prompt | Qwen3.8-27B | Glimmer 1.5 | Qwen4-35B-A3B |
  |---|---|---|---|
  | ~15K tokens | 3,890 tok/s | 4,220 tok/s | 7,020 tok/s |
  | ~60K tokens | 3,220 tok/s | 3,870 tok/s | 8,050 tok/s |
  | ~110K tokens | 2,680 tok/s (41 s) | | |
  | ~200K tokens | (past its 128K) | 3,030 tok/s (63 s) | 7,040 tok/s (30 s) |

- All three read Ignore All's card 44 exactly at 1920 and 1024 px wide and pass a two-step tool call.
  Through `claude-local`, each fixed three planted bugs in a small Python module without touching its
  tests and confirmed with the test suite, in 7 or 8 turns (20 to 29 s including the load). That task is
  too easy to rank them.
- PCIe runs at Gen5 x16 under load (Gen1 at idle is power saving).

## OpenClaw on a macOS VM

This VM is behind libvirt NAT, so tunnel from here: `ssh -R 8080:127.0.0.1:8080 <mac-vm>`. OpenClaw then
uses `http://127.0.0.1:8080/v1` with `api: "openai-completions"`, the key from `api-keys`, model ids
`qwen3.8-27b`, `glimmer-1.5` or `qwen4-35b-a3b`, `input: ["text", "image"]`, and a `contextWindow` no larger than the
model's context above.

## Licences

- **Code:** [MIT](LICENSE).
- **`templates/qwen3.8-27b*.jinja`:** Qwen3.8-27B's chat template, by the Qwen team, under the
  [Apache License 2.0](LICENSES/Apache-2.0.txt). `qwen3.8-27b.jinja` is modified, as its header says.
- **llama.cpp and the models** aren't in this repo: `setup.sh` downloads them from their publishers, and
  each stays under its own licence.
