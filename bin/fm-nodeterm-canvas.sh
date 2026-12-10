#!/usr/bin/env bash
# fm-nodeterm-canvas.sh - opt-in nodeterm canvas views of spawned workers.
#
# docs/configuration.md "Canvas worker views" owns the public contract (the
# setting, what appears on the canvas, and limits). This header owns the
# mechanics.
#
# This is a visibility layer, not a runtime backend: the worker keeps running
# on its real backend, and supervision, monitoring, steering, and cleanup keep
# using that backend unchanged. Every failure here is best-effort: it prints
# one "note: nodeterm canvas: ..." line on stderr and exits 0, so a producer's
# own outcome never changes.
#
# Producers:
#   bin/fm-spawn.sh     open <task>, after a fresh ship or scout launch has
#                       committed, guarded by one file test on
#                       config/nodeterm-canvas
#   bin/fm-teardown.sh  close <task>, guarded by the task record carrying
#                       canvas_node=
#
# Usage:
#   fm-nodeterm-canvas.sh open <task>
#   fm-nodeterm-canvas.sh close <task>
#   fm-nodeterm-canvas.sh view <tmux-socket> <window-target> <viewer-session>
#   fm-nodeterm-canvas.sh check-group <label>
#
# open (tmux tasks only) asks the nodeterm shim to open one terminal node in
# the task's worktree whose command is this script's `view` verb, records the
# returned node id as canvas_node=<id> in state/<task>.meta under the task's
# meta lock, renames the node to the task id, and then groups it.
#
# A task whose record carries canvas_group=<label> (bin/fm-spawn.sh
# --canvas-group) belongs to that label's batch frame:
#   - when state/.nodeterm-canvas-groups records a frame for <label> that the
#     canvas still lists, the node is moved into that frame;
#   - otherwise the node, together with this home's other recorded nodes the
#     canvas still lists whose task carries the same label, is wrapped in a new
#     frame labeled <label>, even when the new node is the only one, and the
#     frame id is recorded against <label> for reuse by later spawns.
# A task with no canvas_group= belongs to the home-wide default frame:
#   - when state/.nodeterm-canvas-group names a frame the canvas still lists,
#     the node is moved into that frame;
#   - otherwise, when any other unlabeled task record of this home carries a
#     canvas_node= the canvas still lists, those nodes and the new one are
#     wrapped in a new frame labeled "Firstmate workers (<home name>)", whose id
#     is recorded in state/.nodeterm-canvas-group for reuse by later spawns;
#   - otherwise the single node stays loose.
# Labeled nodes are never gathered into the default frame, and a node is never
# gathered into another label's frame.
# state/.nodeterm-canvas-groups holds one "<frame-id><TAB><label>" line per
# label; recording a frame drops the label's previous line and every line whose
# frame the canvas no longer lists.
# After a move or a new frame, the frame is arranged. Grouping runs under the
# home lock state/.nodeterm-canvas.lock so two concurrent spawns cannot both
# create a frame. It never moves, groups, or closes a node this home did not
# record.
#
# check-group exits 0 when <label> is a usable canvas group label and 1, with
# one error line, when it is not: a label must be 1-80 characters, contain a
# non-space character, and contain no control character such as a newline or
# tab. bin/fm-spawn.sh calls it to validate --canvas-group; it never contacts
# nodeterm.
#
# Each open-terminal and group call carries a fresh --request-id. A call that
# outlives its 10-second bound may still take effect in the app, so its note
# says the node may still appear and names that id; nothing retries or adopts
# it.
#
# close reads canvas_node= from the task record and asks the shim, in a
# detached background process, to close exactly that node, because the desktop
# app asks the user to confirm and teardown must not wait on that dialog.
# Around that close the same background process reads the node's frame
# (`list --geometry on` rows end in "in <frame>"); once the close is done, it
# removes that frame with `ungroup --group <frame>` only when this home
# recorded the frame (state/.nodeterm-canvas-group or -groups) and a fresh list
# shows no node left inside it, under the grouping lock, and drops the frame's
# record. Any failure along the way is silent and leaves the frame in place.
#
# view runs inside the canvas node. It builds a private tmux session that
# links only the task's window, then attaches to it read/write with
# destroy-unattached set, so closing the node removes the viewer session and
# killing the task window ends the view instead of exposing another window.
#
# Setting: config/nodeterm-canvas. Present opts the home in. Absent, producers
# never run this script.
#
# Environment: FM_HOME, FM_STATE_OVERRIDE, and FM_CONFIG_OVERRIDE resolve the
# home exactly as the other bin/ scripts do. FM_NODETERM_SHIM names the shim
# (default: nodeterm's canvas-control/nodeterm.sh under the macOS application
# support directory, then ~/.config/node-terminal). Each shim call is bounded
# to 10 seconds; the background close, which waits on the user's confirmation,
# to 300 seconds.
#
# Exit status: 0 on success, when off, and on every best-effort failure; 2 on a
# usage error. view exits non-zero when it cannot build the viewer session, and
# check-group exits 1 on an unusable label.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

