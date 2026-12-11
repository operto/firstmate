#!/usr/bin/env bash
# Base revision (d9e4a3e0) of bin/fm-park.sh on the incident and default-home cases.
. "$(dirname "$0")/park-lib.sh"
PARK=$PARK_OVERRIDE
echo "### fm-park.sh under test: base d9e4a3e0"
echo "=== B1 incident lane (review,fixing), explicit park"
w=$(make_world base-incident "$GH_URL"); gh_fixture "$w/gh.1.json"
printf 'paused [at=1]: waiting on the review fix round\n' > "$w/state/lane.status"
nm_status "$w" running "intent,completed
review,fixing
ci,pending"
rc=0; out=$(run_park "$w" park lane 2>&1) || rc=$?; echo "$out"; echo "exit=$rc"; echo "stop calls: $(cat "$w/control.log" 2>/dev/null)"
echo "=== B2 default home (no config flags), clean idle lane, tick"
w=$(make_world base-default "$GH_URL"); gh_fixture "$w/gh.1.json"
out=$(run_park "$w" tick 2>&1); sleep 3; out2=$(run_park "$w" tick 2>&1); echo "tick1=[$out] tick2=[$out2]"; echo "stop calls: [$(cat "$w/control.log" 2>/dev/null)]"
