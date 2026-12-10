#!/usr/bin/env bash
# Keep durable PR-announcement batches and list the PRs still awaiting review.
#
# Usage: fm-pr-announce.sh config
#        fm-pr-announce.sh batch <batch> <task-id>...
#        fm-pr-announce.sh ready <batch> <task-id> <pr-url>
#        fm-pr-announce.sh finish <batch> <task-id>
#        fm-pr-announce.sh status <batch>
#        fm-pr-announce.sh posted <batch>
#        fm-pr-announce.sh list
#        fm-pr-announce.sh drop <batch>
#
# Every command refuses while the optional config/pr-announce file is absent,
# so a home that never configured announcements gains no records. This helper
# never posts anywhere: the agent posts through its own chat tool, and the
# pr-announce skill owns when and what to post.
#
# config/pr-announce holds `key=value` lines; blank lines and lines starting
# with `#` are ignored. Keys: `channel` (channel name, e.g. #pr-review-request),
# `channel_id` (the chat tool's channel id), and optional `example` (an
# https:// link to a message whose format announcements copy). At least one of
# channel and channel_id is required, each key appears at most once, values are
# single tokens without whitespace, and an unknown key is refused. `config`
# prints the validated keys back as `key=value` lines.
#
# A batch is the set of tasks dispatched together for one ask; a task
# dispatched alone is a batch of one. Batch names and task ids use the task-id
# character set [A-Za-z0-9._-]. `batch` adds members still waiting for a
# result and leaves existing members unchanged. `ready` records a member's
# ready PR URL (any recognized forge URL), adding the member if it was not
# registered. `finish` records a member that finished without a PR to
# announce. Both refuse once the batch has been posted.
#
# `status` prints `batch: <name> waiting|ready|posted` first. While any member
# lacks a result it then prints `waiting<TAB><task-id>` per such member and
# reads nothing from the forge. Once every member has a result it reads each
# GitHub PR's current state with `gh pr view` and prints one line per PR:
#   post<TAB><url><TAB><title>       open, not a draft, and not approved
#   skip<TAB><url><TAB><reason>      merged, closed, draft, or approved
# A non-GitHub URL is listed as `post` with the note that its approval was not
# read. A PR that cannot be read refuses the whole listing rather than
# announcing a partial batch. A posted batch prints `posted<TAB><epoch>`.
# `posted` marks a ready batch announced so a repeat `status` does not ask for
# a second message; it refuses while members are still waiting. `list` prints
# `<batch><TAB>waiting|ready|posted` per record, and `drop` deletes one.
#
# Records live in state/pr-announce/<batch>, one `member<TAB><id><TAB><result>
# <TAB><url>` line per member (result is waiting, pr, or none) plus a
# `posted<TAB><epoch>` line once announced. Changes serialize under
# state/.pr-announce.lock and replace the record atomically.
# Exit 0 on success, 1 on refusal or failed read, 2 on usage error.
set -eu
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
export FM_HOME FM_STATE_OVERRIDE="$STATE" FM_CONFIG_OVERRIDE="$CONFIG"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"

fail() { printf 'fm-pr-announce: %s\n' "$*" >&2; exit 1; }
usage_error() { printf 'fm-pr-announce: %s\n' "$*" >&2; exit 2; }
usage() { sed -n '2,/^set -eu$/s/^# \{0,1\}//p' "$0"; }

CONFIG_FILE="$CONFIG/pr-announce"
DIR="$STATE/pr-announce"
LOCK="$STATE/.pr-announce.lock"
HELD=0
TMP=
cleanup() {
  [ -z "$TMP" ] || rm -f -- "$TMP"
  [ "$HELD" = 0 ] || fm_lock_release "$LOCK" || true
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

CFG_CHANNEL=
CFG_CHANNEL_ID=
CFG_EXAMPLE=
read_config() {
  local line key value seen=' '
  [ -e "$CONFIG_FILE" ] || fail 'config/pr-announce is absent; PR announcements are off'
  [ -f "$CONFIG_FILE" ] && [ ! -L "$CONFIG_FILE" ] || fail 'config/pr-announce is not a regular file'
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in
      *=*) key=${line%%=*} value=${line#*=} ;;
      *) fail "config/pr-announce: expected key=value, got: $line" ;;
    esac
    case "$value" in
      ''|*[[:space:]]*) fail "config/pr-announce: $key needs one value without whitespace" ;;
    esac
    case "$seen" in *" $key "*) fail "config/pr-announce: $key appears more than once" ;; esac
    seen="$seen$key "
    case "$key" in
      channel) CFG_CHANNEL=$value ;;
      channel_id) CFG_CHANNEL_ID=$value ;;
      example)
        case "$value" in https://?*) ;; *) fail 'config/pr-announce: example must be an https:// link' ;; esac
        CFG_EXAMPLE=$value
        ;;
      *) fail "config/pr-announce: unknown key: $key" ;;
    esac
  done < "$CONFIG_FILE"
  [ -n "$CFG_CHANNEL$CFG_CHANNEL_ID" ] || fail 'config/pr-announce: set channel or channel_id'
}

