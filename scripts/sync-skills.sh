#!/usr/bin/env bash
# employment 레포 origin/main의 개인 스킬을 받아 .agents/skills에 링크한다.
# Claude Code와 Codex의 SessionStart 훅이 부른다. 받지 못해도 세션은 막지 않는다.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="${CHAENPICS_SKILLS_CACHE:-$HOME/.cache/chaenpics/employment}"
LOCAL="$HOME/Documents/personal/employment"
REMOTE="${CHAENPICS_SKILLS_REMOTE:-$(git -C "$LOCAL" remote get-url origin 2>/dev/null || echo git@github.com:pcwadarong/employment.git)}"
export GIT_TERMINAL_PROMPT=0
export GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o ConnectTimeout=5}"

# 작업용 클론은 origin과 갈라져 있을 수 있어 따로 받는다. 11-agent 밖의 개인 문서는 받지 않는다.
fetch() {
  if [ ! -d "$CACHE/.git" ]; then
    mkdir -p "$(dirname "$CACHE")"
    git clone -q --depth 1 --branch main --filter=blob:none --sparse "$REMOTE" "$CACHE" || return 1
  fi
  git -C "$CACHE" sparse-checkout set 11-agent/skills &&
    git -C "$CACHE" fetch -q --depth 1 origin main &&
    git -C "$CACHE" reset -q --hard FETCH_HEAD
}

state="최신"
fetch >/dev/null 2>&1 || state="새로 받지 못해 전에 받은 것을 씀"
if [ ! -d "$CACHE/11-agent/skills" ]; then
  echo "개인 스킬을 받지 못했다. SSH 권한을 확인하고 scripts/sync-skills.sh를 다시 실행한다."
  exit 0
fi

DEST="$ROOT/.agents/skills"
mkdir -p "$DEST"
# 원본에서 없어진 스킬의 링크만 지운다. 이 레포에 직접 둔 스킬은 건드리지 않는다.
for link in "$DEST"/*; do
  [ -L "$link" ] || continue
  case "$(readlink "$link")" in "$CACHE"/*) [ -e "$link" ] || rm "$link" ;; esac
done
names=""
for src in "$CACHE"/11-agent/skills/*/; do
  src="${src%/}"; name="$(basename "$src")"
  if [ ! -f "$src/SKILL.md" ]; then continue; fi
  if [ ! -e "$DEST/$name" ] && [ ! -L "$DEST/$name" ]; then ln -s "$src" "$DEST/$name"; fi
  names="$names $name"
done
echo "개인 스킬($state, $(git -C "$CACHE" rev-parse --short HEAD)):$names. 작업에 맞는 .agents/skills/<이름>/SKILL.md를 먼저 읽는다(AGENTS.md 6번)."
