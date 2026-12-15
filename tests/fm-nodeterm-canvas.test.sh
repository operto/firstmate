#!/usr/bin/env bash
# tests/fm-nodeterm-canvas.test.sh - the opt-in nodeterm canvas worker views,
# driven through bin/fm-spawn.sh (fake tmux, real git worktree) and
# bin/fm-nodeterm-canvas.sh against a stub nodeterm shim.
# docs/configuration.md "Canvas worker views" owns the contract.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# Never reach a live canvas from the suite.
unset NODETERM_NODE_ID NODETERM_HOOK_ENDPOINT NODETERM_HOOK_SOCK NODETERM_HOOK_PORT \
  NODETERM_HOOK_TOKEN NODETERM_CANVAS_CONTROL NODETERM_AGENT_ID

TMP_ROOT=$(fm_test_tmproot fm-nodeterm-canvas)

# make_stub_shim <dir>: a POSIX sh stand-in for nodeterm.sh that logs every
# call to <dir>/calls and answers in nodeterm's own reply wording. A
# --request-id value is logged to <dir>/request-ids instead of the call line. A
# <dir>/down file makes every call fail the way an unreachable app does; a
# <dir>/hang file makes open-terminal outlast the caller's bound; a
# <dir>/no-assign file makes assign fail the way a shim without that verb does.
# assign to a column <dir>/board does not list (case-insensitively) replies in
# nodeterm's own "no column" wording and moves nothing; <dir>/no-column-fails
# makes that reply go to stderr with a non-zero exit. <dir>/board uses
# nodeterm's board format with To Do, In Progress, and Done columns unless a
# test rewrites it.
make_stub_shim() {  # <dir>
  local dir=$1
  mkdir -p "$dir"
  : > "$dir/nodes"
  cat > "$dir/board" <<'EOF'
To Do (0) [column id: kcol-todo]:
In Progress (1) [column id: kcol-doing]:
 - Terminal (id: term-other)
Done (0) [column id: kcol-done]:
EOF
  cat > "$dir/nodeterm.sh" <<'SH'
#!/bin/sh
dir=$(cd "$(dirname "$0")" && pwd)
n=$#
i=0
take=
while [ "$i" -lt "$n" ]; do
  a=$1
  shift
  i=$((i + 1))
  if [ -n "$take" ]; then
    printf '%s\n' "$a" >> "$dir/request-ids"
    take=
  elif [ "$a" = --request-id ]; then
    take=1
  else
    set -- "$@" "$a"
  fi
done
printf '%s\n' "$*" >> "$dir/calls"
if [ -e "$dir/down" ]; then
  echo "Could not reach nodeterm (control endpoint unreachable)." >&2
  exit 1
fi
verb=$1
shift
case "$verb" in
  list) cat "$dir/nodes" ;;
  open-terminal)
    [ ! -e "$dir/hang" ] || exec sleep 20
    n=$(($(wc -l < "$dir/nodes") + 1))
    printf 'term-stub-%s [terminal] Terminal\n' "$n" >> "$dir/nodes"
    printf 'opened 1 terminal(s): term-stub-%s\n' "$n"
    ;;
  group)
    n=$(($(grep -c '\[group\]' "$dir/nodes") + 1))
    printf 'group-stub-%s [group] frame\n' "$n" >> "$dir/nodes"
    printf 'grouped 2 node(s) into group-stub-%s\n' "$n"
    ;;
  close)
    grep -v "^$2 " "$dir/nodes" > "$dir/nodes.new"
    mv "$dir/nodes.new" "$dir/nodes"
    printf 'ok\n'
    ;;
  assign)
    if [ -e "$dir/no-assign" ]; then
      echo "unknown verb assign" >&2
      exit 1
    fi
    column=
    while [ "$#" -gt 0 ]; do
      [ "$1" = --column ] && column=$2
      shift
    done
    columns=$(sed -n 's/^\(.*\) ([0-9]*) \[column id: .*$/\1/p' "$dir/board")
    want=$(printf '%s' "$column" | tr '[:upper:]' '[:lower:]')
    if ! printf '%s\n' "$columns" | tr '[:upper:]' '[:lower:]' | grep -Fqx -- "$want"; then
      reply="assign: no column \"$column\" — columns: $(printf '%s\n' "$columns" | paste -sd, - | sed 's/,/, /g')"
      if [ -e "$dir/no-column-fails" ]; then
        printf '%s\n' "$reply" >&2
        exit 1
      fi
      printf '%s\n' "$reply"
      exit 0
    fi
    printf 'ok\n'
    ;;
  rename|move|arrange|ungroup) printf 'ok\n' ;;
  *) echo "unknown verb $verb" >&2; exit 1 ;;
esac
SH
  printf '%s\n' "$dir/nodeterm.sh"
}

make_fakebin() {  # <dir>
  local fakebin
  fakebin=$(fm_fakebin "$1")
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
window_file="$(dirname "$0")/.spawn-window"
case "$*" in
  *"#{pane_current_path}"*) printf '%s\n' "${FM_FAKE_PANE_PATH:-}"; exit 0 ;;
  *"#{socket_path}"*) printf '/fake/tmux/socket\n'; exit 0 ;;
