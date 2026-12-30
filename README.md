# Custom Antigravity Skills

Repository for managing custom Antigravity skills with Git. Supports both Ubuntu (bash) and Windows (PowerShell 5.1 / 7+).

## Included Skills

- `opus-worker`: Delegates tasks to the local Claude Code Opus worker CLI (`claude-worker` / `claude -p`).
- `external-orchestrator`: Single-thread orchestration where AGY handles planning and verification while delegating bounded implementation steps to an external CLI executor (Claude Opus default; Codex optional).
- `external-swarm`: Hybrid swarm workflow that keeps AGY coordination and board/UI while delegating coding work to external Claude Code Opus workers.
- `codex-worker`: Delegates tasks to the local Codex CLI (`codex exec`).

## Repository Layout

```text
.
├── install.sh / install.ps1        # Ubuntu / Windows install scripts
├── bin/claude-worker               # claude wrapper injecting worker rules (bash)
├── shared/worker-rules.md          # shared worker rules source
├── opus-worker/scripts/            # run_opus_worker.sh / .ps1
├── codex-worker/scripts/           # run_codex_worker.sh / .ps1
├── external-orchestrator/
└── external-swarm/
```

## Installation: Ubuntu

```bash
./install.sh
```

| Source | Link Target |
| --- | --- |
| 4 skills | `~/.gemini/config/skills/<skill>` |
| `shared/worker-rules.md` | `~/.claude/worker-rules.md`, `~/.codex/worker-rules.md` |
| `bin/claude-worker` | `~/.local/bin/claude-worker` |

- `--backup`: Moves an existing file or directory with different contents to `<target>.bak.<YYYYMMDD_HHMMSS>` before linking.
- `--skills-only`: Links only the 4 skills.
- Override target directories with `GEMINI_SKILLS_DIR` and `LOCAL_BIN_DIR`.

Existing symlinks and identical files are replaced with new symlinks. Files with different contents are skipped with a warning unless `--backup` is passed. If you previously installed `~/.local/bin/claude-worker`, run `./install.sh --backup` to replace it.

## Installation: Windows

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

- Skills are linked via Directory Junctions, so neither administrator privileges nor Developer Mode is required.
- `worker-rules.md` tries a symlink first and falls back to copying when symlink privileges are unavailable. If copied, re-run with `-Backup` after updating the source file.
- Options: `-SkillsDir <path>`, `-Backup`, `-SkillsOnly` (if using a custom `-SkillsDir`, set `GEMINI_SKILLS_DIR` to the same path so skill invocation snippets resolve automatically).
- `bin/claude-worker` is bash-only and is not installed on Windows; `run_opus_worker.ps1` locates `claude` directly and injects the rules.
- For prompts containing non-ASCII text, pass a UTF-8 file with `--prompt-file` instead of piping via stdin.

## Worker Rules Resolution Order

1. `CLAUDE_WORKER_RULES` / `CODEX_WORKER_RULES` environment variable (used exclusively when set)
2. `~/.claude/worker-rules.md` / `~/.codex/worker-rules.md`
3. Repository `shared/worker-rules.md`

## Line Endings (`.gitattributes`)

`*.sh` and `bin/claude-worker` always check out as LF even on Windows, while `*.ps1` checks out as CRLF.
