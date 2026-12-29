#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_DIR="${GEMINI_SKILLS_DIR:-${HOME}/.gemini/config/skills}"
BIN_DIR="${LOCAL_BIN_DIR:-${HOME}/.local/bin}"
SKILLS=(opus-worker external-orchestrator external-swarm codex-worker)
TS="$(date +%Y%m%d_%H%M%S)"
BACKUP=0
SKILLS_ONLY=0

usage() {
  cat <<'USAGE'
Usage: ./install.sh [--backup] [--skills-only] [-h|--help]

  --backup       Move differing existing files/directories to <dst>.bak.<YYYYMMDD_HHMMSS> before linking
  --skills-only  Link only the 4 skills; skip worker-rules.md and claude-worker
  -h, --help     Show this help

Environment:
  GEMINI_SKILLS_DIR  Skill target directory (default: ~/.gemini/config/skills)
  LOCAL_BIN_DIR      claude-worker target directory (default: ~/.local/bin)
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup)
      BACKUP=1
      ;;
    --skills-only)
      SKILLS_ONLY=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

link_item() {
  local src="$1" dst="$2"

  if [[ ! -e "$src" ]]; then
    echo "warning: source not found, skipping: ${src}" >&2
    return 0
  fi

  mkdir -p "$(dirname "$dst")"

  if [[ -e "$dst" && ! -L "$dst" ]]; then
    if [[ "$dst" -ef "$src" ]]; then
      echo "already in place: ${dst}"
      return 0
    fi
    if [[ -f "$src" && -f "$dst" ]] && cmp -s "$src" "$dst"; then
      :
    elif [[ "$BACKUP" -eq 1 ]]; then
      mv "$dst" "${dst}.bak.${TS}"
      echo "backed up: ${dst} -> ${dst}.bak.${TS}"
    else
      echo "warning: existing target differs, skipping (use --backup to replace): ${dst}" >&2
      return 0
    fi
  fi

  ln -sfn "$src" "$dst"
  echo "linked: ${dst} -> ${src}"
}

for skill in "${SKILLS[@]}"; do
  link_item "${SCRIPT_DIR}/${skill}" "${TARGET_DIR}/${skill}"
done

if [[ "$SKILLS_ONLY" -eq 0 ]]; then
  link_item "${SCRIPT_DIR}/shared/worker-rules.md" "${HOME}/.claude/worker-rules.md"
  link_item "${SCRIPT_DIR}/shared/worker-rules.md" "${HOME}/.codex/worker-rules.md"
  link_item "${SCRIPT_DIR}/bin/claude-worker" "${BIN_DIR}/claude-worker"
fi