esac
case "${1:-}" in
  display-message) printf 'firstmate\n' ;;
  list-windows) [ ! -s "$window_file" ] || cat "$window_file" ;;
  new-window)
    name=
    previous=
    for arg in "$@"; do
      [ "$previous" = -n ] && name=$arg
      previous=$arg
    done
    printf '%s\n' "$name" > "$window_file"
    ;;
  kill-window) : > "$window_file" ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  # tasks-axi answers `show <id>` from <dir>/titles/<id>, else as an unknown item.
  cat > "$fakebin/tasks-axi" <<'SH'
#!/usr/bin/env bash
titles="$(dirname "$0")/../titles"
if [ "${1:-}" = show ] && [ -f "$titles/${2:-}" ]; then
  printf 'task:\n  id: %s\n  title: "%s"\n  state: in_flight\n' "$2" "$(cat "$titles/$2")"
  exit 0
fi
printf 'error: task not found\ncode: NOT_FOUND\n'
exit 1
SH
  chmod +x "$fakebin/tasks-axi"
  fm_fake_exit0 "$fakebin" treehouse no-mistakes
  printf '%s\n' "$fakebin"
}

# Sets HOME_DIR PROJ_DIR WT_DIR FAKEBIN TASK SHIM STUB for one isolated case.
make_case() {  # <name> <on|off>
  local dir="$TMP_ROOT/$1"
  HOME_DIR="$dir/home"
  PROJ_DIR="$dir/sample"
  TASK="$1-t1"
  WT_DIR="$dir/wt"
  STUB="$dir/stub"
  mkdir -p "$HOME_DIR/data/$TASK" "$HOME_DIR/projects" "$HOME_DIR/state" "$HOME_DIR/config" "$HOME_DIR/user-home"
  printf 'claude\n' > "$HOME_DIR/config/crew-harness"
  printf '%s\n' "$$" > "$HOME_DIR/state/.lock"
  touch "$HOME_DIR/state/.last-watcher-beat"
  [ "$2" = off ] || : > "$HOME_DIR/config/nodeterm-canvas"
  SHIM=$(make_stub_shim "$STUB")
  FAKEBIN=$(make_fakebin "$dir")
  mkdir -p "$dir/titles"
}

backlog_title() {  # <task> <title>: the fake backlog's title for <task>
  printf '%s' "$2" > "$(dirname "$HOME_DIR")/titles/$1"
}

make_spawnable() {
  fm_git_worktree "$PROJ_DIR" "$WT_DIR" "fm/$TASK"
  cat > "$HOME_DIR/data/$TASK/brief.md" <<EOF
# Task
## Captain's intent
Exercise the canvas view for $TASK.

## Firstmate spec
Nothing to build.
EOF
}

in_home() {  # <command...>: run one real script against the case home
  env -u FM_TRACE_CONTEXT FM_ROOT_OVERRIDE='' FM_HOME="$HOME_DIR" \
    HOME="$HOME_DIR/user-home" CLAUDE_CONFIG_DIR='' \
    FM_STATE_OVERRIDE="$HOME_DIR/state" FM_DATA_OVERRIDE="$HOME_DIR/data" \
    FM_PROJECTS_OVERRIDE="$HOME_DIR/projects" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$WT_DIR" TMUX="fake,1,0" \
    FM_NODETERM_SHIM="$SHIM" PATH="$FAKEBIN:$PATH" "$@"
}

spawn_task() {  # [extra fm-spawn args...]
  in_home "$ROOT/bin/fm-spawn.sh" "$TASK" "$PROJ_DIR" --mode local-only --yolo off "$@" 2>&1
}

open_task() {  # <task>
  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open "$1" >/dev/null 2>&1 || fail "open $1 failed"
}

# labeled_frames: the recorded "<frame> <label>" lines, tab shown as a space.
labeled_frames() {
  tr '\t' ' ' < "$HOME_DIR/state/.nodeterm-canvas-groups" 2>/dev/null || true
}

# write_task_meta <task> [extra key=value...]: a recorded tmux ship task.
write_task_meta() {
  local task=$1
  shift
  fm_write_meta "$HOME_DIR/state/$task.meta" "window=firstmate:fm-$task" "kind=ship" \
    "worktree=$WT_DIR" "$@"
}

calls() {
  cat "$STUB/calls" 2>/dev/null || true
}

# assert_request_ids <count>: the stub saw <count> distinct request ids, each
# valid under nodeterm's id rule (1-64 of letters, digits, ".", "_", ":" or
# "-", starting with a letter or digit).
assert_request_ids() {
  local ids
  ids=$(cat "$STUB/request-ids" 2>/dev/null || true)
  assert_equals "$1" "$(printf '%s\n' "$ids" | grep -c .)" "request ids sent"
  assert_equals "$1" "$(printf '%s\n' "$ids" | sort -u | grep -Ec '^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$')" "distinct valid request ids"
}

# assert_call <exact-line> <msg>: the stub received exactly this call line.
assert_call() {
  grep -Fqx -- "$1" "$STUB/calls" 2>/dev/null || fail "$2"$'\n'"--- calls ---"$'\n'"$(calls)"
}

