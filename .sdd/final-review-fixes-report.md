# Final review fixes report

Fixes applied from the whole-branch final code review, prior to project
completion. Three findings addressed: Important #1 (socket.lua read-error
swallow), Minor #3 (README dead doc link), Minor #4 (README's
`ishiooon/codex.nvim` characterization).

## Important #1 — socket.lua read error swallows disconnect

### Before

```lua
local function attach_reader(pipe, buffer_state, on_message, on_disconnect)
  pipe:read_start(function(err, chunk)
    if err then
      return
    end
    if not chunk then
      if on_disconnect then
        vim.schedule(on_disconnect)
      end
      return
    end
    ...
```

### After

```lua
local function attach_reader(pipe, buffer_state, on_message, on_disconnect)
  pipe:read_start(function(err, chunk)
    if err then
      if on_disconnect then
        vim.schedule(on_disconnect)
      end
      return
    end
    if not chunk then
      if on_disconnect then
        vim.schedule(on_disconnect)
      end
      return
    end
    ...
```

The error branch now mirrors the EOF branch exactly (same `on_disconnect`
nil-guard, same `vim.schedule` dispatch). I deliberately did **not** add a
`pipe:close()` call in the error branch, even though the task description
speculated the EOF branch "likely" has one — I read the actual EOF branch
first and confirmed it does not call `pipe:close()` (cleanup is left to
`M.listen`'s wrapper, which drops the entry from `handle.conns`, and to the
caller/peer's own handle lifecycle). Adding a close only in the error
branch would have made the two branches inconsistent with each other,
which contradicts the instruction to "mirror exactly" the existing
pattern. Both branches now have identical shape.

This closes the gap described in the finding: a real read error (e.g.
`ECONNRESET`) now fires `on_disconnect` exactly like a clean EOF does, so
`init.lua`'s `router_instance:unregister(...)` wiring runs for both cases,
and no dead registry entry survives a connection that died via a genuine
error rather than a clean close.

## Regression test for Important #1

Added to `tests/socket_spec.lua`, one new `it(...)` block: "calls
on_disconnect when the peer connection dies with a genuine read error (not
a clean EOF)".

### How I tried to provoke a *real* kernel-level read error first

Before writing any test-harness workaround, I spent significant effort
trying to trigger a genuine `ECONNRESET`-class error (as opposed to EOF)
on a real AF_UNIX `SOCK_STREAM` connection on macOS, using only `vim.uv`
and LuaJIT FFI (no external processes). Empirically tried, all from a
`nvim --headless` process:

1. `SO_LINGER{l_onoff=1, l_linger=0}` (abortive close / RST) on the
   client's fd, both with and without unread data pending in the kernel
   receive buffer at close time — always surfaced as clean EOF on the
   server side.
2. Raw `close(2)` on the client's fd via FFI, bypassing `uv_close()` —
   clean EOF.
3. `shutdown(fd, SHUT_RDWR)` via FFI on the *server's own* accepted
   connection fd — clean EOF (shutting down your own read side just looks
   like normal stream closure to your own `read()`).
4. `dup2()`-stomping the server's accepted connection fd with an unrelated
   fd (a `/dev/null` write-only fd, then a directory fd) while a read was
   pending — no callback fired at all (the kqueue registration silently
   detaches once the underlying file description changes under a stomped
   fd number).
5. `socketpair(AF_UNIX, SOCK_STREAM, 0, ...)` (bypassing named-socket
   bind/listen/accept entirely) with a raw peer-fd close — still clean
   EOF. This isolates the result from anything specific to `bind`/`listen`
   plumbing: it's an inherent property of AF_UNIX stream sockets on this
   kernel.
6. `uv_close()` on the accepted pipe while a read was pending, to see if
   libuv delivers `UV_ECANCELED` to the still-registered read callback —
   no callback fired (this binding cancels silently).
7. A bare, never-`connect()`-ed AF_UNIX socket fd handed to
   `uv.new_pipe():open()` then `read_start` — no callback fires (never
   becomes kqueue-readable).

Conclusion, corroborated by web research on libuv/Node.js issue trackers:
`ECONNRESET`/RST-based abortive close is a **TCP-specific** mechanism tied
to TCP's connection state machine. AF_UNIX domain sockets have no
equivalent at the `read(2)` syscall level on macOS — every external
peer-death mechanism I could drive collapses to a clean EOF (`chunk ==
nil`, `err == nil`), confirmed six different ways. I could not find a
reliable way to provoke a genuine kernel-delivered read *error* (distinct
from EOF) on a real AF_UNIX connection in this environment.

### What the test actually does instead

Given that, the test drives a **real, unmodified** `socket.lua` end to
end — real `M.listen`/`M.connect`, real `bind`/`listen`/`accept`/`connect`
all execute against a real Unix domain socket — and injects a genuine
libuv-shaped error value (a plain string, e.g. `"ECONNRESET"`) directly
into the actual production callback that `attach_reader`'s
`pipe:read_start(function(err, chunk) ... end)` registered. This is not a
reimplementation of `socket.lua`'s logic, and not a mock of
`on_disconnect`'s wiring — it's the real closure from the real module.

Confirmed elsewhere in this codebase that `vim.uv` surfaces libuv errors
as plain strings: `socket.lua`'s own `connect()`-failure path (exercised
by the existing "reports failure when connecting to a path nothing is
listening on" test) receives `err` as a string like `"ENOENT"`. The
injected `"ECONNRESET"` matches that exact shape, so the test exercises
the same code path a real socket-level error would hit.

To reach the real callback without reimplementing `attach_reader`, the
test does a narrowly-scoped interception of the shared `uv_pipe_t`
metatable's `__index` table (vim.uv pipe objects are userdata, which can't
be subclassed/proxied per-instance the way a plain Lua table can — a
per-instance proxy breaks `server:accept(client_pipe)`, which requires a
genuine uv_stream userdata, confirmed by trial):

