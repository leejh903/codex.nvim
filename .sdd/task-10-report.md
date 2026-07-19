# Task 10 Report: Manual multi-instance router/client + failover verification

## Summary

Wrote `tests/manual/probe_multi_instance.lua` exactly as specified in the
brief, then launched two real headless Neovim instances against different
working directories and drove the router/client/discovery path with raw
socket connections (no fakes). This surfaced **three genuine bugs** in the
router/client/discovery integration — invisible to the existing 46-test
unit suite — all fixed and re-verified. Also discovered the brief's
Step 4/5 cleanup command (`pkill -f "CODEX_IDE_TEST_LABEL"`) doesn't
actually match anything on macOS.

Baseline process before starting: pre-existing `codex` at PID 98991 (the
user's own separate interactive session) — confirmed untouched throughout
and still running at the end.

## Step 1: Write the probe script

Created `tests/manual/probe_multi_instance.lua` verbatim from the brief.
No deviations.

## Step 2: Launch two instances, confirm router/client split

Ran the brief's launch sequence (A from `/tmp/codex-ide-test-project-a`,
2s stagger, then B from `/tmp/codex-ide-test-project-b`), repeated multiple
times across the debugging process. Final clean confirmation run:

```
=== A status log ===
A cwd=/private/tmp/codex-ide-test-project-a
A status={ { connected_clients = 0, path = "/Users/ivo/.codex/ipc/ipc.sock", role = "router" },
           { connected_clients = 0, path = ".../codex-ipc/ipc-501.sock", role = "router" } }

=== B status log ===
B cwd=/private/tmp/codex-ide-test-project-b
B status={ { connected_clients = 0, path = "/Users/ivo/.codex/ipc/ipc.sock", role = "client" },
           { connected_clients = 0, path = ".../codex-ipc/ipc-501.sock", role = "client" } }

=== stdouts (expect empty) ===
A: (empty)
B: (empty)
```

**Result: PASS.** A became router on both socket paths, B became client on
both, with no errors in either instance's stdout (this was not true before
Bug 1 was fixed — see below).

Note: macOS resolves `/tmp` to `/private/tmp` via symlink, so
`vim.loop.cwd()` inside Neovim reports `/private/tmp/...` even though the
shell launched it from `/tmp/...`. All subsequent `workspaceRoot` probes
used the resolved `/private/tmp/...` form to match.

## Step 3: Verify workspaceRoot-based routing

First attempt (before any fixes) failed with `no-client-found` for B's
root and crashed A's router process outright (see Bug 3). After all three
fixes, re-ran with each instance additionally opening a real named buffer
(`main_a.lua` / `main_b.lua`) to make `openTabs` differ meaningfully rather
than both reporting an empty scratch buffer:

Request scoped to `/private/tmp/codex-ide-test-project-a`:
```
activeFile.fsPath = "/private/tmp/codex-ide-test-project-a/main_a.lua"
openTabs = [{ fsPath = ".../main_a.lua", label = "main_a.lua", path = "main_a.lua" }]
```

Request scoped to `/private/tmp/codex-ide-test-project-b`:
```
activeFile.fsPath = "/private/tmp/codex-ide-test-project-b/main_b.lua"
openTabs = [{ fsPath = ".../main_b.lua", label = "main_b.lua", path = "main_b.lua" }]
```

Both requests went through A's router socket
(`/Users/ivo/.codex/ipc/ipc.sock`); also spot-checked the legacy `$TMPDIR`
socket path with the same result.

**Result: PASS.** Routing correctly discriminates by `workspaceRoot` and
returns each instance's own distinct buffer state, not the other's. Both
A and B confirmed alive (`ps -p`) throughout every probe in this step.

## Step 4: Verify failover