test_off_spawn_never_calls_the_shim() {
  local out
  make_case off off
  make_spawnable
  out=$(spawn_task) || fail "spawn failed with the setting off: $out"
  assert_contains "$out" "spawned $TASK" "the spawn did not report success"
  assert_absent "$STUB/calls" "the shim was called with the setting off"
  assert_no_regex '^canvas_node=' "$HOME_DIR/state/$TASK.meta" "an off home recorded a canvas node"
  assert_not_contains "$out" "nodeterm canvas" "an off home printed a canvas note"
  pass "setting off: a spawn never calls the shim and records no canvas node"
}

test_on_spawn_opens_and_records_a_view() {
  local out node
  make_case on on
  make_spawnable
  backlog_title "$TASK" 'Canvas view check'
  out=$(spawn_task) || fail "spawn failed with the setting on: $out"
  assert_contains "$out" "spawned $TASK" "the spawn did not report success"
  node=$(sed -n 's/^canvas_node=//p' "$HOME_DIR/state/$TASK.meta")
  assert_equals "term-stub-1" "$node" "recorded canvas node"
  assert_call "open-terminal --cwd $WT_DIR --cmd='$ROOT/bin/fm-nodeterm-canvas.sh' view '/fake/tmux/socket' 'firstmate:fm-$TASK' 'fm-canvas-$TASK'" \
    "the view did not attach to the task's own window"
  assert_call "rename --node term-stub-1 --title Canvas view check — 🔨 working" \
    "the view was not titled with the backlog title and its status"
  assert_grep 'canvas_label=Canvas view check' "$HOME_DIR/state/$TASK.meta" "the title label was not recorded"
  assert_call "assign --node term-stub-1 --column In Progress" "the new card was not filed under In Progress"
  assert_no_regex '^(group|move) ' "$STUB/calls" "a single worker view was grouped"
  assert_request_ids 1
  pass "setting on: a spawn opens one view attached to the task's window, titles it from the backlog, files its card, and records its node id"
}

test_title_falls_back_to_the_brief_then_the_task_id_and_names_the_runtime() {
  local out
  make_case runtime on
  write_task_meta a harness=codex
  write_task_meta b harness=claude
  write_task_meta c harness=codex
  backlog_title b 'A very long backlog title that keeps going well past the sixty character bound'
  mkdir -p "$HOME_DIR/data/c"
  cat > "$HOME_DIR/data/c/brief.md" <<'EOF'
# Task
## Context
Not the intent.

## Captain's intent

> "Fix the flaky login retry"
More context.

## Firstmate spec
Nothing to build.
EOF
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open a 2>&1) || fail "open failed: $out"
  assert_call "rename --node term-stub-1 --title a (Codex) — 🔨 working" \
    "a task with neither a backlog title nor a brief was not titled with its id and runtime"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open b 2>&1) || fail "open failed: $out"
  assert_call "rename --node term-stub-2 --title A very long backlog title that keeps going well past the… — 🔨 working" \
    "a long title was not clipped at a word boundary, or a claude task named its runtime"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open c 2>&1) || fail "open failed: $out"
  assert_call "rename --node term-stub-4 --title Fix the flaky login retry (Codex) — 🔨 working" \
    "a task with no backlog title was not titled from its brief's intent"
  pass "title: falls back to the brief's intent, then the task id, clips a long title, and names a non-claude runtime"
}

# utf8_locale: the first UTF-8 locale this host offers, empty when none.
utf8_locale() {
  locale -a 2>/dev/null | grep -Ei '^(C|en_US)\.utf-?8$' | head -n 1
}

# Under a UTF-8 locale, bash 3.2 reads a multibyte character right after a bare
# $name as part of the name, so the clipped title's ellipsis must not follow one.
test_long_title_clips_under_a_utf8_locale_with_set_u() {
  local out loc
  loc=$(utf8_locale)
  [ -n "$loc" ] || { pass "title: no UTF-8 locale on this host, clip-under-UTF-8 case skipped"; return 0; }
  make_case utf8clip on
  write_task_meta a harness=claude
  backlog_title a 'A very long backlog title that keeps going well past the sixty character bound'
  out=$(in_home env LC_ALL="$loc" "$ROOT/bin/fm-nodeterm-canvas.sh" open a 2>&1) || fail "open failed under $loc: $out"
  case "$out" in *"unbound variable"*) fail "open hit an unbound variable under $loc: $out" ;; esac
  assert_call "rename --node term-stub-1 --title A very long backlog title that keeps going well past the… — 🔨 working" \
    "a long title was not clipped with an ellipsis under $loc"
  pass "title: a long title clips with an ellipsis under a UTF-8 locale and set -u"
}

