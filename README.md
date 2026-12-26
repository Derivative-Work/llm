# Local inference

One llama.cpp server on `127.0.0.1:8080` loads either of two vision-capable models on request, one at a
time. It is tuned for a 32 GB RTX 5090 and serves Claude Code, OpenAI-compatible clients and OpenClaw.

| Model id | Model | Context | GPU memory |
|---|---|---|---|
| `qwen3.8-27b` | Qwen3.8-27B Q4_K_M, BF16 vision projector, DFlash2 drafter | 128K (q8_0 KV) | 26.9 GB |
| `glimmer-1.5` | Muse Glimmer 1.5 30B INT4 (Meta's GGUF), vision projector, DFlash-2 drafter | 256K | 24.7 GB |

## Set up

    git clone <this repo> ~/llm && cd ~/llm
    ./setup.sh                 # or: ./setup.sh --models qwen3.8-27b --check

`setup.sh` is safe to re-run. It:

1. checks for the tools it needs and the disk space (about 42 GB for everything);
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

- A model loads on the first request that names it (about 14 s) and unloads after 15 idle minutes, which
  frees the GPU. Asking for the other model swaps them.
- Unload now and keep the server up:
  `curl -X POST -H "Authorization: Bearer $(grep -v '^#' api-keys | head -1)" -d '{"model":"qwen3.8-27b"}' 'http://127.0.0.1:8080/models/unload?wait=1'`
- Chat: http://127.0.0.1:8080, the built-in web UI (it asks for the key).
- Claude Code: `source ~/llm/claude-local.sh`, then `claude-local`, or `LLM_MODEL=glimmer-1.5 claude-local`.
- OpenAI-compatible: `http://127.0.0.1:8080/v1`. Anthropic-compatible: `http://127.0.0.1:8080` (`/v1/messages`).
- Test a model: `python3 -I tools/check.py qwen3.8-27b [image.jpg ...]` (`--unload` to free the GPU after).

## Files

- `manifest.tsv`: every download, with size, sha256 and pinned URL.
- `models.ini`: the server's model presets (paths relative to this directory). The server reads it only at
  startup: `systemctl --user restart llama-server` after editing.
- `templates/qwen3.8-27b.jinja`: Qwen3.8's chat template with one change. `qwen3.8-27b.gguf.jinja` is the
  original as embedded in the GGUF (Apache-2.0, from Qwen). `setup.sh` warns if the GGUF's template
  stops matching it.
- `claude-local.sh`: the `claude-local` shell function.
- `tools/check.py`: smoke test. `tools/gguf_template.py`: prints a GGUF's embedded chat template.

## Why the settings are what they are

- **Qwen's template patch.** Claude Code sends system messages in the middle of the conversation; Qwen's
  template refuses any system message that isn't first (HTTP 500). The patched copy renders them in place.
  Glimmer's template already accepts them.
- **`--effort xhigh` in `claude-local`.** Claude Code asks for reasoning effort "high", which Qwen's template
  rejects (it takes low, medium, xhigh). xhigh is both models' own default. Override with `LLM_EFFORT`.
- **Every Claude Code model slot points at one model**, so background calls don't make the server swap models.
- **Drafter lengths.** Qwen's DFlash2 drafter has a block of 8; raising `spec-draft-n-max` from the default 3
  to 7 took code generation from 195 to 301 tok/s. Glimmer uses Meta's 15. The per-request
  `speculative.n_max` field is ignored by the server.
- **`cram = 4096`** halves the host-RAM prompt cache, because this machine has 38 GiB of RAM shared with ComfyUI.

## Measured on the RTX 5090 (2026-12-26)

- Qwen3.8-27B: 77.5 tok/s alone, 301 tok/s with the drafter on code. Prompts 4,580 tok/s.
- Glimmer 1.5: 94 tok/s alone, 160 to 245 tok/s with the drafter. Prompts 4,700 tok/s.
- Both read Ignore All's card 44 exactly at 1920 and 1024 px wide, pass a two-step tool call, and complete a
  read-only Claude Code task.
- PCIe runs at Gen5 x16 under load (Gen1 at idle is power saving).

## OpenClaw on a macOS VM

This VM is behind libvirt NAT, so tunnel from here: `ssh -R 8080:127.0.0.1:8080 <mac-vm>`. OpenClaw then
uses `http://127.0.0.1:8080/v1` with `api: "openai-completions"`, the key from `api-keys`, model ids
`qwen3.8-27b` or `glimmer-1.5`, `input: ["text", "image"]`, and a `contextWindow` no larger than the
model's context above.