Killed A (`kill -9`, confirmed via `ps -p` it was gone, B still alive).
Queried B's live in-process state via Neovim RPC (`--listen`/`--server
--remote-expr`, since a headless instance has no other way to introspect
without killing it):

```
--- B status right after A dies ---
{ { role = "client", path = ".../ipc.sock" }, { role = "client", path = ".../ipc-501.sock" } }
--- (3s later, unchanged) ---
{ { role = "client", ... }, { role = "client", ... } }
--- fresh external client connecting to the now-orphaned socket path ---
connected=false disconnected=true
```

B never self-promoted. This matches the brief's anticipated gap exactly:
`role.acquire` only runs its stale-socket-cleanup/takeover logic when
invoked, and nothing in `init.lua` invokes it again on an existing client
connection's disconnect.

Tested the brief's suggested workaround — calling `stop()` then `start()`
inside B's own process via RPC:

```
--- calling stop() --- -> 1
--- calling start() --- -> 1
--- B status after stop()+start() ---
{ { role = "router", path = ".../ipc.sock" }, { role = "router", path = ".../ipc-501.sock" } }
```

Confirmed B was then genuinely functional as router by sending it a real
`ide-context` request scoped to its own workspace — got back a correct
success response with `main_b.lua` as `activeFile`.

**Result: Failover requires an explicit `stop()`/`start()` cycle; it does
not happen automatically on router disconnect.** This is documented as a
known limitation in README.md per the brief's instruction (see below), and
is real user-facing impact: after a router-instance crash, the entire IDE
context feature is broken (new connections to the orphaned socket path
fail outright) for all surviving instances until intervention.

## Step 5: Cleanup

All spawned nvim/codex processes killed by PID and verified gone via
`ps -p`. Test directories (`/tmp/codex-ide-test-project-{a,b}`), probe
output files (`/tmp/codex_ide_probe_multi_*.txt`,
`/tmp/probe_multi_*_stdout.txt`), the RPC socket
(`/tmp/codex_ide_b_rpc.sock`), and orphaned IPC sockets
(`~/.codex/ipc/ipc.sock`, `$TMPDIR/codex-ipc/ipc-501.sock`) all removed.
Final sweep confirmed:

```
=== all nvim processes ===          (empty)
=== all codex processes ===         ivo 98991 ... codex   <- baseline, untouched
=== test label / project matches == (empty)
=== socket dirs ===                 both empty (dirs themselves left in place, as expected)
```

**Note on the brief's cleanup command:** `pkill -9 -f "CODEX_IDE_TEST_LABEL"`
as given in Steps 4 and 5 does **not** match anything on macOS — verified
directly: `pkill -f` matches a process's argv/cmdline, not environment
variables, and `CODEX_IDE_TEST_LABEL=A nvim ...` sets an env var, not an
argv token. A minimal repro (`CODEX_IDE_TEST_LABEL=A sleep 60 &` then
`pgrep -f "CODEX_IDE_TEST_LABEL"`) confirmed zero matches while the process
was demonstrably running. This means the brief's Step 4/5 pkill commands
would silently no-op and leave both test instances running indefinitely if
followed literally. Cleanup in this task instead tracked PIDs explicitly
(`echo "instance A pid $!"`) and killed by PID.

## Bugs found and fixed

All three were found through real two-process execution, not unit tests,
and none were caught by the existing 46-test suite (rationale for why is
noted per-bug below and in code comments at the fix sites).

### Bug 1 — `role.lua`: client-role message arity mismatch

**Evidence:** B's stdout showed:
```
vim.schedule callback: .../init.lua:76: attempt to index local 'message' (a nil value)
stack traceback:
  .../init.lua:76: in function 'handle_message_as_client'
  .../init.lua:98: in function 'on_message'
  .../socket.lua:32: in function <.../socket.lua:31>
