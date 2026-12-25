#!/usr/bin/env bash
# Prints the git part of a tmux tab name for the given directory: the branch
# (or short hash when detached), `*` for uncommitted changes including
# untracked files, and `↑N` for commits that are not pushed. Prints nothing
# outside a repo. Used by the zsh prompt hook and claude/tab-state.sh.
set -euo pipefail

dir="${1:-.}"

# This runs in the background, so it must not take the index lock from under
# a git command the user is typing.
status=$(git -C "${dir}" --no-optional-locks status --porcelain=2 --branch 2>/dev/null) || exit 0

oid="" head="" ahead="" dirty=""
while IFS= read -r line; do
  case "${line}" in
    "# branch.oid "*) oid="${line#\# branch.oid }" ;;
    "# branch.head "*) head="${line#\# branch.head }" ;;
    "# branch.ab "*)
      ahead="${line#\# branch.ab +}"
      ahead="${ahead%% *}"
      ;;
    "#"* | "") ;;
    *)
      dirty="*"
      break
      ;;
  esac
done <<<"${status}"

if [[ "${head}" == "(detached)" ]]; then
  printf '%s%s\n' "${oid:0:7}" "${dirty}"
  exit 0
fi

# No upstream yet: count the commits that no remote has. Without any remote
# there is nowhere to push, so nothing to report.
if [[ -z "${ahead}" ]]; then
  remotes=$(git -C "${dir}" remote 2>/dev/null) || remotes=""
  if [[ -n "${remotes}" ]]; then
    ahead=$(git -C "${dir}" rev-list --count HEAD --not --remotes 2>/dev/null) || ahead=""
  fi
fi

unpushed=""
if [[ "${ahead:-0}" != 0 ]]; then
  unpushed=" ↑${ahead}"
fi
printf '%s%s%s\n' "${head}" "${dirty}" "${unpushed}"
