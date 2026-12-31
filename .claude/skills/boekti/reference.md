# Boekti flow: reference

Read this only when the skill points here.

## Ticket

- Titles, epics too: `[Module] : Description`, e.g. `[Loyalty] : Bonus points by payment method`.
  Module in Title Case: reuse the names the project has. The description starts with a capital. No FEAT,
  FIX or CHORE: the type field says that.
- **Epics:** one for each module. Every other ticket stands under the epic of its module (`parent`); a new
  module gets its epic first.
- **Dates:** start and due are never left empty. Nobody said the due date? Estimate it, with
  `due_is_estimate`. Boekti fills in the start when work begins and the due date when it is done.
- Status names, labels and people are the project's own: `list_projects` with the project shows them.
- `save_item` keeps what a person set and names it in `kept`: tell the person, do not force it.
- Fill what you can support: type, priority, parent epic, labels, dates, and the description with what
  done means. `missing` in the answer names what is still empty.
- Running as a subagent: the session that started you owns the ticket. Do not read, change or comment on
  it; report back to that session.

## Planning and PRD

1. **Look before you ask:** the ticket, `recall`, the owning wiki page and the connected code.
2. **Ask, never assume:** never invent business rules, permissions, money or points math, state changes or
   UI layouts. Say what you understood in under 100 words, then ask 3 to 5 questions on what is open:
   - **Scope:** the smallest complete v1, and what is out.
   - **Actors and tenancy:** the permission key (never a role name) and the tenant scope.
   - **User flow:** entry point, URL query state, and the two empty states ("none yet", "none matching").
   - **Data:** tables, states and invariants; no floats for money; balances change in SQL.
   - **Failure:** idempotency, cancel, concurrent edits, error codes.
   - **Side effects:** audit, notifications and jobs in the same transaction.
   - **Trade-offs:** with 2 or 3 valid designs, show them and let the person pick.
3. **Plan by slice:** the exact files from database to service, API, UI, tests and docs. Wait for approval.

## Docs rules

- **Read:** find a page with `recall`, or `list_pages` for a title or path. `read` it with `outline: true`,
  then the one `section` you need. Do not read a page twice in a session.
- A `docs/...md` path in code names a wiki page: `list_pages` with `q`, the path in the pushed
  folder (`api/errors.md`).
- **Write:** one topic per page, a one-sentence summary first, current state only. Over about 1,500 words,
  split by topic. Link instead of repeating. Tables and bullets over prose. Point at code as `path:line`.
- **Decisions:** a row in the project's decision log: what, why, alternatives, one or two sentences each.
- **Places:** top folders are `product`, `features`, `architecture`, `guides`, `decisions`, `research` and
  `plans`, and no others. What people outside read stands in `shared`. Rules a user can notice go to
  `features`, how it works inside to `architecture`, steps to `guides`.
- **Names:** folders and files in lowercase kebab-case, folders at most 3 levels with a `README.md`, no
  dates or version numbers. Titles in sentence case, at most 6 words, unique in the space.
- `boekti docs pull <dir>` writes the pages to files, `boekti docs push <dir>` sends them back.

## When something is off

- No brief at session start: `boekti brief` says why, mostly that nobody is logged in
  (`boekti login <address>`). Work continues without it.
- Codex and OpenCode read the token from the variable `BOEKTI_TOKEN`. Never write it into a file of the
  repository.
