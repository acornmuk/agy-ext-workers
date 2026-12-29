---
name: opus-worker
description: >-
  Delegate tasks to the local Claude Code Opus worker CLI (`claude-worker` /
  `claude -p`) with `stream-json` logging and zero-token background waiting.
disable-model-invocation: true
---

# Opus Worker (`claude -p`)

## Rules
- **English brief by default**: Write `<task brief>` in English for token efficiency and alignment with `worker-rules.md`. If non-English UI strings, comments, or docs are required, state the target language explicitly in the brief.
- **No polling (background task ID only)**: When `run_command` returns a background task ID, end your turn with no more tool calls and wait for the completion notification (0-token wait).
- **Synchronous exit**: If `run_command` exits within 500ms instead (e.g. invalid flags, missing binary, fast auth/API failure), no notification will arrive; inspect the exit code and stderr immediately.
- **Check-in on timeout only**: Only when `NotificationTimeoutSeconds` fires, call `manage_task(status)` once to inspect recent `stream-json` output, briefly report progress, and keep waiting. With `--compact`, stdout stays empty until exit, so read the last few lines of `log=<path>` instead.
- **Never kill or duplicate**: Never kill a running worker or spawn a duplicate on the same files without explicit user approval.

## Run (`run_command`)
Pass a concise, self-contained task brief (goal, scope, constraints, verification) via heredoc (Linux/bash):

```bash
"${HOME}/.gemini/config/skills/opus-worker/scripts/run_opus_worker.sh" \
  --cwd "/absolute/path/to/workspace" \
  --effort medium <<'EOF'
<task brief>
EOF
```

On Windows (PowerShell 5.1 or 7+), write the brief to a UTF-8 temp file and pass `--prompt-file`; piped stdin can garble non-ASCII text:

```powershell
$brief = @'
<task brief>
'@
$promptFile = Join-Path $env:TEMP "opus-brief-$([guid]::NewGuid()).md"
[System.IO.File]::WriteAllText($promptFile, $brief, (New-Object System.Text.UTF8Encoding($false)))
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\.gemini\config\skills\opus-worker\scripts\run_opus_worker.ps1" `
  --cwd "C:\absolute\path\to\workspace" --effort medium --prompt-file $promptFile
```

- Required `run_command` params: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- Defaults: `--model claude-opus-5-6`, clean user scope via `--setting-sources project,local` (excludes global `~/.claude/CLAUDE.md` and user-level settings/MCPs while keeping project/local `CLAUDE.md`; override via `-- --setting-sources ...`), and `~/.claude/worker-rules.md` (fallback: repo `shared/worker-rules.md`) appended to the system prompt.
- Optional flags: `--effort <low|medium|high|xhigh|max>` (pass when user specifies e.g. `medium` / `high`; omit to use Claude CLI default), `--model <id>` (default `claude-opus-5-6`), `--resume <session_id>` (continue a previous session), `--log <path>`, `--prompt-file <path>`, `--compact` (print only the final answer to stdout, prefixed with `[exit=<N>; partial output]` on non-zero exit; full raw JSONL stays in `log=<path>` shown on stderr), `--max-chars <N>` (`--compact` output limit, default `12000`, range `1..999999999`; longer text keeps head 1/3 + tail 2/3), `--read-only` (review/analysis only, see below), `-- <extra claude flags>`.
- `--read-only`: replaces `--dangerously-skip-permissions` with `--strict-mcp-config`, `--permission-mode dontAsk`, and `Read,Grep,Glob` as the only tools. No write tools or Bash, so the worker cannot run `git diff` or tests; include the needed diff and test output in the brief.
- Session ID: printed to stderr on exit as `[opus-worker] session_id=<id>` for follow-up `--resume` turns.
- Live monitoring (for user, Linux): `tail -n +1 -f "$(ls -t "${TMPDIR:-/tmp}"/opus-worker-*.jsonl | head -n 1)" | jq -R --unbuffered 'fromjson? | select(.type == "assistant" or .type == "result")'`
- Live monitoring (for user, Windows): `Get-Content (Get-ChildItem "$env:TEMP\opus-worker-*.jsonl" | Sort-Object LastWriteTime | Select-Object -Last 1).FullName -Wait -Encoding UTF8`
- On completion: check the exit code first (on non-zero, inspect stderr and `log=<path>` before trusting any output), then check the final `result` event (with `--compact`, the printed answer), verify key outputs if needed, and report concisely.