test_sync_retitles_on_a_state_change() {
  local out
  make_case sync on
  write_task_meta a
  backlog_title a 'Alpha fix'
  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open a >/dev/null 2>&1 || fail "open failed"
  # A node this home recorded but never titled, as before this behavior existed.
  write_task_meta legacy canvas_node=term-legacy
  printf 'working [at=1]: started\n' > "$HOME_DIR/state/legacy.status"

  : > "$STUB/calls"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" sync 2>&1) || fail "sync failed: $out"
  assert_equals "" "$(calls)" "an unchanged state renamed a node"

  printf 'done [at=2]: PR https://github.com/o/r/pull/5 checks green\n' >> "$HOME_DIR/state/a.status"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" sync 2>&1) || fail "sync failed: $out"
  assert_equals "rename --node term-stub-1 --title Alpha fix — 🟡 PR #5 ready for review" "$(calls)" "PR-ready rename"

  : > "$STUB/calls"
  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" sync >/dev/null 2>&1 || fail "second sync failed"
  assert_equals "" "$(calls)" "a repeated sync renamed an unchanged node again"

  printf 'needs-decision [at=3]: pick a column name\n' >> "$HOME_DIR/state/a.status"
  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" sync >/dev/null 2>&1 || fail "third sync failed"
  assert_equals "rename --node term-stub-1 --title Alpha fix — ⏸ waiting on your call" "$(calls)" "decision rename"
  assert_no_grep 'term-legacy' "$STUB/calls" "a node this home never titled was renamed"

  rm -f "$HOME_DIR/config/nodeterm-canvas"
  printf 'failed [at=4]: gave up\n' >> "$HOME_DIR/state/a.status"
  : > "$STUB/calls"
  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" sync >/dev/null 2>&1 || fail "sync with the setting off failed"
  assert_equals "" "$(calls)" "sync contacted nodeterm with the setting off"
  pass "sync: renames a titled node once per state change and never touches untitled nodes"
}

test_open_skips_a_missing_assign_silently() {
  local out
  make_case noassign on
  write_task_meta "$TASK"
  : > "$STUB/no-assign"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open "$TASK" 2>&1) || fail "open failed: $out"
  assert_call "assign --node term-stub-1 --column In Progress" "open did not try to file the card"
  assert_not_contains "$out" "nodeterm canvas" "a shim without assign printed a note"
  assert_grep 'canvas_node=term-stub-1' "$HOME_DIR/state/$TASK.meta" "the node was not recorded"
  pass "open: a shim without assign is skipped silently"
}

test_card_moves_only_the_recorded_node_and_notes_a_missing_column() {
  local out rc
  make_case card on
  write_task_meta a canvas_node=term-mine
  write_task_meta b

  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" card a 'In Progress' 2>&1) || fail "card failed: $out"
  assert_call "assign --node term-mine --column In Progress" "the card was not moved to In Progress"

  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" card a 'In Review' 2>&1) || fail "card failed: $out"
  assert_contains "$out" 'the board has no "In Review" column; card for a left where it is' "the missing column was not noted"
  assert_not_contains "$out" "could not move" "a missing column was reported as a failure"

  : > "$STUB/no-column-fails"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" card a 'In Review' 2>&1) || fail "card failed: $out"
  assert_contains "$out" 'the board has no "In Review" column; card for a left where it is' "a failing missing-column reply was not noted"
  assert_not_contains "$out" "could not move" "a failing missing-column reply was reported as a failure"
  rm -f "$STUB/no-column-fails"

  printf 'In Review (0) [column id: kcol-review]:\n' >> "$STUB/board"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" card a 'in review' 2>&1) || fail "card failed: $out"
  assert_call "assign --node term-mine --column in review" "the card was not moved to a listed column"
  assert_not_contains "$out" "nodeterm canvas" "a successful move printed a note"

  : > "$STUB/down"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" card a 'In Progress' 2>&1) || fail "card failed: $out"
  assert_contains "$out" "could not move the card for a to In Progress: Could not reach nodeterm" "an unreachable shim was not noted"
  rm -f "$STUB/down"

  : > "$STUB/calls"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" card a Done 2>&1)
  rc=$?
  assert_equals 2 "$rc" "card Done exit status"
  assert_contains "$out" "done stays human" "card Done was not refused"
  assert_equals "" "$(calls)" "card Done contacted nodeterm"

  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" card b 'In Progress' 2>&1) || fail "card without a node failed: $out"
  assert_contains "$out" "no canvas node recorded" "a task without a node was not noted"
  assert_equals "" "$(calls)" "a task without a node contacted nodeterm"
  pass "card: moves only the task's recorded node, notes a column the board lacks, never moves to Done"
}

# run_staged_launch: run the launch command this case's spawn staged, from a
# shell that carries the supervisor's own nodeterm identity the way a pane of a
# tmux server started inside nodeterm does, with a stand-in claude that records
# the identity it was started with. Prints that record.
run_staged_launch() {
  local launch="" dir agentbin f
  for f in /tmp/fm-"$TASK"+*/launch.*.sh; do
    if [ -e "$f" ]; then launch=$f; break; fi
  done
  [ -n "$launch" ] || fail "the spawn staged no launch file"
  dir=$(dirname "$HOME_DIR")
  agentbin="$dir/agentbin"
  mkdir -p "$agentbin"
  cat > "$agentbin/claude" <<'SH'
#!/bin/sh
printf 'node=%s agent=%s\n' "${NODETERM_NODE_ID-unset}" "${NODETERM_AGENT_ID-unset}" > "$FM_TEST_AGENT_ENV"
SH
  chmod +x "$agentbin/claude"
  # shellcheck disable=SC2016 # $1 expands in the inner sh, not here
  env FM_TEST_AGENT_ENV="$dir/agent-env" NODETERM_NODE_ID=term-supervisor NODETERM_AGENT_ID=claude \
    PATH="$agentbin:$PATH" sh -c '. "$1"' _ "$launch" >/dev/null 2>&1 || true
  rm -rf "$(dirname "$launch")"
  cat "$dir/agent-env" 2>/dev/null || true
}