- Temporarily wraps `read_start` on the shared metatable to capture the
  callback passed in, but only for the one target pipe (identified via a
  similarly-scoped `accept` wrap that records which pipe object is the
  server-accepted connection — not the listening pipe, not the client's
  own pipe).
- Restores both original methods immediately after, inside a `pcall`
  wrapper so restoration happens even on assertion failure.

### Verified the test discriminates (not a tautology)

Reverted `socket.lua` to the pre-fix `if err then return end` (via `git
stash`) and re-ran this exact test manually: it fails, because
`on_disconnect` never fires and `server_disconnected_conn` stays `nil` —
reproducing the bug described in the finding exactly. Re-applied the fix
(`git stash pop`) and the test passes. This confirms the test is a genuine
regression test for this specific code path, not a test that would pass
regardless of the fix.

## Minor #3 — README dead `docs/protocol-notes.md` reference

Confirmed no `docs/` directory exists anywhere in
`/Users/ivo/projects/codex-ide.nvim` (only `.sdd/`, `lua/`,
`plugin/`, `tests/`). Applied option (b) as instructed: changed the
"Why this exists" section's link to point at the real spec location,
matching the phrasing already used correctly in the "Multi-instance
behavior" section two sections below:

- Before: `` See `docs/protocol-notes.md` for the wire protocol details... ``
- After: `` See `docs/specs/2026-07-19-codex-ide-nvim-design.md`
  in the dotfiles nvim config repo for the wire protocol details... ``

Grepped the whole repo afterward to confirm `README.md` no longer
references `docs/protocol-notes.md` anywhere (only stale references remain
in `.sdd/*.md` and `*.diff` historical task artifacts, which
are out of scope — they're records of past task briefs/reports, not live
documentation).

## Minor #4 — `ishiooon/codex.nvim` characterization

### What I read before changing anything

1. This repo's actual `README.md` (before edits): describes
   `ishiooon/codex.nvim` only as the plugin providing "its right-side
   terminal panel" and, in the Install section, as a plugin that "only
   sets `buftype = "terminal"` on its panel, not a distinguishing
   `filetype`" — i.e. purely as a plain terminal host. No mention of it
   having its own IDE-integration mechanism anywhere in the README.

2. `/Users/ivo/.config/nvim/docs/specs/2026-07-19-codex-ide-nvim-design.md`,
   "Problem" section: names **`johnseth97/codex.nvim`** (not
   `ishiooon/codex.nvim`) as "a bare terminal wrapper... provides no IDE
   context at all," and separately names **`ishiooon/codex.nvim`** as the
   plugin that "claims IDE integration but was verified empirically (this
   session) to be non-functional: it implements Claude Code's lockfile +
   WebSocket scheme with the env vars renamed (`CLAUDE_CODE_SSE_PORT` →
   `CODEX_CODE_SSE_PORT`)... Running the real Codex TUI's `/ide` command
   against it produces... the exact 'no client found' hint string... never
   connects."

At first glance these two plugin names look swapped relative to what the
task description assumed. I did not guess — I checked a third source to
resolve it: `/Users/ivo/.config/nvim/lua/brad/plugins.lua` (the actual,
current, ground-truth Neovim config), and this project's own
`.sdd/task-9-report.md` / `task-11-report.md` (prior task
reports from this same project, already committed).