```

**Root cause:** `socket.lua`'s `M.listen` reader invokes
`on_message(conn_id, message)` (2 args — a server can have many
connections), but `M.connect`'s reader invokes `on_message(message)`
(1 arg — a client handle only ever has the one connection to the router).
`role.lua`'s `M.acquire` passed the same `callbacks.on_message` (written to
the 2-arg shape, since `init.lua` shares it between both roles) straight
into `socket.connect` without adapting the arity. Every message received
while acting as a client landed the real message table in the `conn_id`
parameter and `nil` in `message`.

**Why unit tests missed it:** `role_spec.lua`'s fake `socket.connect` never
invokes `on_message` at all (its scripted steps only exercise
`on_connect`/`on_disconnect`). `init_spec.lua`'s client-role test only
checks that the client *sends* `initialize`; it never delivers an inbound
message to the client-role branch.

**Fix:** `lua/codex-ide/role.lua` — added a `client_on_message(message)`
wrapper that calls `callbacks.on_message(nil, message)`, adapting the
1-arg client-reader shape to the 2-arg contract, and passed that wrapper
(not `callbacks.on_message` directly) to `socket.connect`.

### Bug 2 — `init.lua`: real socket connections never registered with the router

**Evidence:** With Bug 1 fixed, `ide-context` requests scoped to B's own
`workspaceRoot` (B being a real, socket-connected client, confirmed alive)
consistently returned `no-client-found`, while the identical request
scoped to A's own (router/loopback) workspace succeeded. Direct debug
instrumentation confirmed the router's registered-client list contained
only the loopback (`nvim-1`) — B's connection never appeared in the
registry, even though B had successfully sent and received a response to
its own `initialize` request.

**Root cause:** `router.lua`'s `Router:register(send)` is the only way an
entry is added to the router's `self.clients` table. `init.lua` called
`router_instance:register(...)` exactly once, for the router's own
loopback client — no code path registered real accepted socket
connections. `Router:_handle_initialize` does
`if self.clients[conn_id] then self.clients[conn_id].initialized = true end`
with no `else`; for an unregistered `conn_id` this silently no-ops, and the
connecting instance still receives a success response (masking the
problem entirely from its own perspective), while remaining permanently
excluded from `_registered_clients()` and thus every future discovery
broadcast.

**Why unit tests missed it:** `router_spec.lua` always calls
`router:register()` explicitly before simulating any message — it never
exercises the real integration point where `init.lua` is responsible for
wiring a live socket connection into the registry. `init_spec.lua` only
ever exercises the router's own loopback client, never a second real
connection.

**Fix:** `lua/codex-ide/init.lua` — wired `on_connect`/`on_disconnect`
into the `role.acquire` callbacks table (previously only `on_message` was
provided). `on_connect` now calls `router_instance:register(...)` for any
connection accepted while acting as router; `on_disconnect` calls
`router_instance:unregister(...)`. Because `router.lua`'s `register()`
mints its own `"nvim-N"` id independent of `socket.lua`'s own `"conn-N"`
id (two unrelated id spaces, both used elsewhere in the codebase on
purpose), added a `router_conn_id_by_socket_conn_id` map per session to
translate between them, and updated `on_message`'s router branch to look
up the router-level id before calling `router_instance:handle_message`.

### Bug 3 — `router.lua`: discovery broadcast loop corrupted by the loopback's synchronous response

**Evidence:** With Bugs 1 and 2 fixed, routing to B's `workspaceRoot` still
failed, and this time A's stdout showed a crash:
```
vim.schedule callback: .../router.lua:137: attempt to index a nil value
stack traceback:
  .../router.lua:137: in function '_handle_incoming_request'
  .../router.lua:198: in function 'handle_message'
