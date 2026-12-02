#!/usr/bin/env bash
# Drives the real bin/fm-spawn.sh batch path (id=repo pairs) with --canvas-group
# in a disposable home; tmux/treehouse are faked, nodeterm is a recording shim.
set -u
ROOT=$1
cd "$ROOT"
. tests/lib.sh
unset NODETERM_NODE_ID NODETERM_HOOK_ENDPOINT NODETERM_HOOK_SOCK NODETERM_HOOK_PORT NODETERM_HOOK_TOKEN NODETERM_CANVAS_CONTROL NODETERM_AGENT_ID
T=$(mktemp -d "${TMPDIR:-/tmp}/fm-batch.XXXXXX"); T=$(cd -P "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
H=$T/home; mkdir -p $H/state $H/data $H/projects $H/config $H/user-home
printf 'claude\n' > $H/config/crew-harness; printf '%s\n' $$ > $H/state/.lock; touch $H/state/.last-watcher-beat
: > $H/config/nodeterm-canvas
STUB=$T/stub; mkdir -p $STUB; : > $STUB/nodes
sed -n '/^  cat > "\$dir\/nodeterm.sh" <<.SH.$/,/^SH$/p' tests/fm-nodeterm-canvas.test.sh | sed '1d;$d' > $STUB/nodeterm.sh; chmod +x $STUB/nodeterm.sh
FB=$T/fakebin; mkdir -p $FB
cat > $FB/tmux <<'SH'
#!/usr/bin/env bash
wf="$(dirname "$0")/.windows"; touch "$wf"
case "$*" in
  *"#{pane_current_path}"*) for a in "$@"; do t=$a; done; n=${t##*:fm-}; n=${n%%.*}; [ -d "$FM_WT_ROOT/$n" ] && printf '%s\n' "$FM_WT_ROOT/$n" || printf '%s\n' "$FM_WT_ROOT/$(tail -n1 "$wf" | sed 's/^fm-//')"; exit 0 ;;
  *"#{socket_path}"*) printf '/fake/tmux/socket\n'; exit 0 ;;
esac
case "${1:-}" in
  display-message) printf 'firstmate\n' ;;
  list-windows) cat "$wf" ;;
  new-window) p=; for a in "$@"; do [ "$p" = -n ] && echo "$a" >> "$wf"; p=$a; done ;;
esac
exit 0
SH
chmod +x $FB/tmux; fm_fake_exit0 $FB treehouse no-mistakes
P=$T/sample; fm_git_init_commit $P; fm_git_add_origin $P $P.origin.git
for t in jira-101 jira-102 jira-103 skill-a1 skill-b2; do
  git -C $P worktree add --quiet -b fm/$t $T/wt/$t
  mkdir -p $H/data/$t; printf '# Task\n## Captain'"'"'s intent\nCanvas batch %s.\n\n## Firstmate spec\nNothing.\n' $t > $H/data/$t/brief.md
done
run() { env -u FM_TRACE_CONTEXT FM_ROOT_OVERRIDE='' FM_HOME=$H HOME=$H/user-home CLAUDE_CONFIG_DIR='' \
  FM_STATE_OVERRIDE=$H/state FM_DATA_OVERRIDE=$H/data FM_PROJECTS_OVERRIDE=$H/projects FM_CONFIG_OVERRIDE=$H/config \
  FM_SPAWN_NO_GUARD=1 FM_WT_ROOT=$T/wt TMUX="fake,1,0" FM_NODETERM_SHIM=$STUB/nodeterm.sh PATH="$FB:$PATH" "$@"; }
echo "### Batch 1: three Jira workers, one fm-spawn.sh call, --canvas-group 'Jira sprint 42'"
echo "\$ fm-spawn.sh jira-101=sample jira-102=sample jira-103=sample --mode local-only --yolo off --canvas-group 'Jira sprint 42'"
run bin/fm-spawn.sh jira-101=$P jira-102=$P jira-103=$P --mode local-only --yolo off --canvas-group "Jira sprint 42" 2>&1; echo "exit=$?"
echo; echo "### Batch 2: two skill/plugin workers, --canvas-group 'Plugin skills'"
run bin/fm-spawn.sh skill-a1=$P skill-b2=$P --mode local-only --yolo off --canvas-group "Plugin skills" 2>&1; echo "exit=$?"
echo; echo "### Recorded canvas_group= / canvas_node= per task (state/<id>.meta)"
for t in jira-101 jira-102 jira-103 skill-a1 skill-b2; do printf '%-9s %s | %s\n' $t "$(grep '^canvas_group=' $H/state/$t.meta)" "$(grep '^canvas_node=' $H/state/$t.meta)"; done
echo; echo "### state/.nodeterm-canvas-groups (frame<TAB>label)"; cat -t $H/state/.nodeterm-canvas-groups
echo; echo "### state/.nodeterm-canvas-group (home-wide default frame)"; cat $H/state/.nodeterm-canvas-group 2>&1 || true
echo; echo "### nodeterm calls issued (group/move only)"; grep -E '^(group|move) ' $STUB/calls
echo; echo "### Adversarial: bad labels and secondmate refused"
run bin/fm-spawn.sh x1=$P x2=$P --mode local-only --yolo off --canvas-group $'two\nlines' 2>&1; echo "exit=$?"
run bin/fm-spawn.sh x1=$P x2=$P --mode local-only --yolo off --canvas-group '   ' 2>&1; echo "exit=$?"
run bin/fm-spawn.sh x1=$P x2=$P --mode local-only --yolo off --canvas-group "$(printf 'a%.0s' $(seq 81))" 2>&1; echo "exit=$?"
run bin/fm-spawn.sh mate-z --secondmate --canvas-group jira 2>&1; echo "exit=$?"
ls $H/state/x1.meta $H/state/x2.meta 2>&1
echo; echo "### Adversarial: relaunch cannot override the recorded group"
run bin/fm-spawn.sh jira-101 $P --relaunch --canvas-group other 2>&1; echo "exit=$?"
