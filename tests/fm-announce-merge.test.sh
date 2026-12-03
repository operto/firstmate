#!/usr/bin/env bash
# Regression tests for bin/fm-announce-merge.sh message building and its skip path.
# Covers the Slack payload built from a sample merged-PR list (title link, "What
# Changed" section, update instruction, escaping, truncation, commit-only items),
# the announce path against a stubbed GitHub API and Slack webhook, and the clean
# skip when the webhook secret is absent.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/bin/fm-announce-merge.sh"
TMP_ROOT=$(fm_test_tmproot fm-announce-merge)

cat > "$TMP_ROOT/items.json" <<'JSON'
[
  {"number": 12, "title": "feat: add <thing> & more", "url": "https://github.com/o/r/pull/12",
   "body": "## Why\nBecause.\n\n## What Changed\n- Added **thing**\n- Fixed [docs](http://x)\n\n## Testing\nran tests\n"},
  {"number": 13, "title": "fix: no sections", "url": "https://github.com/o/r/pull/13",
   "body": "First paragraph only.\n\nSecond paragraph."},
  {"title": "chore: direct commit", "url": "https://github.com/o/r/commit/abc", "body": ""}
]
JSON

bash "$SCRIPT" format "$TMP_ROOT/items.json" > "$TMP_ROOT/payload.json"
text=$(jq -r .text "$TMP_ROOT/payload.json")
case "$text" in *'*<https://github.com/o/r/pull/12|#12 feat: add &lt;thing&gt; &amp; more>*'*) ;; *) fail "PR title link missing or unescaped: $text" ;; esac
case "$text" in *'• Added *thing*'*) ;; *) fail "What Changed bullets missing: $text" ;; esac
case "$text" in *'• Fixed docs'*) ;; *) fail "markdown link not flattened: $text" ;; esac
case "$text" in *Because*|*'ran tests'*) fail "text outside What Changed leaked: $text" ;; esac
case "$text" in *'First paragraph only.'*) ;; *) fail "first-paragraph fallback missing: $text" ;; esac
case "$text" in *'Second paragraph'*) fail "fallback took more than first paragraph: $text" ;; esac
case "$text" in *'*<https://github.com/o/r/commit/abc|chore: direct commit>*'*) ;; *) fail "commit-only item missing: $text" ;; esac
case "$text" in *'/updatefirstmate'*) ;; *) fail "update instruction missing: $text" ;; esac
[ "$(jq 'keys' -c "$TMP_ROOT/payload.json")" = '["text"]' ] || fail "payload has unexpected keys"

python3 -I -c 'import json,sys; json.dump([{"number":1,"title":"t","url":"u","body":"## What Changed\n"+"word "*400}], open(sys.argv[1],"w"))' "$TMP_ROOT/long.json"
long=$(bash "$SCRIPT" format "$TMP_ROOT/long.json" | jq -r .text)
case "$long" in *'...'*) ;; *) fail "long summary not truncated" ;; esac

out=$(env -u SLACK_ENG_DEPLOYMENTS_WEBHOOK_URL bash "$SCRIPT" announce) || fail "absent secret must exit 0"
case "$out" in *'::notice::'*skipping*) ;; *) fail "skip notice missing: $out" ;; esac

