#!/usr/bin/env bash
# Disposable live lab: real fm-spawn secondmate in a private tmux server, a
# stand-in "codex" agent that stays alive but never acts on steers (the stall),
# real fm-send steer, real fm-watch inbox_steer_check polls, real fm-control relaunch.
set -u
SRC=$1; EVID=$2
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX"); LAB=$(cd "$LAB" && pwd -P)
echo "# lab=$LAB"
"$SRC/bin/fm-lab-home.sh" create "$LAB/home" >/dev/null || exit 1
H="$LAB/home"
git -C "$H" init -q -b main
git -C "$H" fetch -q "$SRC" HEAD && git -C "$H" checkout -q -f -B main FETCH_HEAD || exit 1
TD=$("$SRC/bin/fm-lab-home.sh" tmux-dir "$H") || exit 1
SOCK="$TD/tmux-$(id -u)/default"
mkdir -p "$LAB/user" "$LAB/fakebin"; mkdir -p -m 700 "$TD/tmux-$(id -u)"
# stand-in codex: argv0 "codex", logs each start + each line typed into it, never acks
cat > "$LAB/fakebin/codex" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in --version|-V) echo "codex-cli 0.99.0"; exit 0;; esac
echo "start pid=$$ $(date +%s)" >> "$FM_LAB_AGENT_LOG"
stty -echo 2>/dev/null
clear; printf 'stand-in codex (stalled: reads steers, never acts)\n\n› '
exec -a codex perl -e '$|=1; while(<STDIN>){open(my $f,">>",$ENV{FM_LAB_AGENT_LOG});print $f "typed: $_";close $f; exit 0 if m{^/(quit|exit)}; print "\r\n› "}'
SH
chmod +x "$LAB/fakebin/codex"
printf 'tmux\n' > "$H/config/backend"
printf 'codex\n' > "$H/config/secondmate-harness"
export HOME="$LAB/user" TMUX_TMPDIR="$TD" FM_LAB_AGENT_LOG="$LAB/agent.log"
unset TMUX NO_MISTAKES_GATE FM_GATE_REFUSE_BYPASS FM_ROOT_OVERRIDE FM_STATE_OVERRIDE FM_DATA_OVERRIDE FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE
export PATH="$LAB/fakebin:$PATH"
cleanup() { [ -S "$SOCK" ] && tmux -S "$SOCK" kill-server 2>/dev/null; "$SRC/bin/fm-lab-home.sh" teardown "$H" >/dev/null 2>&1; chmod -R u+w "$LAB" 2>/dev/null; rm -rf "$LAB" /tmp/fm-labmate1 /tmp/fm-labmate1+*; }
trap cleanup EXIT
tmux -S "$SOCK" -f /dev/null new-session -d -s firstmate -x 200 -y 50 -c "$H" "exec sleep 3000" || exit 1
ID=labmate1
(cd "$H" && FM_HOME="$H" FM_SECONDMATE_CHARTER='Lab PR-watcher mate for stall validation.' FM_SECONDMATE_SCOPE='lab stall validation' \
  "$H/bin/fm-home-seed.sh" "$ID" "$LAB/mate" --no-projects) > "$EVID/seed.log" 2>&1 || { echo "seed failed"; tail -20 "$EVID/seed.log"; exit 1; }
(cd "$H" && FM_HOME="$H" TMUX="$SOCK,1,0" "$H/bin/fm-spawn.sh" "$ID" --secondmate) > "$EVID/spawn.log" 2>&1 || { echo "spawn failed"; tail -30 "$EVID/spawn.log"; exit 1; }
echo "# spawned:"; cat "$H/state/$ID.meta"
sleep 3
W=$(sed -n 's/^window=//p' "$H/state/$ID.meta")
pid1=$(tmux -S "$SOCK" display-message -p -t "$W" '#{pane_pid}')
echo "# agent state before: $(cd "$H" && FM_HOME="$H" TMUX="$SOCK,1,0" bash -c '. bin/fm-backend.sh; fm_backend_agent_state tmux "$1"' _ "$W")  pane_pid=$pid1"
# The steer, through the real fm-send (durable inbox record + doorbell)
[ -n "${SKIP_SEND:-}" ] || (cd "$H" && FM_HOME="$H" TMUX="$SOCK,1,0" "$H/bin/fm-send.sh" "$ID" "review the re-requested PR #42 now") > "$EVID/send.log" 2>&1; echo "# fm-send rc=$?"; cat "$EVID/send.log"
ls "$H/state/$ID.inbox/"
poll() { (cd "$H" && env FM_HOME="$H" TMUX="$SOCK,1,0" FM_TASK_INBOX_GRACE_SECS=2 FM_TASK_INBOX_RING_MAX=2 FM_SECONDMATE_INBOX_STALL_SECS=6 "$@" \
  bash -c '. bin/fm-watch.sh && inbox_steer_check "$1" "$2"' _ "$W" "$ID") 2>&1; }
for i in $(seq 1 14); do
  sleep 2.5
  out=$(poll); echo "poll $i: rc=$? $(cat "$H/state/$ID.inbox/.ring-state" 2>/dev/null | tr '\t' ' ') stall=[$(tr '\t' ' ' < "$H/state/$ID.inbox/.stall-watch" 2>/dev/null)] out=[$out]"
  [ -s "$H/state/.secondmate-relaunch-$ID" ] && grep -q relaunched "$H/state/.secondmate-relaunch-$ID" && break
done
pid2=$(tmux -S "$SOCK" display-message -p -t "$W" '#{pane_pid}')
echo "# pane_pid after: $pid2 (before $pid1)"
echo "# ledger:"; cat "$H/state/.secondmate-relaunch-$ID" 2>/dev/null
echo "# wake queue:"; cat "$H/state/.wake-queue" 2>/dev/null
echo "# inbox after relaunch:"; ls -a "$H/state/$ID.inbox/"; cat "$H/state/$ID.inbox/.ring-state" 2>/dev/null
# Redelivery: polls after the relaunch ring the record into the replacement
for i in 1 2 3; do sleep 2.5; out=$(poll); echo "post poll $i: out=[$out]"; done
echo "# agent log (starts and typed lines):"; cat "$LAB/agent.log"
echo "# replacement pane:"; tmux -S "$SOCK" capture-pane -p -t "$W" | grep -v '^$' | tail -15
echo "# record still unhandled (owed to replacement):"; ls "$H/state/$ID.inbox/"
