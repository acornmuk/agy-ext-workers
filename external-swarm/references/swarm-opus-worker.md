# Swarm Opus Worker

Delegate all code changes to Claude Code Opus via `run_opus_worker.sh` (Linux) or `run_opus_worker.ps1` (Windows). Never edit or create code directly with `edit_file` or `write_file`.

## Run (`run_command`)
- Params: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- **Background task ID returned**: End your turn immediately (0-token wait, no polling). If the timeout notification fires, call `manage_task(status)` once: if the task is still running normally, do **not** `kill` it — end your turn immediately and wait for the completion notification.
- **Synchronous exit (within 500ms, no task ID)**: No notification will arrive; inspect the exit code and stderr immediately, then follow Report & Follow-up.
- In `workspace:"share"`, always use `--cwd "$(pwd)"` and never pass `--worktree`.
- Use the `--effort` assigned in your brief (`medium`, `high`, or `max`; default `high`):

```bash
"${HOME}/.gemini/config/skills/opus-worker/scripts/run_opus_worker.sh" \
  --cwd "$(pwd)" \
  --effort <medium|high|max> <<'EOF'
<goal, owned files, forbidden scope, verification criteria>
EOF
```

On Windows (PowerShell 5.1 or 7+):

```powershell
$brief = @'
<goal, owned files, forbidden scope, verification criteria>
'@
$promptFile = Join-Path $env:TEMP "opus-brief-$([guid]::NewGuid()).md"
[System.IO.File]::WriteAllText($promptFile, $brief, (New-Object System.Text.UTF8Encoding($false)))
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\.gemini\config\skills\opus-worker\scripts\run_opus_worker.ps1" `
  --cwd "$PWD" --effort <medium|high|max> --prompt-file $promptFile
```

## Report & Follow-up
- Check the exit code first. On a non-zero exit, inspect stderr and `log=<log_file>`, then post `@coordinator [blocked]` with the error and log path instead of `[done]`.
- On exit 0, extract `result` and `session_id` from `stream-json` (if stdout is truncated, read the last 5 lines of the `log=<log_file>` path printed on stderr: `tail -n 5 <log_file>`, or `Get-Content <log_file> -Tail 5 -Encoding UTF8` on Windows).
- Check `pwd`, `git branch --show-current`, `git status --short`, and `git diff --stat`, then post `@verifier [done]` (or `@coordinator [done]`) including your workspace `pwd`, branch name, changed files, verification output, and `session_id` (in `workspace:"share"`, commit owned files locally only if instructed in your brief).
- On change requests, pass `--resume <session_id>` (same flag on Linux and Windows) to continue the same session (fall back to a fresh run if resume fails).
