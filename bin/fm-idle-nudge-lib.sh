# shellcheck shell=bash
# fm-idle-nudge-lib.sh - the watcher's one automatic nudge for a ship worker
# that committed its work and then stopped without delivering it.
#
# A no-mistakes or direct-PR ship worker can end its turn with commits on its
# task branch and no PR: it wrote its first `done:` (the no-mistakes handoff),
# or it simply went idle. Firstmate's next step there is always the same steer -
# run the delivery step and report the PR URL - so bin/fm-watch.sh asks this
# library first, on both its signal path and its stale path, before it wakes
# firstmate. When every condition below holds, the library records the stall
# and sends that steer through bin/fm-send.sh's steering inbox, and the watcher
# absorbs the wake it would otherwise have surfaced.
#
# Eligibility, checked cheapest first; any miss or unreadable input answers
# "not eligible", so the watcher falls through to its ordinary behaviour:
#   - state/<id>.meta records kind=ship (absent kind means ship), mode
#     no-mistakes or direct-PR, a branch, an existing worktree, no pr=, and no
#     remote_host=. Scouts, secondmates, and local-only tasks never qualify.
#   - The status log holds no standing declared wait (paused: or captain-held),
#     no decision the worker opened that is still open, and its newest event is
#     none, working:, note:, resolved, or a done: that names no https:// URL.
#     needs-decision:, blocked:, paused:, failed:, and a done: carrying a PR URL
#     never qualify. The log past the caller's surfaced offset (the whole log
#     by default) also holds no needs-decision:, blocked:, or failed: line, so
#     a routine line appended after one cannot hide it.
#   - The worktree is on the recorded branch, and that branch has at least one
#     commit not on its base: origin/<base_branch> when the task records one,
#     else the worktree's origin/HEAD, else origin/main or origin/master.
#   - This exact HEAD commit has not been nudged before (state/<id>.idle-nudged
#     holds the last nudged HEAD). A stall is one HEAD: the same worker idle
#     again at the same commit after its nudge falls through to firstmate, and
#     only a new commit can earn another nudge.
#   - bin/fm-captain-hold.sh answers that no captain hold is open on the task;
#     its "cannot tell" answer does not qualify.
#   - The current-state read (FM_CREW_STATE_BIN, bin/fm-crew-state.sh) is not
#     working, parked, or paused, and attributes no no-mistakes run to the
#     branch: a run that exists already started delivery, so its outcome is
#     firstmate's to read.
#   - A bounded GitHub read (gh-axi, FM_IDLE_NUDGE_FORGE_SECS, default 5s) in
#     the worktree answers that no PR in any state exists for the branch. A
#     failed, timed-out, or non-GitHub read is not proof of absence.
# The HEAD marker is written before the send, so a failed send is never
# retried: the watcher then surfaces the wake exactly as it would have.
# The away posture (state/.afk) bypasses this library entirely; the watcher
# hands every wake to the daemon there, as before.
#
# FM_IDLE_NUDGE_SEND_BIN replaces bin/fm-send.sh for hermetic tests.

_FM_IDLE_NUDGE_LIB_DIR="$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd 2>/dev/null)" || _FM_IDLE_NUDGE_LIB_DIR="."
if ! command -v last_status_line >/dev/null 2>&1; then
  # shellcheck source=bin/fm-classify-lib.sh
  . "$_FM_IDLE_NUDGE_LIB_DIR/fm-classify-lib.sh"
fi

FM_IDLE_NUDGE_FORGE_SECS=${FM_IDLE_NUDGE_FORGE_SECS:-5}
case "$FM_IDLE_NUDGE_FORGE_SECS" in ''|*[!0-9]*|0) FM_IDLE_NUDGE_FORGE_SECS=5 ;; esac

fm_idle_nudge_marker() {  # <state> <task>
  printf '%s/%s.idle-nudged' "$1" "$2"
}

