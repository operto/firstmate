#!/usr/bin/env bash
# fm-announce-merge.sh - announce merges to main in Slack.
#
# Usage:
#   bin/fm-announce-merge.sh announce
#   bin/fm-announce-merge.sh format <items.json>
#
# announce (run by .github/workflows/announce-merge.yml on every push to main):
#   Reads EVENT_BEFORE and EVENT_AFTER (the push's commit range), GITHUB_REPOSITORY,
#   GH_TOKEN, and SLACK_ENG_DEPLOYMENTS_WEBHOOK_URL from the environment. It lists the
#   merged pull requests behind the pushed commits through the GitHub API, builds
#   one message, and posts it to the incoming webhook. The webhook is bound to its
#   channel, so no channel name appears in code.
#   When the webhook variable is empty (forks, other homes) it prints a notice and
#   exits 0. A commit whose lookup fails is left out; a push with nothing found, an
#   unparseable lookup result, or a failed message build or post prints a warning and
#   exits 0, so an announcement problem never turns main red.
# format:
#   Reads a JSON array of {number,title,url,body} from <items.json> (an item with
#   no number is a plain commit) and prints the Slack webhook payload. Each item
#   shows its title as a link plus the "What Changed" section of its body, or the
#   first paragraph when there is none. This is the tested message-building path.
set -eu

format_payload() {  # <items.json>
  python3 -I - "$1" <<'PY'
import json
import re
import sys

MAX_SUMMARY = 600
MAX_ITEMS = 10

def esc(text):
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

def section(body):
    lines = body.replace("\r\n", "\n").split("\n")
    heading = re.compile(r"^\s{0,3}#{1,6}\s+(.*?)\s*#*\s*$")
    for i, line in enumerate(lines):
        m = heading.match(line)
        if m and re.search(r"what changed|summary", m.group(1), re.I):
            out = []
            for nxt in lines[i + 1:]:
                if heading.match(nxt):
                    break
                out.append(nxt)
            text = "\n".join(out).strip()
            if text:
                return text
    out = []
    for line in lines:
        if heading.match(line):
            if out:
                break
            continue
        if not line.strip():
            if out:
                break
            continue
        out.append(line)
    return "\n".join(out).strip()

def mrkdwn(text):
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    text = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r"\1", text)
    text = esc(text)
    text = re.sub(r"\*\*(.+?)\*\*", r"*\1*", text)
    text = re.sub(r"^(\s*)[-*]\s+", r"\1• ", text, flags=re.M)
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    if len(text) > MAX_SUMMARY:
        text = text[:MAX_SUMMARY].rsplit(" ", 1)[0].rstrip() + "..."
    return text

with open(sys.argv[1], encoding="utf-8") as fh:
    items = json.load(fh)

parts = [":ship: *Firstmate main has new changes*"]
for item in items[:MAX_ITEMS]:
    title = esc((item.get("title") or "").strip())
    if item.get("number") is not None:
        title = "#%s %s" % (item["number"], title)
    url = item.get("url")
    head = "*<%s|%s>*" % (url, title) if url else "*%s*" % title
    summary = mrkdwn(section(item.get("body") or ""))
    parts.append(head + ("\n" + summary if summary else ""))
if len(items) > MAX_ITEMS:
    parts.append("...and %d more." % (len(items) - MAX_ITEMS))
parts.append("Engineers: please update your firstmate by running `/updatefirstmate` in your firstmate session.")
print(json.dumps({"text": "\n\n".join(parts)}))
PY
}

announce() {
  if [ -z "${SLACK_ENG_DEPLOYMENTS_WEBHOOK_URL:-}" ]; then
    echo "::notice::SLACK_ENG_DEPLOYMENTS_WEBHOOK_URL is not set; skipping the Slack announcement."
    return 0
  fi
  : "${GITHUB_REPOSITORY:?}" "${EVENT_AFTER:?}"
  before=${EVENT_BEFORE:-}
  after=$EVENT_AFTER
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  # Commits in the push; a new branch (all-zero before) or failed compare falls back to the head commit.
  shas=
  if [ -n "$before" ] && [ "${before#*[!0]}" != "$before" ]; then
    shas=$(gh api "repos/$GITHUB_REPOSITORY/compare/$before...$after" --jq '.commits[].sha' 2>/dev/null) || shas=
  fi
  [ -n "$shas" ] || shas=$after
  : > "$tmp/prs.ndjson"
  for sha in $shas; do
    prs=$(gh api "repos/$GITHUB_REPOSITORY/commits/$sha/pulls" \
      --jq '.[] | select(.merged_at != null) | {number, title, url: .html_url, body}' 2>/dev/null) || prs=
    if [ -n "$prs" ]; then
      printf '%s\n' "$prs" >> "$tmp/prs.ndjson"
    else
      commit=$(gh api "repos/$GITHUB_REPOSITORY/commits/$sha" \
        --jq '{title: (.commit.message | split("\n")[0]), url: .html_url, body: ""}' 2>/dev/null) || commit=
      [ -z "$commit" ] || printf '%s\n' "$commit" >> "$tmp/prs.ndjson"
    fi
  done
  if ! jq -s 'unique_by(.number // .url)' "$tmp/prs.ndjson" > "$tmp/items.json"; then
    echo "::warning::Could not parse the GitHub API results; nothing announced."
    return 0
  fi
  if [ "$(jq length "$tmp/items.json")" = 0 ]; then
    echo "::warning::No merged pull requests or commits found for this push; nothing to announce."
    return 0
  fi
  if ! format_payload "$tmp/items.json" > "$tmp/payload.json"; then
    echo "::warning::Slack announcement could not be built."
    return 0
  fi
  if ! curl -fsS -X POST -H 'Content-Type: application/json' --data @"$tmp/payload.json" "$SLACK_ENG_DEPLOYMENTS_WEBHOOK_URL" >/dev/null; then
    echo "::warning::Slack announcement failed to post."
  fi
}

case "${1:-}" in
  announce) announce ;;
  format) [ -n "${2:-}" ] || { echo "usage: fm-announce-merge.sh format <items.json>" >&2; exit 2; }; format_payload "$2" ;;
  *) echo "usage: fm-announce-merge.sh announce | format <items.json>" >&2; exit 2 ;;
esac
