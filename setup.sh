#!/usr/bin/env bash
# Set up local inference from this repo: the llama.cpp prebuilt CUDA build, the models in
# manifest.tsv, an API key, and the llama-server systemd user service (installed, not enabled).
# Safe to re-run: anything already in place and verified is skipped. See README.md.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE"

CUDA=13.5
MODELS=""          # empty = every model group in the manifest
SERVICE=1
VERIFY=0
CHECK=0
UNIT_NAME=llama-server

usage() {
  cat <<EOF
Usage: ./setup.sh [options]

  --models LIST   comma-separated models to download (default: all of: $(model_groups | paste -sd, -))
  --cuda VER      llama.cpp CUDA build: 13.5 (default) or 12.8 (for drivers older than CUDA 13)
  --no-service    don't install the systemd user unit
  --verify        re-hash files that were already verified
  --check         afterwards, start the service if needed and test each model (tools/check.py)
  -h, --help      show this help
EOF
}

say()  { printf '\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

manifest() { awk -F'\t' '!/^#/ && NF >= 5' manifest.tsv; }
model_groups() { awk -F'\t' '!/^#/ && NF >= 5 && $1 !~ /^engine-/ && !seen[$1]++ { print $1 }' manifest.tsv; }
has_group() { awk -F'\t' -v g="$1" '$1 == g { f = 1 } END { exit !f }' manifest.tsv; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --models) MODELS="${2:?--models needs a list}"; shift 2 ;;
    --cuda) CUDA="${2:?--cuda needs a version}"; shift 2 ;;
    --no-service) SERVICE=0; shift ;;
    --verify) VERIFY=1; shift ;;
    --check) CHECK=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done

ENGINE_GROUP="engine-cuda-$CUDA"
has_group "$ENGINE_GROUP" || die "no llama.cpp build for CUDA $CUDA in manifest.tsv"
if [[ -z "$MODELS" ]]; then
  mapfile -t GROUPS_SEL < <(model_groups)
else
  IFS=, read -r -a GROUPS_SEL <<< "$MODELS"
  for g in "${GROUPS_SEL[@]}"; do
    [[ "$g" != engine-* ]] && has_group "$g" || die "unknown model '$g' (known: $(model_groups | paste -sd' ' -))"
  done
fi

# ---------------------------------------------------------------- preflight
say "Checking prerequisites"
for c in curl sha256sum tar python3 stat df awk; do
  command -v "$c" >/dev/null || die "missing command: $c"
done
if command -v nvidia-smi >/dev/null && nvidia-smi >/dev/null 2>&1; then
  nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader | sed 's/^/    GPU: /'
else
  warn "nvidia-smi not working: the CUDA build needs an NVIDIA GPU and driver"
fi

# Rows of the manifest for one group: "path size sha url" per line.
rows() { manifest | awk -F'\t' -v g="$1" '$1 == g { print $2 "\t" $3 "\t" $4 "\t" $5 }'; }

size_of() { [[ -f "$1" ]] && stat -c %s "$1" || echo 0; }

# Bytes still to download for a group (skips verified files).
missing_bytes() {
  local total=0 path size sha url have
  while IFS=$'\t' read -r path size sha url; do
    [[ -f "$path.ok" && "$(size_of "$path")" == "$size" ]] && continue
    have=$(size_of "$path"); (( have > size )) && have=0
    total=$(( total + size - have ))
  done < <(rows "$1")
  echo "$total"
}

fetch_file() { # path size sha url
  local path=$1 size=$2 sha=$3 url=$4 have
  mkdir -p "$(dirname "$path")"
  have=$(size_of "$path")
  if [[ -f "$path.ok" && "$have" == "$size" && $VERIFY == 0 ]]; then
    echo "    ok        $path"
    return
  fi
  if (( have > size )); then
    warn "$path is larger than expected; downloading it again"
    rm -f "$path" "$path.ok"; have=0
  fi
  if (( have < size )); then
    echo "    download  $path ($(( (size - have) / 1000000 )) MB)"
    local progress=(-sS); [[ -t 1 ]] && progress=(--progress-bar)
    curl -fL --retry 5 --retry-delay 5 -C - "${progress[@]}" -o "$path" "$url" \
      || die "download failed: $url (re-run to resume)"
  fi
  echo "    verify    $path"
  if ! echo "$sha  $path" | sha256sum -c --quiet - 2>/dev/null; then
    mv -f "$path" "$path.bad"
    die "checksum mismatch for $path (moved to $path.bad); re-run to download it again"
  fi
  echo "$sha" > "$path.ok"
}

fetch_group() {
  local path size sha url
  while IFS=$'\t' read -r path size sha url; do
    fetch_file "$path" "$size" "$sha" "$url"
  done < <(rows "$1")
}

# ---------------------------------------------------------------- engine
TAG=$(rows "$ENGINE_GROUP" | sed -nE '1s/.*llama-(b[0-9]+)-bin.*/\1/p')
ENGINE_DIR="llama-$TAG"
engine_ok() { [[ -x "$ENGINE_DIR/llama-server" && "$(cat "$ENGINE_DIR/.variant" 2>/dev/null)" == "cuda-$CUDA" ]]; }

