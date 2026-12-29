# Custom Antigravity Skills

개인 커스텀 Antigravity 스킬을 Git으로 통합 관리하는 저장소예요. Ubuntu(bash)와 Windows(PowerShell 5.1 / 7+)를 모두 지원해요.

## 포함된 스킬

- `opus-worker`: 로컬 Claude Code Opus worker CLI(`claude-worker` / `claude -p`)에 작업을 위임하는 스킬
- `external-orchestrator`: AGY가 계획·검증을 맡고 외부 CLI 실행자(Claude Opus 5.6 기본 / Codex Astra 6.3 선택)에 구현을 위임하는 단일 스레드 오케스트레이션 스킬
- `external-swarm`: AGY 조율 및 보드/UI를 유지하면서 외부 Claude Code Opus worker에 코딩 작업을 위임하는 하이브리드 swarm 스킬
- `codex-worker`: 로컬 Codex CLI(`codex exec`)에 작업을 위임하는 스킬

## 저장소 구조

```text
.
├── install.sh / install.ps1        # Ubuntu / Windows 설치 스크립트
├── bin/claude-worker               # worker 규칙을 주입하는 claude 래퍼 (bash)
├── shared/worker-rules.md          # 공용 worker 규칙 원본
├── opus-worker/scripts/            # run_opus_worker.sh / .ps1
├── codex-worker/scripts/           # run_codex_worker.sh / .ps1
├── external-orchestrator/
└── external-swarm/
```

## 설치: Ubuntu

```bash
./install.sh
```

| 원본 | 링크 위치 |
| --- | --- |
| 스킬 4개 | `~/.gemini/config/skills/<skill>` |
| `shared/worker-rules.md` | `~/.claude/worker-rules.md`, `~/.codex/worker-rules.md` |
| `bin/claude-worker` | `~/.local/bin/claude-worker` |

- `--backup`: 내용이 다른 기존 파일/디렉터리를 `<대상>.bak.<YYYYMMDD_HHMMSS>`로 옮긴 뒤 링크해요.
- `--skills-only`: 스킬 4개만 링크해요.
- `GEMINI_SKILLS_DIR`, `LOCAL_BIN_DIR` 환경 변수로 대상 경로를 바꿀 수 있어요.

기존 심볼릭 링크와 내용이 같은 파일은 새 링크로 교체해요. 내용이 다른 파일은 `--backup`이 없으면 경고만 출력하고 건너뛰어요. 예전 `~/.local/bin/claude-worker`를 쓰고 있었다면 `./install.sh --backup`으로 교체하세요.

## 설치: Windows

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

- 스킬은 Directory Junction으로 연결하므로 관리자 권한이나 개발자 모드가 필요 없어요.
- `worker-rules.md`는 심볼릭 링크를 먼저 시도하고, 권한이 없으면 복사해요. 복사된 경우에는 원본을 수정한 뒤 `-Backup`으로 다시 설치하세요.
- 옵션은 `-SkillsDir <경로>`, `-Backup`, `-SkillsOnly`예요.
- `bin/claude-worker`는 bash 전용이라 설치하지 않아요. `run_opus_worker.ps1`이 `claude`를 직접 찾아 규칙을 주입해요.
- 한글이 포함된 작업 지시는 stdin 대신 UTF-8 파일과 `--prompt-file`로 전달하세요.

## worker 규칙 탐색 순서

1. `CLAUDE_WORKER_RULES` / `CODEX_WORKER_RULES` 환경 변수 (설정하면 이 경로만 사용)
2. `~/.claude/worker-rules.md` / `~/.codex/worker-rules.md`
3. 저장소의 `shared/worker-rules.md`

## 줄바꿈 (`.gitattributes`)

`*.sh`와 `bin/claude-worker`는 Windows에서 clone해도 항상 LF로, `*.ps1`은 CRLF로 체크아웃돼요.
