# Task 5 Report: router.lua

## What I implemented

`lua/codex-ide/router.lua` — pure in-process message-routing logic for codex-ide.nvim:

- `M.new()` — constructs a fresh router instance with its own `clients` registry and `pending` discovery-tracking table (state on the instance, not module-level).
- `Router:register(send) -> conn_id` — registers a connection with a `send` callback, assigns it an id like `nvim-1`, `nvim-2`, ...; starts `initialized = false`.
- `Router:unregister(conn_id)` — drops a connection from the registry.
- `Router:handle_message(conn_id, message, respond)` — dispatches on `message.type`/`message.method`:
  - `request` with `method == "initialize"` → marks the connection initialized, responds with `{ resultType = "success", result = { clientId = conn_id } }`.
  - any other `request` → runs discovery: if no initialized clients are registered, immediately responds `no-client-found` via `respond`; otherwise broadcasts a `client-discovery-request` to every initialized client and parks the original request + `respond` callback in `pending`, keyed by a fresh discovery UUID.
  - `client-discovery-response` → on `canHandle = true`, forwards the real request (with a new UUID) to that client and re-keys the pending entry under the forward id; on `canHandle = false`, removes that client from the `awaiting` set, and once no one is left awaiting, replies `no-client-found` to the original caller.
  - `response` (i.e., a reply to a request the router itself forwarded) → looks up the pending entry by `requestId`, rewrites `requestId` back to the original caller's id, and relays it via the original `respond`.

This implements the **design decision** from the brief: a `request` (other than `initialize`) from an *unregistered* connection is treated as a one-shot external caller (the real Codex CLI dialing in once per `/ide` invocation) — the router runs discovery against currently-registered, initialized clients and forwards the answer straight back via `respond`, without ever registering the caller. Connections that send `initialize` first become long-lived peers in the discovery pool.

## TDD Evidence

### RED

Command:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/router_spec.lua')" \
  -c "qa!" 2>&1
```

Output (relevant excerpt):
```
Error in command line:
E5108: Lua: ...lua/plenary/busted.lua:268: tests/router_spec.lua:1: module 'codex-ide.router' not found:
	no field package.preload['codex-ide.router']
	no file './codex-ide/router.lua'
	...
```

Expected and confirmed: the test file requires `codex-ide.router`, which did not exist yet, so the whole spec file fails to load. This is the expected RED state before any implementation.

### GREEN

Same command, after writing `lua/codex-ide/router.lua`:

```
========================================
Testing: 	tests/router_spec.lua
Success	||	codex-ide.router assigns a clientId on initialize
Success	||	codex-ide.router replies no-client-found when no client can handle the workspaceRoot
Success	||	codex-ide.router broadcasts discovery to registered clients and forwards to the one that can handle it

