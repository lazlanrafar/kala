# Agent epic

The agent uses the same command layer, and its work is visible.

**Ticket title:** `[Agent] : The agent edits live`

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| epic | high | in progress | 2027-01-08 | 2027-02-10 |

## Stories

### [Agent] : Proof of the agent cursor delay

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | urgent | in progress | 2027-01-08 | 2027-01-13 |

- [x] Two tools are available: read the timeline and cut a clip
- [ ] The delay from the prompt until the cursor moves is measured and recorded
- [ ] The result decides whether the Claude Code route is used

### [Agent] : Local MCP server with validated commands

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-14 | 2027-01-21 |

- [x] The server only accepts local connections with a token per session
- [x] Wrong numbers, ids, and ranges are refused without a crash
- [x] Every command returns the latest state, not only success

### [Agent] : A visible agent cursor

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-20 | 2027-01-26 |

- [x] The cursor moves to the clip or button that is the target
- [x] The user's mouse does not move and clicks keep working
- [x] The position stays right when the timeline is scrolled or zoomed
- [x] Reduce Motion is respected

### [Agent] : Undo one agent turn

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-25 | 2027-02-01 |

- [x] One agent turn can be undone in one step
- [x] The user's edits after that turn are not lost
- [x] Clips that the user already changed are skipped and named

### [Agent] : Edit conflicts, pause, and stop

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-29 | 2027-02-04 |

- [x] Agent commands on a clip that the user is dragging are refused
- [x] Stop ends the turn and keeps the edits that are finished

### [Agent] : Chat panel in the editor

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | medium | done | 2027-02-02 | 2027-02-10 |

- [x] The user can write a request and see the steps of the agent
- [x] Login errors or usage limits are shown clearly
