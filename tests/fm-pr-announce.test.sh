#!/usr/bin/env bash
# Behavioral tests for bin/fm-pr-announce.sh.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$ROOT/bin/fm-pr-announce.sh"
TMP_ROOT=$(fm_test_tmproot fm-pr-announce-tests)
FAKEBIN=$(fm_fakebin "$TMP_ROOT")
command -v jq >/dev/null 2>&1 \
  || fail "these tests run the script's own jq program over API-shaped JSON with the real jq, which was not found"

# The fake gh answers `gh pr view <url> --json ... --jq <program>` with the JSON
# shape GitHub returns for the PR number and runs the received --jq program
# with the real jq, so the field selection is what is under test. PR 404
# simulates an unreadable PR.
cat > "$FAKEBIN/gh" <<'SH'
#!/usr/bin/env bash
set -o pipefail
[ "${1:-}" = pr ] && [ "${2:-}" = view ] || { printf 'unexpected gh call: %s\n' "$*" >&2; exit 91; }
printf '%s\n' "$3" >> "$FM_TEST_GH_LOG"
prog=
prev=
for arg in "$@"; do
  [ "$prev" != --jq ] || prog=$arg
  prev=$arg
done
case "$3" in
  */pull/1) json='{"state":"OPEN","isDraft":false,"reviewDecision":"REVIEW_REQUIRED","title":"Add widget\tsupport"}' ;;
  */pull/2) json='{"state":"OPEN","isDraft":false,"reviewDecision":"APPROVED","title":"Approved one"}' ;;
  */pull/3) json='{"state":"MERGED","isDraft":false,"reviewDecision":"APPROVED","title":"Merged one"}' ;;
  */pull/4) json='{"state":"OPEN","isDraft":true,"reviewDecision":null,"title":"Draft one"}' ;;
  */pull/5) json='{"state":"OPEN","isDraft":false,"reviewDecision":null,"latestReviews":[{"state":"COMMENTED"}],"title":"No review rule"}' ;;
  */pull/7) json='{"state":"OPEN","isDraft":false,"reviewDecision":null,"latestReviews":[{"state":"APPROVED"},{"state":"COMMENTED"}],"title":"Approved without a rule"}' ;;
  */pull/8) json='{"state":"OPEN","isDraft":false,"reviewDecision":null,"latestReviews":[{"state":"APPROVED"},{"state":"CHANGES_REQUESTED"}],"title":"Approved and blocked"}' ;;
  */pull/6) json='{"state":"CLOSED","isDraft":false,"reviewDecision":"","title":"Closed one"}' ;;
  *) printf 'could not resolve to a PullRequest\n' >&2; exit 1 ;;
esac
printf '%s\n' "$json" | jq -r "$prog"
SH
chmod +x "$FAKEBIN/gh"

new_home() {  # <name> [config-body]
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state" "$home/config" "$home/data"
  if [ "$#" -ge 2 ]; then
    printf '%s' "$2" > "$home/config/pr-announce"
  fi
  printf '%s\n' "$home"
}

announce() {  # <home> <args...>
  local home=$1
  shift
  PATH="$FAKEBIN:$PATH" FM_HOME="$home" FM_ROOT_OVERRIDE='' FM_STATE_OVERRIDE='' \
    FM_CONFIG_OVERRIDE='' FM_DATA_OVERRIDE='' FM_TEST_GH_LOG="$home/gh.log" \
    "$SCRIPT" "$@"
}

U=https://github.com/o/r/pull

test_absent_config_refuses_and_writes_nothing() {
  local home out status=0
  home=$(new_home off)
  out=$(announce "$home" batch b1 t1 2>&1) || status=$?
  [ "$status" -eq 1 ] || fail "an unconfigured home must refuse batch registration (exit $status)"
  assert_contains "$out" 'config/pr-announce is absent' "the refusal must name the missing opt-in"
  assert_absent "$home/state/pr-announce" "an unconfigured home must gain no announcement records"
  status=0
  announce "$home" config >/dev/null 2>&1 || status=$?
  [ "$status" -eq 1 ] || fail "config must refuse in an unconfigured home"
  pass "an unconfigured home refuses every command and gains no records"
}

test_config_validates_and_prints_keys() {
  local home out status
  home=$(new_home cfg $'# review channel\nchannel=#review-requests\n\nchannel_id=C0123ABC\nexample=https://chat.example.com/archives/C0123ABC/p1\n')
  out=$(announce "$home" config) || fail "a valid config was refused"
  assert_equals "$out" $'channel=#review-requests\nchannel_id=C0123ABC\nexample=https://chat.example.com/archives/C0123ABC/p1' \
    "config must print the validated keys"
  local bad
  for bad in $'example=https://x.example/1\n' $'channel=#a\nchannel=#b\n' $'channel=#a\nwebhook=x\n' \
    $'channel=two words\n' $'channel=#a\nexample=http://x.example/1\n' $'just-a-word\n'; do
    printf '%s' "$bad" > "$home/config/pr-announce"
    status=0
    announce "$home" config >/dev/null 2>&1 || status=$?
    [ "$status" -eq 1 ] || fail "malformed config was accepted: $bad"
  done
  pass "config validates keys and values and prints them back"
}

test_batch_waits_until_every_member_finishes() {
  local home out
  home=$(new_home wait $'channel=#review-requests\n')
  announce "$home" batch b1 t1 t2 t3 || fail "batch registration was refused"
  announce "$home" ready b1 t1 "$U/1" || fail "ready was refused"
  out=$(announce "$home" status b1) || fail "status was refused"
  assert_equals "$out" $'batch: b1 waiting\nwaiting\tt2\nwaiting\tt3' \
    "a batch with unfinished members must list them and nothing to post"
  assert_absent "$home/gh.log" "a waiting batch must not read the forge"
  announce "$home" finish b1 t3 || fail "finish was refused"
  out=$(announce "$home" status b1) || fail "status was refused"
  assert_equals "$out" $'batch: b1 waiting\nwaiting\tt2' "only the unfinished member must remain listed"
  pass "a batch reports waiting members until every member has a result"
}

