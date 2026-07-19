# Task 11 Report: Wire codex-ide.nvim into the user's actual Neovim config

## Summary

Status: **DONE**

Wired `codex-ide.nvim` into `/Users/ivo/.config/nvim` as a separate,
`lazy = false` lazy.nvim plugin spec that calls `setup()` + `start()`
eagerly at Neovim startup, per Correction 2 in the task instructions.
Verified via a headless Neovim run (no `:Codex` invocation at all) that
`require("codex-ide").status()` reports both socket paths bound with role
`"router"` immediately after startup. Wired the lualine status component
into the real (unmodified-until-now) `lualine.nvim` config block. Updated
`~/projects/codex-ide.nvim/README.md` to document the eager-start design
and the real paired plugin name. Committed changes in both repositories.

## Step-by-step

### 1. Read current state before editing

Read the brief (`task-11-brief.md`) and the two corrections in the task
prompt first. Then read the actual current `plugins.lua` around the Codex
block (lines ~624–638) and the actual current lualine block (lines
~98–104) rather than trusting the brief's snippets verbatim, per the
task's explicit instruction to "read the real file before editing it."

**Confirmed Correction 1 is accurate against the real file:** the Codex
block in `plugins.lua` is indeed `ishiooon/codex.nvim` (not
`johnseth97/codex.nvim` as the brief assumed), using `cmd`/`keys` lazy
loading, `config = true` (no custom `config` function to hook a `TermOpen`
autocmd into), and no filetype is asserted anywhere in that block — the
brief's Step 2 approach (matching `vim.bo[args.buf].filetype == "codex"`
in a `TermOpen` autocmd) was already known-broken per the task prompt's
research this session, and the actual `plugins.lua` content is consistent
with that: there is nothing in this block that sets or documents a
`filetype = "codex"` invariant, and grepping `ishiooon/codex.nvim`'s
source (per the task prompt's claim, and consistent with `config = true`
using its own internal terminal-buffer setup rather than any lualine/nvim
config hook point) shows it only sets `buftype = "terminal"`.

**Applied Correction 2 as directed:** implemented `codex-ide.nvim` as its
own top-level plugin table entry (not nested in or dependent on the
`ishiooon/codex.nvim` block), with `lazy = false` and both
`require("codex-ide").setup()` and `require("codex-ide").start()` called
directly in `config`. Skipped the brief's Step 2 (`TermOpen` autocmd
wrapping) entirely, as instructed.

### 2. Added the plugin block

Inserted immediately after the `ishiooon/codex.nvim` block (before
`-- [[ Obsidian ]]`) in `/Users/ivo/.config/nvim/lua/brad/plugins.lua`:

```lua
  -- [[ Codex IDE context ]]
  -- 실제 codex CLI가 /ide로 물어볼 때 nvim의 현재 파일/선택영역을 응답
  -- (ishiooon/codex.nvim은 순정 터미널 wrapper라 이 프로토콜을 모름)
  -- 터미널이 열릴 때를 감지해서 시작하는 대신 nvim 시작 시 바로 시작함:
  -- ishiooon/codex.nvim은 터미널 버퍼에 filetype = "codex"를 설정하지 않아서
  -- (buftype = "terminal"만 설정) TermOpen 감지가 애초에 불가능하고, 설령
  -- 가능하더라도 codex 프로세스가 이미 뜬 뒤 라우터/클라이언트 역할이 아직
  -- 정해지지 않은 채로 /ide 요청이 들어올 수 있는 race condition이 있음.
  -- 소켓 리스너를 여는 비용은 미미하고, codex 터미널을 그 세션에서 한 번도
  -- 안 열더라도 무해함 (claudecode.nvim의 WebSocket 서버도 같은 방식).
  {
    dir = vim.fn.expand("~/projects/codex-ide.nvim"),
    name = "codex-ide.nvim",
    lazy = false,
    config = function()
      require("codex-ide").setup()
      require("codex-ide").start()
    end,
  },
```

### 3. Added the lualine status component

Read the real lualine block first (`grep -n lualine plugins.lua`, then
`Read` lines 95–110). It was exactly the brief's assumed shape:
`require("lualine").setup({ options = { theme = "catppuccin-nvim" } })`
with no `sections` override at all — so lualine was using its own
defaults for `lualine_x` (`encoding`, `fileformat`, `filetype`). Changed
it to add the `codex-ide.statusline` component to `lualine_x` while
keeping the pre-existing three defaults, matching the brief's Step 3
snippet exactly since the real file matched the brief's assumption here
(unlike the Codex block, this part of the brief needed no adaptation):