```
Debug instrumentation showed `_handle_incoming_request` correctly computed
`targets = {nvim-1, nvim-2}` (loopback + B, both `initialized = true`), but
only ever logged a discovery evaluation for the loopback (`nvim-1`) — B
never received the `client-discovery-request` at all.

**Root cause:** `_handle_incoming_request`'s original loop did, for each
target in a single pass: (1) mark it `awaiting[target_id] = true`, then
(2) immediately call `.send(...)` for that target. For a real socket
target this is safe because the send is fire-and-forget. But the router's
own loopback client's `send` is a direct, same-process function call that
resolves synchronously and re-enters the router (`_handle_discovery_response`)
before the loop's next iteration runs. When the loopback happened to be
the first target processed, its synchronous `canHandle=false` response
cleared `awaiting[nvim-1]`, leaving `awaiting` empty *before the loop had
added `nvim-2`*, which made `next(pending.awaiting) == nil` look true
prematurely — the pending request resolved as `no-client-found` and
`self.pending[discovery_request_id]` was deleted. The loop's next
iteration (`target_id = nvim-2`) then tried
`self.pending[discovery_request_id].awaiting[nvim-2] = true` against the
now-nil pending entry and crashed, so B never received the broadcast at
all and (with a real `codex` client instead of a headless probe) the
router process would have errored on every such request.

**Why unit tests missed it:** all of `router_spec.lua`'s fake `send`
functions only record messages into a list; none of them synchronously
calls back into the router the way the real loopback client does, so the
loop-interleaving hazard was structurally impossible to observe with those
fakes.

**Fix:** `lua/codex-ide/router.lua` — split `_handle_incoming_request`'s
single combined loop into two passes: first populate `awaiting` for every
target, *then* send to each target. This guarantees the full `awaiting`
set exists before any target (including a synchronously-responding
loopback) can observe or mutate it.

## Regression suite

Full 46-test suite run after each fix and again as final verification —
all passing, zero failures/errors, all 8 spec files:

```
frame_spec.lua:      7 success, 0 failed, 0 errors
context_spec.lua:    9 success, 0 failed, 0 errors
socket_spec.lua:     5 success, 0 failed, 0 errors
role_spec.lua:       3 success, 0 failed, 0 errors
router_spec.lua:     5 success, 0 failed, 0 errors
client_spec.lua:     8 success, 0 failed, 0 errors
init_spec.lua:       3 success, 0 failed, 0 errors
statusline_spec.lua: 6 success, 0 failed, 0 errors
```

## Files changed

- `tests/manual/probe_multi_instance.lua` (new) — the probe script, verbatim from the brief
- `lua/codex-ide/role.lua` — Bug 1 fix (client on_message arity adapter)
- `lua/codex-ide/init.lua` — Bug 2 fix (register real connections with the router via on_connect/on_disconnect)
- `lua/codex-ide/router.lua` — Bug 3 fix (two-pass discovery broadcast, no more loop-interleaving hazard)
- `README.md` — added "Known limitations" section documenting the failover gap found in Step 4

Committed as `509c0d2` on `master`.

## Process hygiene confirmation

- Baseline `codex` process (PID 98991, user's own separate session):
  confirmed present before starting and confirmed still running,
  untouched, at the end.
- All spawned test nvim instances (multiple generations across the
  debugging process, PIDs 92286–99678 range) killed by explicit PID;
  final `ps aux | grep nvim` and `ps aux | grep CODEX_IDE_TEST_LABEL`
  sweeps both empty.
- Test directories, probe output files, RPC socket, and orphaned IPC
  socket files all removed. `~/.codex/ipc/` and `$TMPDIR/codex-ipc/`
  directories left in place (empty) — these are real protocol artifacts,
  not test pollution, consistent with Task 9's findings.
- Confirmed `pkill -f "CODEX_IDE_TEST_LABEL"` (as written in the brief)
  does not match env-var-only process launches on macOS; used PID-based
  kills throughout instead. Flagging this so future manual probes don't
  rely on that pattern for cleanup.

## Concerns / follow-ups

1. **Automatic router failover is a real, user-facing gap**, now
   documented in README.md. Recommend a v1.1 task for
   reconnect-on-disconnect (client-role `on_disconnect` re-invoking
   `role.acquire` for that path) rather than requiring the user or a
   wrapper to call `stop()`/`start()` manually.
2. The three bugs fixed here were all in the *integration* between
   modules that are each individually well-tested in isolation
   (`role.lua`, `router.lua`, `init.lua`, `socket.lua`) — the common
   thread is that no existing test exercised two *real* connections
   (loopback + one genuine socket peer) going through the router
   simultaneously. Worth considering an `init_spec.lua` test that spins
   up a second real `socket.connect` client (not just the loopback) and
   drives a full discovery round-trip through the real router, to close
   this specific gap in the unit suite going forward — flagging as a
   suggestion, not doing it as part of this task since it's out of scope
   for a manual-verification task.

---

## Addendum: regression tests for the 3 bugs (post-review follow-up)

Following review feedback (applying the same standard Task 9 was held to:
a manual-verification-found bug should not land without an automated
regression test), added two new tests closing this gap. Concern #2 above
is now resolved by this addendum, not just flagged.

### New test 1 — `tests/role_spec.lua`: "adapts the client-role reader's 1-arg on_message(message) to the 2-arg (conn_id, message) callback shape"

Covers **Bug 1** (`role.lua`'s client `on_message` arity mismatch). Unlike
the file's existing fakes (which never invoke `on_message` at all), this
test's fake `socket.connect` calls the client's `on_message` with exactly
one argument — the real `socket.lua`/`M.connect` reader contract — using a
sentinel message table. Asserts that `role.acquire`'s own
`callbacks.on_message` (the 2-arg function `init.lua` actually writes)
receives `(nil, message)`, not `(message, nil)`. This locks in `role.lua`'s
`client_on_message` wrapper.

### New test 2 — `tests/init_spec.lua`: "registers a second real socket-connected client and routes to it via discovery, alongside the loopback"

Covers **Bug 2** (`init.lua` never registered real accepted connections
with the router) and **Bug 3** (`router.lua`'s discovery loop corrupted by
the loopback's synchronous response) together, as the reviewer suggested.
Starts a session as router, then opens a second, genuinely separate
`socket.connect` client (not the loopback) against the same socket path,
sends its `initialize`, then sends an `ide-context` request (from a third,
one-shot external connection) scoped to a `workspaceRoot`
(`/tmp/codex-ide-second-client-workspace`) that only the second client is
scripted to answer `canHandle=true` for — deliberately chosen not to match
the test process's own cwd, so the loopback can only ever answer `false`.
Asserts the response comes back `resultType = "success"` with the second
client's own scripted state (`openTabs[1].label == "second-client-marker.lua"`),
not `no-client-found` and not a crash.

### TDD verification against pre-fix code

Per the coordinator's instruction, used a throwaway `git worktree` (not
the `EnterWorktree` tool, which requires explicit user request) at commit
`cb03a43` — the commit immediately before Task 10's three fixes landed in
`509c0d2` — copied both new test files in, and ran them:

- **role_spec.lua's new test:** failed as expected —
  `Expected objects to be the same. Passed in: (table) {method=..., requestId='sentinel-1', ...} Expected: type nil`.
  Direct inspection confirmed `received_conn_id` held the sentinel message
  and `received_message` was `nil` — an exact reproduction of the original
  arity-swap bug (matching the original crash's root cause: `message` being
  `nil` inside `init.lua`'s `handle_message_as_client`).

- **init_spec.lua's new test:** failed as expected —
  `Expected objects to be equal. Passed in: (string) 'error' Expected: (string) 'success'`,
  with the response body confirmed to be `{ error = "no-client-found",
  resultType = "error", ... }`, matching Bug 2's exact observed behavior
  (the second client's connection was never registered, so only the
  non-matching loopback was ever asked).

- **Isolated Bug 3 check:** to confirm the test genuinely exercises *both*
  bugs (not just Bug 2), applied *only* `init.lua`'s fix on top of the
  pre-fix worktree (via `git show 509c0d2 -- lua/codex-ide/init.lua |
  git apply`), leaving `router.lua`'s Bug 3 unfixed, and re-ran. Result:
  the test now crashes instead of failing cleanly —
  `vim.schedule callback: .../router.lua:126: attempt to index a nil value`,
  reproducing the *exact* stack trace signature from the original Task 10
  investigation (`_handle_incoming_request` → `handle_message` →
  `on_message`), at the same pre-fix line number (126). This confirms the
  test fails one way when Bug 2 is present and a different way when only
  Bug 3 is present — genuinely covering both, not just whichever bug
  happens to dominate.

Worktree removed (`git worktree remove --force`) after verification;
confirmed back to a single worktree (`git worktree list`) with no leftover
files.

### Full test-file runs (post-fix, as specified)

```
tests/role_spec.lua: 4 success, 0 failed, 0 errors
tests/init_spec.lua: 4 success, 0 failed, 0 errors
```

### Full regression suite (final)

```
frame_spec.lua:      7 success, 0 failed, 0 errors
context_spec.lua:    9 success, 0 failed, 0 errors
socket_spec.lua:     5 success, 0 failed, 0 errors
role_spec.lua:       4 success, 0 failed, 0 errors   (+1 new)
router_spec.lua:     5 success, 0 failed, 0 errors
client_spec.lua:     8 success, 0 failed, 0 errors
init_spec.lua:        4 success, 0 failed, 0 errors  (+1 new)
statusline_spec.lua: 6 success, 0 failed, 0 errors
```

Total: 48/48 passing (46 previous + 2 new).

### Files changed (this addendum)

- `tests/role_spec.lua` — new regression test for Bug 1
- `tests/init_spec.lua` — new regression test for Bugs 2 and 3

Committed as `9f2964e` on `master` ("Add regression tests for the 3
multi-instance router/client bugs found in Task 10").

### Process hygiene (this addendum)

No nvim/codex processes spawned by this addendum's work remained after
completion (`ps aux | grep nvim` empty). No stray temp sockets left behind
(the tests' own `codex_ide.stop()`/`socket.close()` calls and the
worktree's isolated `/tmp/codex-ide-init-test-prefix-check.sock` were both
cleaned up). Git worktree at `/tmp/codex-ide-prefix-check` removed.
