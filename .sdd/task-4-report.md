# Task 4: role.lua - Report

## Implementation Summary

Successfully implemented `lua/codex-ide/role.lua` with comprehensive unit tests following TDD methodology. The module decides whether a Neovim instance becomes a router (socket listener) or client (socket connector) with automatic failover handling for stale socket files.

## Files Created

1. **`lua/codex-ide/role.lua`** - Main implementation
   - Exports `M.acquire(path, callbacks, deps)` function
   - Handles three scenarios: router bind success, client connection success, and stale-socket failover
   - Properly injects dependencies for testability
   - 48 lines of clear, focused code

2. **`tests/role_spec.lua`** - Test suite
   - Provides `make_fake_socket(script)` helper for test fixtures
   - Three comprehensive tests covering all code paths
   - 103 lines of clear test code

## TDD Evidence

### RED (Failing Tests)

Command:
```bash
cd /Users/ivo/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/role_spec.lua')" \
  -c "qa!" 2>&1
```

Output (before implementation):
```
Error in command line:
E5108: Lua: ...ocal/share/nvim/lazy/plenary.nvim/lua/plenary/busted.lua:268: tests/role_spec.lua:2: module 'codex-ide.role' not found:
	no field package.preload['codex-ide.role']
	...
```

Expected failure: module doesn't exist yet. ✓

### GREEN (Passing Tests)

Command:
```bash
cd /Users/ivo/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/role_spec.lua')" \
  -c "qa!" 2>&1
```

Output (after implementation):
```
========================================	
Testing: 	tests/role_spec.lua	
Success	||	codex-ide.role becomes the router when bind succeeds	
Success	||	codex-ide.role becomes a client when bind fails with EADDRINUSE and connect succeeds	
Success	||	codex-ide.role deletes a stale socket file and takes over as router when connect fails	
	
Success: 3	
Failed : 0	
Errors : 0	
========================================
```

All three tests pass. ✓

### Full Test Suite Verification

Verified that all existing tests still pass:

- **frame_spec.lua**: Success: 7, Failed: 0, Errors: 0 ✓
- **context_spec.lua**: Success: 9, Failed: 0, Errors: 0 ✓
- **socket_spec.lua**: Success: 4, Failed: 0, Errors: 0 ✓

## Implementation Details

The implementation correctly handles:

1. **Router Success Path**: When `socket.listen()` succeeds, immediately return `"router"` role with the server handle.

2. **Client Success Path**: When listen fails (EADDRINUSE), attempt `socket.connect()`. If the connection succeeds (on_connect called, not on_disconnect), return `"client"` role.

3. **Stale Socket Failover**: When listen fails and connect also fails (on_disconnect called instead of on_connect), indicating a stale socket file with no listener:
   - Call `delete_file(path)` to remove the stale socket
   - Retry `socket.listen()` to take over as router
   - Error if retry fails (should not happen in normal conditions)

The implementation uses a clever pattern: wraps the original `on_disconnect` callback and sets a `connect_failed` flag when it's called. This allows synchronous detection of asynchronous socket failures in the test environment (fake socket calls it synchronously; real socket will call it from libuv callback on next event loop tick).

## Commits Created

```
843ac39 Add role.lua: router/client acquisition with stale-socket failover
```

Commit includes both implementation and tests, exactly as specified in the brief.

## Self-Review Findings

### Completeness
- ✓ All three test cases implemented and passing
- ✓ All code paths covered (router, client, failover)
- ✓ Error handling present (throws on final failure)
- ✓ Dependency injection working correctly

### Quality
- ✓ Code follows brief specification exactly
- ✓ Test coverage is comprehensive
- ✓ No extraneous features added
- ✓ Proper Lua patterns used (closures, table functions)

### Testing Quality
- ✓ Tests verify actual behavior, not just mock invocations
- ✓ All existing tests still pass
- ✓ Test output is pristine (no warnings)

### Issues
None found. Implementation is clean and complete.

## Conclusion

Task 4 complete. All requirements met, TDD workflow followed, all tests passing, code is clean and focused.

---

## Addendum: Post-Review Fix (dead-code bug in async connect handling)

### The bug found in review

Code review (Approved, with an Important flag) identified a real design bug — not an implementation deviation from the brief, but a flaw in the brief's original design that both the brief and my implementation faithfully reproduced.

`M.acquire`'s original synchronous check (`if not connect_failed then return "client", client_handle end`, executed immediately after calling `socket.connect(...)`) could never observe `connect_failed == true` in production. The real `socket.connect` (Task 3, already committed) resolves asynchronously via `vim.schedule` — `on_connect`/`on_disconnect` always fire on a *later* event-loop tick, never before `connect()` itself returns. So in real usage, `M.acquire` would always report `"client"` on the first attempt, even when the socket file was stale and nothing was actually listening — the entire stale-socket router-takeover path was dead code.

My original tests didn't catch this because the brief's original fake `connect` called its callbacks *synchronously*, which masked the exact bug that only manifests against the real async implementation.