CANVAS_CONFIG="$CONFIG/nodeterm-canvas"
CANVAS_GROUP_FILE="$STATE/.nodeterm-canvas-group"
CANVAS_GROUPS_FILE="$STATE/.nodeterm-canvas-groups"
CANVAS_LABEL_MAX=80
CANVAS_LOCK="$STATE/.nodeterm-canvas.lock"
CALL_TIMEOUT=10
CLOSE_TIMEOUT=300

# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"

usage() {
  echo "usage: fm-nodeterm-canvas.sh open <task> | close <task> | view <tmux-socket> <window-target> <viewer-session> | check-group <label>" >&2
  exit 2
}

note() {
  printf 'note: nodeterm canvas: %s\n' "$*" >&2
}

canvas_enabled() {
  [ -e "$CANVAS_CONFIG" ]
}

valid_task() {
  case "$1" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
}

valid_node_id() {
  case "$1" in ''|*[!A-Za-z0-9._:-]*) return 1 ;; esac
}

valid_group_label() {
  case "$1" in *[[:cntrl:]]*) return 1 ;; esac
  case "$1" in *[![:space:]]*) ;; *) return 1 ;; esac
  [ "${#1}" -le "$CANVAS_LABEL_MAX" ]
}

meta_value() {  # <meta> <key>: the last value recorded for <key>
  awk -v k="$2=" 'index($0, k) == 1 { v = substr($0, length(k) + 1) } END { if (v != "") print v }' "$1" 2>/dev/null
}

resolve_shim() {
  local candidate
  if [ -n "${FM_NODETERM_SHIM:-}" ]; then
    [ -r "$FM_NODETERM_SHIM" ] || return 1
    printf '%s\n' "$FM_NODETERM_SHIM"
    return 0
  fi
  for candidate in \
    "$HOME/Library/Application Support/node-terminal/canvas-control/nodeterm.sh" \
    "$HOME/.config/node-terminal/canvas-control/nodeterm.sh"; do
    [ -r "$candidate" ] || continue
    printf '%s\n' "$candidate"
    return 0
  done
  return 1
}

# shim <verb> [args...]: one bounded shim call. Its reply is left in SHIM_OUT
# and its stderr, flattened to one line, in SHIM_ERR for the note; it runs in
# this shell so both survive the call.
SHIM=
SHIM_OUT=
SHIM_ERR=
shim() {
  local err rc
  SHIM_OUT=
  SHIM_ERR=
  err=$(mktemp "${TMPDIR:-/tmp}/fm-nodeterm-canvas.XXXXXX") || return 1
  SHIM_OUT=$(fm_run_timed "$CALL_TIMEOUT" sh "$SHIM" "$@" 2>"$err" </dev/null)
  rc=$?
  SHIM_ERR=$(tr '\n' ' ' < "$err" 2>/dev/null | sed 's/  */ /g; s/ $//')
  rm -f "$err"
  if fm_timed_out "$rc"; then
    SHIM_ERR="no reply within ${CALL_TIMEOUT}s"
  fi
  return "$rc"
}

