#!/usr/bin/env bash
# tests/fm-idle-nudge.test.sh - the watcher's one automatic delivery nudge for a
# ship worker that stopped with commits beyond its base and no PR
# (bin/fm-idle-nudge-lib.sh). The library's eligibility and send are exercised
# directly against a real git origin and clone, then a real fm-watch.sh proves
# the signal path absorbs a nudged wake and surfaces the same stall the second
# time, and the stale path absorbs a nudged idle pane.
# Shared fixtures live in tests/watch-triage-helpers.sh.
set -u

# shellcheck source=tests/watch-triage-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/watch-triage-helpers.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-idle-nudge-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-idle-nudge-tests)

tgit() {  # <dir> <git args...>
  local dir=$1
  shift
  git -C "$dir" -c user.name=t -c user.email=t@example.test -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null "$@"
}

# make_nudge_case <name> [mode] [kind]: a case dir holding a bare origin with one
# commit on main, a task clone on branch fm/<name> carrying one more commit, an
# FM_HOME with an empty data dir (no captain hold), and state/<name>.meta. Its
# fakebin carries the watcher's fake tmux and crew state plus a fake gh-axi
# (FM_FAKE_GH_PRS none|row|fail) and a send recorder logging to <dir>/sent.log.
make_nudge_case() {
  local name=$1 mode=${2:-no-mistakes} kind=${3:-ship} dir seed
  dir=$(make_case "$name")
  seed="$dir/seed"
  mkdir -p "$dir/home/data" "$seed"
  git init -q -b main "$seed"
  printf 'base\n' > "$seed/file"
  tgit "$seed" add file
  tgit "$seed" commit -q -m base
  git clone -q --bare "$seed" "$dir/origin.git"
  git clone -q "$dir/origin.git" "$dir/wt"
  tgit "$dir/wt" checkout -q -b "fm/$name"
  printf 'change\n' >> "$dir/wt/file"
  tgit "$dir/wt" commit -q -am change
  printf 'kind=%s\nmode=%s\nbranch=fm/%s\nworktree=%s\n' "$kind" "$mode" "$name" "$dir/wt" \
    > "$dir/state/$name.meta"
  cat > "$dir/fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
case "${FM_FAKE_GH_PRS:-none}" in
  none) printf 'count: 0\npull_requests: []\n' ;;
  row) printf 'count: 1\npull_requests[1]{number,title,state,author,draft,review}:\n  7,"x",open,a,no,none\n' ;;
  *) exit 1 ;;
esac
SH
  cat > "$dir/fakebin/send" <<'SH'
#!/usr/bin/env bash
{ printf 'CALL %s home=%s\n' "$1" "${FM_HOME:-}"; printf '%s\n' "$2"; } >> "$FM_TEST_SENT_LOG"
SH
  chmod +x "$dir/fakebin/gh-axi" "$dir/fakebin/send"
  printf '%s\n' "$dir"
}

# Run one library call for <task> in <dir>'s environment; extra assignments
# (e.g. FM_FAKE_GH_PRS=row) go before the function name.
nudge_lib() {  # <dir> <eligible|send|both> <task> [VAR=value...]
  local dir=$1 what=$2 task=$3
  shift 3
  (
    export PATH="$dir/fakebin:$PATH" FM_HOME="$dir/home" \
      FM_CREW_STATE_BIN="$dir/fakebin/fm-crew-state.sh" \
      FM_IDLE_NUDGE_SEND_BIN="$dir/fakebin/send" FM_TEST_SENT_LOG="$dir/sent.log"
    while [ "$#" -gt 0 ]; do export "${1?}"; shift; done
    case "$what" in
      eligible) fm_idle_nudge_eligible "$dir/state" "$task" "${FM_TEST_NUDGE_OFFSET:-}" ;;
      both) fm_idle_nudge_eligible "$dir/state" "$task" && fm_idle_nudge_send "$dir/state" "$task" ;;
    esac
  )
}