Success: 	3
Failed : 	0
Errors : 	0
========================================
```

3/3 passing, output pristine (no warnings/noise).

### Full suite (regression check)

Ran each spec file individually (plenary busted doesn't support directory globs via `.run()` in this setup):

```
context_spec.lua  -> Success: 9, Failed: 0, Errors: 0
frame_spec.lua    -> Success: 7, Failed: 0, Errors: 0
role_spec.lua     -> Success: 3, Failed: 0, Errors: 0
router_spec.lua   -> Success: 3, Failed: 0, Errors: 0
socket_spec.lua   -> Success: 4, Failed: 0, Errors: 0
```

All 26 tests across the suite pass; router.lua did not affect any other module (it has no dependency on frame/socket/context/role and nothing else yet depends on it).

## Files changed

- `lua/codex-ide/router.lua` (new, 159 lines)
- `tests/router_spec.lua` (new, 122 lines)

## Self-review findings

- Verified the code against both known bug classes flagged in the task:
  1. Closure-captures-stale-local: `next_client_num` (in `M.new()`) closes over `next_id`, but `next_id` is declared on its own `local next_id = 1` statement *before* the table constructor that defines the closure — not the `local x = f(function() ... x ... end)` shape that captures a stale nil. The counter correctly increments across calls (confirmed by test 3, where client A gets `nvim-1` and client B gets `nvim-2`, and both ids are used correctly for the rest of that test).
  2. Assuming an async callback has already fired: not applicable — every function in this module (`_handle_initialize`, `_handle_incoming_request`, `_handle_discovery_response`, `_handle_forwarded_response`) calls `respond`/`send` synchronously within the same call stack as `handle_message`. No `vim.schedule`, timers, or other deferred execution appears anywhere in this module.
- Minor limitation (not a spec violation): `unregister` does not purge that connection's id from any `pending[...].awaiting` sets it may be part of. If a registered client disconnects mid-discovery (after being sent a `client-discovery-request` but before answering), the pending entry's `awaiting` table keeps a phantom entry for it, and `next(pending.awaiting) == nil` will never become true from that alone if it's the last one owed an answer — the external caller could hang without a `no-client-found` fallback. The brief's interface spec doesn't mention this interaction (register/unregister vs. in-flight discovery), and no test covers it, so I implemented exactly what was specified rather than guessing at additional behavior. Flagging it here for awareness/future work rather than silently fixing scope the brief didn't ask for.
- Code matches the brief's provided implementation verbatim; no deviations were needed.

## Issues or concerns

None blocking. The one item noted above (unregister vs. in-flight discovery) is a design gap in the spec itself, not something I introduced — worth a follow-up task or a note in the design spec if it matters for the real socket-close path, but out of scope for what Task 5 asked for.

---

## Addendum: code review fix (post-approval)

Code review approved Task 5 but raised one Important finding: the "minor limitation" flagged in my self-review above (`unregister` not touching `self.pending`) is a real bug with two concrete hang scenarios, and matters because Task 7 will call `unregister` for real on socket disconnect — a normal occurrence (someone closes their editor mid-request). Fixed per reviewer instructions.

### The bug

`Router:unregister(conn_id)` only did `self.clients[conn_id] = nil`, never touching `self.pending`:

1. **Mid-discovery disconnect:** if client B is the last client still owed a discovery answer (`pending[req_id].awaiting[B] = true`) and B disconnects before responding, nothing removes B from `awaiting`, so `next(pending.awaiting) == nil` never becomes true. The external caller's `respond` is never called — permanent hang, leaked `pending` entry.
2. **Disconnect after forwarding:** if the request was already forwarded to B (re-keyed under `forward_id`, with `pending.forwarded_to = B`) and B disconnects before answering the *forwarded* request, `_handle_forwarded_response` simply never fires for that requestId — same silent hang.

### Investigation before fixing

Per the reviewer's caution about a pending entry possibly being reachable under two live keys simultaneously (the original discovery requestId and the re-keyed forward_id), I re-read `_handle_discovery_response` closely (lines 99-130) rather than assuming. Confirmed: when a client answers `canHandle = true`, the same code path that does `self.pending[forward_id] = pending` (line 111) also does `self.pending[message.requestId] = nil` (line 112) in the same function call — so the old discovery key is deleted at the exact moment the new forward key is created. A logical pending entry is therefore reachable under exactly one live key in `self.pending` at any time; no risk of resolving the same logical entry twice when scanning `self.pending` by key.

### The fix

`Router:unregister` now, after clearing `self.clients[conn_id]`, snapshots `self.pending`'s keys (since the loop body mutates `self.pending`), then for each pending entry:
- If `pending.forwarded_to == conn_id` (request already forwarded to the now-disconnecting client): resolve immediately.
- Else if `conn_id` is present in `pending.awaiting`: remove it; if that empties `awaiting`, resolve.
- "Resolve" means: delete the entry from `self.pending` under its current key, then call `pending.respond` with `{ type = "response", requestId = pending.original.requestId, resultType = "error", error = "no-client-found" }` — the same shape `_handle_discovery_response` already uses for the "nobody could handle it" case.

### New tests

Added two tests to `tests/router_spec.lua`:

1. `"resolves the pending request with no-client-found when the last awaited client disconnects mid-discovery"` — registers clients A and B, external request triggers discovery to both, A answers `canHandle: false`, then B (the sole remaining awaited client) is unregistered without ever answering. Asserts the external caller receives exactly one response: `resultType = "error"`, `error = "no-client-found"`, correct original `requestId`.
2. `"resolves the pending request with no-client-found when the client disconnects after being forwarded the request"` — registers one client, it answers `canHandle: true` (request forwarded to it, re-keyed under `forward_id`), then it's unregistered before ever answering the forwarded request. Asserts the external caller still receives a `no-client-found` error rather than hanging with no response.

### TDD evidence for the fix

**RED (tests fail without the fix):** stashed only `lua/codex-ide/router.lua` (keeping the new tests), reran `tests/router_spec.lua`:

```
Fail	||	codex-ide.router resolves the pending request with no-client-found when the last awaited client disconnects mid-discovery
            tests/router_spec.lua:160: Expected objects to be equal.
            Passed in:   (number) 0
            Expected:    (number) 1
Fail	||	codex-ide.router resolves the pending request with no-client-found when the client disconnects after being forwarded the request
            tests/router_spec.lua:207: Expected objects to be equal.
            Passed in:   (number) 0
            Expected:    (number) 1

Success: 	3
Failed : 	2
Errors : 	0
```

Confirms `#ext_sent == 0` (external caller never got a response) prior to the fix — a genuine hang, not a vacuous test.

**GREEN (after restoring the fix):**

```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/router_spec.lua')" \
  -c "qa!" 2>&1
```

```
Success	||	codex-ide.router assigns a clientId on initialize
Success	||	codex-ide.router replies no-client-found when no client can handle the workspaceRoot
Success	||	codex-ide.router broadcasts discovery to registered clients and forwards to the one that can handle it
Success	||	codex-ide.router resolves the pending request with no-client-found when the last awaited client disconnects mid-discovery
Success	||	codex-ide.router resolves the pending request with no-client-found when the client disconnects after being forwarded the request

Success: 	5
Failed : 	0
Errors : 	0
```

5/5 passing, output pristine.

**Full suite regression check** (all spec files run individually, as in the original report):

```
frame_spec.lua    -> Success: 7,  Failed: 0, Errors: 0
context_spec.lua  -> Success: 9,  Failed: 0, Errors: 0
socket_spec.lua   -> Success: 4,  Failed: 0, Errors: 0
role_spec.lua     -> Success: 3,  Failed: 0, Errors: 0
router_spec.lua   -> Success: 5,  Failed: 0, Errors: 0
```

All 28 tests across the suite pass.

### Files changed (this addendum)

- `lua/codex-ide/router.lua` (modified: `Router:unregister` now scans and resolves in-flight `self.pending` entries affected by the disconnecting client)
- `tests/router_spec.lua` (modified: 2 new tests added, 5 total)

### Commit

`7e5bf7e` — "Fix router.lua: resolve in-flight pending discovery on client unregister" (new commit, not an amend, per reviewer instruction)

### Remaining concerns

None. The two Minor findings from the review (dead-looking `forwarded_to`/`forwarded_request_id` fields, no explicit self-discovery exclusion) required no action per the reviewer's own note — the first resolved itself once `unregister` started reading those fields, and the second was already fine as-is.