shim_note() {  # <what>
  if [ -n "$SHIM_ERR" ]; then
    note "$1: $SHIM_ERR"
  else
    note "$1"
  fi
}

# request_id <verb> <task>: a fresh id for one open-terminal or group call, so
# a call that outlives its bound can still be traced on the canvas.
request_id() {
  local rid
  rid="fm-$1-${2:0:32}-$(date +%s)-$$"
  printf '%s\n' "${rid:0:64}"
}

# shim_fail_note <rc> <request-id> <what-may-appear> <failure-note>
shim_fail_note() {
  if fm_timed_out "$1"; then
    note "no reply within ${CALL_TIMEOUT}s; $3 may still appear on the canvas (request id $2)"
  else
    shim_note "$4"
  fi
}

# list_parents <list-output>: "<id> <frame>" for every row `list --geometry on`
# shows inside a frame.
list_parents() {
  printf '%s\n' "$1" | awk '
    match($0, / @ [^ ]+ [^ ]+ in [A-Za-z0-9._:-]+( collapsed)?$/) {
      s = substr($0, RSTART, RLENGTH)
      sub(/^ @ [^ ]+ [^ ]+ in /, "", s)
      sub(/ collapsed$/, "", s)
      print $1, s
    }'
}

# own_frame <frame>: whether this home recorded <frame> as one it created.
own_frame() {
  local default=''
  [ ! -r "$CANVAS_GROUP_FILE" ] || read -r default < "$CANVAS_GROUP_FILE" || true
  [ "$default" = "$1" ] && return 0
  [ -r "$CANVAS_GROUPS_FILE" ] || return 1
  awk -F '\t' -v f="$1" '$1 == f { found = 1 } END { exit !found }' "$CANVAS_GROUPS_FILE"
}

forget_frame() {  # <frame>: drop every record of the removed frame
  local default='' tmp="$CANVAS_GROUPS_FILE.tmp.$$"
  [ ! -r "$CANVAS_GROUP_FILE" ] || read -r default < "$CANVAS_GROUP_FILE" || true
  [ "$default" != "$1" ] || rm -f "$CANVAS_GROUP_FILE"
  [ -r "$CANVAS_GROUPS_FILE" ] || return 0
  if awk -F '\t' -v f="$1" '$1 != f' "$CANVAS_GROUPS_FILE" > "$tmp"; then
    mv -f "$tmp" "$CANVAS_GROUPS_FILE" || rm -f "$tmp"
  else
    rm -f "$tmp"
  fi
}

# remove_frame_if_empty <frame>: ungroup a frame this home created once no node
# is left inside it. Called with SHIM set, from the background close.
remove_frame_if_empty() {
  local frame=$1
  own_frame "$frame" || return 0
  # shellcheck source=bin/fm-wake-lib.sh
  declare -F fm_lock_acquire_wait_max >/dev/null || . "$SCRIPT_DIR/fm-wake-lib.sh" || return 0
  fm_lock_acquire_wait_max "$CANVAS_LOCK" "$CALL_TIMEOUT" || return 0
  if shim list --geometry on \
    && printf '%s\n' "$SHIM_OUT" | awk 'NF { print $1 }' | grep -Fqx -- "$frame" \
    && ! list_parents "$SHIM_OUT" | awk '{ print $2 }' | grep -Fqx -- "$frame" \
    && shim ungroup --group "$frame"; then
    forget_frame "$frame"
  fi
  fm_lock_release "$CANVAS_LOCK"
}

squote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}


