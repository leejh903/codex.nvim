## Task 11: Wire into the user's actual Neovim config

**Files:**
- Modify: `/Users/ivo/.config/nvim/lua/brad/plugins.lua`
- Modify: `~/projects/codex-ide.nvim/README.md`

**Interfaces:**
- Consumes: the finished `codex-ide.nvim` plugin from Tasks 1–10, lazy.nvim's `dir` spec field (points lazy.nvim at a local path instead of cloning from GitHub — appropriate since this repo lives locally at `~/projects/codex-ide.nvim` and per the spec, whether/when to push it to GitHub is left to the user).

- [ ] **Step 1: Add the plugin to `plugins.lua`, next to the existing `johnseth97/codex.nvim` block**

Read the current Codex block first to place this correctly:

```bash
grep -n "codex" /Users/ivo/.config/nvim/lua/brad/plugins.lua
```

Add immediately after the existing `johnseth97/codex.nvim` entry:

```lua
  -- [[ Codex IDE context ]]
  -- 실제 codex CLI가 /ide로 물어볼 때 nvim의 현재 파일/선택영역을 응답
  -- (johnseth97/codex.nvim은 순정 터미널 wrapper라 이 프로토콜을 모름)
  {
    dir = vim.fn.expand("~/projects/codex-ide.nvim"),
    name = "codex-ide.nvim",
    lazy = false,
    config = function()
      require("codex-ide").setup()
    end,
  },
```

- [ ] **Step 2: Hook `codex-ide`'s start into the existing `:Codex`/`:CodexToggle` commands**

Per the spec, `codex-ide` should start when the sidebar opens rather than
unconditionally at Neovim startup. `johnseth97/codex.nvim` exposes no
autocmd/event for this, so wrap its commands. Add this to the
`config = function() ... end` block from Step 1 (after `require("codex-ide").setup()`):

```lua
      local codex_ide_started = false
      vim.api.nvim_create_autocmd("TermOpen", {
        pattern = "*",
        callback = function(args)
          if vim.bo[args.buf].filetype == "codex" and not codex_ide_started then
            codex_ide_started = true
            require("codex-ide").start()
          end
        end,
      })
```

This relies on `johnseth97/codex.nvim` setting `filetype = "codex"` on its
terminal buffer (confirmed in that plugin's `create_clean_buf()` —
`vim.api.nvim_buf_set_option(buf, "filetype", "codex")` — during earlier
research this session).

- [ ] **Step 3: Add the lualine status component**

Find the existing `lualine.nvim` config block:

```bash
grep -n "lualine" /Users/ivo/.config/nvim/lua/brad/plugins.lua
```

It currently reads (from earlier in this session):
```lua
      require("lualine").setup({ options = { theme = "catppuccin-nvim" } })
```

Change it to add the codex-ide component to an existing lualine section
(e.g. `lualine_x`):

```lua
      require("lualine").setup({
        options = { theme = "catppuccin-nvim" },
        sections = {
          lualine_x = {
            require("codex-ide.statusline").lualine_spec(function()
              return require("codex-ide").status()
            end),
            "encoding",
            "fileformat",
            "filetype",
          },
        },
      })
```

(Keep whatever the existing `lualine_x` default components are —
`encoding`/`fileformat`/`filetype` is lualine's own default for that
section; adjust to match whatever is actually there if this project
customized it further since the plugins.lua snippet seen earlier this
session did not show a `sections` override, meaning it was using lualine's
defaults for every section except `options.theme`.)

- [ ] **Step 4: Verify the config loads without errors**

```bash
cd /Users/ivo/.config/nvim
nvim --headless -c "redir! > /tmp/codex_ide_config_check.txt" -c "messages" -c "redir END" -c "qa" 2>&1
cat /tmp/codex_ide_config_check.txt
```
Expected: no output (no errors).

- [ ] **Step 5: Verify `:Codex` still opens the terminal and starts codex-ide**

```bash
cd /Users/ivo/.config/nvim
nvim --headless lua/brad/plugins.lua -c "lua vim.wait(500)" -c "Codex" -c "lua vim.wait(2000)" \
  -c "lua vim.fn.writefile({vim.inspect(require('codex-ide').status())}, '/tmp/codex_ide_wiring_check.txt')" \
  -c "qa!" 2>&1
cat /tmp/codex_ide_wiring_check.txt
```
Expected: a non-empty list with at least one entry whose `role` is
`"router"` or `"client"`.

- [ ] **Step 6: Update `~/projects/codex-ide.nvim/README.md` with real usage instructions**