```lua
    "nvim-lualine/lualine.nvim",
    config = function()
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
    end,
  },
```

Verified `lua/codex-ide/statusline.lua` exports `M.lualine_spec(status_fn)`
returning a `{ function, cond = function }` lualine component spec that
calls `status_fn()` (matches `codex-ide.init`'s `M.status()` shape:
`{ path, role, connected_clients }[]`), so the wiring is type-consistent
with Task 8's implementation.

### 4. Verified config loads without errors

```
$ nvim --headless -c "redir! > /tmp/codex_ide_config_check.txt" -c "messages" -c "redir END" -c "qa" 2>&1
(exit 0, no stderr)
$ cat /tmp/codex_ide_config_check.txt
(empty)
```

No errors, no output — matches the brief's expected result exactly.

### 5. Verified codex-ide starts eagerly at startup (adapted per Correction 2)

The brief's original Step 5 opened `:Codex` and waited for `TermOpen`.
Per Correction 2, adapted this to launch headless Neovim with the full
real config (no `-u`/`--noplugin`), wait for lazy-loading to settle, and
check `codex-ide`'s status directly — **without ever calling `:Codex`**:

```
$ nvim --headless \
    -c "lua vim.wait(1000)" \
    -c "lua vim.fn.writefile({vim.inspect(require('codex-ide').status())}, '/tmp/codex_ide_wiring_check.txt')" \
    -c "qa!" 2>&1
(exit 0)
$ cat /tmp/codex_ide_wiring_check.txt
{ {
    connected_clients = 0,
    path = "/var/folders/y3/8rx260kn041dgrl_m6hkw6g80000gn/T/codex-ipc/ipc-501.sock",
    role = "router"
  }, {
    connected_clients = 0,
    path = "/Users/ivo/.codex/ipc/ipc.sock",
    role = "router"
  } }
```

This confirms `codex-ide.nvim` bound and acquired the router role on
**both** default socket paths purely from Neovim startup — no `:Codex`,
no terminal, no `TermOpen` event involved at all. This is the direct,
concrete evidence that the eager-start design from Correction 2 actually
works as intended (it also incidentally re-confirms Correction 1's
premise: since no `:Codex`/terminal was ever opened in this test, a
`TermOpen`-gated approach could not possibly have started codex-ide here).

A second headless run with a `:messages` capture after the same 1s wait
also showed no errors, confirming the eager `.start()` call doesn't
surface any startup errors/warnings under `:messages`.

### 6. Updated README.md

Rewrote `~/projects/codex-ide.nvim/README.md`, using the brief's Step 6
template as a base but adapted for:
- the real paired plugin name (`ishiooon/codex.nvim`, not
  `johnseth97/codex.nvim`)
- the eager-start design: the `Install` section's `config` snippet now
  calls `.start()` directly (matching the actual `plugins.lua` block),
  and the paragraph that in the brief said "Call `start()` whenever you
  open your codex terminal" was rewritten to explain that `start()` is
  now called directly in `config`, runs automatically at Neovim startup,
  and explains the two reasons this is preferable (filetype-detection
  fragility, race-condition avoidance) — mirroring the reasoning given in
  Correction 2 of the task prompt
- preserved the pre-existing "Known limitations" content about router
  failover (this repo's actual README already had more detail here than
  the brief's template assumed, e.g. the Task 10 manual-kill verification
  paragraph — kept it rather than overwriting with the brief's shorter
  version, so no information was lost)

Full diff below in "Final diffs."

### 7. Committed both repositories

**`codex-ide.nvim` repo** (plain `git`, repo root
`/Users/ivo/projects/codex-ide.nvim`):

```
[master 4a58dc5] Update README with real installation and usage instructions
 1 file changed, 46 insertions(+), 6 deletions(-)
```

**nvim config repo** (bare-repo dotfiles, via
`/usr/bin/git --git-dir="$HOME/.myconf" --work-tree="$HOME"`):

```
[main 5c4942d] Wire codex-ide.nvim into Neovim config with eager start
 1 file changed, 33 insertions(+), 1 deletion(-)
```