check_name() {  # <kind> <value>
  fm_task_id_path_safe "$2" || usage_error "invalid $1: $2"
}

lock_dir() {
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || fail 'home state directory unavailable'
  if [ ! -d "$DIR" ]; then
    mkdir -m 700 "$DIR" 2>/dev/null || [ -d "$DIR" ] || fail 'could not create state/pr-announce'
  fi
  [ ! -L "$DIR" ] || fail 'state/pr-announce is a symlink'
  fm_lock_acquire_wait "$LOCK" || fail 'could not lock announcement records'
  HELD=1
}

# Loaded record: parallel arrays of members, plus the posted epoch.
IDS=()
RESULTS=()
URLS=()
POSTED=
load() {  # <batch>
  local file="$DIR/$1" kind id result url extra
  IDS=() RESULTS=() URLS=() POSTED=
  [ -e "$file" ] || return 1
  [ -f "$file" ] && [ ! -L "$file" ] || fail "record for $1 is not a regular file"
  while IFS=$'\t' read -r kind id result url extra || [ -n "$kind" ]; do
    [ -z "${extra:-}" ] || fail "unreadable record for $1"
    case "$kind" in
      member)
        fm_task_id_path_safe "$id" || fail "unreadable record for $1"
        case "$result" in
          waiting|none) [ -z "$url" ] || fail "unreadable record for $1" ;;
          pr) fm_pr_url_parse "$url" || fail "unreadable record for $1" ;;
          *) fail "unreadable record for $1" ;;
        esac
        IDS+=("$id") RESULTS+=("$result") URLS+=("$url")
        ;;
      posted)
        case "$id" in ''|*[!0-9]*) fail "unreadable record for $1" ;; esac
        POSTED=$id
        ;;
      *) fail "unreadable record for $1" ;;
    esac
  done < "$file"
  [ "${#IDS[@]}" -gt 0 ] || fail "unreadable record for $1"
}

save() {  # <batch>
  local i
  TMP=$(umask 077; mktemp "$DIR/.record.XXXXXX") || fail 'could not stage record'
  {
    for i in "${!IDS[@]}"; do
      printf 'member\t%s\t%s\t%s\n' "${IDS[$i]}" "${RESULTS[$i]}" "${URLS[$i]}"
    done
    [ -z "$POSTED" ] || printf 'posted\t%s\n' "$POSTED"
  } > "$TMP"
  mv -f -- "$TMP" "$DIR/$1"
  TMP=
}

member_index() {  # <task-id>; prints index or nothing
  local i
  for i in "${!IDS[@]}"; do
    [ "${IDS[$i]}" != "$1" ] || { printf '%s\n' "$i"; return 0; }
  done
  return 0
}

batch_state() {
  local r
  [ -z "$POSTED" ] || { printf 'posted\n'; return 0; }
  for r in "${RESULTS[@]}"; do
    [ "$r" != waiting ] || { printf 'waiting\n'; return 0; }
  done
  printf 'ready\n'
}

set_result() {  # <batch> <task-id> <result> <url>
  local i
  load "$1" || true
  [ -z "$POSTED" ] || fail "batch $1 was already posted"
  i=$(member_index "$2")
  if [ -z "$i" ]; then
    IDS+=("$2") RESULTS+=("$3") URLS+=("$4")
  else
    RESULTS[i]=$3
    URLS[i]=$4
  fi
  save "$1"
}

pr_line() {  # <url>
  local url=$1 fields state draft decision title
  fm_pr_url_parse "$url" || fail "unreadable PR URL $url"
  if [ "$FM_PR_PROVIDER" != github ]; then
    printf 'post\t%s\tapproval not read (not a GitHub pull request)\n' "$url"
    return 0
  fi
  command -v gh >/dev/null 2>&1 || fail 'gh is required to read GitHub pull requests'
  # shellcheck disable=SC2016 # $r is a jq variable.
  fields=$(fm_pr_github_host_export "$FM_PR_HOST"; gh pr view "$url" \
    --json state,isDraft,reviewDecision,latestReviews,title \
    --jq '[(.latestReviews // [])[].state] as $r
      | [.state, (.isDraft|tostring),
         (.reviewDecision // "" | if . != "" then .
          elif any($r[]; . == "CHANGES_REQUESTED") then "CHANGES_REQUESTED"
          elif any($r[]; . == "APPROVED") then "APPROVED" else "" end),
         (.title | gsub("[\t\r\n\u001f]"; " "))] | join("\u001f")') \
    || fail "could not read $url; nothing listed"
  # A unit separator is not IFS whitespace, so an empty review decision keeps
  # its field rather than collapsing into the next one.
  IFS=$'\037' read -r state draft decision title <<EOF_FIELDS
$fields
EOF_FIELDS
  case "$state" in
    MERGED) printf 'skip\t%s\tmerged\n' "$url" ;;
    CLOSED) printf 'skip\t%s\tclosed\n' "$url" ;;
    OPEN)
      if [ "$draft" = true ]; then
        printf 'skip\t%s\tdraft\n' "$url"
      elif [ "$decision" = APPROVED ]; then
        printf 'skip\t%s\tapproved\n' "$url"
      else
        printf 'post\t%s\t%s\n' "$url" "$title"
      fi
      ;;
    *) fail "GitHub returned no usable state for $url; nothing listed" ;;
  esac
}

