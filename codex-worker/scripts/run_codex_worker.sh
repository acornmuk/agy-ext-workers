#!/usr/bin/env bash
set -euo pipefail

resolve_path() {
  local path="$1" target
  if target="$(readlink -f "$path" 2>/dev/null)" && [[ -n "$target" ]]; then
    printf '%s\n' "$target"
    return
  fi
  while [[ -L "$path" ]]; do
    target="$(readlink "$path")"
    [[ "$target" == /* ]] || target="$(dirname "$path")/${target}"
    path="$target"
  done
  printf '%s/%s\n' "$(cd -P "$(dirname "$path")" && pwd -P)" "$(basename "$path")"
}

# -I keeps modules in the worker cwd (e.g. json.py) from shadowing the standard library.
PYTHON_CMD=()
find_python() {
  local check='import sys; sys.exit(sys.version_info[0] != 3)'
  if python3 -I -c "$check" >/dev/null 2>&1; then
    PYTHON_CMD=(python3 -I)
  elif python -I -c "$check" >/dev/null 2>&1; then
    PYTHON_CMD=(python -I)
  elif py -3 -I -c "$check" >/dev/null 2>&1; then
    PYTHON_CMD=(py -3 -I)
  fi
}

# Prints any errors, then the final agent message, sliced to MAX_CHARS and labeled on non-zero exit.
emit_compact() {
  local text="" head_chars tail_chars
  [[ -f "$LOG_FILE" ]] || return 0
  if [[ ${#PYTHON_CMD[@]} -gt 0 ]]; then
    "${PYTHON_CMD[@]}" - "$LOG_FILE" "$MAX_CHARS" "$STATUS" <<'PY' 2>/dev/null && return 0
import json, os, re, sys

def collapse(value):
    lines = value.replace("\r\n", "\n").split("\n")
    return "\n".join(line.rstrip("\r").rsplit("\r", 1)[-1] for line in lines)

log_file, max_chars, status = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
with open(log_file, "rb") as f:
    raw = f.read().decode("utf-8", "replace")

answer = ""
errors = []
for line in raw.split("\n"):
    line = line.strip()
    if not line.startswith("{"):
        continue
    try:
        event = json.loads(line)
    except Exception:
        continue
    kind = event.get("type")
    if kind == "item.completed":
        item = event.get("item")
        if isinstance(item, dict) and item.get("type") == "agent_message":
            value = item.get("text")
            answer = value if isinstance(value, str) else ""
    elif kind in ("error", "turn.failed"):
        source = event.get("error") if kind == "turn.failed" else event
        message = source.get("message") if isinstance(source, dict) else None
        if isinstance(message, str) and message and message not in errors:
            errors.append(message)

parts = ["[error] " + message for message in errors]
text = "\n".join(parts + ([answer] if answer.strip() else []))
if not text.strip():
    text = "\n".join(line for line in collapse(raw).split("\n") if not re.match(r'\s*\{\s*["}]', line))

text = collapse(text)
if not text.strip():
    notice = "[codex-worker] compact: no final agent message in log (exit=%d); full log: " % status
    sys.stdout.buffer.write(notice.encode("utf-8") + os.fsencode(log_file) + b"\n")
    sys.stdout.buffer.flush()
else:
    out = text.encode("utf-8", "replace")
    if len(text) > max_chars:
        head = max_chars // 3
        marker = "\n[... truncated %d chars (head 1/3 + tail 2/3); full log: " % (len(text) - max_chars)
        out = (
            text[:head].encode("utf-8", "replace")
            + marker.encode("utf-8")
            + os.fsencode(log_file)
            + b" ...]\n"
            + text[head - max_chars:].encode("utf-8", "replace")
        )
    if status != 0:
        out = b"[exit=%d; partial output]\n" % status + out
    sys.stdout.buffer.write(out if out.endswith(b"\n") else out + b"\n")
    sys.stdout.buffer.flush()
PY
  fi
  if command -v jq >/dev/null 2>&1; then
    text="$(jq -nrR '
      [inputs | fromjson? | objects] as $events
      | (([$events[] | select(.type == "item.completed") | .item | objects | select(.type == "agent_message")]
          | last | .text | strings) // "") as $answer
      | (reduce ($events[]
          | if .type == "error" then .message elif .type == "turn.failed" then .error.message? else empty end
          | strings | select(. != "")) as $message
          ([]; if index([$message]) then . else . + [$message] end)) as $errors
      | [($errors[] | "[error] " + .), ($answer | select(test("\\S")))] | join("\n")
    ' "$LOG_FILE" 2>/dev/null || true)"
  else
    echo "warning: python3 or jq is required to extract the final answer from ${LOG_FILE}" >&2
  fi
  if [[ "$text" =~ [^[:space:]] ]]; then
    text="$(printf '%s\n' "$text" | LC_ALL=C sed -e $'s/\r*$//' -e $'s/.*\r//')"
  else
    text="$(LC_ALL=C sed -e $'s/\r*$//' -e $'s/.*\r//' -e '/^[[:space:]]*{[[:space:]]*["}]/d' "$LOG_FILE")"
  fi
  if [[ ! "$text" =~ [^[:space:]] ]]; then
    printf '[codex-worker] compact: no final agent message in log (exit=%s); full log: %s\n' "$STATUS" "$LOG_FILE"
    return 0
  fi
  if [[ "$STATUS" -ne 0 ]]; then
    printf '[exit=%s; partial output]\n' "$STATUS"
  fi
  if [[ ${#text} -gt $MAX_CHARS ]]; then
    head_chars=$((MAX_CHARS / 3))
    tail_chars=$((MAX_CHARS - head_chars))
    printf '%s\n[... truncated %s chars (head 1/3 + tail 2/3); full log: %s ...]\n%s\n' \
      "${text:0:head_chars}" "$((${#text} - MAX_CHARS))" "$LOG_FILE" "${text: -tail_chars}"
  else
    printf '%s\n' "$text"
  fi
}

REPO_ROOT="$(dirname "$(dirname "$(dirname "$(resolve_path "${BASH_SOURCE[0]}")")")")"
CWD="$(pwd)"
MODEL="${CODEX_MODEL:-gpt-6.3-astra}"
EFFORT="${CODEX_EFFORT:-medium}"
SANDBOX="${CODEX_SANDBOX:-workspace-write}"
CODEX_BIN="${CODEX_BIN:-$(command -v codex 2>/dev/null || echo "${HOME}/.local/bin/codex")}"
PERSIST=0
RESUME_ID=""
LOG_FILE=""
PROMPT_FILE=""
COMPACT=0
MAX_CHARS=12000
EXTRA_ARGS=()

if [[ -n "${CODEX_WORKER_RULES:-}" ]]; then
  RULES_FILE="$CODEX_WORKER_RULES"
elif [[ -f "${HOME}/.codex/worker-rules.md" ]]; then
  RULES_FILE="${HOME}/.codex/worker-rules.md"
else
  RULES_FILE="${REPO_ROOT}/shared/worker-rules.md"
fi

# Rejects an absent value or a wrapper flag in its place; other values may start with "-".
require_value() {
  if [[ $# -ge 2 ]]; then
    case "$2" in
      --cwd|--model|--effort|--sandbox|--persist|--resume|--log|--prompt-file|--compact|--max-chars|--read-only|--) ;;
      *) return 0 ;;
    esac
  fi
  echo "error: missing value for $1" >&2
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cwd)
      require_value "$@"
      CWD="$2"
      shift 2
      ;;
    --model)
      require_value "$@"
      MODEL="$2"
      shift 2
      ;;
    --effort)
      require_value "$@"
      EFFORT="$2"
      shift 2
      ;;
    --sandbox)
      require_value "$@"
      SANDBOX="$2"
      shift 2
      ;;
    --persist)
      PERSIST=1
      shift
      ;;
    --resume)
      require_value "$@"
      RESUME_ID="$2"
      PERSIST=1
      shift 2
      ;;
    --log)
      require_value "$@"
      LOG_FILE="$2"
      shift 2
      ;;
    --prompt-file)
      require_value "$@"
      PROMPT_FILE="$2"
      shift 2
      ;;
    --compact)
      COMPACT=1
      shift
      ;;
    --max-chars)
      require_value "$@"
      MAX_CHARS="$2"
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

if [[ ! "$MAX_CHARS" =~ ^0*[1-9][0-9]{0,8}$ ]]; then
  echo "error: invalid --max-chars value '${MAX_CHARS}' (expected: integer from 1 to 999999999)" >&2
  exit 2
fi
MAX_CHARS=$((10#$MAX_CHARS))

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

if [[ "$SANDBOX" == "read-only" ]]; then
  EXPECT_CONFIG=0
  for arg in "${EXTRA_ARGS[@]}"; do
    CONFIG=""
    if [[ "$EXPECT_CONFIG" -eq 1 ]]; then
      CONFIG="$arg"
    fi
    EXPECT_CONFIG=0
    case "$arg" in
      -s*|--sandbox|--sandbox=*|--dangerously-bypass-*|--full-auto|--yolo|--approve-for-me|--add-dir|--add-dir=*)
        echo "error: ${arg%%=*} cannot be combined with --sandbox read-only" >&2
        exit 2
        ;;
      -c|--config) EXPECT_CONFIG=1 ;;
      --config=*) CONFIG="${arg#--config=}" ;;
      -c*) CONFIG="${arg#-c}"; CONFIG="${CONFIG#=}" ;;
    esac
    CONFIG_KEY="${CONFIG%%=*}"
    CONFIG_KEY="${CONFIG_KEY//[[:space:]\"\']/}"
    if [[ "$CONFIG_KEY" =~ ^(sandbox([._-]|$)|approval_policy([.]|$)) ]]; then
      echo "error: config override '${CONFIG_KEY}' cannot be combined with --sandbox read-only" >&2
      exit 2
    fi
  done
fi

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
  LOG_DIR="${TMPDIR:-/tmp}"
  LOG_FILE="${LOG_DIR%/}/codex-worker-${TS}-$$.jsonl"
fi

mkdir -p "$(dirname "$LOG_FILE")"
if [[ "$LOG_FILE" != /* ]]; then
  LOG_FILE="$(CDPATH= cd -- "$(dirname "$LOG_FILE")" && pwd)/$(basename "$LOG_FILE")"
fi
[[ "$CWD" == "-" ]] && CWD="./-"
CDPATH= cd -- "$CWD"
CWD="$(pwd -P)"
find_python

RULES_ARGS=()
if [[ -f "$RULES_FILE" ]]; then
  RULES_TOML=""
  if [[ ${#PYTHON_CMD[@]} -gt 0 ]]; then
    RULES_TOML="$("${PYTHON_CMD[@]}" -c 'import json, sys; sys.stdout.write(json.dumps(sys.stdin.buffer.read().decode("utf-8").strip()))' < "$RULES_FILE")"
  elif command -v jq >/dev/null 2>&1; then
    RULES_TOML="$(jq -Rs 'sub("^\\s+"; "") | sub("\\s+$"; "")' < "$RULES_FILE" || true)"
  fi
  if [[ -n "$RULES_TOML" ]]; then
    RULES_ARGS=(-c "developer_instructions=${RULES_TOML}")
  else
    echo "warning: python3 or jq is required to encode worker rules; continuing without ${RULES_FILE}" >&2
  fi
fi

GIT_ARGS=()
if ! git -C "$CWD" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  GIT_ARGS=(--skip-git-repo-check)
fi

EPHEMERAL_ARGS=()
if [[ "$PERSIST" -eq 0 ]]; then
  EPHEMERAL_ARGS=(--ephemeral)
fi

echo "[codex-worker] cwd=${CWD} model=${MODEL} effort=${EFFORT} sandbox=${SANDBOX} persist=${PERSIST} resume=${RESUME_ID:-none} compact=${COMPACT} log=${LOG_FILE}" >&2

if [[ -n "$RESUME_ID" ]]; then
  CODEX_CMD=(
    "$CODEX_BIN" exec resume
    -m "$MODEL"
    --ignore-user-config
    --ignore-rules
    --disable memories
    --disable plugins
    --effort "$EFFORT"
    -c 'approval_policy="never"'
    -c "sandbox_mode=\"${SANDBOX}\""
    --json
    "${RULES_ARGS[@]}"
    "${GIT_ARGS[@]}"
    "${EXTRA_ARGS[@]}"
    "$RESUME_ID" -
  )
else
  CODEX_CMD=(
    "$CODEX_BIN" exec
    -m "$MODEL"
    -C "$CWD"
    --ignore-user-config
    --ignore-rules
    --disable memories
    --disable plugins
    --no-read-memories
    --effort "$EFFORT"
    -c 'approval_policy="never"'
    -s "$SANDBOX"
    "${EPHEMERAL_ARGS[@]}"
    --json
    "${RULES_ARGS[@]}"
    "${GIT_ARGS[@]}"
    "${EXTRA_ARGS[@]}"
    -
  )
fi

STATUS=0
if [[ "$COMPACT" -eq 1 ]]; then
  "${CODEX_CMD[@]}" <<< "$PROMPT" > "$LOG_FILE" || STATUS=$?
else
  "${CODEX_CMD[@]}" <<< "$PROMPT" | tee "$LOG_FILE" || STATUS=$?
fi

SESSION_ID=""
if [[ ${#PYTHON_CMD[@]} -gt 0 ]]; then
  SESSION_ID="$("${PYTHON_CMD[@]}" - "$LOG_FILE" <<'PY' 2>/dev/null || true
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
sys.stdout.write(sid)
PY
)"
elif command -v jq >/dev/null 2>&1; then
  SESSION_ID="$(jq -rR 'fromjson? | objects | .thread_id // empty' "$LOG_FILE" 2>/dev/null | head -n 1 || true)"
fi
if [[ -n "$SESSION_ID" ]]; then
  echo "[codex-worker] session_id=${SESSION_ID}" >&2
fi

if [[ "$COMPACT" -eq 1 ]]; then
  (emit_compact) || true
fi

exit "$STATUS"