```bash
cat > ~/projects/codex-ide.nvim/README.md << 'EOF'
# codex-ide.nvim

Neovim IDE context provider for the real Codex CLI IPC protocol
(`~/.codex/ipc/ipc.sock` / `${TMPDIR}/codex-ipc/ipc-${uid}.sock`).

Lets `/ide` inside a real `codex` TUI see the active file, cursor,
selection, and open tabs from Neovim — the way claudecode.nvim does for
Claude Code. Does not manage a terminal itself; pair it with a plugin that
launches the real `codex` binary (built and tested against
`johnseth97/codex.nvim`'s right-side terminal panel).

## Why this exists

No other Neovim `codex.nvim` plugin found (as of 2026-07) implements the
protocol Codex's own `/ide` command actually speaks. See
`docs/protocol-notes.md` for the wire protocol details and how they were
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
  end,
}
```

Call `require("codex-ide").start()` whenever you open your `codex` terminal
(see the parent nvim config's `plugins.lua` for an example hooking this
into `johnseth97/codex.nvim`'s `TermOpen` autocmd).

## Commands

- `:CodexIdeStart` / `:CodexIdeStop` / `:CodexIdeStatus`

## Multi-instance behavior

The first Neovim instance to start becomes the router for a given socket
path; every other instance connects as a client and only answers
`ide-context` requests whose `workspaceRoot` matches its own buffers/cwd/LSP
workspace folders. See `docs/specs/2026-07-19-codex-ide-nvim-design.md`
in the dotfiles nvim config repo for the full design rationale.

## Known limitations

- v1 has no LSP/MCP diagnostics/references/workspace-symbol bridge.
- Router failover (when the router instance crashes) is currently only
  re-evaluated on `stop()`/`start()`, not automatically on disconnect —
  confirm current status in Task 10 of the implementation plan before
  relying on this in a long-running session.
EOF

cd ~/projects/codex-ide.nvim
git add README.md
git commit -m "Update README with real installation and usage instructions"
```

- [ ] **Step 7: Commit the nvim config changes**

```bash
/usr/bin/git --git-dir="$HOME/.myconf" --work-tree="$HOME" add \
  .config/nvim/lua/brad/plugins.lua
/usr/bin/git --git-dir="$HOME/.myconf" --work-tree="$HOME" commit -m "$(cat <<'EOF'
Wire codex-ide.nvim into the Codex terminal panel

Starts the IDE IPC provider when the johnseth97/codex.nvim terminal
opens, and surfaces router/client status in lualine.

Co-Authored-By: Claude Sonnet 5 <noreply@anthropic.com>
EOF
)"
```

---

## Plan self-review notes

- **Spec coverage:** frame format (Task 1), pull-based context snapshot
  (Task 2), real socket I/O (Task 3), router/client role acquisition +
  stale-socket failover (Task 4), discovery/forwarding (Task 5),
  workspaceRoot matching + response assembly (Task 6), wiring +
  both-socket-paths default (Task 7), status indicator (Task 8), the two
  required empirical verifications from the spec's "Testing / verification"
  section (Tasks 9–10), and final integration into the user's actual config
  (Task 11) are all covered.
- **Deferred by design, not missed:** LSP/MCP bridge and terminal
  management are explicitly out of v1 scope per the spec; no task
  implements them, correctly.
- **Known gap fixed during Task 4's review, not left inline:** the original
  draft had `role.acquire` return `role, handle` synchronously, with the
  client/failover branch decided by checking a flag immediately after
  calling the real (asynchronous) `socket.connect` — which meant the flag
  could never be true in time, making the stale-socket takeover permanently
  unreachable in production despite passing its own (synchronous-fake)
  tests. A task reviewer caught this against the real `socket.lua`
  semantics from Task 3. Fixed by making `role.acquire` report its result
  via an `on_result(role, handle)` callback instead of a return value, and
  correspondingly fixed `init.lua` (Task 7) to read `session.role`/
  `session.handle` (mutated by that callback) from its `on_message`
  handler rather than a stale same-scope local — and to actually send the
  client-side `initialize` handshake over the socket, which the original
  draft never did at all (a client that never announces itself is never
  added to the router's discovery pool, silently breaking multi-instance
  discovery). Both fixes are reflected directly in Tasks 4 and 7 above, not
  left as follow-up notes.
- **Type/name consistency check:** `context.snapshot` (Task 2) is consumed
  by `client.handle_ide_context_request` (Task 6) and by the manual probe
  in Task 9 only indirectly through `init.lua` — verified the field names
  (`activeFile`, `openTabs`, `fsPath`, `selection`, `activeSelectionContent`)
  match the spec's documented response shape exactly, not just informally.
  `role.acquire`'s callback signature (`on_result(role, handle)`) is used
  consistently in Task 7. `router:handle_message(conn_id, message, respond)`'s
  three-argument shape matches every call site in Task 7.
