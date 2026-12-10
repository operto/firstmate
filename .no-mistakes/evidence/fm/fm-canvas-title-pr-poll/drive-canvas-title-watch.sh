#!/usr/bin/env bash
# Usage: drive-canvas-title-watch.sh <repo-root> <scenario: canvas|bogus>
# Builds a disposable FM home, registers a real PR merge poll, lets the real
# bin/fm-nodeterm-canvas.sh `sync` append canvas_title= after pr= (fake nodeterm
# shim = the desktop app boundary), then runs the real bin/fm-watch.sh one cycle
# against a fake gh (GitHub boundary) and reports whether the PR poll survived.
set -u
R=$1; SCEN=$2
H=$(mktemp -d "${TMPDIR:-/tmp}/fm-drive.XXXXXX")
# Load the repo's own test fixture helpers (definitions only, no test run).
last=$(grep -n '^test_parser_matrix$' "$R/tests/fm-pr-check-security.test.sh" | cut -d: -f1)
sed -n "1,$((last-1))p" "$R/tests/fm-pr-check-security.test.sh" \
  | sed "s#\$(dirname \"\${BASH_SOURCE\[0\]}\")/lib.sh#$R/tests/lib.sh#" > "$H/helpers.sh"
. "$H/helpers.sh"
dir=$(make_case drive-$SCEN); state="$dir/home/state"
write_poll_meta "$state" task-a https://github.com/o/r/pull/1 \
  canvas_node=node-1 canvas_label=task-a "canvas_title=stale title"
seed_canonical_poll "$dir" task-a https://github.com/o/r/pull/1
echo "== meta after PR registration"; cat "$state/task-a.meta"
if [ "$SCEN" = canvas ]; then
  : > "$dir/home/config/nodeterm-canvas"
  printf 'printf "%%s\\n" "$*" >> "%s/shim.log"\n' "$dir" > "$dir/shim.sh"
  FM_HOME="$dir/home" FM_NODETERM_SHIM="$dir/shim.sh" "$R/bin/fm-nodeterm-canvas.sh" sync
  echo "== canvas sync shim calls"; cat "$dir/shim.log"
else
  printf 'bogus_field=x\n' >> "$state/task-a.meta"
fi
echo "== meta after title update"; cat "$state/task-a.meta"
if fm_pr_poll_snapshot_capture "$state" task-a "$POLL"; then echo "snapshot_capture rc=0"; else echo "snapshot_capture rc=$?"; fi
add_stop_custom_check "$dir"
rc=0
FM_TEST_GH_STATE=OPEN run_watcher_bounded "$dir/home" "$dir/fakebin" > "$dir/watch.out" 2> "$dir/watch.err" || rc=$?
echo "== fm-watch.sh rc=$rc stdout:"; cat "$dir/watch.out"
echo "== fm-watch.sh stderr:"; cat "$dir/watch.err"
n=$(grep -c 'pr view' "$dir/gh.log" 2>/dev/null); n=${n:-0}
echo "== PR-status reads (gh pr view) made by the merge poll this cycle: $n"
if grep -qF 'rejected unauthenticated state checks' "$dir/watch.out" "$dir/watch.err"; then echo "watcher reported: rejected unauthenticated state checks"; fi
if [ "$n" -gt 0 ]; then echo "RESULT: PR merge poll RAN"; else echo "RESULT: PR merge poll DID NOT RUN"; fi
rm -rf "$H" "$TMP_ROOT"