need=0
engine_ok || need=$(missing_bytes "$ENGINE_GROUP")
for g in "${GROUPS_SEL[@]}"; do need=$(( need + $(missing_bytes "$g") )); done
free=$(( $(df -B1 --output=avail "$HERE" | tail -1) ))
say "Disk: $(( need / 1000000000 )) GB to download, $(( free / 1000000000 )) GB free"
(( need + 5000000000 > free )) && die "not enough disk space (need the download plus 5 GB to spare)"

if engine_ok; then
  say "llama.cpp $TAG (CUDA $CUDA) already installed"
else
  say "Installing llama.cpp $TAG (CUDA $CUDA)"
  fetch_group "$ENGINE_GROUP"
  tmp=$(mktemp -d "$HERE/.extract.XXXXXX")
  while IFS=$'\t' read -r path _; do tar -xzf "$path" -C "$tmp"; done < <(rows "$ENGINE_GROUP")
  [[ -d "$tmp/$ENGINE_DIR" ]] || die "unexpected archive layout (no $ENGINE_DIR/)"
  for d in "$tmp"/cudart-*/; do
    if [[ -d "$d" ]]; then cp -a "$d". "$tmp/$ENGINE_DIR/"; fi
  done
  echo "cuda-$CUDA" > "$tmp/$ENGINE_DIR/.variant"
  rm -rf "$ENGINE_DIR"; mv "$tmp/$ENGINE_DIR" "$ENGINE_DIR"; rm -rf "$tmp"
  while IFS=$'\t' read -r path _; do rm -f "$path" "$path.ok"; done < <(rows "$ENGINE_GROUP")
fi
ln -sfn "$ENGINE_DIR" bin
version=$(bin/llama-server --version 2>&1 || true)
devices=$(bin/llama-server --list-devices 2>&1 || true)
sed -n 's/^version/    version/p' <<< "$version"
if [[ "$devices" == *CUDA0* ]]; then
  sed -n 's/^ *\(CUDA\)/    \1/p' <<< "$devices"
else
  sed 's/^/    /' <<< "$devices" >&2
  warn "llama.cpp sees no CUDA device. On a driver older than CUDA 13, try: ./setup.sh --cuda 12.8"
fi

# ---------------------------------------------------------------- models
for g in "${GROUPS_SEL[@]}"; do
  say "Model: $g"
  fetch_group "$g"
done

# Qwen3.8's template is served from templates/ with one patch; warn if the GGUF's own template
# no longer matches the original it was patched from (e.g. after a model update).
if [[ -f models/qwen3.8-27b/Qwen3.8-27B-Q4_K_M.gguf ]]; then
  embedded=$(python3 -I tools/gguf_template.py models/qwen3.8-27b/Qwen3.8-27B-Q4_K_M.gguf)
  if [[ "$embedded" != "$(cat templates/qwen3.8-27b.gguf.jinja)" ]]; then
    warn "Qwen3.8's embedded chat template differs from templates/qwen3.8-27b.gguf.jinja; re-check the patch"
  fi
fi

# ---------------------------------------------------------------- API key
if [[ ! -s api-keys ]]; then
  say "Creating API key (api-keys)"
  ( umask 077
    { echo "# llama-server API key, one per line (used by claude-local.sh, tools/check.py, OpenClaw)"
      python3 -I -c 'import secrets; print("sk-local-" + secrets.token_urlsafe(24))'; } > api-keys )
else
  chmod 600 api-keys
fi

# ---------------------------------------------------------------- service
if (( SERVICE )); then
  unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
  unit="$unit_dir/$UNIT_NAME.service"
  mkdir -p "$unit_dir"
  rendered=$(sed "s|@LLM_HOME@|$HERE|g" systemd/llama-server.service.in)
  if [[ -f "$unit" ]] && [[ "$(cat "$unit")" == "$rendered" ]]; then
    say "Service $UNIT_NAME already up to date"
  else
    say "Installing service $unit"
    printf '%s\n' "$rendered" > "$unit"
    systemctl --user daemon-reload
    systemctl --user is-active -q "$UNIT_NAME" && warn "$UNIT_NAME is running; restart it to apply: systemctl --user restart $UNIT_NAME"
  fi
fi

# ---------------------------------------------------------------- check
if (( CHECK )); then
  (( SERVICE )) || die "--check needs the service (drop --no-service)"
  started=0
  if ! systemctl --user is-active -q "$UNIT_NAME"; then
    say "Starting $UNIT_NAME for the check"
    systemctl --user start "$UNIT_NAME"; started=1
    for _ in $(seq 30); do curl -s -o /dev/null http://127.0.0.1:8080/health && break; sleep 1; done
  fi
  for g in "${GROUPS_SEL[@]}"; do
    say "Checking $g"
    python3 -I tools/check.py --unload "$g"
  done
  (( started )) && systemctl --user stop "$UNIT_NAME"
fi

echo
echo "Done. Next:"
if (( SERVICE )); then
  echo "  systemctl --user start $UNIT_NAME      # serves on http://127.0.0.1:8080 (not enabled at boot)"
else
  echo "  ./setup.sh                             # without --no-service, to install the $UNIT_NAME unit"
fi
echo "  source $HERE/claude-local.sh && claude-local"
echo "  python3 -I tools/check.py ${GROUPS_SEL[0]}   # quick test of one model"
