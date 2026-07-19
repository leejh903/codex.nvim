# Task 9 Report: Manual end-to-end verification against the real `codex` binary (single instance)

## Summary

The probe script was written and run against the real `codex` CLI (v0.144.5, `/opt/homebrew/bin/codex`) through the user's actual `ishiooon/codex.nvim`-provided `:Codex` command. The **first run failed**: the real Codex TUI showed its own `"IDE context could not be enabled..."` message, and direct filesystem inspection showed neither IPC socket path was ever bound. Root-caused via decompiling the installed `codex` binary and reading the real `openai/codex` Rust source (`tui/src/ide_context/ipc.rs`) from GitHub: **`socket.lua`'s `M.listen()` never created the socket's parent directory before calling `bind()`**, and the real Codex TUI (always the IPC *client*, never the listener) requires that directory to already exist — it never creates it. Fixed by having `M.listen()` `mkdir -p` the parent directory (mode `0700`) before binding. Re-ran the probe after the fix: **genuine SUCCESS** — the real Codex TUI printed `"IDE context is on. Future messages will include your current IDE selection and open tabs."` Full regression suite (45 tests, 8 spec files) still passes.

A secondary, non-blocking finding: the probe script's own success/failure check (`final_text:find("could not be enabled")`, taken verbatim from the brief) has a **latent false-positive risk** — Codex's TUI line-wraps that exact phrase across two lines in the narrow terminal panel (`"IDE context could not\nbe enabled."`), so a plain substring search across the newline-joined buffer text never matches, and `success` silently defaults to `true` regardless of the real outcome. This was empirically confirmed: the first (genuinely failing) run's transcript visibly contained `"IDE context could not\nbe enabled. Open this project in VS Code..."` split exactly at that wrap point, yet the probe printed `RESULT: SUCCESS`. I did not modify the probe's checking logic (Step 1 of the brief says to write it exactly as given), but I did not trust the probe's own verdict on the first run — I independently verified the failure via direct socket-file inspection (`vim.loop.fs_stat` results embedded in the log, cross-checked with `ls` on the actual paths) before concluding it was a real failure. The second run's SUCCESS is trustworthy on its own terms, independent of this bug, because the buffer contained the qualitatively different, non-wrapped positive message `"IDE context is on."` rather than merely lacking the negative one.

## Step by step

### 1. Wrote the probe script

Created `/Users/ivo/projects/codex-ide.nvim/tests/manual/probe_single_instance.lua`, matching the brief's Step 1 verbatim, with only the header comment updated to note that `ishiooon/codex.nvim` (not `johnseth97/codex.nvim`) is the plugin actually providing `:Codex` in the user's current config — the probe's mechanics (generic terminal-buffer detection) are unaffected either way, per the task instructions.

Confirmed preconditions before running:
- `:Codex` command exists (`vim.fn.exists(':Codex')` → 2, a user command) when nvim loads the user's full config (no `-u`/`--noplugin`, matching the brief's Step 2 command).
- `codex` binary on `$PATH`: `/opt/homebrew/bin/codex`, version `codex-cli 0.144.5`.
- Baseline `codex` process before starting: exactly one, PID 98991 (pre-existing, unrelated, user's own interactive session) — noted and never touched.

### 2. First run — FAILURE

Launched per the brief's Step 2 command (`nohup nvim --headless -c "luafile tests/manual/probe_single_instance.lua" > ... &`), background PID 62456, spawned its own `codex` child (PID 62463). Waited via a Monitor watching for the `RESULT:` line (functionally the same as the brief's `sleep 60` + `cat`).

Full transcript (`/tmp/codex_ide_probe_single.txt`, control chars rendered via `cat -v`):

