# Second mate charter templates

A charter template is a ready-made charter for a persistent second mate that several people want to run the same way.
Each template lives under [`docs/examples/secondmate-charters/`](examples/secondmate-charters/) and holds only the charter text, with placeholders for the details that differ per person.
Because the templates are tracked, a fix to one reaches every home through `/updatefirstmate`; a second mate that is already running keeps the charter it was seeded with until it is re-seeded.
The seeded home's `data/charter.md` wraps the template text in the standard second mate lifecycle, so a template states only the persistent responsibility and its domain rules.

| Template | Second mate | Placeholders |
| --- | --- | --- |
| [`pr-reviewer.md`](examples/secondmate-charters/pr-reviewer.md) | Reviews the operto pull requests posted in Slack #pr-review-request and posts binary verdicts as you, skipping PRs that already have 3 or more other reviewers or commenters | `<YOUR_GH_USER>` |

## PR-reviewer second mate

### Prerequisites

- A Slack MCP connector, available to the harness the second mate and its workers run on, that can read #pr-review-request (channel id `C0A020XNR1Q`).
  Without it the reviewer reports a blocker instead of reviewing.
- `gh` authenticated as the GitHub user the reviews are posted as; `gh auth status` shows the active account.
- The `mattpocock-skills` plugin installed for that harness, because reviews use its code-review skill.

### Set it up

Run these from the root of your primary firstmate home, replacing `your-github-login` with your GitHub login:

```sh
FM_SECONDMATE_CHARTER="$(sed 's/<YOUR_GH_USER>/your-github-login/g' docs/examples/secondmate-charters/pr-reviewer.md)" \
FM_SECONDMATE_SCOPE='Reviewing pull requests posted in Slack #pr-review-request on behalf of GitHub user your-github-login' \
  bin/fm-home-seed.sh pr-reviewer - --no-projects
bin/fm-spawn.sh pr-reviewer --secondmate
```

`fm-home-seed.sh` scaffolds the charter from the template, leases a fresh firstmate worktree from your treehouse pool as the second mate's home (pass an absolute path instead of `-` to use a home you already have), and records the route in `data/secondmates.md`.
`--no-projects` is deliberate: the reviewer reads pull requests through `gh` and needs no project clones.
The route's summary is the whole charter flattened onto one line; shorten it to one sentence in `data/secondmates.md` so the route stays concise.
`fm-spawn.sh --secondmate` launches the second mate in that home on your configured second mate harness.
Each script's `--help` and header own its exact flags and refusals.

### Announce your own ready PRs in the same channel

The reviewer never reviews your own PRs, so to have teammates review them, let your primary firstmate post them to #pr-review-request.
Create the home-local `config/pr-announce` in your primary firstmate home with:

```text
channel=#pr-review-request
channel_id=C0A020XNR1Q
```

Firstmate then posts each batch of ready PRs it ships to that channel; [PR announcements](configuration.md#pr-announcements-configpr-announce) owns what it posts and when.
PRs you open by hand are not announced, so post those to the channel yourself.

### Start the watch

A second mate does nothing until its firstmate routes it work, so finish by telling your firstmate to start the PR-reviewer watch.
Asking your firstmate to set up the PR-reviewer second mate from this template for your GitHub login does the same steps for you.
