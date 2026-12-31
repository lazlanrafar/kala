---
name: boekti
description: Boekti ticket, planning, wiki docs, memory and credential and release flow for this repo. Use when starting a ticket, clarifying scope or planning a feature (ask, never assume), naming a branch or commit, needing or changing project docs, saving a project fact or a credential, deploying to production, or when finishing.
---

# Boekti flow

Tickets, wiki, memory and credentials are in Boekti (MCP server `boekti`). `.boekti.json` names the
project. The session starts with its brief, so do not ask for it again.

Record everything there at the moment it happens, without being asked. Nothing waits for the end.

## Start
1. `read` the ticket once by its key. No key: look with `list_items`, else make one with `save_item`
   ([titles and fields](reference.md#ticket)). Then set its status and `start_date`.
   While you work, move the status the moment it changes: waiting, in review, done.
2. Branch `<KEY>-short-slug`. Every commit message names the key.

## Plan and scope (ask, never assume)
- `recall` first (send 2 or 3 phrasings), and read the connected code. Do not ask what they answer.
- If scope, user flow, permission, data invariant or edge case is open, **stop and ask the person**:
  3 to 5 concrete questions, each with a recommended option and its trade-off.
- For work over several files, list the files and get approval before coding
  ([planning](reference.md#planning-and-prd)).

## Docs
- When behavior changes, update the owning page with `save_page` in the same task: the `id` and the
  `version` you read, and one `section` when only that changes.
- Read and write by the [docs rules](reference.md#docs-rules). Never preload docs.

## Memory
- `recall` when a task starts, and before you ask or decide.
- `remember` at once, without asking, what the user decides, prefers or corrects, and what the repo cannot
  tell. Replace a fact that is no longer true with `supersedes`. The log and undo are the safety.

## Credentials
- Every credential you create, get or find goes to the vault in the same task:
  `boekti secret save <title> --field name=@file`, or `save_secret` when it is only in the conversation.
- Need one? Look there before you ask: `boekti secret read <title> --out <file>`. Add `--crucial` when you
  save what could cost everything (a root key, an owner login, a live payment key): agents then cannot
  read it. Never put a value in a committed file, a ticket, a page, a memory or a comment.

## Release
- Each time something goes to production: `save_release` with status `released` and what changed for the
  people who use it, with the commit or tag. Then `save_item` with the keys that went out and `release`.
- Name it by the version, else by the day (`2026-12-23`). A planned one is the same call with `planned`.
- A deploy that failed or was rolled back is a comment on the ticket, not a release.

## Finish
1. Run the tests, e2e too when a screen changed.
2. Set the status and `due_date` with `save_item`.
3. One `comment`: what changed, the proof (commit, test output), what is left. `link` the pull request,
   the page and related tickets.
