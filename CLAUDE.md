<!-- boekti:start -->
## Boekti

Tickets, wiki, memory and credentials of this repository are in Boekti (MCP server `boekti`). Its project is `KALA`; `.boekti.json` says so to the tools.

Record everything there, at the moment it happens and without being asked:

- **Memory:** `recall` when a task starts, and before you ask or decide. `remember` at once, without asking, what the user decides, prefers or corrects, and what you learn that the code cannot tell; replace what is no longer true (`supersedes`). Not what the repository or a ticket says already, and no memory file of your own.
- **Work:** always on a ticket. Find it with `list_items` or make it with `save_item`, and fill every field you can support, dates too (an estimate will do). Its title is `[Module] : Description`, such as `[Loyalty] : Bonus points by payment method`: reuse the modules the project has, without FEAT or FIX. Move its status when you start, when it waits and when it is done, not all at the end: Boekti then fills in a start or due date you left out. `comment` the result with its proof, and `link` its pull request, page and related tickets. `boekti file attach <ticket> <file>` adds a screenshot or log, `boekti file get <id> --out <file>` opens one that `read` names. A document about the project, such as a contract, goes in its Documents tab: `boekti document add <file>`.
- **Production:** each time something goes live, `save_release` with status `released` and what changed, then put the tickets that went out in it with `save_item` (`release`).
- **Docs:** when behavior changes, update its page with `save_page`, or in `docs/` where that is the source.
- **Designs:** when the user asks for a screen, mockup, prototype or redesign, or for work on its comments, use the skill `boekti-design` before you write anything.
- **Credentials:** every password, key or token that you make, get or find goes in the vault at once: `boekti secret save <title> --field name=@file`, or `save_secret` when it is only in the conversation. Never in a committed file, a ticket, a page, a comment or a memory. Agents may read what is there with `boekti secret read <title> --out <file>`, so look there before you ask for one. Add `--crucial` only for what could cost everything, such as a root key.
- **Skills:** read `.agents/skills/<name>/SKILL.md` (the same as in `.claude/skills/`) when a task fits its name and your tool did not load it.
<!-- boekti:end -->