meta_record_node() {  # <meta> <node-id>
  local meta=$1 node=$2 lock
  # shellcheck source=bin/fm-wake-lib.sh
  declare -F fm_meta_lock_path >/dev/null || . "$SCRIPT_DIR/fm-wake-lib.sh" || return 1
  lock=$(fm_meta_lock_path "$meta") || return 1
  fm_lock_acquire_wait_max "$lock" "$CALL_TIMEOUT" || return 1
  if [ -f "$meta" ]; then
    printf 'canvas_node=%s\n' "$node" >> "$meta"
  fi
  fm_lock_release "$lock"
}

home_label() {
  local root name
  root=$(cd "$FM_HOME" 2>/dev/null && pwd -P) || root=$FM_HOME
  name=${root##*/}
  printf 'Firstmate workers (%s)\n' "${name:-firstmate}"
}

# labeled_frame <label>: the frame recorded for <label>, if any.
labeled_frame() {
  [ -r "$CANVAS_GROUPS_FILE" ] || return 0
  FM_CANVAS_LABEL=$1 awk -F '\t' '$2 == ENVIRON["FM_CANVAS_LABEL"] { f = $1 } END { if (f != "") print f }' "$CANVAS_GROUPS_FILE" 2>/dev/null
}

# record_labeled_frame <label> <frame> <live>: record <frame> for <label>,
# dropping its previous line and every line whose frame <live> no longer lists.
record_labeled_frame() {
  local label=$1 frame=$2 live=$3 tmp
  tmp="$CANVAS_GROUPS_FILE.tmp.$$"
  if ! {
    if [ -r "$CANVAS_GROUPS_FILE" ]; then
      FM_CANVAS_LABEL=$label FM_CANVAS_LIVE=$live awk -F '\t' '
        BEGIN { n = split(ENVIRON["FM_CANVAS_LIVE"], ids, "\n"); for (i = 1; i <= n; i++) live[ids[i]] = 1 }
        $2 != ENVIRON["FM_CANVAS_LABEL"] && ($1 in live)
      ' "$CANVAS_GROUPS_FILE"
    fi
    printf '%s\t%s\n' "$frame" "$label"
  } > "$tmp" || ! mv -f "$tmp" "$CANVAS_GROUPS_FILE"; then
    rm -f "$tmp"
    note "could not record frame $frame for canvas group $label"
  fi
}

# live_peers <task> <node> <label> <live>: "id,id," of this home's other
# recorded nodes that <live> lists and whose task carries canvas group <label>
# (empty <label>: no canvas group).
live_peers() {
  local task=$1 node=$2 label=$3 live=$4 meta other peers=''
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] || continue
    [ "$meta" != "$STATE/$task.meta" ] || continue
    [ "$(meta_value "$meta" canvas_group)" = "$label" ] || continue
    other=$(meta_value "$meta" canvas_node)
    if [ -z "$other" ] || [ "$other" = "$node" ] || ! valid_node_id "$other"; then
      continue
    fi
    printf '%s\n' "$live" | grep -Fqx -- "$other" || continue
    peers="$peers$other,"
  done
  printf '%s' "$peers"
}

