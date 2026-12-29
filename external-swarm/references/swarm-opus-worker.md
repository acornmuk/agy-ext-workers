---
name: swarm-opus-worker
description: >-
  Coding wrapper worker instructions for external-swarm: delegate coding tasks
  to Claude Code Opus via run_opus_worker.sh and report results on the swarm
  board.
disable-model-invocation: true
---

# Swarm Opus Worker

Delegate all code changes to Claude Code Opus via `run_opus_worker.sh`. Never edit or create code directly with `edit_file` or `write_file`.

## Run (`run_command`)
- Params: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- End your turn immediately after launching (0-token wait, no polling). If the timeout notification fires, call `manage_task(status)` once: if the task is still running normally, do **not** `kill` it — end your turn immediately and wait for the completion notification.
- In `workspace:"share"`, always use `--cwd "$(pwd)"` and never pass `--worktree`.
- Use the `--effort` assigned in your brief (`medium`, `high`, or `max`; default `high`):

```bash
/home/kim/.gemini/config/skills/opus-worker/scripts/run_opus_worker.sh \
  --cwd "$(pwd)" \
  --effort <medium|high|max> <<'EOF'
<goal, owned files, forbidden scope, verification criteria>
EOF
```

## Report & Follow-up
- On completion, extract `result` and `session_id` from `stream-json` (if stdout is truncated, run `tail -n 5 <log_file>` on the `log=/tmp/opus-worker-*.jsonl` path printed on stderr).
- Check `pwd`, `git branch --show-current`, `git status --short`, and `git diff --stat`, then post `@verifier [done]` (or `@coordinator [done]`) including your workspace `pwd`, branch name, changed files, verification output, and `session_id` (in `workspace:"share"`, commit owned files locally only if instructed in your brief).
- On change requests, append `-- --resume <session_id>` before `<<'EOF'` to continue the same session (fall back to a fresh run if resume fails).
