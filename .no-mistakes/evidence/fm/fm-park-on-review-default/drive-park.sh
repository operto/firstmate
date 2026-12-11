#!/usr/bin/env bash
# Drives the real bin/fm-park.sh (park + tick) in disposable homes; gh, tmux,
# no-mistakes and lifecycle owners are disposable stubs. PARK may be overridden
# to run the base revision for a before/after comparison.
. "$(dirname "$0")/park-lib.sh"
[ -z "${PARK_OVERRIDE:-}" ] || PARK=$PARK_OVERRIDE
echo "### fm-park.sh under test: $PARK"
show() { echo "--- $1"; echo "\$ fm-park.sh $2"; local rc=0 out; out=$(run_park "$3" $2 2>&1) || rc=$?; echo "$out"; echo "exit=$rc"; }
lane_state() { echo "agent stop calls: $(cat "$1/control.log" 2>/dev/null | paste -sd';' - || true)"; echo "review-park record: $([ -e "$1/state/lane.review-park" ] && echo PRESENT || echo absent)"; }

echo; echo "=== S1 incident: no-mistakes run in review fix round (paused, idle worker, green PR), default home, no config flags"
w=$(make_world drv-incident "$GH_URL"); gh_fixture "$w/gh.1.json"
printf 'state: paused · source: status-log · waiting on the pipeline\n' > "$w/crew-state"
printf 'paused [at=1]: waiting on the review fix round\n' > "$w/state/lane.status"
nm_status "$w" running "intent,completed
rebase,completed
review,fixing
test,pending
push,pending
pr,pending
ci,pending"
echo "config dir: [$(ls "$w/config")]"; cat "$w/nm.status"
show "explicit park" "park lane" "$w"; lane_state "$w"
show "default watcher tick" "tick" "$w"; sleep 2; show "follow-up tick" "tick" "$w"; lane_state "$w"

echo; echo "=== S2 run status fixing while ci row still says running"
w=$(make_world drv-cifix "$GH_URL"); gh_fixture "$w/gh.1.json"
nm_status "$w" fixing "intent,completed
review,completed
push,completed
pr,completed
ci,running"
show "explicit park" "park lane" "$w"; lane_state "$w"

echo; echo "=== S3 run only monitoring the PR (ci running, all earlier steps done), default home -> tick parks"
w=$(make_world drv-monitor "$GH_URL"); gh_fixture "$w/gh.1.json"
nm_status "$w" running "intent,completed
review,completed
push,completed
pr,completed
ci,running"
show "default watcher tick" "tick" "$w"; wait_report "$w" drv-monitor; show "reporting tick" "tick" "$w"; lane_state "$w"

echo; echo "=== S4 another branch's active run answered from this worktree -> parks"
w=$(make_world drv-other "$GH_URL"); gh_fixture "$w/gh.1.json"
nm_status "$w" running "intent,completed
review,fixing
ci,pending"
sed -i.bak 's/^  branch: fm\/lane$/  branch: fm\/other/' "$w/nm.status"; rm -f "$w/nm.status.bak"
show "explicit park" "park lane" "$w"; lane_state "$w"

echo; echo "=== S5 opt-out: config/park-on-review-off -> tick does nothing"
w=$(make_world drv-off "$GH_URL"); gh_fixture "$w/gh.1.json"; : > "$w/config/park-on-review-off"
echo "config dir: [$(ls "$w/config")]"
show "default watcher tick" "tick" "$w"; sleep 2; show "follow-up tick" "tick" "$w"; lane_state "$w"