test_worker_takes_its_own_node_id_only_with_canvas_views_on() {
  local out
  make_case inherit-off off
  make_spawnable
  out=$(spawn_task) || fail "spawn failed with the setting off: $out"
  assert_equals "node=term-supervisor agent=claude" "$(run_staged_launch)" "worker identity with the setting off"

  make_case inherit-on on
  make_spawnable
  out=$(spawn_task) || fail "spawn failed with the setting on: $out"
  assert_equals "node=term-stub-1 agent=claude" "$(run_staged_launch)" "worker identity with the setting on"
  pass "worker launch: leaves the inherited identity alone with the setting off, and reports as its own view's node with it on"
}

test_env_file_exports_only_a_recorded_node() {
  local out sh_bin got
  make_case envfile on
  out="$TMP_ROOT/envfile/node.sh"
  write_task_meta "$TASK"
  ! in_home "$ROOT/bin/fm-nodeterm-canvas.sh" env-file "$TASK" 0 codex "$out" 2>/dev/null \
    || fail "env-file succeeded without a recorded node"
  assert_absent "$out" "env-file wrote a file without a recorded node"
  write_task_meta "$TASK" canvas_node=term-own-7
  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" env-file "$TASK" 0 codex "$out" \
    || fail "env-file failed with a recorded node"
  for sh_bin in sh bash zsh; do
    command -v "$sh_bin" >/dev/null 2>&1 || continue
    # shellcheck disable=SC2016 # $1 expands in the inner shell, not here
    got=$(env NODETERM_NODE_ID=term-supervisor NODETERM_AGENT_ID=claude "$sh_bin" -c \
      '. "$1" && printf "node=%s agent=%s" "$NODETERM_NODE_ID" "$NODETERM_AGENT_ID"' _ "$out")
    assert_equals "node=term-own-7 agent=codex" "$got" "identity sourced by $sh_bin"
  done
  rm -f "$HOME_DIR/config/nodeterm-canvas" "$out"
  ! in_home "$ROOT/bin/fm-nodeterm-canvas.sh" env-file "$TASK" 0 codex "$out" 2>/dev/null \
    || fail "env-file succeeded with the setting off"
  assert_absent "$out" "env-file wrote a file with the setting off"
  pass "env-file: writes one export of the recorded node and agent, and nothing without a node or with the setting off"
}

test_unreachable_shim_leaves_the_spawn_unchanged() {
  local out
  make_case down on
  make_spawnable
  : > "$STUB/down"
  out=$(spawn_task) || fail "spawn failed with an unreachable shim: $out"
  assert_contains "$out" "spawned $TASK" "the spawn did not report success"
  assert_equals 1 "$(printf '%s\n' "$out" | grep -c 'nodeterm canvas')" "canvas note lines"
  assert_contains "$out" "Could not reach nodeterm" "the note did not carry the shim's reason"
  assert_no_regex '^canvas_node=' "$HOME_DIR/state/$TASK.meta" "an unreachable shim recorded a canvas node"
  pass "unreachable shim: the spawn succeeds unchanged with one note line"
}

test_timed_out_open_names_its_request_id() {
  local out rid
  make_case hang on
  write_task_meta "$TASK"
  : > "$STUB/hang"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open "$TASK" 2>&1) || fail "a timed-out open failed: $out"
  rid=$(cat "$STUB/request-ids" 2>/dev/null)
  [ -n "$rid" ] || fail "the open sent no request id"
  assert_equals 1 "$(printf '%s\n' "$out" | grep -c 'nodeterm canvas')" "canvas note lines"
  assert_contains "$out" "may still appear on the canvas (request id $rid)" "the note did not name the request id"
  assert_not_contains "$out" "could not open" "a timed-out open was reported as not opened"
  assert_no_regex '^canvas_node=' "$HOME_DIR/state/$TASK.meta" "a timed-out open recorded a canvas node"
  pass "timed-out open: one note says the view may still appear and names its request id"
}

test_missing_shim_is_a_noop() {
  local out
  make_case missing on
  write_task_meta "$TASK"
  SHIM="$STUB/absent.sh"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open "$TASK" 2>&1) || fail "open failed without a shim: $out"
  assert_contains "$out" "shim not found" "the missing shim was not noted"
  assert_absent "$STUB/calls" "a missing shim was somehow called"
  assert_no_regex '^canvas_node=' "$HOME_DIR/state/$TASK.meta" "a missing shim recorded a canvas node"
  pass "missing shim: open notes it once and changes nothing"
}

