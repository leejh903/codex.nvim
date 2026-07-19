# codex.nvim

Neovim integration for the real `codex` CLI, in the spirit of
[`coder/claudecode.nvim`](https://github.com/coder/claudecode.nvim) but for
Codex: a right-side terminal running the real `codex` binary, plus a real
implementation of Codex's own local IDE IPC protocol
(`~/.codex/ipc/ipc.sock` / `${TMPDIR}/codex-ipc/ipc-${uid}.sock`) so `/ide`
inside that terminal automatically sees the active file, cursor, selection,
and open tabs from Neovim.

No other Neovim `codex.nvim` plugin found (as of 2026-07) implements the
protocol Codex's own `/ide` command actually speaks — verified empirically
against several candidates this project replaced, including one
(`ishiooon/codex.nvim`) that reimplements Claude Code's lockfile + WebSocket
scheme with the env vars renamed, which is a different protocol Codex does
not speak, confirmed non-functional against the real `codex` binary. See
`docs/superpowers/specs/2026-07-19-codex-ide-nvim-design.md` in the dotfiles
nvim config repo for the wire protocol details and how they were confirmed
against both the `openai/codex` Rust source and a reverse-engineered VS Code
extension reference.

## Install (lazy.nvim, local path)

```lua
{
  dir = "~/projects/codex.nvim",
  name = "codex.nvim",
  dependencies = { "folke/snacks.nvim" },
  lazy = false,
  config = function()
    require("codex").setup()
    require("codex").start()
    require("codex.terminal").setup({
      split_side = "right",
      split_width_percentage = 0.30,
    })
  end,
  keys = {
    { "<leader>cc", "<cmd>Codex<cr>", desc = "Codex: toggle (right)" },
    { "<leader>cf", "<cmd>CodexFocus<cr>", desc = "Codex: focus" },
    { "<leader>cs", "<cmd>CodexSend<cr>", mode = "v", desc = "Codex: send selection" },
  },
}
```

`codex.terminal` is a minimal, self-contained Snacks.nvim-based terminal
wrapper — no separate terminal plugin needed. `require("codex").start()` is
called directly in `config`, so the IDE IPC provider comes up automatically
at Neovim startup, independent of whether/when the terminal is ever opened.
This avoids a race where the real `codex` process could ask `/ide` before
the router/client role has finished being acquired. Binding the two socket
paths eagerly is cheap and harmless in sessions where the terminal is never
opened — the same pattern `claudecode.nvim` uses for its WebSocket server.

## Commands

- `:Codex` — toggle the right-side terminal running the real `codex` CLI
- `:CodexFocus` — focus the terminal (opening it if closed) without toggling it shut
- `:CodexSend` (visual mode) — reference the current selection in the terminal's prompt as an `@file:line-line` mention (Codex's own native mention syntax; resolves via fuzzy file search and attaches the referenced range) — for pointing at a *past* selection no longer under the cursor. The IDE IPC provider already shares the *current* file/selection automatically the moment Codex asks via `/ide`, so this is for the separate "let me point you at something else" case, mirroring `claudecode.nvim`'s send-selection UX via Codex's own prompt syntax rather than a push RPC Codex's protocol doesn't expose.
- `:CodexIpcStart` / `:CodexIpcStop` / `:CodexIpcStatus` — manage the IDE IPC provider directly (auto-started at Neovim startup; these are for manual control/debugging, not part of normal daily use)

## Multi-instance behavior

The first Neovim instance to start becomes the router for a given socket
path; every other instance connects as a client and only answers
`ide-context` requests whose `workspaceRoot` matches its own buffers/cwd/LSP
workspace folders. See `docs/superpowers/specs/2026-07-19-codex-ide-nvim-design.md`
in the dotfiles nvim config repo for the full design rationale.

## Known limitations

- v1 has no LSP/MCP diagnostics/references/workspace-symbol bridge.
- No diff accept/reject UI (unlike `claudecode.nvim`'s `ClaudeCodeDiffAccept`/
  `ClaudeCodeDiffDeny`): Codex's `/ide` IPC protocol only covers editor
  context (`ide-context`), not a push/tool-call mechanism for proposed edits
  the way Claude Code's MCP integration does. Reviewing and applying Codex's
  proposed changes happens directly in the `:Codex` terminal itself.
- **No automatic router failover.** If the Neovim instance acting as router
  (the one that bound the socket first) crashes or is killed, surviving
  client instances do not detect this and self-promote automatically —
  `role.lua`'s stale-socket takeover only runs the next time `role.acquire`
  is invoked, i.e. on the next `require("codex").stop()` followed by
  `require("codex").start()`, not on socket disconnect. Verified
  manually in Task 10: after killing the router process, a surviving client
  instance kept reporting `role = "client"` indefinitely (new connection
  attempts to the now-orphaned socket path failed outright), until
  `stop()`/`start()` was called explicitly inside its process, at which
  point it correctly took over as router. Automatic reconnect-on-disconnect
  is tracked as a follow-up (v1.1).
