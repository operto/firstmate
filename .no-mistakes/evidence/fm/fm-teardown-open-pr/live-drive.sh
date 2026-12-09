#!/usr/bin/env bash
# Live drive of bin/fm-teardown.sh's open-PR guard: real teardown, real gh reading
# real public GitHub PRs, disposable lab home + local git repos. tmux/treehouse/
# no-mistakes are stubbed only so cleanup never touches the operator's tmux server,
# treehouse pool, or no-mistakes daemon.
set -u
WT=$1
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/fm-tdlive.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT
FB=$SCRATCH/fakebin; mkdir -p "$FB"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FB/tmux"; printf '#!/usr/bin/env bash\nexit 0\n' > "$FB/treehouse"; printf '#!/usr/bin/env bash\nexit 0\n' > "$FB/no-mistakes"
chmod +x "$FB"/*

drive() {  # name pr-url-or-empty [teardown args]
  local name=$1 pr=$2; shift 2
  local c=$SCRATCH/$name LAB rc
  mkdir -p "$c"
  LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX")
  LAB=$(cd "$LAB" && pwd -P); "$WT/bin/fm-lab-home.sh" create "$LAB" >/dev/null
  git init -q --bare "$c/origin.git"; git -C "$c/origin.git" symbolic-ref HEAD refs/heads/main
  git clone -q "$c/origin.git" "$c/seed" 2>/dev/null
  git -C "$c/seed" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
  git -C "$c/seed" push -q origin main
  git clone -q "$c/origin.git" "$c/project"; git -C "$c/project" remote set-head origin main 2>/dev/null
  git -C "$c/project" worktree add -q -b fm/task-x1 "$c/wt" main
  git -C "$c/wt" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "pushed work"
  git -C "$c/wt" push -q origin fm/task-x1; git -C "$c/project" fetch -q origin
  touch "$LAB/state/.last-watcher-beat"
  { printf '%s\n' window=firstmate:fm-task-x1 endpoint_task_id=task-x1 "worktree=$c/wt" "project=$c/project" kind=ship mode=no-mistakes spawn_gen=live-task-x1
    [ -z "$pr" ] || echo "pr=$pr"; } > "$LAB/state/task-x1.meta"
  echo "=== $name: pr=${pr:-<none>} args: $* ==="
  echo "\$ gh pr view (real forge): $( [ -n "$pr" ] && gh pr view "$pr" --json state -q .state 2>&1 || echo n/a)"
  echo "\$ bin/fm-teardown.sh task-x1 $*"
  env -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE -u FM_PROJECTS_OVERRIDE \
    FM_HOME="$LAB" PATH="$FB:$PATH" "$WT/bin/fm-teardown.sh" task-x1 "$@" 2>&1 | sed 's/^/  | /'
  rc=${PIPESTATUS[0]}
  echo "exit=$rc  task meta: $([ -f "$LAB/state/task-x1.meta" ] && echo RETAINED || echo removed)  worktree: $([ -d "$c/wt" ] && echo present || echo removed)"
  echo
  rm -rf "$LAB"
}
drive open-pr       https://github.com/cli/cli/pull/15302
drive open-pr-force https://github.com/cli/cli/pull/15302 --force
drive merged-pr     https://github.com/cli/cli/pull/15296
drive closed-pr     https://github.com/cli/cli/pull/15297
drive no-pr         ""
drive unreadable-pr https://github.com/cli/cli/pull/999999999