# The steer text. It must not start with "/" or "$": fm-send would then type it
# as a harness-native command instead of recording it in the steering inbox.
fm_idle_nudge_message() {  # <mode> <branch>
  local mode=$1 branch=$2 deliver
  case "$mode" in
    no-mistakes) deliver="run /no-mistakes from your worktree now to validate it and open the PR, as your instructions' Definition of done describes" ;;
    *) deliver="push your branch and open the PR now, as your instructions' Definition of done describes" ;;
  esac
  printf '%s\n' "Firstmate supervision: your task branch $branch has commits beyond its base but no PR, and you have stopped." \
    "If the implementation is complete, $deliver, then report the PR URL in your done: status line." \
    "If the work is not complete, continue it." \
    "If you are waiting on something, record that with a paused: or blocked: status line instead."
}

# The worktree's base ref for <branch-base>, or nonzero when none resolves.
_fm_idle_nudge_base_ref() {  # <worktree> <base-branch>
  local wt=$1 base=$2 ref
  if [ -n "$base" ]; then
    ref="origin/$base"
    git -C "$wt" rev-parse --verify --quiet "$ref^{commit}" >/dev/null 2>&1 && { printf '%s' "$ref"; return 0; }
    return 1
  fi
  ref=$(git -C "$wt" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null) || ref=
  for ref in $ref origin/main origin/master; do
    git -C "$wt" rev-parse --verify --quiet "$ref^{commit}" >/dev/null 2>&1 && { printf '%s' "$ref"; return 0; }
  done
  return 1
}

# 0 only when the bounded forge read positively answers that <branch> has no
# PR in any state; 1 for an existing PR or any read that does not answer.
_fm_idle_nudge_no_pr() {  # <worktree> <branch>
  local wt=$1 branch=$2 out
  out=$(cd "$wt" && fm_run_timed "$FM_IDLE_NUDGE_FORGE_SECS" \
    gh-axi pr list --state all --head "$branch" --limit 1 2>/dev/null) || return 1
  printf '%s\n' "$out" | grep -Eq '^[[:space:]]*[0-9]+,' && return 1
  printf '%s\n' "$out" | grep -Eq '^count: 0([^0-9]|$)'
}

# 0 when <task> passes every eligibility check in the header; sets
# FM_IDLE_NUDGE_HEAD, FM_IDLE_NUDGE_MODE, and FM_IDLE_NUDGE_BRANCH for
# fm_idle_nudge_send. Reads only; the crew-state and forge reads are bounded.
fm_idle_nudge_eligible() {  # <state> <task> [surfaced-offset]
  local state=$1 task=$2 start=${3:-0} meta status line kind='' mode='' branch='' wt='' base='' pr='' remote=''
  local last verb head current base_ref ahead crew src rc size span
  FM_IDLE_NUDGE_HEAD=
  FM_IDLE_NUDGE_MODE=
  FM_IDLE_NUDGE_BRANCH=
  [ -n "$task" ] || return 1
  meta="$state/$task.meta"
  status="$state/$task.status"
  [ -f "$meta" ] && [ -r "$meta" ] && [ ! -L "$meta" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      kind=*) kind=${line#kind=} ;;
      mode=*) mode=${line#mode=} ;;
      branch=*) branch=${line#branch=} ;;
      worktree=*) wt=${line#worktree=} ;;
      base_branch=*) base=${line#base_branch=} ;;
      pr=*) pr=${line#pr=} ;;
      remote_host=*) remote=${line#remote_host=} ;;
    esac
  done < "$meta"
  [ "${kind:-ship}" = ship ] || return 1
  case "$mode" in no-mistakes|direct-PR) ;; *) return 1 ;; esac
  [ -z "$pr" ] && [ -z "$remote" ] && [ -n "$branch" ] && [ -n "$wt" ] && [ -d "$wt" ] || return 1
  if [ -e "$status" ] || [ -L "$status" ]; then
    [ -f "$status" ] && [ -r "$status" ] && [ ! -L "$status" ] || return 1
    [ -z "$(status_declared_wait_line "$status")" ] || return 1
    [ -z "$(status_own_open_decisions "$status")" ] || return 1
    last=$(last_status_line "$status")
    verb=
    [ -z "$last" ] || status_line_verb "$last" verb
    case "$verb" in
      ''|working|note|"${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}") ;;
      done) case "$last" in *https://*) return 1 ;; esac ;;
      *) return 1 ;;
    esac
    size=$(_fm_status_file_size "$status") || return 1
    size=${size//[[:space:]]/}
    case "$size" in ''|*[!0-9]*) return 1 ;; esac
    case "$start" in ''|*[!0-9]*) start=0 ;; esac
    [ "$start" -le "$size" ] || start=0
    span=$(_fm_status_read_span "$status" "$start" "$((size - start))" 2>/dev/null) || return 1
    while IFS= read -r line || [ -n "$line" ]; do
      verb=
      status_line_verb "$line" verb
      case "$verb" in needs-decision|blocked|failed) return 1 ;; esac
    done <<EOF
