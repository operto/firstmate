# Model and effort

Load this with the selected tool reference before choosing, validating, or changing either axis.
Add `references/common/dispatch.md` for configured profile precedence.

## Axes and precedence

`../../../bin/fm-spawn.sh` accepts concrete `--harness`, `--model`, and `--effort` values selected at intake; scripts never parse natural-language dispatch rules.
The tool reference records verified flags, accepted values, omission behavior, and discovery for pane-backed launches.
For T3 Code, resolve both axes through the [provider catalog contract](../../../../../docs/t3code-backend.md#provider-instances-and-models) before selecting a profile.

Each axis resolves separately: a per-task captain instruction, then the applicable dispatch profile or secondmate pin, then that axis's fallback below.
Never replace either higher-precedence value.
Use a fallback only for an axis neither specifies.

### Task-fit model fallback

When neither names a model for a crewmate or scout, choose one by the job before launch instead of accepting the harness's default, and pass it as `--model`.
Pick among the reasoning classes the selected harness currently offers:

- its strongest class for ambiguous investigation, design, security triage, or multi-file architecture;
- a mid class for ordinary feature and bug work;
- a lighter, cheaper class for small, well-specified, mechanical changes.

Establish those classes from the tool reference's discovery surface; a mapping a tool reference records is an example, never a substitute for current discovery.
Omit `--model`, leaving the harness default, only when the harness offers no such choice or discovery cannot establish one, and say so.
A secondmate has no single job to fit, so its model comes only from its pin or the harness default.
Whenever a launch is reported to the captain, name the model chosen for that worker.

### Effort fallback

Use `low` for well-understood work with an explicit bounded path and `xhigh` for ambiguous investigation or design.
Choose intermediate levels as complexity, uncertainty, blast radius, or open-ended reasoning rises.
If an adapter lacks `xhigh`, cap at its highest supported non-`max` level rather than silently omitting the intent.
Never select `max` through this fallback; only an explicit per-task or standing captain preference permits it.

The explicit native `ultra` value follows the model-scoped refusal contract in `../../../bin/fm-harness.sh validate-native-effort`; it is never silently omitted or mapped to a Pi level.
[`configuration.md`](../../../../../docs/configuration.md#crew-dispatch-profiles-configcrew-dispatchjson) owns backend-specific refusal or omission behavior for other effort values, including harnesses with no verified interactive effort flag.
Polytoken uses its [model-scoped selectable-reference contract](../harness/polytoken.md) instead of record-and-omit.

## Harness and provider identity

Harness identity is independent of model provider.
`harness=pi` with `model=xai/grok-*` is Pi using xAI, not standalone Grok Build, and does not require Grok CLI login.
`harness=cursor` with `model=cursor-grok-4.5-*` is Cursor routing a Grok model, not `harness=grok`.

No script resolves credential provenance for you.
Establish it from the tool's discovery surface and `quota-axi auth --json` per-provider sources, and show the reasoning rather than inferring it from a name.

## Discovery

Treat model and provider knowledge as current discovery, not a permanent namespace or mapping.
Use the selected tool reference's authoritative surface in the current authenticated environment because availability changes by version, account, and configuration.

For an unfamiliar namespace, establish support and provider identity from that harness's CLI help, model listing, or current documentation.
An account-reaching listing that omits a model is concrete unsupported evidence; block the candidate and quote it.
An unreachable surface establishes nothing; report uncertainty instead of a verdict.

For a matched profile array, return to `quota-array-dispatch` only after establishing every candidate's harness support, provider relationship, and uncertainty.