### The fix

The coordinator redesigned `role.lua`'s public API to report its result via a callback instead of a return value, and rewrote the brief (`/Users/ivo/projects/codex-ide.nvim/.sdd/task-4-brief.md`) accordingly. I re-read the new brief in full and rewrote both files to match it exactly (full replacement, not a patch):

**New signature:** `M.acquire(path, callbacks, deps, on_result)` where `on_result(role, handle)` is called exactly once:
- **Synchronously** for the router branch (bind/listen are themselves synchronous — no change in behavior here).
- **Asynchronously** for the client/failover branch, since the real `socket.connect` only settles on a later event-loop tick.

Implementation details of the fix:
- Introduced a `settled` guard flag to prevent double-handling of `on_result` (in case both callbacks somehow fired).
- `client_handle` is declared before `socket.connect(...)` is called and assigned via `client_handle = socket.connect(...)`, so the wrapped callbacks (which read `client_handle`) always see the correct value — deliberately avoiding the "closure captures pre-declaration local" bug class flagged at the start of this task.
- `wrapped_on_connect` marks `settled`, invokes the original `callbacks.on_connect` if present, then calls `on_result("client", client_handle)`.
- `wrapped_on_disconnect` marks `settled`, deletes the stale socket file, retries `socket.listen`, and calls `on_result("router", retry_handle)` (or errors if the retry itself fails).

The test fake's `connect` was updated to schedule its callback invocation via `vim.schedule(...)` rather than calling it inline, so the tests now genuinely exercise the asynchronous path instead of masking it. Tests 2 and 3 now use `vim.wait(1000, function() return result_role ~= nil end, 20)` to wait for the scheduled callback to fire before asserting.

### TDD Evidence (fix)

**RED** — ran the new callback-based tests against the old return-value implementation:

```bash
cd /Users/ivo/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua -c "lua require('plenary.busted').run('tests/role_spec.lua')" -c "qa!"
```

```
Fail	||	codex-ide.role becomes the router when bind succeeds
            tests/role_spec.lua:54: Expected objects to be equal.
            Passed in: (nil)
            Expected: (string) 'router'
Fail	||	codex-ide.role becomes a client when bind fails with EADDRINUSE and connect succeeds
            tests/role_spec.lua:75: Expected objects to be equal.
            Passed in: (nil)
            Expected: (string) 'client'
Fail	||	codex-ide.role deletes a stale socket file and takes over as router when connect fails
            tests/role_spec.lua:106: Expected objects to be equal.
            Passed in: (nil)
            Expected: (string) 'router'

Success: 0
Failed : 3
Errors : 0
```

Expected failure: the old implementation still returns values instead of calling `on_result`, so `result_role`/`result_handle` are never assigned by the callback — all three tests see `nil`. Confirms the test rewrite genuinely depends on the new callback API.

**GREEN** — after rewriting `lua/codex-ide/role.lua` to the new callback-based design:

```bash
cd /Users/ivo/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua -c "lua require('plenary.busted').run('tests/role_spec.lua')" -c "qa!"
```

```
Success	||	codex-ide.role becomes the router when bind succeeds
Success	||	codex-ide.role becomes a client when bind fails with EADDRINUSE and connect succeeds
Success	||	codex-ide.role deletes a stale socket file and takes over as router when connect fails

Success: 3
Failed : 0
Errors : 0
```

**Full suite re-run** (frame + context + socket + role), confirming nothing else broke:

```bash
cd /Users/ivo/projects/codex-ide.nvim
for f in tests/frame_spec.lua tests/context_spec.lua tests/socket_spec.lua tests/role_spec.lua; do
  nvim --headless --noplugin -u tests/minimal_init.lua -c "lua require('plenary.busted').run('$f')" -c "qa!"
done
```

Results: frame_spec 7/7, context_spec 9/9, socket_spec 4/4, role_spec 3/3 — 23/23 passing total, output pristine.

### Files changed (fix)

- `lua/codex-ide/role.lua` — rewritten to callback-based `M.acquire(path, callbacks, deps, on_result)`.
- `tests/role_spec.lua` — rewritten to use the new `on_result` callback and an async fake `connect` (via `vim.schedule`).

### Commit

```
d06b23f Fix role.lua: report result via async callback, not synchronous return
```

(New commit, not an amend, per instructions — preserves the original `843ac39` commit history.)

### Self-review of the fix

- Confirmed the new implementation matches the brief's Step 3 code exactly (no deviations).
- Confirmed the new tests match the brief's Step 1 code exactly.
- Verified the forward-declaration pattern (`local client_handle; client_handle = socket.connect(...)`) is correctly used so the wrapped callbacks close over the right variable — this is the same bug class flagged in the task instructions, and I double-checked it's handled correctly here.
- Verified `settled` guard prevents `on_result` from firing twice.
- No other files in the repo reference `role.lua`'s old return-value signature yet (Task 5's `router.lua`, which will consume this API, is a separate not-yet-started task), so this change has no ripple effects on already-committed code.
