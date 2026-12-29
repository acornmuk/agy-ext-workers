#!/usr/bin/env bash
set -euo pipefail

CWD="$(pwd)"
MODEL="${CODEX_MODEL:-gpt-6.3-astra}"
EFFORT="${CODEX_EFFORT:-medium}"
SANDBOX="${CODEX_SANDBOX:-workspace-write}"
CODEX_BIN="${CODEX_BIN:-$(command -v codex 2>/dev/null || echo "${HOME}/.local/bin/codex")}"
RULES_FILE="${CODEX_WORKER_RULES:-${HOME}/.codex/worker-rules.md}"
PERSIST=0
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
    --sandbox)
      SANDBOX="$2"
      shift 2
      ;;
    --persist)
      PERSIST=1
      shift
      ;;
    --resume)
      RESUME_ID="$2"
      PERSIST=1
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

case "$EFFORT" in
  low|medium|high|xhigh|max|ultra|persistent)
    ;;
  *)
    echo "error: invalid --effort value '${EFFORT}' (expected: low|medium|high|xhigh|max|ultra|persistent)" >&2
    exit 2
    ;;
esac

case "$SANDBOX" in
  read-only|workspace-write|danger-full-access)
    ;;
  *)
    echo "error: invalid --sandbox value '${SANDBOX}' (expected: read-only|workspace-write|danger-full-access)" >&2
    exit 2
    ;;
esac

if [[ ! -x "$CODEX_BIN" ]]; then
  echo "error: codex binary not found or not executable: ${CODEX_BIN}" >&2
  exit 127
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
  LOG_FILE="/tmp/codex-worker-${TS}-$$.jsonl"
fi

mkdir -p "$(dirname "$LOG_FILE")"
cd "$CWD"

RULES_ARGS=()
if [[ -f "$RULES_FILE" ]]; then
  RULES_TOML="$(python3 -c 'import json, sys; print(json.dumps(sys.stdin.read().strip()))' < "$RULES_FILE")"
  RULES_ARGS=(-c "developer_instructions=${RULES_TOML}")
fi

GIT_ARGS=()
if ! git -C "$CWD" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  GIT_ARGS=(--skip-git-repo-check)
fi

EPHEMERAL_ARGS=()
if [[ "$PERSIST" -eq 0 ]]; then
  EPHEMERAL_ARGS=(--ephemeral)
fi

echo "[codex-worker] cwd=${CWD} model=${MODEL} effort=${EFFORT} sandbox=${SANDBOX} persist=${PERSIST} resume=${RESUME_ID:-none} log=${LOG_FILE}" >&2

STATUS=0
if [[ -n "$RESUME_ID" ]]; then
  "$CODEX_BIN" exec resume \
    -m "$MODEL" \
    --ignore-user-config \
    --disable memories \
    --disable plugins \
    --effort "$EFFORT" \
    -c 'approval_policy="never"' \
    -c "sandbox_mode=\"${SANDBOX}\"" \
    --json \
    "${RULES_ARGS[@]}" \
    "${GIT_ARGS[@]}" \
    "${EXTRA_ARGS[@]}" \
    "$RESUME_ID" - <<< "$PROMPT" | tee "$LOG_FILE" || STATUS=$?
else
  "$CODEX_BIN" exec \
    -m "$MODEL" \
    -C "$CWD" \
    --ignore-user-config \
    --disable memories \
    --disable plugins \
    --no-read-memories \
    --effort "$EFFORT" \
    -c 'approval_policy="never"' \
    -s "$SANDBOX" \
    "${EPHEMERAL_ARGS[@]}" \
    --json \
    "${RULES_ARGS[@]}" \
    "${GIT_ARGS[@]}" \
    "${EXTRA_ARGS[@]}" \
    - <<< "$PROMPT" | tee "$LOG_FILE" || STATUS=$?
fi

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
        if isinstance(obj, dict) and obj.get("thread_id"):
            sid = obj["thread_id"]
            break
print(sid)
PY
)"
if [[ -n "$SESSION_ID" ]]; then
  echo "[codex-worker] session_id=${SESSION_ID}" >&2
fi

exit "$STATUS"
