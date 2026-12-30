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

run_with_python_timeout() {
  "${PYTHON_CMD[@]}" -c '
import os, signal, subprocess, sys
timeout_sec = int(sys.argv[1])
proc = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    sys.exit(proc.wait(timeout=timeout_sec))
except subprocess.TimeoutExpired:
    for sig, grace in ((signal.SIGTERM, 5), (signal.SIGKILL, 1)):
        try:
            os.killpg(proc.pid, sig)
        except ProcessLookupError:
            break
        try:
            proc.wait(timeout=grace)
            break
        except subprocess.TimeoutExpired:
            pass
    sys.exit(124)
' "$TIMEOUT" "$@"
}

# Prints any errors, then the final agent message, sliced to MAX_CHARS and labeled on non-zero exit.
emit_compact() {
  local text="" head_chars tail_chars exit_prefix=""
  [[ -f "$LOG_FILE" ]] || return 0
  if [[ "$TIMED_OUT" -eq 1 ]]; then
    exit_prefix="[exit=${STATUS}; timed out after ${TIMEOUT}s; partial output]"
  elif [[ "$STATUS" -ne 0 ]]; then
    exit_prefix="[exit=${STATUS}; partial output]"
  fi
  if [[ ${#PYTHON_CMD[@]} -gt 0 ]]; then
    "${PYTHON_CMD[@]}" - "$LOG_FILE" "$MAX_CHARS" "$STATUS" "$TIMED_OUT" "$TIMEOUT" <<'PY' 2>/dev/null && return 0
import json, os, re, sys

def collapse(value):
    lines = value.replace("\r\n", "\n").split("\n")
    return "\n".join(line.rstrip("\r").rsplit("\r", 1)[-1] for line in lines)

log_file, max_chars, status = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
timed_out, timeout_sec = int(sys.argv[4]), int(sys.argv[5])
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
    if timed_out:
        notice = "[codex-worker] compact: timed out after %ds with no final agent message (exit=%d); full log: " % (timeout_sec, status)
    else:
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
    if timed_out:
        out = ("[exit=%d; timed out after %ds; partial output]\n" % (status, timeout_sec)).encode("utf-8") + out
    elif status != 0:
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
    if [[ "$TIMED_OUT" -eq 1 ]]; then
      printf '[codex-worker] compact: timed out after %ss with no final agent message (exit=%s); full log: %s\n' "$TIMEOUT" "$STATUS" "$LOG_FILE"
    else
      printf '[codex-worker] compact: no final agent message in log (exit=%s); full log: %s\n' "$STATUS" "$LOG_FILE"
    fi
    return 0
  fi
  if [[ -n "$exit_prefix" ]]; then
    printf '%s\n' "$exit_prefix"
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

emit_telemetry() {
  local elapsed_int=$(( ${END_EPOCH%%.*} - ${START_EPOCH%%.*} ))
  [[ "$elapsed_int" -lt 0 ]] && elapsed_int=0
  if [[ ${#PYTHON_CMD[@]} -gt 0 && -f "$LOG_FILE" ]]; then
    "${PYTHON_CMD[@]}" - "$LOG_FILE" "$STATUS" "$START_EPOCH" "$END_EPOCH" <<'PY' >&2 2>/dev/null && return 0
import json, sys

log_file, status = sys.argv[1], int(sys.argv[2])
try:
    wall_s = max(0.0, float(sys.argv[4]) - float(sys.argv[3]))
except Exception:
    wall_s = 0.0

sid = ""
turns = 0
has_usage = False
in_tok = cached_tok = out_tok = 0

with open(log_file, "r", encoding="utf-8", errors="ignore") as f:
    for line in f:
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            obj = json.loads(line)
        except Exception:
            continue
        if not isinstance(obj, dict):
            continue
        if not sid and obj.get("thread_id"):
            sid = str(obj["thread_id"])
        if obj.get("type") == "turn.completed":
            turns += 1
            u = obj.get("usage")
            if isinstance(u, dict):
                has_usage = True
                in_tok += int(u.get("input_tokens") or 0)
                cached_tok += int(u.get("cached_input_tokens") or 0)
                out_tok += int(u.get("output_tokens") or 0)

if sid:
    sys.stdout.write(f"[codex-worker] session_id={sid}\n")

parts = [f"exit={status}"]
if turns > 0:
    parts.append(f"turns={turns}")
parts.append(f"duration={wall_s:.1f}s")
if has_usage:
    parts.append(f"in={in_tok}")
    parts.append(f"cached={cached_tok}")
    parts.append(f"out={out_tok}")
sys.stdout.write("[codex-worker] stats: " + " ".join(parts) + "\n")
PY
  fi
  if [[ -f "$LOG_FILE" ]] && command -v jq >/dev/null 2>&1; then
    local sid=""
    sid="$(jq -rR 'fromjson? | objects | .thread_id // empty' "$LOG_FILE" 2>/dev/null | head -n 1 || true)"
    [[ -n "$sid" ]] && echo "[codex-worker] session_id=${sid}" >&2
  fi
  echo "[codex-worker] stats: exit=${STATUS} duration=${elapsed_int}.0s" >&2
}

REPO_ROOT="$(dirname "$(dirname "$(dirname "$(resolve_path "${BASH_SOURCE[0]}")")")")"
CWD="$(pwd)"
MODEL="${CODEX_MODEL:-gpt-6.3-astra}"
EFFORT="${CODEX_EFFORT:-medium}"
SANDBOX="${CODEX_SANDBOX:-workspace-write}"
SANDBOX_FLAG=""
READ_ONLY_FLAG=0
CODEX_BIN="${CODEX_BIN:-$(command -v codex 2>/dev/null || echo "${HOME}/.local/bin/codex")}"
PERSIST=0
RESUME_ID=""
LOG_FILE=""
PROMPT_FILE=""
COMPACT=0
MAX_CHARS=12000
TIMEOUT="${WORKER_TIMEOUT:-0}"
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
      --cwd|--model|--effort|--sandbox|--persist|--resume|--log|--prompt-file|--compact|--max-chars|--timeout|--read-only|--) ;;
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
      SANDBOX_FLAG="$2"
      shift 2
      ;;
    --read-only)
      READ_ONLY_FLAG=1
      shift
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
    --timeout)
      require_value "$@"
      TIMEOUT="$2"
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

if [[ ! "$TIMEOUT" =~ ^0*[0-9]{1,8}$ ]]; then
  echo "error: invalid --timeout value '${TIMEOUT}' (expected: integer seconds from 0 to 99999999, 0 to disable)" >&2
  exit 2
fi
TIMEOUT=$((10#$TIMEOUT))

case "$EFFORT" in
  low|medium|high|xhigh|max|ultra|persistent)
    ;;
  *)
    echo "error: invalid --effort value '${EFFORT}' (expected: low|medium|high|xhigh|max|ultra|persistent)" >&2
    exit 2
    ;;
esac

if [[ -n "$SANDBOX_FLAG" ]]; then
  case "$SANDBOX_FLAG" in
    read-only|workspace-write|danger-full-access) ;;
    *)
      echo "error: invalid --sandbox value '${SANDBOX_FLAG}' (expected: read-only|workspace-write|danger-full-access)" >&2
      exit 2
      ;;
  esac
fi

if [[ "$READ_ONLY_FLAG" -eq 1 ]]; then
  if [[ -n "$SANDBOX_FLAG" && "$SANDBOX_FLAG" != "read-only" ]]; then
    echo "error: --sandbox ${SANDBOX_FLAG} cannot be combined with --read-only" >&2
    exit 2
  fi
  SANDBOX="read-only"
fi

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

TIMEOUT_BIN=""
if [[ "$TIMEOUT" -gt 0 ]]; then
  if command -v timeout >/dev/null 2>&1; then
    TIMEOUT_BIN="timeout"
  elif command -v gtimeout >/dev/null 2>&1; then
    TIMEOUT_BIN="gtimeout"
  elif [[ ${#PYTHON_CMD[@]} -eq 0 ]]; then
    echo "error: --timeout requires 'timeout' (coreutils) or python3" >&2
    exit 2
  fi
fi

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

echo "[codex-worker] cwd=${CWD} model=${MODEL} effort=${EFFORT} sandbox=${SANDBOX} persist=${PERSIST} resume=${RESUME_ID:-none} compact=${COMPACT} timeout=${TIMEOUT}s log=${LOG_FILE}" >&2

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

RUN_CMD=("${CODEX_CMD[@]}")
if [[ "$TIMEOUT" -gt 0 ]]; then
  if [[ -n "$TIMEOUT_BIN" ]]; then
    RUN_CMD=("$TIMEOUT_BIN" -k 5 "$TIMEOUT" "${CODEX_CMD[@]}")
  else
    RUN_CMD=(run_with_python_timeout "${CODEX_CMD[@]}")
  fi
fi

START_EPOCH="${EPOCHREALTIME:-$(date +%s)}"
STATUS=0
if [[ "$COMPACT" -eq 1 ]]; then
  "${RUN_CMD[@]}" <<< "$PROMPT" > "$LOG_FILE" || STATUS=$?
else
  "${RUN_CMD[@]}" <<< "$PROMPT" | tee "$LOG_FILE" || STATUS=$?
fi
END_EPOCH="${EPOCHREALTIME:-$(date +%s)}"

TIMED_OUT=0
if [[ "$TIMEOUT" -gt 0 && "$STATUS" -eq 124 ]]; then
  TIMED_OUT=1
  echo "[codex-worker] timed out after ${TIMEOUT}s" >&2
fi

(emit_telemetry) || true

if [[ "$COMPACT" -eq 1 ]]; then
  (emit_compact) || true
fi

exit "$STATUS"