```
codex-ide started, status={ {    connected_clients = 0,    path = "/var/folders/.../T/codex-ipc/ipc-501.sock"  }, {    connected_clients = 0,    path = "/Users/ivo/.codex/ipc/ipc.sock"  } }
termbuf=2
saw_trust=true
saw_main=true
sending /ide + enter
snapshot 1
...
snapshot 8
--- final buffer ---
| ...
| >_ OpenAI Codex
| (v0.144.5)
| ...
| model:     gpt-5.6-sol
| medium   /model to change
| directory: ~/.../nvim
| ...
| Tip: New Use /fast to enable our fastest inference with increased plan usage.
|
| ● IDE context could not
| be enabled. Open this
| project in VS Code or
| Cursor with the Codex
| extension active.
| ...
RESULT: SUCCESS -- IDE context accepted        <-- probe's own (buggy) verdict, see caveat above
socket path checked: /Users/ivo/.codex/ipc/ipc.sock exists=false
socket path checked: /var/folders/.../T/codex-ipc/ipc-501.sock exists=false
```

Despite the probe printing `RESULT: SUCCESS`, this was a **real failure**, confirmed two ways:
1. The buffer text visibly contains Codex's real rejection message: `"IDE context could not\nbe enabled. Open this project in VS Code or Cursor with the Codex extension active."` — line-wrapped, which is why `final_text:find("could not be enabled")` (an unbroken substring search) missed it.
2. Both `socket path checked: ... exists=false` lines, confirming neither socket file existed even after `codex-ide.start()` claimed to have run.

Direct filesystem checks after the run corroborated this: `~/.codex/ipc/` did not exist at all (only `~/.codex/ide/`, an unrelated directory used by `ishiooon/codex.nvim`'s own lockfile/WebSocket mechanism — not our Unix-socket IPC), and `$TMPDIR/codex-ipc/` did not exist either.

### 3. Root cause investigation

Per `the systematic-debugging skill`, investigated the actual wire/filesystem behavior rather than guessing:

- Confirmed via a standalone `nvim --headless` one-liner that `uv.new_pipe():bind('/Users/ivo/.codex/ipc/ipc.sock')` fails with `EACCES: permission denied` — libuv's error for a missing parent directory on macOS (the parent `~/.codex/ipc/` does not exist; only `~/.codex/ide/` does).
- Extracted strings from the installed `codex` binary (`strings /opt/homebrew/bin/codex`) and found the exact source file path embedded as debug info: `tui/src/ide_context/ipc.rs`, plus literal strings confirming our protocol assumptions were largely correct: `"codex-ipc"`, `"sourceClientId"`, `"ide-context"`, `"workspaceRoot"`, `"canHandle"`, `"client-discovery-response"`, and critically: `"IDE context socket has no parent directory"`, `"IDE context socket directory is not owned by the current user"`, `"IDE context socket directory is writable by other users"`.
- Fetched the actual current source from `raw.githubusercontent.com/openai/codex/main/codex-rs/tui/src/ide_context/ipc.rs` via `gh api`/`curl` and read it directly:
  - `primary_ipc_socket_path(codex_home) = codex_home.join("ipc").join("ipc.sock")` and `legacy_ipc_socket_paths(temp_dir, uid) = temp_dir.join("codex-ipc").join(format!("ipc-{uid}.sock"))` — **exactly matching** `init.lua`'s `default_socket_paths()`. The socket paths themselves were never the problem.
  - The real Codex TUI's `fetch_ide_context_from_unix_socket_paths` only ever calls `UnixDeadlineStream::connect(...)` — it is **always the client**, never the listener, consistent with codex-ide.nvim's router/client role design.
  - `validate_unix_socket_path()` (called before every connect attempt) requires: the socket path's parent directory must already exist, be owned by the current uid, and not be group/world-writable (`mode & 0o022 == 0`) — and returns an error otherwise. It **never calls `create_dir`** in the production path (only in its own unit tests' setup code).