test_grouping_reuses_one_frame() {
  local out
  make_case group on
  write_task_meta a
  write_task_meta b
  write_task_meta c
  printf 'term-foreign [terminal] not ours\n' >> "$STUB/nodes"

  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open a >/dev/null 2>&1 || fail "first open failed"
  assert_no_regex '^(group|move|arrange) ' "$STUB/calls" "the first view was grouped"

  : > "$STUB/calls"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open b 2>&1) || fail "second open failed: $out"
  assert_call "group --nodes term-stub-2,term-stub-3 --label Firstmate workers (home)" \
    "the second view did not create the frame from this home's views"
  assert_call "arrange --group group-stub-1" "the new frame was not arranged"
  assert_equals group-stub-1 "$(cat "$HOME_DIR/state/.nodeterm-canvas-group")" "recorded frame"
  assert_request_ids 3

  : > "$STUB/calls"
  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open c >/dev/null 2>&1 || fail "third open failed"
  assert_call "move --nodes term-stub-5 --group group-stub-1" "the third view was not moved into the frame"
  assert_no_regex '^group ' "$STUB/calls" "the third view created a second frame"
  assert_call "arrange --group group-stub-1" "the frame was not arranged after the move"
  assert_no_grep 'term-foreign' "$STUB/calls" "a node this home did not open was touched"
  pass "grouping: one view stays loose, the second creates one labeled frame, and later views move into it"
}

test_grouping_skips_closed_peers_and_regroups_a_lost_frame() {
  make_case regroup on
  write_task_meta a canvas_node=term-gone
  write_task_meta b
  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open b >/dev/null 2>&1 || fail "open with a closed peer failed"
  assert_no_regex '^(group|move) ' "$STUB/calls" "a view was grouped with a node the canvas no longer lists"

  printf 'group-lost\n' > "$HOME_DIR/state/.nodeterm-canvas-group"
  write_task_meta c
  : > "$STUB/calls"
  in_home "$ROOT/bin/fm-nodeterm-canvas.sh" open c >/dev/null 2>&1 || fail "open with a lost frame failed"
  assert_no_grep 'group-lost' "$STUB/calls" "a frame the canvas no longer lists was reused"
  assert_call "group --nodes term-stub-1,term-stub-2 --label Firstmate workers (home)" "the live views were not regrouped"
  pass "grouping: closed peers are skipped and a lost frame is replaced from live views"
}

test_same_label_shares_one_frame() {
  make_case samelabel on
  write_task_meta a canvas_group=jira
  write_task_meta b canvas_group=jira
  open_task a
  assert_call "group --nodes term-stub-1 --label jira" "the first batch view did not get its own frame"
  assert_call "arrange --group group-stub-1" "the new batch frame was not arranged"
  assert_equals "group-stub-1 jira" "$(labeled_frames)" "recorded batch frame"
  : > "$STUB/calls"
  open_task b
  assert_call "move --nodes term-stub-3 --group group-stub-1" "the second batch view was not moved into the batch frame"
  assert_no_regex '^group ' "$STUB/calls" "the second batch view created another frame"
  assert_absent "$HOME_DIR/state/.nodeterm-canvas-group" "a batch view touched the default frame record"
  pass "batch label: the first view gets a frame named by the label and later views with that label move into it"
}

test_different_labels_get_separate_frames() {
  make_case twolabels on
  write_task_meta a canvas_group=jira
  write_task_meta b "canvas_group=plugin skills"
  open_task a
  : > "$STUB/calls"
  open_task b
  assert_call "group --nodes term-stub-3 --label plugin skills" "the second label did not get its own frame"
  assert_no_grep 'term-stub-1' "$STUB/calls" "a view from another batch was gathered into the new frame"
  assert_no_regex '^move ' "$STUB/calls" "a view was moved into another batch's frame"
  assert_equals $'group-stub-1 jira\ngroup-stub-2 plugin skills' "$(labeled_frames)" "recorded batch frames"
  pass "batch labels: different labels get different frames"
}

test_unlabeled_views_keep_the_default_frame() {
  make_case nolabel on
  write_task_meta a canvas_group=jira
  write_task_meta b
  write_task_meta c
  open_task a
  : > "$STUB/calls"
  open_task b
  assert_no_regex '^(group|move) ' "$STUB/calls" "an unlabeled view was grouped with a batch view"
  : > "$STUB/calls"
  open_task c
  assert_call "group --nodes term-stub-3,term-stub-4 --label Firstmate workers (home)" \
    "unlabeled views did not form the default frame"
  assert_no_grep 'term-stub-1' "$STUB/calls" "a batch view was gathered into the default frame"
  assert_equals group-stub-2 "$(cat "$HOME_DIR/state/.nodeterm-canvas-group")" "recorded default frame"
  assert_equals "group-stub-1 jira" "$(labeled_frames)" "recorded batch frames"
  pass "no label: unlabeled views keep the home-wide default frame and never gather batch views"
}