test_ready_batch_lists_only_open_unapproved_prs() {
  local home out
  home=$(new_home ready $'channel_id=C0123ABC\n')
  announce "$home" batch b2 t1 t2 t3 t4 t5 t6 t7 t8 t9 || fail "batch registration was refused"
  announce "$home" ready b2 t1 "$U/1" || fail "ready t1 refused"
  announce "$home" ready b2 t2 "$U/2" || fail "ready t2 refused"
  announce "$home" ready b2 t3 "$U/3" || fail "ready t3 refused"
  announce "$home" ready b2 t4 "$U/4" || fail "ready t4 refused"
  announce "$home" ready b2 t5 "$U/5" || fail "ready t5 refused"
  announce "$home" ready b2 t6 "$U/6" || fail "ready t6 refused"
  announce "$home" finish b2 t7 || fail "finish t7 refused"
  announce "$home" ready b2 t8 "$U/7" || fail "ready t8 refused"
  announce "$home" ready b2 t9 "$U/8" || fail "ready t9 refused"
  out=$(announce "$home" status b2) || fail "status of a finished batch was refused"
  assert_equals "$out" "batch: b2 ready
post	$U/1	Add widget support
skip	$U/2	approved
skip	$U/3	merged
skip	$U/4	draft
post	$U/5	No review rule
skip	$U/6	closed
skip	$U/7	approved
post	$U/8	Approved and blocked" "a finished batch must post only open, non-draft, unapproved PRs"
  pass "a finished batch lists only its open unapproved PRs to post"
}

test_unreadable_pr_refuses_listing() {
  local home out status=0
  home=$(new_home unreadable $'channel=#review-requests\n')
  announce "$home" ready b3 t1 "$U/1" || fail "ready t1 refused"
  announce "$home" ready b3 t2 "$U/404" || fail "ready t2 refused"
  out=$(announce "$home" status b3 2>/dev/null) || status=$?
  [ "$status" -eq 1 ] || fail "an unreadable PR must refuse the listing (exit $status)"
  assert_not_contains "$out" 'post' "no partial post list may be printed when a PR cannot be read"
  pass "an unreadable PR refuses the whole listing"
}

test_solo_task_and_posted_dedupe() {
  local home out status=0
  home=$(new_home solo $'channel=#review-requests\n')
  announce "$home" ready solo1 solo1 "$U/1" || fail "ready on an unregistered batch must create it"
  status=0
  announce "$home" posted nosuch >/dev/null 2>&1 || status=$?
  [ "$status" -eq 1 ] || fail "posted must refuse an unknown batch"
  out=$(announce "$home" status solo1) || fail "status refused"
  assert_contains "$out" "post	$U/1	Add widget support" "a solo ready task must be listed to post"
  announce "$home" posted solo1 || fail "posted was refused"
  : > "$home/gh.log"
  out=$(announce "$home" status solo1) || fail "status of a posted batch refused"
  assert_contains "$out" 'batch: solo1 posted' "a posted batch must report posted"
  assert_not_contains "$out" 'post	' "a posted batch must not list PRs again"
  [ ! -s "$home/gh.log" ] || fail "a posted batch must not read the forge"
  status=0
  announce "$home" ready solo1 other "$U/5" >/dev/null 2>&1 || status=$?
  [ "$status" -eq 1 ] || fail "a posted batch must refuse new results"
  out=$(announce "$home" list) || fail "list refused"
  assert_equals "$out" $'solo1\tposted' "list must report each batch and its state"
  announce "$home" drop solo1 || fail "drop refused"
  out=$(announce "$home" list) || fail "list refused after drop"
  assert_equals "$out" '' "drop must remove the record"
  pass "a solo task posts once and a posted batch is not announced again"
}

test_posted_refuses_waiting_batch_and_bad_input() {
  local home status
  home=$(new_home input $'channel=#review-requests\n')
  announce "$home" batch b4 t1 t2 || fail "batch refused"
  status=0
  announce "$home" posted b4 >/dev/null 2>&1 || status=$?
  [ "$status" -eq 1 ] || fail "posted must refuse while members wait"
  status=0
  announce "$home" batch '../x' t1 >/dev/null 2>&1 || status=$?
  [ "$status" -eq 2 ] || fail "a path-unsafe batch name must be a usage error"
  status=0
  announce "$home" ready b4 t1 7 >/dev/null 2>&1 || status=$?
  [ "$status" -eq 2 ] || fail "a bare number is not a PR URL"
  status=0
  announce "$home" frobnicate >/dev/null 2>&1 || status=$?
  [ "$status" -eq 2 ] || fail "an unknown command must be a usage error"
  printf 'member\tt1\tbogus\t\n' > "$home/state/pr-announce/b4"
  status=0
  announce "$home" status b4 >/dev/null 2>&1 || status=$?
  [ "$status" -eq 1 ] || fail "a corrupt record must be refused"
  pass "premature posting, unsafe names, bad URLs, and corrupt records are refused"
}

fm_test_run \
  test_absent_config_refuses_and_writes_nothing \
  test_config_validates_and_prints_keys \
  test_batch_waits_until_every_member_finishes \
  test_ready_batch_lists_only_open_unapproved_prs \
  test_unreadable_pr_refuses_listing \
  test_solo_task_and_posted_dedupe \
  test_posted_refuses_waiting_batch_and_bad_input
