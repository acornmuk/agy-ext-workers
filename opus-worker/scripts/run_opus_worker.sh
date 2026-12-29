#!/usr/bin/env bash
set -euo pipefail

CWD="$(pwd)"
MODEL="${ANTHROPIC_MODEL:-claude-opus-5-6}"
EFFORT="${CLAUDE_EFFORT:-}"
WORKER_BIN="${CLAUDE_WORKER_BIN:-}"
RULES_FILE="${CLAUDE_WORKER_RULES:-${HOME}/.claude/worker-rules.md}"
RESUME_ID=""
LOG_FILE=""
PROMPT_FILE=""
EXTRA_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cwd)
      CWD="$2"
      shift 2
      ;;
    --model)
      MODEL="$2"
      shift 2
      ;;
    --effort)
      EFFORT="$2"
      shift 2
      ;;
    --resume)
      RESUME_ID="$2"
      shift 2
      ;;
    --log)
      LOG_FILE="$2"
      shift 2
      ;;
    --prompt-file)
      PROMPT_FILE="$2"
      shift 2
      ;;
    --)
      shift
      EXTRA_ARGS+=("$@")
      break
      ;;
    *)
      EXTRA_ARGS+=("$1")
      shift
      ;;
  esac
done

EFFORT_ARGS=()
if [[ -n "$EFFORT" ]]; then
  case "$EFFORT" in
    low|medium|high|xhigh|max)
      EFFORT_ARGS=(--effort "$EFFORT")
      ;;
    *)
      echo "error: invalid --effort value '${EFFORT}' (expected: low|medium|high|xhigh|max)" >&2
      exit 2
      ;;
  esac
fi

RESUME_ARGS=()
if [[ -n "$RESUME_ID" ]]; then
  RESUME_ARGS=(--resume "$RESUME_ID")
fi

RULES_ARGS=()
if [[ -z "$WORKER_BIN" ]]; then
  if [[ -x "${HOME}/.local/bin/claude-worker" ]]; then
    WORKER_BIN="${HOME}/.local/bin/claude-worker"
  elif command -v claude-worker >/dev/null 2>&1; then
    WORKER_BIN="$(command -v claude-worker)"
  elif command -v claude >/dev/null 2>&1; then
    WORKER_BIN="$(command -v claude)"
    if [[ -f "$RULES_FILE" ]]; then
      RULES_ARGS=(--append-system-prompt "$(cat "$RULES_FILE")")
    fi
  elif [[ -x "${HOME}/.local/bin/claude" ]]; then
    WORKER_BIN="${HOME}/.local/bin/claude"
    if [[ -f "$RULES_FILE" ]]; then
      RULES_ARGS=(--append-system-prompt "$(cat "$RULES_FILE")")
    fi
  else
    echo "error: claude-worker or claude binary not found in PATH" >&2
    exit 127
  fi
fi

if [[ -n "$PROMPT_FILE" ]]; then
  PROMPT="$(cat "$PROMPT_FILE")"
elif [[ ! -t 0 ]]; then
  PROMPT="$(cat)"
else
  echo "error: provide prompt via --prompt-file <path> or stdin" >&2
  exit 2
fi

if [[ -z "$LOG_FILE" ]]; then
  TS="$(date +%Y%m%d_%H%M%S)"
  LOG_FILE="/tmp/opus-worker-${TS}-$$.jsonl"
fi

mkdir -p "$(dirname "$LOG_FILE")"
cd "$CWD"

echo "[opus-worker] cwd=${CWD} model=${MODEL} effort=${EFFORT:-default} resume=${RESUME_ID:-none} log=${LOG_FILE}" >&2

STATUS=0
ANTHROPIC_MODEL="$MODEL" "$WORKER_BIN" \
  "${RULES_ARGS[@]}" \
  --dangerously-skip-permissions \
  --output-format stream-json \
  --verbose \
  "${EFFORT_ARGS[@]}" \
  "${RESUME_ARGS[@]}" \
  "${EXTRA_ARGS[@]}" \
  -p "$PROMPT" | tee "$LOG_FILE" || STATUS=$?

SESSION_ID="$(python3 - "$LOG_FILE" <<'PY' 2>/dev/null || true
import json, sys
sid = ""
with open(sys.argv[1], "r", encoding="utf-8", errors="ignore") as f:
    for line in f:
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            obj = json.loads(line)
        except Exception:
            continue
        if isinstance(obj, dict) and obj.get("session_id"):
            sid = obj["session_id"]
print(sid)
PY
)"
if [[ -n "$SESSION_ID" ]]; then
  echo "[opus-worker] session_id=${SESSION_ID}" >&2
fi

exit "$STATUS"