# group_new_node <task> <node> <label>: move the node into its frame - the
# <label> batch frame, or this home's default frame when <label> is empty - or
# create that frame from the node and its live peers.
group_new_node() {
  local task=$1 node=$2 label=$3 live frame='' peers frame_label rid rc
  shim list || { shim_note "could not list canvas nodes; $node left ungrouped"; return 0; }
  live=$(printf '%s\n' "$SHIM_OUT" | awk 'NF { print $1 }')
  if [ -n "$label" ]; then
    frame=$(labeled_frame "$label")
  else
    [ ! -r "$CANVAS_GROUP_FILE" ] || read -r frame < "$CANVAS_GROUP_FILE" || true
  fi
  if [ -n "$frame" ] && valid_node_id "$frame" && printf '%s\n' "$live" | grep -Fqx -- "$frame"; then
    if ! shim move --nodes "$node" --group "$frame"; then
      shim_note "could not move $node into frame $frame"
      return 0
    fi
  else
    peers=$(live_peers "$task" "$node" "$label" "$live")
    if [ -n "$label" ]; then
      frame_label=$label
    elif [ -n "$peers" ]; then
      frame_label=$(home_label)
    else
      rm -f "$CANVAS_GROUP_FILE"
      return 0
    fi
    rid=$(request_id group "$task")
    shim group --nodes "$peers$node" --label "$frame_label" --request-id "$rid"
    rc=$?
    if [ "$rc" -ne 0 ]; then
      shim_fail_note "$rc" "$rid" "a frame grouping $peers$node" "could not group $peers$node"
      return 0
    fi
    frame=$(printf '%s\n' "$SHIM_OUT" | sed -n 's/^grouped [0-9][0-9]* node(s) into \([A-Za-z0-9._:-]*\).*/\1/p' | head -n 1)
    if [ -z "$frame" ]; then
      note "group reply named no frame: $(printf '%s' "$SHIM_OUT" | head -n 1)"
      return 0
    fi
    if [ -n "$label" ]; then
      record_labeled_frame "$label" "$frame" "$live"
    else
      printf '%s\n' "$frame" > "$CANVAS_GROUP_FILE"
    fi
  fi
  shim arrange --group "$frame" || shim_note "could not arrange frame $frame"
  return 0
}

cmd_open() {
  local task=$1 meta kind backend window wt socket viewer cmd node rc rid label
  valid_task "$task" || usage
  canvas_enabled || return 0
  meta="$STATE/$task.meta"
  [ -f "$meta" ] || { note "no task record for $task"; return 0; }
  kind=$(meta_value "$meta" kind)
  case "$kind" in
    ship|scout) ;;
    *) return 0 ;;
  esac
  backend=$(meta_value "$meta" backend)
  [ -n "$backend" ] || backend=tmux
  if [ "$backend" != tmux ]; then
    note "no canvas view for the $backend backend; $task runs unchanged"
    return 0
  fi
  if [ -n "$(meta_value "$meta" canvas_node)" ]; then
    return 0
  fi
  window=$(meta_value "$meta" window)
  wt=$(meta_value "$meta" worktree)
  label=$(meta_value "$meta" canvas_group)
  [ -n "$window" ] || { note "task $task records no window"; return 0; }
  if ! SHIM=$(resolve_shim); then
    note "nodeterm shim not found; $task runs without a canvas view"
    return 0
  fi
  socket=$(fm_run_timed "$CALL_TIMEOUT" tmux display-message -p -t "$window" '#{socket_path}' 2>/dev/null </dev/null) || socket=
  if [ -z "$socket" ]; then
    note "could not resolve the tmux socket for $window; $task runs without a canvas view"
    return 0
  fi
  viewer="fm-canvas-$(printf '%s' "$task" | tr '.:' '__')"
  cmd="$(squote "$SCRIPT_DIR/fm-nodeterm-canvas.sh") view $(squote "$socket") $(squote "$window") $(squote "$viewer")"
  rid=$(request_id open "$task")
  if [ -n "$wt" ] && [ -d "$wt" ]; then
    shim open-terminal --cwd "$wt" "--cmd=$cmd" --request-id "$rid"
  else
    shim open-terminal "--cmd=$cmd" --request-id "$rid"
  fi
  rc=$?
  if [ "$rc" -ne 0 ]; then
    shim_fail_note "$rc" "$rid" "a view for $task" "could not open a canvas view for $task"
    return 0
  fi
  node=$(printf '%s\n' "$SHIM_OUT" | sed -n 's/^opened 1 terminal(s): \([A-Za-z0-9._:-]*\).*/\1/p' | head -n 1)
  if [ -z "$node" ]; then
    note "open reply named no node for $task: $(printf '%s' "$SHIM_OUT" | head -n 1)"
    return 0
  fi
  if ! meta_record_node "$meta" "$node"; then
    note "opened $node for $task but could not record it; close it on the canvas when $task is cleaned up"
  fi
  shim rename --node "$node" --title "$task" || shim_note "could not title $node"
  if [ -n "$label" ] && ! valid_group_label "$label"; then
    note "ignoring malformed canvas group label for $task; $node left ungrouped"
    return 0
  fi
  # shellcheck source=bin/fm-wake-lib.sh
  declare -F fm_lock_acquire_wait_max >/dev/null || . "$SCRIPT_DIR/fm-wake-lib.sh" || return 0
  if ! fm_lock_acquire_wait_max "$CANVAS_LOCK" "$CALL_TIMEOUT"; then
    note "canvas grouping is busy; $node left ungrouped"
    return 0
  fi
  group_new_node "$task" "$node" "$label"
  fm_lock_release "$CANVAS_LOCK"
  return 0
}

