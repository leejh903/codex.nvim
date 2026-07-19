# codex-ide.nvim

Neovim IDE context provider for the real Codex CLI IPC protocol
(`~/.codex/ipc/ipc.sock` / `${TMPDIR}/codex-ipc/ipc-${uid}.sock`).

Lets `/ide` inside a real `codex` TUI see the active file, cursor,
selection, and open tabs from Neovim — the way claudecode.nvim does for
Claude Code. Does not manage a terminal itself; pair it with a plugin that
launches the real `codex` binary (built and tested against
`ishiooon/codex.nvim`'s right-side terminal panel).

**Note on `ishiooon/codex.nvim`:** that plugin launches a real terminal
running the real `codex` binary, which is the part this project depends on
and pairs with. It *also* separately ships its own IDE-integration
mechanism (a reimplementation of Claude Code's lockfile + WebSocket
scheme, with the env vars renamed) that is unrelated to and unused by
`codex-ide.nvim` — and, per the design spec, was verified non-functional
against the real Codex IPC protocol this project implements. `/ide`
working is entirely this project's doing, running independently alongside
`ishiooon/codex.nvim`'s terminal; do not confuse the two.

## Why this exists

No other Neovim `codex.nvim` plugin found (as of 2026-07) implements the
protocol Codex's own `/ide` command actually speaks. See
`docs/superpowers/specs/2026-07-19-codex-ide-nvim-design.md` in the
dotfiles nvim config repo for the wire protocol details and how they were
confirmed against both the `openai/codex` Rust source and a
reverse-engineered VS Code extension reference.

## Install (lazy.nvim, local path)

```lua
{
  dir = "~/projects/codex-ide.nvim",
  name = "codex-ide.nvim",
  lazy = false,
  config = function()
    require("codex-ide").setup()
    require("codex-ide").start()
  end,
}
```

`start()` is called directly in `config`, so the IDE IPC provider comes up
automatically at Neovim startup — it does not wait for a `codex` terminal
to open. This avoids depending on any particular terminal plugin's buffer
filetype/autocmd behavior (fragile and plugin-specific — `ishiooon/codex.nvim`,
for example, only sets `buftype = "terminal"` on its panel, not a distinguishing
`filetype`) and avoids a race where the real `codex` process could ask `/ide`
before the router/client role has finished being acquired. Binding the two
socket paths eagerly is cheap and harmless in sessions where a `codex`
terminal is never opened, the same pattern claudecode.nvim uses for its
WebSocket server.

## Commands

- `:CodexIdeStart` / `:CodexIdeStop` / `:CodexIdeStatus`

## Multi-instance behavior

The first Neovim instance to start becomes the router for a given socket
path; every other instance connects as a client and only answers
`ide-context` requests whose `workspaceRoot` matches its own buffers/cwd/LSP
workspace folders. See `docs/superpowers/specs/2026-07-19-codex-ide-nvim-design.md`
in the dotfiles nvim config repo for the full design rationale.

## Known limitations

- v1 has no LSP/MCP diagnostics/references/workspace-symbol bridge.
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
