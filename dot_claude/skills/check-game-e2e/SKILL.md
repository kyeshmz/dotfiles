---
name: check-game-e2e
description: Verify the headless full-game multiplayer E2E ("E2E Game (Headless)" / e2e-game.yml) ran and passed for a PR or branch in the outdrawai/outdraw-turbo repo. Use when asked things like "did the e2e pass", "check the game e2e", "is the full-game test green". Note the workflow is OPT-IN per PR (run-e2e label) — never add the label yourself unless the user explicitly asks.
---

# Check the headless full-game E2E

`outdrawai/outdraw-turbo` has a **headless full-game multiplayer E2E**
(`.github/workflows/e2e-game.yml`, check name **"E2E Game (Headless)"**). Since commit
`aa847774e` (2026-07-16) it is **opt-in per PR**: it only runs on PRs carrying the **`run-e2e`**
label (the exhibition sibling `e2e-exhibition.yml` needs `run-e2e-exhibition`). Unlabeled PRs
report the check as "skipped", which counts as passing — that is the expected default.

**⚠️ Do NOT add the `run-e2e` label to a PR yourself.** The suite is heavy (8-vCPU paid runner,
~7–17 min) and was made opt-in deliberately. If a change warrants a full-game run (game flow,
real-time transport, tRPC worker), *suggest* `gh pr edit <n> --add-label run-e2e` and let the
user decide; only add it on an explicit user request.

## How to check

1. Find the PR's head branch (e.g. `gh pr view <#> --json headRefName -q .headRefName`), then:
   ```
   gh run list --branch <branch> --workflow "E2E Game (Headless)" --limit 3 \
     --json databaseId,status,conclusion,headSha,event
   ```
2. Read the conclusion:
   - `success` → the gate passed. Done.
   - `skipped` → **expected and fine**: the PR doesn't carry the `run-e2e` label (the default).
     A skipped E2E job counts as passing — do not "fix" this by adding the label.
   - `failure` → investigate (next step).
3. On failure:
   - `gh run view <id> --json jobs` → find the failed step.
   - Report (per-test pass/fail + error): `gh run download <id> -n playwright-report` — the
     `playwright-report/index.html` embeds a base64 zip; extract it and read `report.json`
     (`stats` + each test's `errors[].message`).
   - Raw job log (most reliable): `gh api repos/outdrawai/outdraw-turbo/actions/jobs/<jobId>/logs`.
   - Known noise to ignore in logs: Steam/`dbus`/`steamclient` errors (headless has no Steam), and
     `Worker "outdraw-inference-development" not found` (the inference worker isn't started in CI;
     the round still resolves).

## What it covers

A full 2-player game driven by Playwright (Electron projector under xvfb via CDP + headless
Chromium players; wrangler+Vite+Electron spawned by `tests/multiplayer/server-manager.ts`; real
prod DB): lobby join → prompt-choice validity (≥1 easy / unique categories+names) → drawing →
guessing → reveal → R2 upload + stroke-JSON invariants → DB drawer/round invariants. A 2-round +
Play-Again variant and a separate exhibition workflow (`e2e-exhibition.yml`) are being added on PR #702.

## Gotchas / context
- The projector's stability + `VITE_E2E` (disables the prompt-select auto-pick timer) are E2E-gated
  in `apps/electron-vite/src/main/index.ts` and `server-manager.ts` — they do not affect production.
- To run it manually: the workflow has a `workflow_dispatch` trigger (once it's on the default branch)
  with an optional `-g` grep input.