cmd_close() {
  local task=$1 meta node
  valid_task "$task" || usage
  meta="$STATE/$task.meta"
  [ -f "$meta" ] || return 0
  node=$(meta_value "$meta" canvas_node)
  [ -n "$node" ] || return 0
  valid_node_id "$node" || { note "ignoring malformed canvas node id for $task"; return 0; }
  if ! SHIM=$(resolve_shim); then
    note "nodeterm shim not found; close canvas node $node for $task by hand"
    return 0
  fi
  (
    trap '' HUP
    frame=
    if shim list --geometry on; then
      frame=$(list_parents "$SHIM_OUT" | awk -v n="$node" '$1 == n { print $2 }' | head -n 1)
    fi
    fm_run_timed "$CLOSE_TIMEOUT" sh "$SHIM" close --node "$node" >/dev/null 2>&1 </dev/null
    if [ -n "$frame" ] && valid_node_id "$frame"; then
      remove_frame_if_empty "$frame"
    fi
  ) </dev/null >/dev/null 2>&1 &
  note "asked nodeterm to close canvas node $node for $task"
  return 0
}

cmd_view() {
  local socket=$1 window=$2 viewer=$3 placeholder
  unset TMUX TMUX_PANE
  if ! tmux -S "$socket" has-session -t "=$viewer" 2>/dev/null; then
    placeholder=$(tmux -S "$socket" new-session -d -P -F '#{window_id}' -s "$viewer") || {
      echo "nodeterm canvas: could not create viewer session $viewer" >&2
      exit 1
    }
    if ! tmux -S "$socket" link-window -d -s "$window" -t "=$viewer:"; then
      tmux -S "$socket" kill-session -t "=$viewer" 2>/dev/null || true
      echo "nodeterm canvas: task window $window is gone" >&2
      exit 1
    fi
    tmux -S "$socket" kill-window -t "$placeholder" 2>/dev/null || true
  fi
  # destroy-unattached is set only once a client is attached: set on a detached
  # session, tmux destroys that session at once.
  exec tmux -S "$socket" attach-session -t "=$viewer:" \; set-option -t "=$viewer:" destroy-unattached on
}

[ "$#" -ge 1 ] || usage
verb=$1
shift
case "$verb" in
  open) [ "$#" -eq 1 ] || usage; cmd_open "$1" ;;
  close) [ "$#" -eq 1 ] || usage; cmd_close "$1" ;;
  view) [ "$#" -eq 3 ] || usage; cmd_view "$1" "$2" "$3" ;;
  check-group)
    [ "$#" -eq 1 ] || usage
    valid_group_label "$1" || {
      echo "error: a canvas group label must be 1-$CANVAS_LABEL_MAX characters with a non-space character and no control characters" >&2
      exit 1
    }
    ;;
  *) usage ;;
esac
exit 0
