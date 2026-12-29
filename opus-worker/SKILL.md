---
name: opus-worker
description: >-
  Delegate tasks to the local Claude Code Opus worker CLI (`claude-worker` /
  `claude -p`) with `stream-json` logging and zero-token background waiting.
disable-model-invocation: true
---

# Opus Worker (`claude -p`)

## Rules
- **English brief by default**: Write `<task brief>` in English for token efficiency and alignment with `worker-rules.md`. If Korean UI strings, comments, or docs are required, state that explicitly in the brief.
- **No polling**: After launching, end your turn with no more tool calls and wait for the completion notification (0-token wait).
- **Check-in on timeout only**: Only when `NotificationTimeoutSeconds` fires, call `manage_task(status)` once to inspect recent `stream-json` output, briefly report progress, and keep waiting.
- **Never kill or duplicate**: Never kill a running worker or spawn a duplicate on the same files without explicit user approval.

## Run (`run_command`)
Pass a concise, self-contained task brief (goal, scope, constraints, verification) via heredoc:

```bash
/home/kim/.gemini/config/skills/opus-worker/scripts/run_opus_worker.sh \
  --cwd "/absolute/path/to/workspace" \
  --effort medium <<'EOF'
<task brief>
EOF
```

- Required `run_command` params: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- Optional flags: `--effort <low|medium|high|xhigh|max>` (pass when user specifies e.g. `medium` / `high`; omit to use Claude CLI default), `--model <id>` (default `claude-opus-5-6`), `--resume <session_id>` (continue a previous session), `--log <path>`, `--prompt-file <path>`, `-- <extra claude flags>`.
- Session ID: printed to stderr on exit as `[opus-worker] session_id=<id>` for follow-up `--resume` turns.
- Live monitoring (for user): `tail -f /tmp/opus-worker-*.jsonl | jq -r --unbuffered 'select(.type == "assistant" or .type == "tool_use" or .type == "result")'`
- On completion: check the final `result` event, verify key outputs if needed, and report concisely.
