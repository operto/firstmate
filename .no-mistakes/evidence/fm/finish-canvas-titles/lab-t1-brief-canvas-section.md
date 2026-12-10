# Canvas kanban card
This home shows your work as a node on the nodeterm canvas; keep its kanban card current, and move only your own card.
When you start work, run `FM_HOME='/private/var/folders/0f/b7rnfrkd74z7rg6_9cy7dw1m0000gn/T/fm-lab.kyBlRH' FM_STATE_OVERRIDE='/private/var/folders/0f/b7rnfrkd74z7rg6_9cy7dw1m0000gn/T/fm-lab.kyBlRH/state' FM_CONFIG_OVERRIDE='/private/var/folders/0f/b7rnfrkd74z7rg6_9cy7dw1m0000gn/T/fm-lab.kyBlRH/config' '{run-worktree}/bin/fm-nodeterm-canvas.sh' card 'lab-t1' 'In Progress'`.
When your PR or ready branch is ready for review, just before you append that `done`, run `FM_HOME='/private/var/folders/0f/b7rnfrkd74z7rg6_9cy7dw1m0000gn/T/fm-lab.kyBlRH' FM_STATE_OVERRIDE='/private/var/folders/0f/b7rnfrkd74z7rg6_9cy7dw1m0000gn/T/fm-lab.kyBlRH/state' FM_CONFIG_OVERRIDE='/private/var/folders/0f/b7rnfrkd74z7rg6_9cy7dw1m0000gn/T/fm-lab.kyBlRH/config' '{run-worktree}/bin/fm-nodeterm-canvas.sh' card 'lab-t1' 'In Review'`; on a board with no In Review column it leaves the card in In Progress.
Never move your card to Done: done stays human.
The command finds your node from this task's own record; never pass `$NODETERM_NODE_ID` or another node id, because in your window that variable can name firstmate's own node rather than yours.
Both moves are best-effort: if the command prints a note, carry on with the task.
