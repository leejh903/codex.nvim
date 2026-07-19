# Task 7 Report: init.lua — wiring it all together

## What I implemented

- `lua/codex-ide/init.lua` — the `require("codex-ide")` entry point. Wires
  `role.lua` (router/client acquisition), `router.lua` (in-process
  discovery/forwarding logic), and `client.lua` (workspaceRoot matching +
  ide-context assembly) together over real Unix domain sockets via
  `socket.lua`. Exposes `M.setup(opts)`, `M.start()`, `M.stop()`,
  `M.status()`, and registers `:CodexIdeStart`/`:CodexIdeStop`/`:CodexIdeStatus`
  user commands.
- `plugin/codex-ide.lua` — guard-only plugin bootstrap file (no `setup()`
  call; that's the user's job per Task 11).
- `tests/init_spec.lua` — three end-to-end tests exercising real socket I/O:
  router answering a raw external `ide-context` request, `stop()` clearing
  all sessions, and client-branch behavior (sends `initialize` handshake)
  when the socket path is already bound by another process.

Implementation matches the brief's code verbatim (the brief's draft had
already incorporated both prior bug fixes: async `on_result` in `role.lua`,
and the client branch actually sending `initialize` over the socket). Before
implementing I read `role.lua`, `router.lua`, `client.lua`, and `socket.lua`
in full to confirm every consumed interface (`role.acquire`'s 4-arg async
signature, `router.new`/`register`/`handle_message`,
`client.handle_discovery_request`/`handle_ide_context_request`,
`socket.listen`/`connect`/`send`/`close`) matches exactly what init.lua
calls — no mismatches found.

## What I tested and results

Ran the task's own test file 6 times in a row (once for initial GREEN
verification, then 5 more repeats) to check for flakiness in the first
real end-to-end async socket path in this plan. All 6 runs: `Success: 3,
Failed: 0, Errors: 0`, output pristine, no timing issues observed.

Then ran the full test suite (all 7 spec files, 39 tests total) to confirm
no regressions:

```
client_spec.lua:  Success: 8, Failed: 0, Errors: 0
context_spec.lua: Success: 9, Failed: 0, Errors: 0
frame_spec.lua:   Success: 7, Failed: 0, Errors: 0
init_spec.lua:    Success: 3, Failed: 0, Errors: 0
role_spec.lua:    Success: 3, Failed: 0, Errors: 0
router_spec.lua:  Success: 5, Failed: 0, Errors: 0
socket_spec.lua:  Success: 4, Failed: 0, Errors: 0
```

All green, all pristine.

## TDD Evidence

### RED

Command:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/init_spec.lua')" \
  -c "qa!" 2>&1
```

Output (before `lua/codex-ide/init.lua` existed):
```
Error in command line:
E5108: Lua: ...ocal/share/nvim/lazy/plenary.nvim/lua/plenary/busted.lua:268: tests/init_spec.lua:1: module 'codex-ide' not found:
	no field package.preload['codex-ide']
	no file './codex-ide.lua'
	...
```

This is exactly the expected failure per the brief's Step 2 ("Expected:
`module 'codex-ide' not found`") — the test file requires `codex-ide` before
any implementation exists, so the failure is a missing-module error, not a
logic bug or typo.

### GREEN

Command:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/init_spec.lua')" \
  -c "qa!" 2>&1
```

Output (after implementing `lua/codex-ide/init.lua` and
`plugin/codex-ide.lua`):
```
========================================
Testing: 	tests/init_spec.lua
Success	||	codex-ide.init start() becomes router on a fresh socket path and answers a raw ide-context request
Success	||	codex-ide.init stop() closes all handles and clears status
Success	||	codex-ide.init start() becomes a client and sends initialize when the path is already bound

Success: 	3
Failed : 	0
Errors : 	0
========================================
```

Matches the brief's Step 5 expectation (`Success: 3`, `Failed: 0`,
`Errors: 0`) exactly, first try, no fix-up needed.

## Files changed

- Created: `/Users/ivo/projects/codex-ide.nvim/lua/codex-ide/init.lua`
- Created: `/Users/ivo/projects/codex-ide.nvim/plugin/codex-ide.lua`
- Created: `/Users/ivo/projects/codex-ide.nvim/tests/init_spec.lua`

Commit: `bc103d2` — "Add init.lua: wire role/router/client together over real sockets"

## Self-review findings

Checked against the two recurring bug classes named in the assignment:

1. **Closure-captures-stale-local-in-same-statement**: `local loopback_id`
   is forward-declared on its own line before being assigned the result of
   `router_instance:register(...)`, whose callback references `loopback_id`
   — matches the required pattern, not the buggy one. No other
   same-statement self-referencing closures exist in the file.
2. **Assuming a callback fired synchronously when it's actually async**:
   `on_message` reads `session.role`/`session.handle` (mutable fields on the
   shared `session` table) rather than a local captured at definition time —
   this correctly handles the router-sync/client-async split. Verified by
   reading `role.lua` directly: the router branch calls `on_result`
   synchronously (bind/listen are synchronous), the client branch calls it
   asynchronously via `wrapped_on_connect`/`wrapped_on_disconnect`, both of
   which only run inside `vim.schedule`-wrapped socket callbacks.

No other issues found. No dead code, no scope creep beyond the brief, no
stray debug output. `plugin/codex-ide.lua` intentionally does not call
`setup()`, per the brief (deferred to Task 11's lazy.nvim spec).

One minor observation (not a defect, just noted for completeness): the test
sockets under `/tmp/codex-ide-init-test-*.sock` are not unlinked by
`socket.close()` — this is pre-existing behavior from `socket.lua` (Task 3),
out of scope for this task, and confirmed harmless since each test uses a
freshly randomized path (`math.random(1, 1e9)`), so stale files never
collide with `M.acquire`'s "am I first to bind" logic across runs. No
leftover `.sock` files were found after the test runs in this session
(`ls /tmp/codex-ide-init-test-*.sock` → no matches), consistent with
`uv.new_pipe`/`bind` semantics on Unix where the inode is unlinked once
the file itself is removed, or in this case simply not needed for the
assertions being made.

## Issues or concerns

None. Implementation matches the brief exactly, all interfaces verified
against actual Task 3-6 source (not assumed), tests are real end-to-end
socket I/O (no mocks), TDD was followed with a genuine RED before GREEN,
and the new async e2e path was run 6x to rule out flakiness before
committing.
