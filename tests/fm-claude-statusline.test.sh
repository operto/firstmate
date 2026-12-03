#!/usr/bin/env bash
# bin/fm-claude-statusline.sh renders the Claude worker status line from Claude
# Code's status-line JSON on stdin: model and folder, then branch and cost.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$ROOT/bin/fm-claude-statusline.sh"
TMP_ROOT=$(fm_test_tmproot fm-claude-statusline)
# Keep git discovery inside the fixtures even when the temp root sits in a repo.
export GIT_CEILING_DIRECTORIES="$TMP_ROOT"

make_repo() {  # <dir> <branch>
  mkdir -p "$1"
  git -C "$1" init -q -b "$2"
  git -C "$1" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
}

render() {  # <json> [cwd]
  (cd "${2:-$TMP_ROOT}" && printf '%s' "$1" | sh "$SCRIPT")
}

expect_output() {  # <actual> <expected> <what>
  [ "$1" = "$2" ] || fail "$3: expected"$'\n'"$2"$'\n'"got"$'\n'"$1"
}

test_full_payload_renders_model_folder_branch_and_cost() {
  local repo out
  repo="$TMP_ROOT/work/my-worktree"
  make_repo "$repo" fm/feature-x
  out=$(render "{\"model\":{\"id\":\"claude-opus-5-5\",\"display_name\":\"Opus 5.5\"},\"workspace\":{\"current_dir\":\"$repo\"},\"cwd\":\"/elsewhere\",\"cost\":{\"total_cost_usd\":0.4213}}")
  expect_output "$out" "[Opus 5.5] my-worktree"$'\n'"branch fm/feature-x | cost \$0.42" "full payload"
  pass "a full payload renders model and folder, then branch and cost"
}

test_missing_fields_fall_back_without_breaking_rows() {
  local plain out
  plain="$TMP_ROOT/plain dir"
  mkdir -p "$plain"
  out=$(render '{}' "$plain")
  expect_output "$out" "[unknown model] plain dir"$'\n'"branch - | cost -" "empty payload"
  out=$(render "{\"model\":{\"id\":\"claude-sonnet-5-5\"},\"cwd\":\"$plain/\",\"cost\":{\"total_cost_usd\":\"n/a\"}}")
  expect_output "$out" "[claude-sonnet-5-5] plain dir"$'\n'"branch - | cost -" "id-only model, cwd, non-numeric cost"
  out=$(render 'not json' "$plain")
  expect_output "$out" "[unknown model] plain dir"$'\n'"branch - | cost -" "malformed input"
  pass "missing or malformed fields fall back to placeholders and both rows still render"
}

test_detached_head_and_control_characters() {
  local repo sha out
  repo="$TMP_ROOT/detached"
  make_repo "$repo" main
  sha=$(git -C "$repo" rev-parse --short HEAD)
  git -C "$repo" checkout -q --detach
  out=$(render "{\"model\":{\"display_name\":\"Op\\u001b[31mus\"},\"workspace\":{\"current_dir\":\"$repo\"},\"cost\":{\"total_cost_usd\":12}}")
  expect_output "$out" "[Op[31mus] detached"$'\n'"branch detached $sha | cost \$12.00" "detached head"
  pass "a detached HEAD shows its short sha and control characters are stripped"
}

test_rows_never_open_with_a_prompt_glyph() {
  local out row
  out=$(render '{"model":{"display_name":"$ model"},"cost":{"total_cost_usd":1}}')
  while IFS= read -r row; do
    case "$row" in
      '['* | 'branch '*) ;;
      *) fail "status row opens with something other than [ or branch: $row" ;;
    esac
  done <<EOF
$out
EOF
  pass "every row opens with [ or branch, never a prompt glyph"
}

fm_test_run \
  test_full_payload_renders_model_folder_branch_and_cost \
  test_missing_fields_fall_back_without_breaking_rows \
  test_detached_head_and_control_characters \
  test_rows_never_open_with_a_prompt_glyph