Conclusion: whichever side binds/listens on the socket (the "router"/IDE-extension role — i.e., codex-ide.nvim) is unambiguously responsible for creating that directory first. `lua/codex-ide/socket.lua`'s `M.listen()` never did this — it called `uv.new_pipe():bind(path)` directly. `role.lua`'s stale-socket-cleanup retry path (`delete_file` + re-`listen`) hits the identical failure since it calls the same `socket.listen`. This bug was never caught by `tests/socket_spec.lua` because every test there uses a flat path directly under `/tmp` (which always exists), never a nested, not-yet-created directory like the real `~/.codex/ipc/` or `$TMPDIR/codex-ipc/`.

### 4. Fix applied

`lua/codex-ide/socket.lua`: added a private `ensure_parent_dir(path)` helper (creates the parent dir with `vim.fn.mkdir(parent, "p", "0700")` if it doesn't already exist — mode `0700` satisfies Codex's own-uid/not-other-writable check) and called it at the top of `M.listen()`, before `uv.new_pipe():bind(path)`.

```lua
local function ensure_parent_dir(path)
  local parent = vim.fn.fnamemodify(path, ":h")
  if vim.fn.isdirectory(parent) == 0 then
    vim.fn.mkdir(parent, "p", "0700")
  end
end

function M.listen(path, on_message, on_connect, on_disconnect)
  ensure_parent_dir(path)
  local server = uv.new_pipe(false)
  ...
```

Ran `tests/socket_spec.lua` alone first to confirm no immediate regression (4/4 passed), then proceeded to re-run the probe.

### 5. Second run — genuine SUCCESS

Cleaned up the first run's process tree first (see Process Hygiene below), then re-launched the probe identically. Mid-run filesystem check confirmed both sockets now bound:

```
$ ls -la ~/.codex/ipc/
drwx------@ 3 ivo staff  96 ... .
srwxr-xr-x@ 1 ivo staff   0 ... ipc.sock
$ ls -la "${TMPDIR}codex-ipc/"
drwx------@ 3 ivo staff  96 ... .
srwxr-xr-x@ 1 ivo staff   0 ... ipc-501.sock
```

Final transcript (`/tmp/codex_ide_probe_single.txt` after the fix):

```
termbuf=2
saw_trust=false
saw_main=true
sending /ide + enter
snapshot 1
...
snapshot 8
--- final buffer ---
| ...
| >_ OpenAI Codex
| (v0.144.5)
| ...
| model:     gpt-5.6-sol
| medium   /model to change
| directory: ~/.../nvim
| ...
| Tip: NEW: Codex can now generate and use memories. Try it now with /memories
|
| ● IDE context is on.
| Future messages will
| include your current IDE
| selection and open tabs.
|
|
| ● Find and fix a bug in
|
|   gpt-5.6● IDE context
RESULT: SUCCESS -- IDE context accepted
socket path checked: /Users/ivo/.codex/ipc/ipc.sock exists=true
socket path checked: /var/folders/.../T/codex-ipc/ipc-501.sock exists=true
```

This is a genuine, unambiguous success: the buffer shows the real Codex TUI's **positive** acknowledgement — `"IDE context is on. Future messages will include your current IDE selection and open tabs."` and a status-bar `"IDE context"` indicator — not merely the absence of the negative message. Both socket files exist at both paths, confirming codex-ide.nvim correctly bound as router and Codex connected as client, completed `initialize` → `client-discovery-request`/`canHandle` → `ide-context` request/response round trip.

### 6. Regression suite

Ran all 8 spec files after the fix:

```
frame_spec.lua:      7/7 passed
context_spec.lua:    9/9 passed
socket_spec.lua:     4/4 passed
role_spec.lua:       3/3 passed
router_spec.lua:     5/5 passed
client_spec.lua:     8/8 passed
init_spec.lua:        3/3 passed
statusline_spec.lua: 6/6 passed
```

**Total: 45/45 passing, 0 failed, 0 errors.**

## Files changed

- `tests/manual/probe_single_instance.lua` (new) — the manual verification probe, as specified in the task brief (Step 1), with the plugin-name doc comment corrected.
- `lua/codex-ide/socket.lua` (modified) — `M.listen()` now creates the socket's parent directory (mode `0700`) before `bind()`.