[ "$#" -gt 0 ] || usage_error 'missing command; see --help'
CMD=$1
shift
case "$CMD" in
  -h|--help) usage; exit 0 ;;
  config)
    [ "$#" -eq 0 ] || usage_error 'usage: fm-pr-announce.sh config'
    read_config
    [ -z "$CFG_CHANNEL" ] || printf 'channel=%s\n' "$CFG_CHANNEL"
    [ -z "$CFG_CHANNEL_ID" ] || printf 'channel_id=%s\n' "$CFG_CHANNEL_ID"
    [ -z "$CFG_EXAMPLE" ] || printf 'example=%s\n' "$CFG_EXAMPLE"
    ;;
  batch)
    [ "$#" -ge 2 ] || usage_error 'usage: fm-pr-announce.sh batch <batch> <task-id>...'
    read_config
    name=$1
    shift
    check_name batch "$name"
    for id in "$@"; do check_name task-id "$id"; done
    lock_dir
    load "$name" || true
    [ -z "$POSTED" ] || fail "batch $name was already posted"
    for id in "$@"; do
      [ -n "$(member_index "$id")" ] || { IDS+=("$id") RESULTS+=(waiting) URLS+=(''); }
    done
    save "$name"
    ;;
  ready)
    [ "$#" -eq 3 ] || usage_error 'usage: fm-pr-announce.sh ready <batch> <task-id> <pr-url>'
    read_config
    check_name batch "$1"
    check_name task-id "$2"
    fm_pr_url_parse "$3" || usage_error "not a recognized PR URL: $3"
    lock_dir
    set_result "$1" "$2" pr "$FM_PR_URL"
    ;;
  finish)
    [ "$#" -eq 2 ] || usage_error 'usage: fm-pr-announce.sh finish <batch> <task-id>'
    read_config
    check_name batch "$1"
    check_name task-id "$2"
    lock_dir
    set_result "$1" "$2" none ''
    ;;
  status)
    [ "$#" -eq 1 ] || usage_error 'usage: fm-pr-announce.sh status <batch>'
    read_config
    check_name batch "$1"
    lock_dir
    load "$1" || fail "no batch named $1"
    st=$(batch_state)
    printf 'batch: %s %s\n' "$1" "$st"
    case "$st" in
      posted) printf 'posted\t%s\n' "$POSTED" ;;
      waiting)
        for i in "${!IDS[@]}"; do
          [ "${RESULTS[$i]}" != waiting ] || printf 'waiting\t%s\n' "${IDS[$i]}"
        done
        ;;
      ready)
        out=
        for i in "${!IDS[@]}"; do
          [ "${RESULTS[$i]}" = pr ] || continue
          line=$(pr_line "${URLS[$i]}") || exit 1
          out="$out$line"$'\n'
        done
        printf '%s' "$out"
        ;;
    esac
    ;;
  posted)
    [ "$#" -eq 1 ] || usage_error 'usage: fm-pr-announce.sh posted <batch>'
    read_config
    check_name batch "$1"
    lock_dir
    load "$1" || fail "no batch named $1"
    case "$(batch_state)" in
      waiting) fail "batch $1 still has members waiting for a result" ;;
      posted) exit 0 ;;
    esac
    POSTED=$(date +%s)
    save "$1"
    ;;
  list)
    [ "$#" -eq 0 ] || usage_error 'usage: fm-pr-announce.sh list'
    read_config
    [ -d "$DIR" ] || exit 0
    lock_dir
    for file in "$DIR"/*; do
      [ -f "$file" ] || continue
      name=${file##*/}
      fm_task_id_path_safe "$name" || continue
      load "$name"
      printf '%s\t%s\n' "$name" "$(batch_state)"
    done
    ;;
  drop)
    [ "$#" -eq 1 ] || usage_error 'usage: fm-pr-announce.sh drop <batch>'
    read_config
    check_name batch "$1"
    lock_dir
    [ -e "$DIR/$1" ] || fail "no batch named $1"
    rm -f -- "$DIR/$1"
    ;;
  *) usage_error "unknown command: $CMD" ;;
esac
