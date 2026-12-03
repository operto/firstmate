---
name: pr-announce
description: Load only in a home whose config/pr-announce exists - when dispatching ship tasks, when a ship reports a ready PR or ends without one, and on a heartbeat while an announcement batch is open.
user-invocable: false
metadata:
  internal: true
---

# PR announcements

This skill applies only while the home's optional `config/pr-announce` exists.
[`docs/configuration.md`](../../../docs/configuration.md#pr-announcements-configpr-announce) owns the setting, and `bin/fm-pr-announce.sh --help` owns the commands and record format.
The file is the captain's standing approval to post ready PRs to the one channel it names; it grants nothing else, so never post anywhere else and never change delivery or merge authority because of it.

## At dispatch

Every ship task belongs to exactly one announcement batch.
Ship tasks dispatched together for one captain ask share a batch, and a ship task dispatched alone is a batch of one named after its task id.
In the same turn as the spawns, run `bin/fm-pr-announce.sh batch <batch> <task-id>...` so the record exists before any member can report ready, and note the batch name in each member's backlog item.
A ship task added later for the same ask, including a promoted scout, joins that batch while the batch is not yet posted.
Scouts produce no PR and join no batch.

## When a member ends

After `ship-landing` registers a member's ready PR, run `bin/fm-pr-announce.sh ready <batch> <task-id> <pr-url>` with the URL copied from the ready signal.
When a member ends without a PR to announce - failed, cancelled, abandoned, or folded into another member's PR - run `bin/fm-pr-announce.sh finish <batch> <task-id>`.
Then run `bin/fm-pr-announce.sh status <batch>` and act on its first line:

- `waiting`: post nothing yet; the batch is announced when its last member ends.
- `ready`: post one message to the configured channel that lists every `post` line's PR by title and full URL, and nothing for `skip` lines, which are already approved, merged, closed, or drafts.
  Post without asking the captain, then run `bin/fm-pr-announce.sh posted <batch>`.
  When the listing has no `post` line, post nothing and still run `posted`.
- `posted`: do nothing; the batch was already announced.

A refusal to read a PR means the forge read failed; retry at the next heartbeat rather than posting a partial list.

## Posting

Read the channel with `bin/fm-pr-announce.sh config`, preferring `channel_id` when the chat tool addresses channels by id.
When `example` is set, read that message once through the chat tool and match its format; otherwise write one short line per PR with its title and full URL.
Post through whatever Slack or chat tool this harness provides.
When no such tool is available or the post fails, tell the captain which PRs were meant for which channel in the next reply, then run `posted` so the same list is not raised again.

## Heartbeat

Run `bin/fm-pr-announce.sh list`.
For each `waiting` batch, record `finish` for any member whose task already ended without a recorded result.
Then act on the status of every batch that is not yet `posted`, as above.
`drop` a `posted` batch once every member's task has been cleaned up.
