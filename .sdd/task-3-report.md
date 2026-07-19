# Task 3: socket.lua - Report

## Status: DONE

## What Was Implemented

- `lua/codex-ide/socket.lua` — thin wrapper over `vim.uv` Unix domain sockets, framing every message through `codex-ide.frame`. Implements:
  - `M.listen(path, on_message, on_connect, on_disconnect) -> server_handle, err`
  - `M.connect(path, on_message, on_connect, on_disconnect) -> client_handle, err`
  - `M.send(handle, conn_id, message)`
  - `M.close(handle)`

  Implementation matches the brief's code exactly, character-for-character. No changes were needed to it during this task — the bug found during implementation (see below) was in the **test file**, not in `socket.lua`.

- `tests/socket_spec.lua` — 4 test cases per the brief, covering: server/client message round-trip, EADDRINUSE-style bind failure, connect failure to a non-listening path, and on_disconnect on peer close.

## Root Cause of Initial Test Failure (Lua scoping gotcha)

While implementing, Test 1 ("lets a client connect to a listening server and exchange one message each way") consistently failed with:

```
attempt to index local 'handle' (a nil value)
```

inside `M.send`, triggered from the server's `on_message` callback trying to call `socket.send(server, conn_id, { pong = true })`.

Root cause: the original test wrote

```lua
local server = socket.listen(sock_path, function(conn_id, message)
  socket.send(server, conn_id, { pong = true })  -- captures the WRONG `server`
end)
```

In Lua, `local x = expr` only brings `x` into scope *after* the statement completes. A closure defined *inside* `expr` that references `x` captures whatever `x` meant *before* this statement — here, since there's no enclosing local `server`, it captures the **global** `server`, which is `nil`. It does not see the local being declared.

I independently debugged this via extensive tracing (raw `vim.uv` scripts, confirming callbacks did fire, confirming `server` was non-nil right after the assertion, confirming the bug persisted even after removing `vim.schedule`) before the coordinator confirmed the same root cause with a minimal repro:

```
local function make(cb) return { called = false, cb = cb } end
local result = make(function() print('inside closure, x =', tostring(x)) end)
x = 'global'
local x = 'local'
result.cb()
-- inside closure, x =    global
```

### Fix Applied

Forward-declare `server` before the `socket.listen(...)` call so the closure captures the already-in-scope local (which holds the correct value by the time the callback actually fires):

```lua
-- NOTE: `server` must be forward-declared before the socket.listen()
-- call, not combined into one `local server = socket.listen(...)`
-- statement. Lua's `local x = expr` only brings `x` into scope *after*
-- the statement -- a closure inside `expr` that references `x` would
-- otherwise capture whatever `x` meant beforehand (an outer local, or
-- nil/global), never the variable being declared. Verified empirically:
-- this exact pattern silently captures global `server` (nil) instead.
local server
server = socket.listen(sock_path, function(conn_id, message)
  server_received = message
  socket.send(server, conn_id, { pong = true })
end)
assert.is_not_nil(server)
```

This was applied to `tests/socket_spec.lua` only. `lua/codex-ide/socket.lua` required no changes.

## TDD Evidence

### RED: module not found (before any implementation)

Command:
```bash
cd ~/projects/codex-ide.nvim && nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/socket_spec.lua')" -c "qa!" 2>&1
```

Output (relevant excerpt):
```
Error in command line:
E5108: Lua: ...busted.lua:268: tests/socket_spec.lua:2: module 'codex-ide.socket' not found:
	no field package.preload['codex-ide.socket']
	no file './codex-ide/socket.lua'
	...
```
Expected and correct — `lua/codex-ide/socket.lua` did not exist yet.

### RED (secondary, unexpected): scoping bug surfaced after implementation

After implementing `socket.lua` per the brief and running with the original (unfixed) test:
```
Success: 3
Failed : 1
Errors : 0

Fail || codex-ide.socket lets a client connect to a listening server and exchange one message each way
    tests/socket_spec.lua:35: attempt to index local 'client_received' (a nil value)
```
with the underlying cause:
```
vim.schedule callback: .../lua/codex-ide/socket.lua:123: attempt to index local 'handle' (a nil value)
```
This was expected once diagnosed (see root cause above) — not a failure of `socket.lua`, but of the test's closure-capture pattern.

### GREEN: all tests pass after fixing the test file

Command:
```bash
cd ~/projects/codex-ide.nvim && nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/socket_spec.lua')" -c "qa!" 2>&1
```

Ran 3 times in a row to rule out flakiness given this is real async socket I/O:

Run 1:
```
Success || codex-ide.socket lets a client connect to a listening server and exchange one message each way
Success || codex-ide.socket reports EADDRINUSE-style failure when the path is already bound
Success || codex-ide.socket reports failure when connecting to a path nothing is listening on
Success || codex-ide.socket calls on_disconnect when the peer closes

Success: 4
Failed : 0
Errors : 0
```

Run 2: identical (4/4 success, 0 failed, 0 errors).
Run 3: identical (4/4 success, 0 failed, 0 errors).

Output was pristine on all three runs — no stray warnings, no error noise.

### Full suite sanity check

Also ran the other two existing spec files (unaffected by this task, run to confirm no regressions):
```
tests/context_spec.lua -> Success: 9, Failed: 0, Errors: 0
tests/frame_spec.lua   -> Success: 7, Failed: 0, Errors: 0
tests/socket_spec.lua  -> Success: 4, Failed: 0, Errors: 0
```
Total: 20/20 passing across the whole suite.

## Files Changed

- Created: `/Users/ivo/projects/codex-ide.nvim/lua/codex-ide/socket.lua` (matches brief exactly, unmodified)
- Created: `/Users/ivo/projects/codex-ide.nvim/tests/socket_spec.lua` (matches brief's updated version, with the forward-declare fix for `server` in Test 1)

## Commit

`7fc6603` — "Add socket.lua: framed Unix domain socket server/client"
```
2 files changed, 235 insertions(+)
create mode 100644 lua/codex-ide/socket.lua
create mode 100644 tests/socket_spec.lua
```

## Self-Review

**Completeness:** All four interface functions (`M.listen`, `M.connect`, `M.send`, `M.close`) implemented per spec. All 4 test cases from the brief present and passing.

**Quality:** Implementation is the brief's verified code, unmodified. Test file matches the brief's corrected version, with the scoping-gotcha comment preserved so future readers understand why the forward-declare is necessary (it's non-obvious and easy to "clean up" back into the buggy one-liner).

**Discipline:** No scope creep — did not touch `frame.lua` or `context.lua`, did not add extra features beyond the specified interface.

**Testing:** Followed TDD: wrote failing test first (module-not-found), implemented, hit a second, unexpected failure (the scoping bug), diagnosed it down to the exact Lua semantics before external confirmation arrived, applied the minimal fix (test-only), reran 3x clean. Test output pristine on every green run.

## Issues or Concerns

None. The one hiccup (Test 1's closure-capture bug) was in the test code as originally drafted in the plan/brief, not in the `socket.lua` implementation; it has since been corrected in both the brief and my test file, with an explanatory comment left in place. No open concerns about correctness of the shipped `socket.lua`.