sent_count() {  # <dir>
  [ -f "$1/sent.log" ] || { echo 0; return; }
  grep -c '^CALL ' "$1/sent.log"
}

test_nudged_once_per_head() {
  local dir head
  dir=$(make_nudge_case once)
  printf 'working: implementing\ndone: implemented, ready for no-mistakes\n' > "$dir/state/once.status"
  nudge_lib "$dir" both once || fail "an idle committed no-mistakes ship with no PR was not nudged"
  [ "$(sent_count "$dir")" = 1 ] || fail "expected one nudge, got $(sent_count "$dir")"
  grep -Fx "CALL once home=$dir/home" "$dir/sent.log" >/dev/null || fail "nudge did not target the task with an explicit FM_HOME: $(cat "$dir/sent.log")"
  grep -F 'run /no-mistakes from your worktree' "$dir/sent.log" >/dev/null || fail "no-mistakes nudge does not name /no-mistakes"
  grep -F 'report the PR URL' "$dir/sent.log" >/dev/null || fail "nudge does not ask for the PR URL"
  head=$(git -C "$dir/wt" rev-parse HEAD)
  [ "$(cat "$dir/state/once.idle-nudged")" = "$head" ] || fail "nudge did not record the stalled HEAD"
  ! nudge_lib "$dir" both once || fail "the same stall was nudged a second time"
  [ "$(sent_count "$dir")" = 1 ] || fail "a repeat stall sent another nudge"
  printf 'more\n' >> "$dir/wt/file"
  tgit "$dir/wt" commit -q -am more
  nudge_lib "$dir" both once || fail "a new commit did not open a new stall"
  [ "$(sent_count "$dir")" = 2 ] || fail "expected a second nudge after a new commit"
  pass "an idle committed ship with no PR is nudged once per HEAD commit, and again only after a new commit"
}

