# Swarm Opus Worker

Delegate all code changes to Claude Code Opus via `run_opus_worker.sh` (Linux/macOS) or `run_opus_worker.ps1` (Windows). Never edit or create code directly with `edit_file` or `write_file`.

## Run (`run_command`)
- Params: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- **Background task ID returned**: End your turn immediately (0-token wait, no polling). If the timeout notification fires, call `manage_task(status)` once and inspect the last few lines of `log=<log_file>`: if the task is still running normally, do **not** `kill` it — end your turn immediately and wait for the completion notification.
- **Synchronous exit (within 500ms, no task ID)**: No notification will arrive; inspect the exit code and stderr immediately, then follow Report & Follow-up.
- In `workspace:"share"`, always use `--cwd "$(pwd)"` and never pass `--worktree`.
- Use the `--effort` assigned in your brief (`medium`, `high`, `xhigh`, or `max`; default `medium`) and always pass `--compact`:

```bash
SKILLS_DIR="${GEMINI_SKILLS_DIR:-${HOME}/.gemini/config/skills}"
"${OPUS_WORKER_SCRIPT:-${SKILLS_DIR}/opus-worker/scripts/run_opus_worker.sh}" \
  --cwd "$(pwd)" \
  --effort <medium|high|xhigh|max> \
  --compact <<'EOF'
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
$skillsDir = if ($env:GEMINI_SKILLS_DIR) { $env:GEMINI_SKILLS_DIR } else { "$HOME\.gemini\config\skills" }
$opus = if ($env:OPUS_WORKER_SCRIPT) { $env:OPUS_WORKER_SCRIPT } else { Join-Path $skillsDir "opus-worker\scripts\run_opus_worker.ps1" }
powershell -NoProfile -ExecutionPolicy Bypass -File $opus `
  --cwd "$PWD" --effort <medium|high|xhigh|max> --compact --prompt-file $promptFile
```

## Report & Follow-up
- Check the exit code first. On a non-zero exit, inspect stderr and `log=<log_file>`, then post `@coordinator [blocked]` with the error and log path instead of `[done]`.
- On exit 0, `--compact` prints only the final answer to stdout while stderr prints `[opus-worker] session_id=<id>` and `log=<log_file>` (open the raw log only when detailed tool traces are needed).
- Check `pwd`, `git branch --show-current`, `git status --short`, and `git diff --stat`, then post `@verifier [done]` (or `@coordinator [done]`) including your workspace `pwd`, branch name, changed files, verification output, and `session_id` (in `workspace:"share"`, commit owned files locally only if instructed in your brief).
- On change requests, pass `--resume "<session_id>"` (with `--compact`) to continue the same session (fall back to a fresh run if resume fails).