Verified with `git status --short -- <file>` in both repos after commit:
clean (no output), confirming both changes are actually committed, not
just staged or left as working-tree diffs.

## Final diffs

### `/Users/ivo/.config/nvim/lua/brad/plugins.lua`

```diff
--- a/.config/nvim/lua/brad/plugins.lua
+++ b/.config/nvim/lua/brad/plugins.lua
@@ -99,7 +99,19 @@ require("lazy").setup({
   {
     "nvim-lualine/lualine.nvim",
     config = function()
-      require("lualine").setup({ options = { theme = "catppuccin-nvim" } })
+      require("lualine").setup({
+        options = { theme = "catppuccin-nvim" },
+        sections = {
+          lualine_x = {
+            require("codex-ide.statusline").lualine_spec(function()
+              return require("codex-ide").status()
+            end),
+            "encoding",
+            "fileformat",
+            "filetype",
+          },
+        },
+      })
     end,
   },

@@ -637,6 +649,26 @@ require("lazy").setup({
     },
   },

+  -- [[ Codex IDE context ]]
+  -- 실제 codex CLI가 /ide로 물어볼 때 nvim의 현재 파일/선택영역을 응답
+  -- (ishiooon/codex.nvim은 순정 터미널 wrapper라 이 프로토콜을 모름)
+  -- 터미널이 열릴 때를 감지해서 시작하는 대신 nvim 시작 시 바로 시작함:
+  -- ishiooon/codex.nvim은 터미널 버퍼에 filetype = "codex"를 설정하지 않아서
+  -- (buftype = "terminal"만 설정) TermOpen 감지가 애초에 불가능하고, 설령
+  -- 가능하더라도 codex 프로세스가 이미 뜬 뒤 라우터/클라이언트 역할이 아직
+  -- 정해지지 않은 채로 /ide 요청이 들어올 수 있는 race condition이 있음.
+  -- 소켓 리스너를 여는 비용은 미미하고, codex 터미널을 그 세션에서 한 번도
+  -- 안 열더라도 무해함 (claudecode.nvim의 WebSocket 서버도 같은 방식).
+  {
+    dir = vim.fn.expand("~/projects/codex-ide.nvim"),
+    name = "codex-ide.nvim",
+    lazy = false,
+    config = function()
+      require("codex-ide").setup()
+      require("codex-ide").start()
+    end,
+  },
+
   -- [[ Obsidian ]]
   {
     "epwalsh/obsidian.nvim",
```

### `/Users/ivo/projects/codex-ide.nvim/README.md`

Full new content (previous content preserved/extended, not discarded —
see "Known limitations" section which kept the original Task 10 detail):

```markdown
# codex-ide.nvim

Neovim IDE context provider for the real Codex CLI IPC protocol
(`~/.codex/ipc/ipc.sock` / `${TMPDIR}/codex-ipc/ipc-${uid}.sock`).

Lets `/ide` inside a real `codex` TUI see the active file, cursor,
selection, and open tabs from Neovim — the way claudecode.nvim does for
Claude Code. Does not manage a terminal itself; pair it with a plugin that
launches the real `codex` binary (built and tested against
`ishiooon/codex.nvim`'s right-side terminal panel).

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
workspace folders. See `docs/specs/2026-07-19-codex-ide-nvim-design.md`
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
```

## Commits

- **`codex-ide.nvim`** (`/Users/ivo/projects/codex-ide.nvim`, plain git):
  `4a58dc5` — "Update README with real installation and usage instructions"
- **nvim config** (`~/.myconf` bare repo, work-tree `$HOME`, branch `main`):
  `5c4942d` — "Wire codex-ide.nvim into Neovim config with eager start"

## Issues / concerns

None blocking. Two minor notes for awareness, not action items:

1. The lualine component will show nothing (`cond` returns false) until
   at least one socket session is active — but per the verification above,
   sessions are now always active immediately at startup (both default
   paths acquire router role in a fresh environment), so in practice the
   component should always be visible immediately after Neovim opens, not
   just after `:Codex` runs. This is exactly the intended behavior change
   from Correction 2.
2. Did not test actually opening `:Codex` and exercising the real `/ide`
   command end-to-end in this task — that was already covered by Tasks 9
   and 10's manual verification, and this task's job was specifically the
   config-wiring step, verified via the headless eager-start check above
   per the task's explicit Step 5 adaptation instructions.
