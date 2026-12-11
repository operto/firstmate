# --- live scenarios appended after the suite's helper definitions ---
SHIMDIR="$TMP_ROOT/shim"; mkdir -p "$SHIMDIR"
cat > "$SHIMDIR/nodeterm.sh" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "${FM_LIVE_SHIM_LOG:-/dev/null}"
exit 0
SH
show_meta() { printf -- '--- %s ---\n' "$1"; cat "$1"; }
canvas_case() { # <name> <extra-line-after-pr or empty>
  local name=$1 extra=$2 dir state rc
  dir=$(make_case "$name"); state="$dir/home/state"
  write_poll_meta "$state" task-a https://github.com/o/r/pull/1 \
    canvas_node=node-123 canvas_label=task-a "canvas_title=task-a — 🔨 working"
  seed_canonical_poll "$dir" task-a https://github.com/o/r/pull/1
  : > "$dir/home/config/nodeterm-canvas"
  printf 'done [at=2]: PR https://github.com/o/r/pull/1 checks green\n' > "$state/task-a.status"
  # Real canvas sync: the task's status changed, so it retitles the node and records canvas_title= after pr=
  FM_HOME="$dir/home" FM_NODETERM_SHIM="$SHIMDIR/nodeterm.sh" FM_LIVE_SHIM_LOG="$dir/shim.log" \
    "$ROOT/bin/fm-nodeterm-canvas.sh" sync; echo "canvas sync rc=$?"
  echo "shim calls: $(cat "$dir/shim.log" 2>/dev/null)"
  [ -z "$extra" ] || printf '%s\n' "$extra" >> "$state/task-a.meta"
  show_meta "$state/task-a.meta"
  if fm_pr_poll_snapshot_capture "$state" task-a "$POLL"; then echo "snapshot_capture rc=0"; else echo "snapshot_capture rc=$?"; fi
  add_stop_custom_check "$dir"
  rc=0
  FM_TEST_GH_LOG="$dir/gh.log" FM_TEST_GH_STATE=OPEN \
    run_watcher_bounded "$dir/home" "$dir/fakebin" > "$dir/watch.out" 2> "$dir/watch.err" || rc=$?
  echo "fm-watch.sh rc=$rc"; echo "--- fm-watch.sh stdout ---"; cat "$dir/watch.out"
  echo "--- gh calls made by the PR poll ---"; grep -v '^host=' "$dir/gh.log" 2>/dev/null || echo "(none)"
  if fm_pr_poll_snapshot_matches "$state" task-a "$POLL"; then echo "poll still armed: yes"; else echo "poll still armed: NO"; fi
}
case "${LIVE_SCENARIO:-}" in
  canvas) canvas_case canvas-title-after-pr "" ;;
  adversarial) canvas_case unknown-field-after-pr "bogus_field=1" ;;
esac
