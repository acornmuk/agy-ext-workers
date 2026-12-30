---
name: codex-worker
description: >-
  Delegate tasks to the local Codex CLI worker (`codex exec`) with clean
  context, JSONL logging, and zero-token background waiting.
disable-model-invocation: true
---

# Codex Worker (`codex exec`)

## Rules
- **English brief by default**: Write `<task brief>` in English for token efficiency and alignment with `worker-rules.md`. If non-English UI strings, comments, or docs are required, state the target language explicitly in the brief.
- **No polling (background task ID only)**: When `run_command` returns a background task ID, end your turn with no more tool calls and wait for the completion notification (0-token wait).
- **Synchronous exit**: If `run_command` exits within 500ms instead (e.g. invalid flags, missing binary, fast auth/API failure), no notification will arrive; inspect the exit code and stderr immediately.
- **Check-in on timeout only**: Only when `NotificationTimeoutSeconds` fires, call `manage_task(status)` once to inspect recent JSONL output, briefly report progress, and keep waiting. With `--compact`, stdout stays empty until exit, so read the last few lines of `log=<path>` instead.
- **Never kill or duplicate**: Never kill a running worker or spawn a duplicate on the same files without explicit user approval.

## Run (`run_command`)
Pass a concise, self-contained task brief (goal, scope, constraints, verification) via heredoc (Linux/bash):

```bash
SKILLS_DIR="${GEMINI_SKILLS_DIR:-${HOME}/.gemini/config/skills}"
"${CODEX_WORKER_SCRIPT:-${SKILLS_DIR}/codex-worker/scripts/run_codex_worker.sh}" \
  --cwd "/path/to/workspace" <<'EOF'
<task brief>
EOF
```

On Windows (PowerShell 5.1 or 7+), write the brief to a UTF-8 temp file and pass `--prompt-file`; piped stdin can garble non-ASCII text:

```powershell
$brief = @'
<task brief>
'@
$promptFile = Join-Path $env:TEMP "codex-brief-$([guid]::NewGuid()).md"
[System.IO.File]::WriteAllText($promptFile, $brief, (New-Object System.Text.UTF8Encoding($false)))
$skillsDir = if ($env:GEMINI_SKILLS_DIR) { $env:GEMINI_SKILLS_DIR } else { "$HOME\.gemini\config\skills" }
$codex = if ($env:CODEX_WORKER_SCRIPT) { $env:CODEX_WORKER_SCRIPT } else { Join-Path $skillsDir "codex-worker\scripts\run_codex_worker.ps1" }
powershell -NoProfile -ExecutionPolicy Bypass -File $codex `
  --cwd "C:\path\to\workspace" --effort medium --prompt-file $promptFile
```

- Required `run_command` params: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- Defaults: wrapper's configured Codex model (override via `--model <id>`), `--effort medium`, `--sandbox workspace-write`, clean context (`--ignore-user-config`, memories & plugins disabled, `--ephemeral`), and `~/.codex/worker-rules.md` (fallback: repo `shared/worker-rules.md`) injected via `developer_instructions`.
- Optional flags: `--effort <low|medium|high|xhigh|max|ultra|persistent>` (`medium` default), `--model <id>`, `--read-only` (shorthand for `--sandbox read-only`, matching `opus-worker`), `--sandbox <read-only|workspace-write|danger-full-access>`, `--persist` (save session instead of `--ephemeral`), `--resume <session_id>` (continue a persisted session via `codex exec resume`), `--timeout <sec>` (`0` default = disabled, or `WORKER_TIMEOUT`; terminates the worker process tree and exits `124` on timeout), `--log <path>`, `--prompt-file <path>`, `--compact` (print only any `[error]` lines followed by the final answer to stdout, prefixed with `[exit=<N>; ...]` on non-zero exit/timeout; full raw JSONL stays in `log=<path>` shown on stderr), `--max-chars <N>` (`--compact` output limit, default `12000`, range `1..999999999`; longer text keeps head 1/3 + tail 2/3), `-- <extra codex flags>`.
- Session ID & Telemetry: printed to stderr on exit as `[codex-worker] session_id=<id>` (for follow-up `--resume` turns) and `[codex-worker] stats: exit=<code> turns=<N> duration=<sec>s in=<tok> cached=<tok> out=<tok>`.
- Live monitoring (for user, Linux): `tail -n +1 -f "$(ls -t "${TMPDIR:-/tmp}"/codex-worker-*.jsonl | head -n 1)" | jq -R --unbuffered 'fromjson? | select(.type == "item.completed" or .type == "turn.completed" or .type == "turn.failed" or .type == "error")'`
- Live monitoring (for user, Windows): `Get-Content (Get-ChildItem "$env:TEMP\codex-worker-*.jsonl" | Sort-Object LastWriteTime | Select-Object -Last 1).FullName -Wait -Encoding UTF8`
- On completion: check the exit code first (on non-zero, inspect stderr and `log=<path>` before trusting any output), then check the final message and `git diff` / test results as needed, and report concisely.
