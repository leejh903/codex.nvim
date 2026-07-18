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
