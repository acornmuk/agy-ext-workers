---
name: codex-worker
description: >-
  Delegate tasks to the local Codex CLI worker (`codex exec`) with clean
  context, JSONL logging, and zero-token background waiting.
disable-model-invocation: true
---

# Codex Worker (`codex exec`)

## Rules
- **English brief by default**: Write `<task brief>` in English for token efficiency and alignment with `worker-rules.md`. If Korean UI strings, comments, or docs are required, state that explicitly in the brief.
- **No polling**: After launching, end your turn with no more tool calls and wait for the completion notification (0-token wait).
- **Check-in on timeout only**: Only when `NotificationTimeoutSeconds` fires, call `manage_task(status)` once to inspect recent JSONL output, briefly report progress, and keep waiting.
- **Never kill or duplicate**: Never kill a running worker or spawn a duplicate on the same files without explicit user approval.

## Run (`run_command`)
Pass a concise, self-contained task brief (goal, scope, constraints, verification) via heredoc:

```bash
/home/kim/.gemini/config/skills/codex-worker/scripts/run_codex_worker.sh \
  --cwd "/absolute/path/to/workspace" <<'EOF'
<task brief>
EOF
```

- Required `run_command` params: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- Defaults: `--model gpt-6.3-astra`, `--effort medium`, `--sandbox workspace-write`, clean context (`--ignore-user-config`, memories & plugins disabled, `--ephemeral`), and `~/.codex/worker-rules.md` injected via `developer_instructions`.
- Optional flags: `--effort <low|medium|high|xhigh|max|ultra|persistent>`, `--model <id>`, `--sandbox <read-only|workspace-write|danger-full-access>`, `--persist` (save session instead of `--ephemeral`), `--resume <session_id>` (continue a persisted session via `codex exec resume`), `--log <path>`, `--prompt-file <path>`, `-- <extra codex flags>`.
- Session ID: printed to stderr on exit as `[codex-worker] session_id=<id>` for follow-up `--resume` turns.
- Live monitoring (for user): `tail -f /tmp/codex-worker-*.jsonl | jq -r --unbuffered 'select(.type == "item.completed" or .type == "turn.completed" or .type == "error")'`
- On completion: check the final message and `git diff` / test results as needed, and report concisely.