test_direct_pr_message_and_inbox_plane() {
  local dir msg
  dir=$(make_nudge_case directpr direct-PR)
  nudge_lib "$dir" both directpr || fail "an idle committed direct-PR ship with no status was not nudged"
  grep -F 'push your branch and open the PR' "$dir/sent.log" >/dev/null || fail "direct-PR nudge does not ask to push and open the PR"
  grep -F '/no-mistakes' "$dir/sent.log" >/dev/null && fail "direct-PR nudge names /no-mistakes"
  for mode in no-mistakes direct-PR; do
    msg=$(fm_idle_nudge_message "$mode" fm/x)
    case "$msg" in /*|\$*) fail "$mode nudge starts with a typed-plane prefix: $msg" ;; esac
  done
  pass "a direct-PR nudge asks to push and open the PR, and no nudge text starts with a typed-plane prefix"
}

test_not_nudged_when_a_pr_exists() {
  local dir
  dir=$(make_nudge_case haspr)
  nudge_lib "$dir" eligible haspr FM_FAKE_GH_PRS=row && fail "a branch with a PR on the forge was nudged"
  nudge_lib "$dir" eligible haspr FM_FAKE_GH_PRS=fail && fail "a failed forge read was treated as no PR"
  printf 'pr=https://github.com/o/r/pull/7\n' >> "$dir/state/haspr.meta"
  nudge_lib "$dir" eligible haspr && fail "a task with a recorded pr= was nudged"
  sed -i.bak '/^pr=/d' "$dir/state/haspr.meta"
  printf 'done: PR https://github.com/o/r/pull/7 checks green\n' > "$dir/state/haspr.status"
  nudge_lib "$dir" eligible haspr && fail "a done: line reporting a PR URL was nudged"
  [ "$(sent_count "$dir")" = 0 ] || fail "a PR case sent a nudge"
  pass "a branch with a PR on the forge, a recorded PR, a done: PR URL, or an unanswered forge read is not nudged"
}

test_not_nudged_when_blocked_or_paused() {
  local dir line
  dir=$(make_nudge_case waits)
  for line in 'blocked: need the staging credential' \
    'needs-decision: pick A or B' \
    'paused [wait=job]: no-mistakes run validating' \
    'failed: tests cannot run here'; do
    printf 'working: implementing\n%s\n' "$line" > "$dir/state/waits.status"
    nudge_lib "$dir" eligible waits && fail "a worker whose newest status is '$line' was nudged"
  done
  printf 'needs-decision [key=k1]: pick A or B\nworking: still implementing meanwhile\n' > "$dir/state/waits.status"
  nudge_lib "$dir" eligible waits && fail "a worker with a still-open decision was nudged"
  for line in 'blocked: need the staging credential' 'failed: tests cannot run here'; do
    printf 'working: implementing\n%s\nnote: committed the fix\n' "$line" > "$dir/state/waits.status"
    nudge_lib "$dir" eligible waits && fail "a routine line after '$line' hid it from eligibility"
  done
  nudge_lib "$dir" eligible waits FM_TEST_NUDGE_OFFSET="$(( $(wc -c < "$dir/state/waits.status") - 24 ))" \
    || fail "a failed: line before the surfaced offset still blocked eligibility"
  printf 'working: implementing\n' > "$dir/state/waits.status"
  nudge_lib "$dir" eligible waits FM_CREW_STATE_BIN=false \
    && fail "a failed current-state read was treated as not working"
  nudge_lib "$dir" eligible waits FM_FAKE_CREW_STATE='state: working · source: run-step · running · run: R' \
    && fail "a worker with an executing no-mistakes run was nudged"
  nudge_lib "$dir" eligible waits FM_FAKE_CREW_STATE='state: failed · source: run-step · failed · run: R' \
    && fail "a worker with an attributed no-mistakes run was nudged"
  nudge_lib "$dir" eligible waits FM_FAKE_CREW_STATE='state: paused · source: status-log · waiting' \
    && fail "a worker read as paused was nudged"
  nudge_lib "$dir" eligible waits || fail "the same worker with only a working: line was not eligible"
  [ "$(sent_count "$dir")" = 0 ] || fail "a waiting worker was sent a nudge"
  pass "a worker that is blocked, paused, awaiting a decision, failed, or validating is not nudged"
}

test_not_nudged_without_new_commits() {
  local dir
  dir=$(make_nudge_case nocommit)
  tgit "$dir/wt" reset -q --hard origin/main
  nudge_lib "$dir" eligible nocommit && fail "a branch with no commits beyond its base was nudged"
  printf 'base_branch=release\n' >> "$dir/state/nocommit.meta"
  nudge_lib "$dir" eligible nocommit && fail "an unresolvable recorded base was treated as a base"
  pass "a branch with no commits beyond its base, or no resolvable base, is not nudged"
}

test_not_nudged_outside_ship_delivery() {
  local dir kind mode
  for kind in scout secondmate; do
    dir=$(make_nudge_case "kind-$kind" no-mistakes "$kind")
    nudge_lib "$dir" eligible "kind-$kind" && fail "a $kind was nudged"
  done
  dir=$(make_nudge_case mode-local local-only)
  nudge_lib "$dir" eligible mode-local && fail "a local-only ship was nudged"
  dir=$(make_nudge_case mode-none)
  sed -i.bak '/^mode=/d' "$dir/state/mode-none.meta"
  nudge_lib "$dir" eligible mode-none && fail "a ship with no recorded mode was nudged"
  dir=$(make_nudge_case held)
  rm -rf "$dir/home/data"
  nudge_lib "$dir" eligible held && fail "a task whose captain-hold read cannot tell was nudged"
  pass "scouts, secondmates, local-only or unmoded ships, and an unreadable captain-hold answer are not nudged"
}

# --- through the real watcher ------------------------------------------------

nudge_watch_bg() {  # <dir> [VAR=value...]
  local dir=$1
  shift
  watch_bg "$dir/state" "$dir/fakebin" "$dir/watch.out" env FM_HOME="$dir/home" \
    FM_IDLE_NUDGE_SEND_BIN="$dir/fakebin/send" FM_TEST_SENT_LOG="$dir/sent.log" "$@"
}

test_watcher_signal_nudges_once_then_surfaces() {
  local dir pid
  dir=$(make_nudge_case sig)
  printf 'done: implemented, ready for no-mistakes\n' > "$dir/state/sig.status"
  nudge_watch_bg "$dir"
  pid=$!
  wait_poll_cycle "$dir/state" "$pid" || fail "watcher exited on a nudged done: signal: $(cat "$dir/watch.out")"
  wait_poll_cycle "$dir/state" "$pid" || fail "watcher exited after a nudged done: signal: $(cat "$dir/watch.out")"
  [ "$(sent_count "$dir")" = 1 ] || fail "watcher sent $(sent_count "$dir") nudges, want 1"
  ! grep -F 'sig.status' "$dir/state/.wake-queue" >/dev/null 2>&1 || fail "a nudged signal was queued for firstmate"
  [ -s "$dir/state/.hb-surfaced-sig" ] || fail "a nudged signal was not marked surfaced for the heartbeat backstop"
  printf 'done: implemented, still ready for no-mistakes\n' >> "$dir/state/sig.status"
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "watcher did not surface the same stall after its nudge"; }
  grep -F "signal: $dir/state/sig.status" "$dir/watch.out" >/dev/null || fail "the repeat stall did not surface as a signal: $(cat "$dir/watch.out")"
  [ "$(sent_count "$dir")" = 1 ] || fail "the repeat stall sent another nudge"
  pass "the watcher answers an idle committed ship's done: with one nudge and no wake, then surfaces the same stall"
}

test_watcher_stale_nudges_idle_pane() {
  local dir state window key capture pid
  dir=$(make_nudge_case stalepane)
  state="$dir/state"; window="test:fm-stalepane"; capture="$dir/pane.txt"
  printf 'window=%s\n' "$window" >> "$state/stalepane.meta"
  printf 'idle prompt' > "$capture"
  printf 'working: implementing\n' > "$state/stalepane.status"
  prime_status_seen "$state" "$state/stalepane.status"
  key=$(watch_window_key "$window")
  hash_text 'idle prompt' > "$state/.hash-$key"
  printf '1\n' > "$state/.count-$key"
  nudge_watch_bg "$dir" FM_FAKE_TMUX_WINDOW="$window" FM_FAKE_TMUX_CAPTURE="$capture"
  pid=$!
  wait_poll_cycle "$state" "$pid" || fail "watcher exited on a nudged idle pane: $(cat "$dir/watch.out")"
  wait_poll_cycle "$state" "$pid" || fail "watcher exited after a nudged idle pane: $(cat "$dir/watch.out")"
  [ "$(sent_count "$dir")" = 1 ] || fail "watcher sent $(sent_count "$dir") nudges for an idle pane, want 1"
  [ ! -s "$state/.wake-queue" ] || fail "a nudged idle pane was queued for firstmate: $(cat "$state/.wake-queue")"
  [ -s "$state/.stale-since-$key" ] || fail "a nudged idle pane did not start its idle timer"

  # The doorbell redraws the pane and the worker goes idle again at the same commit.
  printf 'idle prompt after the doorbell' > "$capture"
  wait_for_exit "$pid" 100 || { reap "$pid"; fail "watcher did not surface an idle pane already nudged at this commit"; }
  grep -Fx "stale: $window" "$dir/watch.out" >/dev/null || fail "an already-nudged idle pane did not surface as stale: $(cat "$dir/watch.out")"
  [ "$(sent_count "$dir")" = 1 ] || fail "an already-nudged idle pane was nudged again"
  pass "the watcher nudges an idle committed ship's quiet pane once instead of waking, then surfaces it at the same commit"
}

fm_test_run \
  test_nudged_once_per_head \
  test_direct_pr_message_and_inbox_plane \
  test_not_nudged_when_a_pr_exists \
  test_not_nudged_when_blocked_or_paused \
  test_not_nudged_without_new_commits \
  test_not_nudged_outside_ship_delivery \
  test_watcher_signal_nudges_once_then_surfaces \
  test_watcher_stale_nudges_idle_pane