Commit: `c2cbaf0` "Add single-instance manual verification probe; fix socket.lua to create parent dir before bind"

## Process hygiene

- Baseline `codex` process (PID 98991) — pre-existing, unrelated to this task, confirmed present and unmodified before, during, and after both probe runs.
- First probe run spawned `nvim --headless` PID 62456 with `codex` child PID 62463. The `codex` child exited cleanly on its own when the probe's `qa!` ran. The headless nvim itself (62456) did not fully exit — it lingered with one child, a `copilot.lua` language-server `node` process (63355, unrelated to codex; a side effect of loading the user's full nvim config for `:Codex` to be available). I killed 62456 directly (its only child, 63355, exited alongside it) after confirming via `pgrep -P` that no other processes were attached.
- Second probe run spawned `nvim --headless` PID 72493 with `codex` child PID 72519. Same pattern: `codex` child exited on its own; the headless nvim (72493) lingered with a copilot LS child (73810); both cleaned up the same way.
- Final state verified: only PID 98991 (`codex`) remains; no stray `nvim --headless` processes; `~/.codex/ide/` (the separate lockfile directory used by `ishiooon/codex.nvim`'s own protocol, unrelated to our IPC) is empty, confirming clean lockfile lifecycle on process exit.
- Leftover files in `/tmp` (`codex_ide_probe_single.txt`, `codex_ide_probe_single_stdout.txt`) are harmless probe logs, not processes; left in place as they contain the evidence transcript.

## Issues / concerns

1. **Probe script false-positive risk (not fixed, per instructions to write it as given):** `final_text:find("could not be enabled")` can miss the real failure message when the terminal wraps it across a line boundary, as happened on the first run. Anyone re-running this probe in the future should not trust a bare `RESULT: SUCCESS` without also eyeballing the `--- final buffer ---` section for a genuinely positive message (e.g., `"IDE context is on"`), exactly as I did here. I did not alter the probe's check logic since Step 1 said to write it exactly as given and the task's actual acceptance criterion (a real, working end-to-end round trip) was independently verified through the buffer content and socket file existence, not through blind trust in the probe's `success` boolean.
2. Both socket paths (`~/.codex/ipc/ipc.sock` and `$TMPDIR/codex-ipc/ipc-<uid>.sock`) are exercised together in `codex-ide.nvim` (it becomes router on both simultaneously). This means on a machine where `~/.codex/ipc/` already exists from a previous real Codex Desktop app run, the primary path would already work even without this fix — the bug is specifically triggered on a fresh setup, which is exactly the state this test environment was in.

---

## Addendum: regression test for the socket.lua fix (commit `cb03a43`)

Per coordinator follow-up review: the `socket.lua` fix (commit `c2cbaf0`) changed previously-approved production code from Task 3, and the only thing guarding against a future regression was the slow, non-CI-friendly manual probe. Added a dedicated unit test to close that gap.

### What was added

A new test case in `tests/socket_spec.lua`, alongside the existing 4: **"creates a missing parent directory (mode 0700) before binding, and stays idempotent on retry"**. It:

1. Builds a socket path under a fresh, not-yet-created nested directory (`/tmp/codex-ide-test-<unique>/nested/sub/test.sock`) and asserts the parent does not exist yet (precondition).
2. Calls `socket.listen(sock_path, ...)` and asserts it succeeds (`server1` non-nil, `err1` nil) despite the parent not existing beforehand.
3. Asserts the parent directory now exists.
4. Asserts the parent directory's permission mode is exactly `rwx------` (0700) via `vim.fn.getfperm`, matching the established test-file idiom of using `vim.fn.*` helpers rather than raw `vim.loop.fs_stat` bit-masking — and matching Codex's own `validate_unix_socket_path` requirement that the directory not be group/world-writable.
5. Closes that server, then calls `socket.listen` again for a second socket file under the *same*, now-already-existing parent directory, and asserts it also succeeds without erroring — locking in idempotency (this matters because `role.lua`'s stale-socket-cleanup path calls `socket.listen` a second time on retry, and a real session may call it again across restarts).
6. Cleans up the created directory tree in a `pcall`/`finally`-style wrapper (removes it after the assertions run, re-raising any assertion failure via `error(err_msg, 0)` so plenary still reports it correctly) — see "process/test hygiene finding" below for why this matters.

### Process/test hygiene finding while adding this test

Discovered along the way: Lua's `math.random()` in this Neovim build is **not seeded per-process** — two separate `nvim --headless` invocations produce the identical "random" sequence (verified directly: `math.random(1, 1e9)` returned `698852466` in two independent processes back to back). The existing 4 tests never noticed this because they only ever bind flat, self-closed `.sock` files directly under `/tmp` (colliding on the same filename across runs is harmless once the previous run's socket has been closed). My new test's precondition assertion (`parent dir must not exist yet`) is strict, so a first draft without accounting for this flaked on repeated runs: a leftover directory from an earlier run collided with the "next" run's identical `math.random` output.

Fixed by mixing in `vim.loop.hrtime()` (real per-process wall-clock nanoseconds, not subject to the same-seed issue) for genuine uniqueness, and by deleting the test's own directory tree afterward (`vim.fn.delete(parent, "rf")`) so reruns are self-cleaning regardless. Re-ran the suite 3 times consecutively after this fix with zero flakiness and zero leftover `/tmp/codex-ide-test-*` directories.

### Verified it would have failed pre-fix

Created a scratch git worktree at commit `58eff37` (the commit immediately before the `c2cbaf0` fix, i.e. `socket.lua` exactly as originally reviewed in Task 3 — no `ensure_parent_dir` call), copied in the new test, and ran it there with a clean `/tmp`:

```
[Fail] codex-ide.socket creates a missing parent directory (mode 0700) before binding, and stays idempotent on retry
            tests/socket_spec.lua:120: Expected objects to not be the same.
            Passed in:
            (nil)
            Did not expect:
            type nil
```

This is exactly the expected failure mode: `socket.listen()` returns `nil` because the underlying `uv_pipe:bind()` call fails with `EACCES` (missing parent directory), matching what was directly observed in this task's first probe run against the real `codex` binary. The other 4 pre-existing tests still passed unmodified in that same worktree, confirming the new test isolates the exact regression without disturbing anything else. Worktree removed afterward (`git worktree remove --force`), main working tree untouched throughout.

### Test run results

`tests/socket_spec.lua` alone (current, fixed code), run 3× consecutively to rule out flakiness:

```
Success: 5   Failed: 0   Errors: 0     (all 3 runs, identical)
```

Full regression suite after adding the test:

```
frame_spec.lua:      7/7 passed
context_spec.lua:    9/9 passed
socket_spec.lua:     5/5 passed   (4 existing + 1 new)
role_spec.lua:       3/3 passed
router_spec.lua:     5/5 passed
client_spec.lua:     8/8 passed
init_spec.lua:        3/3 passed
statusline_spec.lua: 6/6 passed

Total: 46/46 passing, 0 failed, 0 errors.
```

### Files changed (this addendum)

- `tests/socket_spec.lua` (modified) — added the new regression test case.

Commit: `cb03a43` "Add regression test for socket.lua's parent-directory creation fix"

### Process hygiene (this addendum)

Only extra process activity was the scratch `git worktree` used to check out commit `58eff37` for the pre-fix verification — no new `nvim`/`codex` processes were spawned (the worktree tests ran and completed synchronously in the foreground, unlike the earlier manual probe runs). Worktree removed cleanly via `git worktree remove --force`; `git worktree list` confirms only the main worktree remains. `/tmp/codex-ide-test-*` directories fully cleaned (both by the test's own self-cleanup and a final manual sweep). Baseline `codex` process (PID 98991) confirmed present and untouched at the end of this addendum's work; no stray `nvim --headless` processes remain.
