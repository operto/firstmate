#!/usr/bin/env bash
# Regression tests for bin/fm-announce-merge.sh message building and its skip path.
# Covers the Slack payload built from a sample merged-PR list (title link, "What
# Changed" section, update instruction, escaping, truncation, commit-only items)
# and the clean skip when the webhook secret is absent.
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

if bash "$SCRIPT" bogus >/dev/null 2>&1; then fail "unknown mode accepted"; fi
echo "fm-announce-merge: ok"
