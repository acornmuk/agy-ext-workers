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

# Prints the final answer from the raw log, sliced to MAX_CHARS and labeled on non-zero exit.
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

result = assistant = ""
for line in raw.split("\n"):
    line = line.strip()
    if not line.startswith("{"):
        continue
    try:
        event = json.loads(line)
    except Exception:
        continue
    if event.get("type") == "result":
        value = event.get("result")
        result = value if isinstance(value, str) else ""
    elif event.get("type") == "assistant":
        message = event.get("message")
        content = message.get("content") if isinstance(message, dict) else None
        blocks = [
            block["text"]
            for block in (content if isinstance(content, list) else [])
            if isinstance(block, dict) and block.get("type") == "text" and isinstance(block.get("text"), str)
        ]
        assistant = "\n".join(blocks) or assistant

text = result if result.strip() else ""
if not text and status == 0:
    text = assistant
if not text.strip():
    text = "\n".join(line for line in collapse(raw).split("\n") if not re.match(r'\s*\{\s*["}]', line))

text = collapse(text)
if not text.strip():
    notice = "[opus-worker] compact: no final result in log (exit=%d); full log: " % status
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
    text="$(jq -nrR --argjson status "$STATUS" '
      [inputs | fromjson? | objects] as $events
      | (([$events[] | select(.type == "result")] | last | .result | strings) // "") as $result
      | if ($result | test("\\S")) or $status != 0 then $result
        else
          [ $events[]
            | select(.type == "assistant")
            | [.message.content[]? | objects | select(.type == "text") | .text | strings]
            | join("\n")
            | select(. != "")
          ] | last // ""
        end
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
    printf '[opus-worker] compact: no final result in log (exit=%s); full log: %s\n' "$STATUS" "$LOG_FILE"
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
MODEL="${ANTHROPIC_MODEL:-claude-opus-5-6}"
EFFORT="${CLAUDE_EFFORT:-}"
WORKER_BIN="${CLAUDE_WORKER_BIN:-}"
RESUME_ID=""
LOG_FILE=""
PROMPT_FILE=""
COMPACT=0
MAX_CHARS=12000
READ_ONLY=0
EXTRA_ARGS=()

if [[ -n "${CLAUDE_WORKER_RULES:-}" ]]; then
  RULES_FILE="$CLAUDE_WORKER_RULES"
elif [[ -f "${HOME}/.claude/worker-rules.md" ]]; then
  RULES_FILE="${HOME}/.claude/worker-rules.md"
else
  RULES_FILE="${REPO_ROOT}/shared/worker-rules.md"
fi

# Rejects an absent value or a wrapper flag in its place; other values may start with "-".
require_value() {
  if [[ $# -ge 2 ]]; then
    case "$2" in
      --cwd|--model|--effort|--resume|--log|--prompt-file|--compact|--max-chars|--read-only|--) ;;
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
    --resume)
      require_value "$@"
      RESUME_ID="$2"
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
    --read-only)
      READ_ONLY=1
      shift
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

PERMISSION_ARGS=(--dangerously-skip-permissions)
if [[ "$READ_ONLY" -eq 1 ]]; then
  for arg in "${EXTRA_ARGS[@]}"; do
    case "${arg%%=*}" in
      --dangerously-skip-permissions|--allow-dangerously-skip-permissions|--permission-mode|--tools|--allowedTools|--allowed-tools|--disallowedTools|--disallowed-tools|--mcp-config|--settings|--setting-sources|--plugin-dir|--plugin-url)
        echo "error: ${arg%%=*} cannot be combined with --read-only" >&2
        exit 2
        ;;
    esac
  done
  PERMISSION_ARGS=(
    --strict-mcp-config
    --permission-mode dontAsk
    --tools Read,Grep,Glob
    --allowedTools Read,Grep,Glob
    --disallowedTools Edit,Write,NotebookEdit,Bash
    --settings '{"disableAllHooks":true}'
  )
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
  LOG_DIR="${TMPDIR:-/tmp}"
  LOG_FILE="${LOG_DIR%/}/opus-worker-${TS}-$$.jsonl"
fi

mkdir -p "$(dirname "$LOG_FILE")"
if [[ "$LOG_FILE" != /* ]]; then
  LOG_FILE="$(CDPATH= cd -- "$(dirname "$LOG_FILE")" && pwd)/$(basename "$LOG_FILE")"
fi
[[ "$CWD" == "-" ]] && CWD="./-"
CDPATH= cd -- "$CWD"
CWD="$(pwd -P)"
find_python

echo "[opus-worker] cwd=${CWD} model=${MODEL} effort=${EFFORT:-default} resume=${RESUME_ID:-none} compact=${COMPACT} readonly=${READ_ONLY} log=${LOG_FILE}" >&2

SETTING_SOURCES_ARGS=(--setting-sources project,local)
for arg in "${EXTRA_ARGS[@]}"; do
  case "${arg%%=*}" in
    --setting-sources)
      SETTING_SOURCES_ARGS=()
      break
      ;;
  esac
done

WORKER_CMD=(
  "$WORKER_BIN"
  "${SETTING_SOURCES_ARGS[@]}"
  "${RULES_ARGS[@]}"
  "${PERMISSION_ARGS[@]}"
  --output-format stream-json
  --verbose
  "${EFFORT_ARGS[@]}"
  "${RESUME_ARGS[@]}"
  "${EXTRA_ARGS[@]}"
  -p
)

STATUS=0
if [[ "$COMPACT" -eq 1 ]]; then
  ANTHROPIC_MODEL="$MODEL" "${WORKER_CMD[@]}" <<< "$PROMPT" > "$LOG_FILE" || STATUS=$?
else
  ANTHROPIC_MODEL="$MODEL" "${WORKER_CMD[@]}" <<< "$PROMPT" | tee "$LOG_FILE" || STATUS=$?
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
        if isinstance(obj, dict) and obj.get("session_id"):
            sid = obj["session_id"]
sys.stdout.write(sid)
PY
)"
elif command -v jq >/dev/null 2>&1; then
  SESSION_ID="$(jq -rR 'fromjson? | objects | .session_id // empty' "$LOG_FILE" 2>/dev/null | tail -n 1 || true)"
fi
if [[ -n "$SESSION_ID" ]]; then
  echo "[opus-worker] session_id=${SESSION_ID}" >&2
fi

if [[ "$COMPACT" -eq 1 ]]; then
  (emit_compact) || true
fi

exit "$STATUS"
