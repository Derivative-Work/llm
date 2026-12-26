# Claude Code against the local llama-server (127.0.0.1:8080). Source this file (bash), then run:
#   claude-local                 # Qwen3.8-27B
#   LLM_MODEL=glimmer-1.5 claude-local
#   LLM_MODEL=qwen4-35b-a3b claude-local
# Every model slot points at the same local model, so background calls never make the
# server swap models (it holds one at a time).
# Effort defaults to xhigh, the one level all three templates accept (Qwen3.8's and Glimmer's
# own default). Qwen3.8 takes low, medium, xhigh; Glimmer low, medium, high, xhigh; Qwen4 low,
# high, xhigh (its default is high). Override with LLM_EFFORT.
_LLM_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

claude-local() {
  local m="${LLM_MODEL:-qwen3.8-27b}" ctx
  case "$m" in glimmer-1.5|qwen4-35b-a3b) ctx=262144 ;; *) ctx=131072 ;; esac
  ANTHROPIC_BASE_URL="${LLM_URL:-http://127.0.0.1:8080}" \
  ANTHROPIC_AUTH_TOKEN="$(grep -v '^#' "$_LLM_HOME/api-keys" | head -1)" \
  ANTHROPIC_MODEL="$m" \
  ANTHROPIC_DEFAULT_OPUS_MODEL="$m" \
  ANTHROPIC_DEFAULT_SONNET_MODEL="$m" \
  ANTHROPIC_DEFAULT_HAIKU_MODEL="$m" \
  ANTHROPIC_DEFAULT_FABLE_MODEL="$m" \
  CLAUDE_CODE_MAX_CONTEXT_TOKENS="$ctx" \
  CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
  CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1 \
  CLAUDE_CODE_ATTRIBUTION_HEADER=0 \
  claude --effort "${LLM_EFFORT:-xhigh}" "$@"
}