test_stale_batch_frame_is_recreated() {
  make_case stalelabel on
  write_task_meta a canvas_group=jira canvas_node=term-stub-1
  write_task_meta b canvas_group=jira
  write_task_meta c canvas_group=old canvas_node=term-gone
  printf 'term-stub-1 [terminal] Terminal\n' >> "$STUB/nodes"
  printf 'group-lost\tjira\ngroup-gone\told\n' > "$HOME_DIR/state/.nodeterm-canvas-groups"
  open_task b
  assert_no_grep 'group-lost' "$STUB/calls" "a batch frame the canvas no longer lists was reused"
  assert_call "group --nodes term-stub-1,term-stub-2 --label jira" "the batch's live views were not regrouped"
  assert_equals "group-stub-1 jira" "$(labeled_frames)" "recorded batch frames after recreation"
  pass "stale batch frame: a frame the canvas no longer lists is recreated from the batch's live views"
}

test_spawn_records_the_canvas_group() {
  local out
  make_case spawnlabel on
  make_spawnable
  out=$(spawn_task --canvas-group "jira batch") || fail "spawn with a canvas group failed: $out"
  assert_contains "$out" "spawned $TASK" "the spawn did not report success"
  assert_equals "jira batch" "$(sed -n 's/^canvas_group=//p' "$HOME_DIR/state/$TASK.meta")" "recorded canvas group"
  assert_call "group --nodes term-stub-1 --label jira batch" "the spawned view did not get its batch frame"
  pass "spawn: --canvas-group is recorded on the task and picks the view's frame"
}

test_spawn_canvas_group_off_and_refusals() {
  local out
  make_case labeloff off
  make_spawnable
  out=$(spawn_task --canvas-group jira) || fail "spawn with a canvas group and the setting off failed: $out"
  assert_equals jira "$(sed -n 's/^canvas_group=//p' "$HOME_DIR/state/$TASK.meta")" "recorded canvas group"
  assert_absent "$STUB/calls" "the shim was called with the setting off"
  if out=$(in_home "$ROOT/bin/fm-spawn.sh" other-t2 "$PROJ_DIR" --mode local-only --yolo off --canvas-group $'two\nlines' 2>&1); then
    fail "a multi-line canvas group was accepted: $out"
  fi
  assert_contains "$out" "canvas group label" "the malformed label refusal did not explain itself"
  if out=$(in_home "$ROOT/bin/fm-spawn.sh" mate-t3 --secondmate --canvas-group jira 2>&1); then
    fail "a secondmate canvas group was accepted: $out"
  fi
  assert_contains "$out" "--canvas-group applies only to ship and scout spawns" "the secondmate refusal did not explain itself"
  pass "spawn: --canvas-group is recorded without contacting nodeterm when off, and refuses malformed labels and secondmates"
}

test_close_targets_only_the_recorded_node() {
  local out i
  make_case close on
  write_task_meta a canvas_node=term-stub-9
  write_task_meta b
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" close b 2>&1) || fail "close without a node failed: $out"
  assert_absent "$STUB/calls" "close called the shim for a task with no canvas node"
  out=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" close a 2>&1) || fail "close failed: $out"
  for i in 1 2 3 4 5 6 7 8 9 10; do
    grep -q '^close ' "$STUB/calls" 2>/dev/null && break
    sleep 0.2
  done
  assert_equals "close --node term-stub-9" "$(calls | grep '^close ')" "close request"
  pass "close: asks nodeterm to close only the node the task record names"
}

test_cleanup_closes_the_spawned_view() {
  local out i
  make_case cleanup on
  make_spawnable
  out=$(spawn_task) || fail "spawn failed: $out"
  printf 'done: ready in branch\n' >> "$HOME_DIR/state/$TASK.status"
  printf 'landed\n' > "$WT_DIR/landed.txt"
  git -C "$WT_DIR" add landed.txt
  git -C "$WT_DIR" -c user.name='Firstmate Tests' -c user.email='tests@example.invalid' \
    commit -qm 'landed'
  printf 'local_done_head=%s\n' "$(git -C "$WT_DIR" rev-parse HEAD)" >> "$HOME_DIR/state/$TASK.meta"
  out=$(in_home "$ROOT/bin/fm-merge-local.sh" "$TASK" 2>&1) || fail "local merge failed: $out"
  : > "$STUB/calls"
  out=$(in_home "$ROOT/bin/fm-teardown.sh" "$TASK" 2>&1) || fail "teardown failed: $out"
  for i in 1 2 3 4 5 6 7 8 9 10; do
    grep -q '^close ' "$STUB/calls" 2>/dev/null && break
    sleep 0.2
  done
  assert_equals "close --node term-stub-1" "$(calls | grep '^close ')" "cleanup close request"
  assert_absent "$HOME_DIR/state/$TASK.meta" "cleanup left the task record behind"
  pass "cleanup: tearing down a task asks nodeterm to close the view its spawn opened"
}

# close_and_wait <task>: run close and return once its background work exits;
# that work inherits fd 3, so the substitution waits for it to close the pipe.
close_and_wait() {
  local _
  _=$(in_home "$ROOT/bin/fm-nodeterm-canvas.sh" close "$1" 3>&1 >/dev/null 2>&1) || fail "close failed"
}

