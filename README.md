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
(`ishiooon/codex.nvim`, a different, unaffiliated project of the same name)
that reimplements Claude Code's lockfile + WebSocket scheme with the env
vars renamed, which is a different protocol Codex does not speak, confirmed
non-functional against the real `codex` binary.

## Requirements

- Neovim >= 0.10
- The real [`codex` CLI](https://github.com/openai/codex), installed and
  logged in (`codex login`)
- [`folke/snacks.nvim`](https://github.com/folke/snacks.nvim) (used for the
  built-in terminal)

## Install

Using [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "leejh903/codex.nvim",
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

### Optional: live "current file" statusline component

`codex.current_file` tracks the most recently focused real file buffer
(staying "sticky" while focus is in the `:Codex` terminal itself), and
`codex.statusline` turns that into a [lualine](https://github.com/nvim-lualine/lualine.nvim)
component:

```lua
require("codex.current_file").setup()

require("lualine").setup({
  sections = {
    lualine_x = {
      require("codex.statusline").lualine_spec(require("codex.current_file").get),
    },
  },
})
```

### Optional: auto-enable IDE context

`codex.terminal`'s `auto_enable_ide` option (default `true`) polls a newly
opened `:Codex` terminal for the real TUI's ready banner and automatically
types `/ide` for you, so IDE context is on from the start of every session
without doing it by hand. Set `auto_enable_ide = false` in
`require("codex.terminal").setup({...})` to disable it.

## Multi-instance behavior

The first Neovim instance to start becomes the router for a given socket
path; every other instance connects as a client and only answers
`ide-context` requests whose `workspaceRoot` matches its own buffers/cwd/LSP
workspace folders.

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
  `require("codex").start()`, not on socket disconnect. Verified manually:
  after killing the router process, a surviving client instance kept
  reporting `role = "client"` indefinitely (new connection attempts to the
  now-orphaned socket path failed outright), until `stop()`/`start()` was
  called explicitly inside its process, at which point it correctly took
  over as router. Automatic reconnect-on-disconnect is tracked as a
  follow-up (v1.1).

## Development

This project was built test-first; the full suite lives under `tests/` and
runs via [plenary.nvim](https://github.com/nvim-lua/plenary.nvim)'s busted
harness:

```sh
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/context_spec.lua')" -c "qa!"
```

(swap in any file under `tests/`; `plenary.nvim` must be on the runtimepath
— `tests/minimal_init.lua` expects it at `~/.local/share/nvim/lazy/plenary.nvim`).

`.sdd/` contains the task-by-task development ledger (briefs,
implementation reports, and review diffs) from the project's original
subagent-driven-development build, kept for anyone curious how it came
together.

## License

[MIT](LICENSE)
