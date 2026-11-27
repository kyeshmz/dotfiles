---
name: fable-opus-handoff
description: Worktree-isolated plan→implement handoff — Fable 5 (the session model) plans, Opus implements via per-dispatch model override. Branches off origin/main into a fresh worktree, runs the project's verification there, fixes what it finds, opens the PR, and removes the worktree only once the PR exists. Load when the user asks for a "fable to opus handoff", "plan on fable / implement on opus", or any plan→implement handoff that should branch, test, PR, and clean up its own worktree.
---

# Fable plans, Opus implements, worktree lifecycle

The entire run happens on a dedicated branch in a dedicated worktree. The session's checkout — whatever branch it is on, however dirty — is never touched. The worktree is removed at exactly one point: **after the PR URL exists**. Never before. Invoking this skill is the user's standing instruction to create the worktree at the start, commit on its branch, open the PR, and remove the worktree at the end — no per-step permission asks for those.

## Model split — the one rule

- Planning, dispatch, test triage, PR authoring: the **session model (Fable 5)**. The `planner` agent inherits it — never pass a `model` to the planner.
- Every `implementer` dispatch: **`model: "opus"`** on the Agent call. This is the sanctioned per-invocation override; never edit an agent definition to hardcode a model — they are engine-agnostic by construction (see `~/.claude/commands/pipeline.md`).
- When the planner does the dispatching (the normal case), its prompt must carry the override verbatim: *"Dispatch every implementer with `model: "opus"` on the Agent call."*

## Stage 1 — Branch off into a worktree

1. `git fetch origin` so the base is current.
2. `EnterWorktree` with a short task-slug `name`. The default `worktree.baseRef` (`fresh`) branches from `origin/<default-branch>` — exactly right: the session's checked-out branch and dirty files are irrelevant to the new branch.
3. The session cwd is now the worktree. Confirm with `git rev-parse --show-toplevel`, then rename the auto-created branch to the conventional name: `git branch -m <feat|fix|chore>/<task-slug>`.
4. A fresh worktree has none of the checkout's ignored files. Recreate what verification needs, from the main checkout:
   - `pnpm install` (store-linked, fast) — or the project's equivalent.
   - Copy the gitignored `.env` files tests read. For outdraw: `packages/trpc/.env`, `apps/vite/.env`, `apps/electron-vite/.env`.

**Subagent gotcha:** subagents inherit the session cwd, which is now the worktree — but every dispatch prompt should still state the absolute worktree root and keep all paths under it. A past run had subagents editing the main checkout while the worktree sat untouched; a pre-flight `git rev-parse --show-toplevel` in the dispatch's verification list catches this.

## Stage 2 — Plan (Fable)

Launch the `planner` agent with the task verbatim plus any conversation context that bears on it, per the `handoff-contract` skill. The plan lands at `<worktree>/.plans/<task-slug>.md`. Add to the planner's prompt: the absolute worktree root, and the implementer model override from above.

If the planner declines (returns a one-line instruction because the change is too small to plan), implement it directly in the worktree yourself — Stages 1, 4, 5, and 6 still apply in full. A small diff earns a small plan, not an exemption from testing or cleanup.

## Stage 3 — Implement (Opus)

The planner dispatches `implementer` phase by phase, each with `model: "opus"`. Commits land on the worktree branch as phases complete — authorized here because the flow ends in a PR; that authorization does not extend to the session checkout or any other branch.

## Stage 4 — Test, and fix what the tests find

Run the project's verification **in the worktree**, per its CLAUDE.md. For outdraw:

- `pnpm typecheck` and `pnpm lint`
- Targeted backend integration tests: `cd packages/trpc && pnpm test:integration`, or a single file via `vitest run <path>` — these need the copied `.env` and the real dev DB.
- Local multiplayer E2E via the project's `run-multiplayer-e2e` skill when the change touches game flow or transport.
- The CI full-game E2E is opt-in via the `run-e2e` label — **never add that label**; write "not run" in the PR and let the author decide.

Failures enter the fix loop: send findings back to the planner to append a remediation phase (dispatched to an Opus implementer), or fix directly if it is a one-liner. Re-run until green, at most 3 rounds. Still red after 3 — stop and report; do **not** open a PR on failing checks, and do **not** delete the worktree.

Record every command run and its result verbatim — the PR body needs it.

## Stage 5 — PR

1. `git push -u origin <branch>` from the worktree.
2. `gh pr create` — `--body` bypasses the PR template, so fill its sections in manually per the project's PR rules: UI change → before/after screenshots; logic-only → named commands with results; anything unverified → an explicit `Not tested:` line.
3. Do not merge, and add no labels (especially not `run-e2e`) unless the user asked.

## Stage 6 — Delete the worktree (only now)

Preconditions, all verified in the worktree:

1. The PR URL exists.
2. The plan file is archived out of the worktree — it is untracked, so it would otherwise block removal or be destroyed with it: `mkdir -p <main-checkout>/.plans/archive && mv .plans/<task-slug>.md <main-checkout>/.plans/archive/`.
3. `git status --porcelain` is empty.
4. `git rev-parse HEAD` equals `git rev-parse @{u}` — every commit is on the remote.

Then `ExitWorktree` with `action: "remove"`. It will refuse because the branch has commits not on the original branch — expected: those commits live on the remote behind the PR, so re-invoke with `discard_changes: true`. That is the **only** pre-authorized use of `discard_changes: true`; if the refusal lists anything the preconditions don't account for (uncommitted files, unpushed commits), stop and show the user instead of forcing.

The local branch is deleted with the worktree; the PR tracks the remote branch, which is the durable copy.

## If it goes wrong

On any dead end — planner escalates a blocker, tests won't go green, push rejected — leave the work intact: `ExitWorktree` with `action: "keep"`, then report the worktree path, the branch name, and where things stand so the user can resume. Worktree deletion is exclusively a success-path action, gated on the PR existing.
