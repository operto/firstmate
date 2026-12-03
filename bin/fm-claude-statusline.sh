#!/bin/sh
# fm-claude-statusline.sh - Claude Code status line for Firstmate's Claude workers.
#
# Usage: Claude Code runs this as a `statusLine` command and pipes its
# status-line session JSON to stdin (https://code.claude.com/docs/en/statusline).
# bin/fm-spawn.sh wires it into the per-launch --settings of every Claude ship,
# scout, and secondmate unless config/claude-statusline-off is present or the
# project's own .claude/settings.json or .claude/settings.local.json defines a
# statusLine; docs/configuration.md "Claude worker status line" owns that
# contract.
#
# Output, two rows (each echo is one status-line row):
#   [<model.display_name>] <basename of workspace.current_dir>
#   branch <git branch> | cost $<cost.total_cost_usd to 2 places>
# A missing model prints `[unknown model]`, a missing directory falls back to
# `cwd` and then this process's working directory, a missing or non-numeric cost
# prints `cost -`, a detached HEAD prints `branch detached <short sha>`, and a
# directory outside git prints `branch -`. Neither row starts with an agent or
# shell prompt glyph, so pane composer detection (bin/fm-composer-lib.sh) never
# reads a row as a prompt. Control characters are stripped from every field.
#
# Reads only stdin plus one local `git` call; no network, always exits 0.
# Without jq the model and cost read as missing and the folder comes from the
# working directory.

LC_ALL=C
export LC_ALL

input=$(cat)

model=
dir=
cost=
if command -v jq >/dev/null 2>&1; then
  fields=$(printf '%s' "$input" | jq -r '
    def one: if type == "string" then gsub("[\n\r]"; " ") else "" end;
    ((.model.display_name // .model.id) | one),
    ((.workspace.current_dir // .cwd) | one),
    (.cost.total_cost_usd | if type == "number" then tostring else "" end)
  ' 2>/dev/null) || fields=
  {
    IFS= read -r model
    IFS= read -r dir
    IFS= read -r cost
  } <<EOF
$fields
EOF
fi

clean() {
  printf '%s' "$1" | tr -d '\000-\037\177'
}

[ -n "$dir" ] || dir=$PWD
folder=${dir%/}
folder=${folder##*/}
[ -n "$folder" ] || folder=$dir

branch=-
if git_dir=$(GIT_OPTIONAL_LOCKS=0 git -C "$dir" rev-parse --git-dir 2>/dev/null) && [ -n "$git_dir" ]; then
  name=$(GIT_OPTIONAL_LOCKS=0 git -C "$dir" branch --show-current 2>/dev/null)
  if [ -n "$name" ]; then
    branch=$name
  else
    sha=$(GIT_OPTIONAL_LOCKS=0 git -C "$dir" rev-parse --short HEAD 2>/dev/null)
    branch="detached ${sha:-unborn}"
  fi
fi

[ -n "$model" ] || model='unknown model'
cost_text=-
case "$cost" in
'' | *[!0-9.eE+-]*) ;;
*) cost_text=$(printf '$%.2f' "$cost" 2>/dev/null) || cost_text=- ;;
esac

printf '[%s] %s\n' "$(clean "$model")" "$(clean "$folder")"
printf 'branch %s | cost %s\n' "$(clean "$branch")" "$cost_text"
exit 0