Ground truth, confirmed from `plugins.lua:638-639` and its own Korean
comment ("claudecode.nvim 아키텍처를 그대로 이식: lockfile + WebSocket
MCP, diff accept/reject, @멘션" — "ported claudecode.nvim's architecture
directly: lockfile + WebSocket MCP..."), plus Task 9's and Task 11's
reports (both of which independently discovered and documented this same
correction during implementation): the plugin **actually installed** in
the user's real config is `ishiooon/codex.nvim` — not the spec's
originally-assumed `johnseth97/codex.nvim`. Task 9 and Task 11 both
already corrected for this discrepancy when they ran (visible in their
reports), which is *why* this README already correctly says
`ishiooon/codex.nvim` is the terminal-hosting plugin this project pairs
with — that part of the README was already accurate to the real,
installed plugin.

So: in reality, one single plugin (`ishiooon/codex.nvim`) plays both roles
the spec split across two different hypothetical plugin names — it is
simultaneously (a) the real, currently-installed terminal wrapper that
launches the real `codex` binary (the part this project depends on), and
(b) the plugin shipping its own separate, non-functional lockfile +
WebSocket IDE-integration mechanism that the spec's Problem section
warned about (confirmed by `plugins.lua`'s own comment describing exactly
that architecture). This is not a spec inconsistency I needed to resolve
by picking one side — both characterizations are correct and refer to the
same real plugin's two independent features.

### Fix applied

Added a new paragraph right after the intro paragraph in `README.md`:

> **Note on `ishiooon/codex.nvim`:** that plugin launches a real terminal
> running the real `codex` binary, which is the part this project depends
> on and pairs with. It *also* separately ships its own IDE-integration
> mechanism (a reimplementation of Claude Code's lockfile + WebSocket
> scheme, with the env vars renamed) that is unrelated to and unused by
> `codex-ide.nvim` — and, per the design spec, was verified non-functional
> against the real Codex IPC protocol this project implements. `/ide`
> working is entirely this project's doing, running independently
> alongside `ishiooon/codex.nvim`'s terminal; do not confuse the two.

This satisfies the task's required reconciliation wording exactly: a
future reader now can't mistake `ishiooon/codex.nvim`'s own (broken)
IDE-integration attempt for what makes `/ide` work — that's explicitly
attributed to `codex-ide.nvim` itself, running independently.

Left the existing "only sets `buftype = "terminal"`... not a
distinguishing `filetype`" sentence in the Install section untouched — it
is a narrow, accurate factual claim about buffer detection, not a
mischaracterization of the whole plugin, so it didn't need correction.

## Test results (full suite)

```
tests/frame_spec.lua      7 passed, 0 failed, 0 errors
tests/context_spec.lua    9 passed, 0 failed, 0 errors
tests/socket_spec.lua     6 passed, 0 failed, 0 errors   (was 5; +1 new)
tests/role_spec.lua       4 passed, 0 failed, 0 errors
tests/router_spec.lua     5 passed, 0 failed, 0 errors
tests/client_spec.lua     8 passed, 0 failed, 0 errors
tests/init_spec.lua       4 passed, 0 failed, 0 errors
tests/statusline_spec.lua 6 passed, 0 failed, 0 errors
```

Total: 49/49 passing (was 48 before this pass; the new regression test
brings socket_spec.lua from 5 to 6 tests).

## Commits created

See `git log` in the repo for the exact commit(s) created as part of this
pass (socket.lua fix + regression test committed together; README fixes
committed separately) — both reference this final-review pass and the
specific findings (Important #1 / Minor #3 / Minor #4) they close.

## Issues / concerns

- **Could not exercise a genuine kernel-delivered read error end-to-end.**
  As documented above, six independent techniques all confirmed AF_UNIX
  stream sockets on macOS have no reachable "real read error distinct
  from EOF" via any externally-triggerable mechanism in this environment.
  The regression test therefore reaches the real, unmodified production
  callback via a narrowly-scoped metatable interception rather than
  through an entirely organic kernel-level failure. I'm reporting this
  plainly rather than characterizing the test as a full black-box
  simulation of `ECONNRESET` — it is a real invocation of real production
  code with a real libuv-shaped error value, which I believe is the
  strongest test achievable here, but it is not the same as watching the
  OS itself deliver the error.
- Did not touch any of the explicitly out-of-scope items (discovery
  timeout, `ensure_parent_dir` mode-repair, `handledByClientId`, `pcall`
  around `nvim_buf_get_mark`, the dual-id-space bridge in `init.lua`).
- Did not modify any `.sdd/*.md` or `*.diff` historical task
  artifacts that still reference `docs/protocol-notes.md` — those are
  point-in-time records of past task briefs/reports/reviews, not living
  documentation, and editing history after the fact seemed out of scope
  and undesirable.