$span
EOF
  fi
  head=$(git -C "$wt" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null) || return 1
  [ -n "$head" ] || return 1
  [ "$(cat "$(fm_idle_nudge_marker "$state" "$task")" 2>/dev/null)" != "$head" ] || return 1
  current=$(git -C "$wt" symbolic-ref --quiet --short HEAD 2>/dev/null) || return 1
  [ "$current" = "$branch" ] || return 1
  base_ref=$(_fm_idle_nudge_base_ref "$wt" "$base") || return 1
  ahead=$(git -C "$wt" rev-list --count "$base_ref..HEAD" 2>/dev/null) || return 1
  case "$ahead" in ''|*[!0-9]*|0) return 1 ;; esac
  rc=0
  FM_HOME="${FM_HOME:-}" "$_FM_IDLE_NUDGE_LIB_DIR/fm-captain-hold.sh" open "$task" >/dev/null 2>&1 || rc=$?
  case "$rc" in 0|2) return 1 ;; esac
  crew=$("${FM_CREW_STATE_BIN:-$_FM_IDLE_NUDGE_LIB_DIR/fm-crew-state.sh}" "$task" 2>/dev/null) || return 1
  case "$crew" in
    'state: working'*|'state: parked'*|'state: paused'*) return 1 ;;
  esac
  src=${crew#*source: }; src=${src%% *}
  [ "$src" != run-step ] || return 1
  _fm_idle_nudge_no_pr "$wt" "$branch" || return 1
  FM_IDLE_NUDGE_HEAD=$head
  FM_IDLE_NUDGE_MODE=$mode
  FM_IDLE_NUDGE_BRANCH=$branch
}

# Record the stall, then send the steer. 0 only when both succeed. Call right
# after a successful fm_idle_nudge_eligible for the same task.
fm_idle_nudge_send() {  # <state> <task>
  local state=$1 task=$2 marker tmp
  [ -n "$FM_IDLE_NUDGE_HEAD" ] || return 1
  marker=$(fm_idle_nudge_marker "$state" "$task")
  tmp=$(mktemp "$marker.XXXXXX" 2>/dev/null) || return 1
  if ! printf '%s\n' "$FM_IDLE_NUDGE_HEAD" > "$tmp" || ! mv -f "$tmp" "$marker"; then
    rm -f "$tmp"
    return 1
  fi
  FM_HOME="${FM_HOME:-}" FM_STATE_OVERRIDE="$state" \
    "${FM_IDLE_NUDGE_SEND_BIN:-$_FM_IDLE_NUDGE_LIB_DIR/fm-send.sh}" "$task" \
    "$(fm_idle_nudge_message "$FM_IDLE_NUDGE_MODE" "$FM_IDLE_NUDGE_BRANCH")" >/dev/null 2>&1
}