# canvas_cleanup_case <name> <recorded frames> <extra node lines>: task a sits
# in frame group-stub-1; this home's frame record holds <recorded frames>; the
# extra lines are other nodes the canvas lists.
canvas_cleanup_case() {
  make_case "$1" on
  write_task_meta a canvas_node=term-stub-1 canvas_group=batch
  printf 'group-stub-1 [group] frame\nterm-stub-1 [terminal] a @ 0,0 10x10 in group-stub-1\n%s' "$3" > "$STUB/nodes"
  printf '%s' "$2" > "$HOME_DIR/state/.nodeterm-canvas-groups"
  close_and_wait a
}

test_close_removes_an_emptied_frame() {
  canvas_cleanup_case empty $'group-stub-1\tbatch\n' ''
  assert_contains "$(calls)" "ungroup --group group-stub-1" "empty frame was not removed"
  pass "close: the last node leaving a recorded frame removes the frame"
}

test_close_keeps_a_frame_with_other_children() {
  canvas_cleanup_case kept $'group-stub-1\tbatch\n' $'term-other [terminal] b @ 0,0 10x10 in group-stub-1\n'
  assert_contains "$(calls)" "close --node term-stub-1" "node was not closed"
  case "$(calls)" in *ungroup*) fail "a frame with a remaining child was removed" ;; esac
  pass "close: a frame that still holds a node is kept"
}

test_close_ignores_unrecorded_frames() {
  canvas_cleanup_case foreign '' ''
  assert_contains "$(calls)" "close --node term-stub-1" "node was not closed"
  case "$(calls)" in *ungroup*) fail "a frame this home did not record was removed" ;; esac
  pass "close: a frame this home did not record is never removed"
}

# A view closed by hand leaves no node to locate its frame through, so the
# task's recorded frame (labeled, or the default frame) is checked instead.
test_close_removes_the_recorded_frame_of_a_gone_node() {
  make_case gone-labeled on
  write_task_meta a canvas_node=term-stub-1 canvas_group=batch
  printf 'group-stub-1 [group] frame\ngroup-stub-2 [group] frame\n' > "$STUB/nodes"
  printf 'group-stub-2\tother\ngroup-stub-1\tbatch\n' > "$HOME_DIR/state/.nodeterm-canvas-groups"
  close_and_wait a
  assert_equals "ungroup --group group-stub-1" "$(calls | grep '^ungroup ')" "labeled frame of a gone node"

  make_case gone-default on
  write_task_meta a canvas_node=term-stub-1
  printf 'group-stub-1 [group] frame\ngroup-stub-2 [group] frame\n' > "$STUB/nodes"
  printf 'group-stub-2\tbatch\n' > "$HOME_DIR/state/.nodeterm-canvas-groups"
  printf 'group-stub-1\n' > "$HOME_DIR/state/.nodeterm-canvas-group"
  close_and_wait a
  assert_equals "ungroup --group group-stub-1" "$(calls | grep '^ungroup ')" "default frame of a gone node"
  pass "close: a node already gone from the canvas still lets its empty recorded frame go"
}

test_close_survives_a_failing_shim() {
  make_case failing on
  write_task_meta a canvas_node=term-stub-1 canvas_group=batch
  printf 'group-stub-1\tbatch\n' > "$HOME_DIR/state/.nodeterm-canvas-groups"
  : > "$STUB/down"
  close_and_wait a
  assert_contains "$(calls)" "close --node term-stub-1" "close was not attempted"
  case "$(calls)" in *ungroup*) fail "a frame was removed while the shim was down" ;; esac
  assert_equals $'group-stub-1\tbatch' "$(cat "$HOME_DIR/state/.nodeterm-canvas-groups")" "frame record after a down shim"
  pass "close: a failing shim never fails cleanup or removes a frame"
}

fm_test_run \
  test_off_spawn_never_calls_the_shim \
  test_on_spawn_opens_and_records_a_view \
  test_title_falls_back_to_the_brief_then_the_task_id_and_names_the_runtime \
  test_long_title_clips_under_a_utf8_locale_with_set_u \
  test_sync_retitles_on_a_state_change \
  test_open_skips_a_missing_assign_silently \
  test_card_moves_only_the_recorded_node_and_notes_a_missing_column \
  test_worker_takes_its_own_node_id_only_with_canvas_views_on \
  test_env_file_exports_only_a_recorded_node \
  test_unreachable_shim_leaves_the_spawn_unchanged \
  test_timed_out_open_names_its_request_id \
  test_missing_shim_is_a_noop \
  test_grouping_reuses_one_frame \
  test_grouping_skips_closed_peers_and_regroups_a_lost_frame \
  test_same_label_shares_one_frame \
  test_different_labels_get_separate_frames \
  test_unlabeled_views_keep_the_default_frame \
  test_stale_batch_frame_is_recreated \
  test_spawn_records_the_canvas_group \
  test_spawn_canvas_group_off_and_refusals \
  test_close_targets_only_the_recorded_node \
  test_cleanup_closes_the_spawned_view \
  test_close_removes_an_emptied_frame \
  test_close_keeps_a_frame_with_other_children \
  test_close_ignores_unrecorded_frames \
  test_close_removes_the_recorded_frame_of_a_gone_node \
  test_close_survives_a_failing_shim
