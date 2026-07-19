# codex-ide.nvim

Neovim IDE context provider for the real Codex CLI IPC protocol
(`~/.codex/ipc/ipc.sock` / `${TMPDIR}/codex-ipc/ipc-${uid}.sock`).

Lets `/ide` inside a real `codex` TUI see the active file, cursor,
selection, and open tabs from Neovim — the way claudecode.nvim does for
Claude Code. Does not manage a terminal itself; pair it with any plugin
that launches the real `codex` binary (this was built against
`johnseth97/codex.nvim`).

See `docs/protocol-notes.md` for the wire protocol this implements.

## Status

Under active development. Not yet ready for general use.

## Known limitations

- **No automatic router failover.** If the Neovim instance acting as router
  (the one that bound the socket first) crashes or is killed, surviving
  client instances do not detect this and self-promote automatically —
  `role.lua`'s stale-socket takeover only runs the next time `role.acquire`
  is invoked, i.e. on the next `require("codex-ide").stop()` followed by
  `require("codex-ide").start()`, not on socket disconnect. Verified
  manually in Task 10: after killing the router process, a surviving client
  instance kept reporting `role = "client"` indefinitely (new connection
  attempts to the now-orphaned socket path failed outright), until
  `stop()`/`start()` was called explicitly inside its process, at which
  point it correctly took over as router. Automatic reconnect-on-disconnect
  is tracked as a follow-up (v1.1).