# announce: stub gh serves a fixed GitHub API (the documented compare, commits/<sha>/pulls,
# and commits/<sha> response shapes) for a push holding one merge commit plus three
# branch commits of merged PR #1 (one also linked to unmerged PR #9) and one direct
# commit, plus a commit whose lookup fails the way gh does (error body on stdout,
# non-zero exit); stub curl records the posted payload.
BEFORE=1111111111111111111111111111111111111111
STUBS="$TMP_ROOT/stubs"
mkdir -p "$STUBS"
cat > "$STUBS/gh" <<'SH'
#!/usr/bin/env bash
[ "$1" = api ] || exit 1
path=$2; expr=$4
echo "$path" >> "$GH_LOG"
pr1='{"number":1,"title":"feat: canvas views","html_url":"https://github.com/o/r/pull/1","body":"## What Changed\n- Canvas views","merged_at":"2026-01-01T00:00:00Z"}'
pr9='{"number":9,"title":"draft: abandoned","html_url":"https://github.com/o/r/pull/9","body":"","merged_at":null}'
case "$path" in
  repos/o/r/compare/1111111111111111111111111111111111111111...merge) json='{"commits":[{"sha":"b1"},{"sha":"b2"},{"sha":"b3"},{"sha":"direct"},{"sha":"gone"},{"sha":"merge"}]}' ;;
  repos/o/r/commits/b1/pulls) json="[$pr1,$pr9]" ;;
  repos/o/r/commits/b2/pulls|repos/o/r/commits/b3/pulls|repos/o/r/commits/merge/pulls) json="[$pr1]" ;;
  repos/o/r/commits/direct/pulls|repos/o/r/commits/gone/pulls) json='[]' ;;
  repos/o/r/commits/direct) json='{"html_url":"https://github.com/o/r/commit/direct","commit":{"message":"chore: direct fix\n\nmore detail"}}' ;;
  *) echo '{"message":"Not Found","status":"404"}'; exit 1 ;;
esac
printf '%s' "$json" | jq -rc "$expr"
SH
cat > "$STUBS/curl" <<'SH'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = --data ] && cp "${2#@}" "$CURL_OUT"; shift; done
SH
chmod +x "$STUBS/gh" "$STUBS/curl"

run_announce() {  # <before>
  rm -f "$TMP_ROOT/posted.json" "$TMP_ROOT/gh.log"
  PATH="$STUBS:$PATH" GH_LOG="$TMP_ROOT/gh.log" CURL_OUT="$TMP_ROOT/posted.json" \
    SLACK_ENG_DEPLOYMENTS_WEBHOOK_URL=https://hooks.example/x GITHUB_REPOSITORY=o/r \
    EVENT_BEFORE="$1" EVENT_AFTER=merge bash "$SCRIPT" announce
}

run_announce "$BEFORE" >/dev/null || fail "announce failed"
posted=$(jq -r .text "$TMP_ROOT/posted.json")
[ "$(grep -o 'pull/1|' <<<"$posted" | wc -l | tr -d ' ')" = 1 ] || fail "PR #1 not listed exactly once: $posted"
case "$posted" in *'*<https://github.com/o/r/commit/direct|chore: direct fix>*'*) ;; *) fail "direct commit missing: $posted" ;; esac
case "$posted" in *'pull/9'*|*'more detail'*) fail "unmerged PR or commit body leaked: $posted" ;; esac
[ "$(grep -c '^\*' <<<"$posted")" = 2 ] || fail "expected exactly two entries (failed lookup must add none): $posted"

for zero in 0000000000000000000000000000000000000000 ""; do
  run_announce "$zero" >/dev/null || fail "announce with before='$zero' failed"
  posted=$(jq -r .text "$TMP_ROOT/posted.json")
  case "$posted" in *'pull/1|'*) ;; *) fail "head commit's PR missing for before='$zero': $posted" ;; esac
  case "$posted" in *direct*) fail "commits beyond head announced for before='$zero': $posted" ;; esac
  if grep -q compare "$TMP_ROOT/gh.log"; then fail "compare called for before='$zero'"; fi
done

printf '#!/bin/sh\nexit 1\n' > "$STUBS/python3"; chmod +x "$STUBS/python3"
out=$(run_announce "$BEFORE") || fail "failed message build must exit 0"
case "$out" in *'::warning::'*) ;; *) fail "build failure warning missing: $out" ;; esac
[ ! -e "$TMP_ROOT/posted.json" ] || fail "payload posted after failed build"
rm "$STUBS/python3"

echo '[{"number":2,"title":null,"url":"u","body":null}]' > "$TMP_ROOT/null.json"
bash "$SCRIPT" format "$TMP_ROOT/null.json" >/dev/null || fail "null title must format"

if bash "$SCRIPT" bogus >/dev/null 2>&1; then fail "unknown mode accepted"; fi
echo "fm-announce-merge: ok"
