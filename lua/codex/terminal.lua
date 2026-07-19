---@brief Minimal Snacks.nvim-based terminal wrapper for the real `codex` CLI.
---Deliberately much simpler than other codex.nvim terminal providers (no
---cursor-anchor-preservation hacks, no lockfile scanning, no status
---indicator): opens/toggles a single right-side terminal running `codex`.
---Pairs with the rest of codex.nvim, which answers /ide requests
---automatically for the *current* file/selection -- :CodexSend below is for
---the separate case of referencing a *past* selection (one no longer under
---the cursor) in a prompt, mirroring claudecode.nvim's send-selection UX via
---Codex's own native `@file:line-line` prompt-mention syntax rather than a
---push RPC Codex's protocol doesn't have.
local M = {}

local defaults = {
  cmd = "codex",
  split_side = "right",
  split_width_percentage = 0.30,
  -- Codex has no CLI flag/config option documented for starting with IDE
  -- context already on (codex-rs/tui/src/chatwidget/constructor.rs shows
  -- IdeContextState::default() always starts disabled). Passing "/ide" as
  -- codex's positional [PROMPT] argument looked like it worked (it printed
  -- an "IDE workspace connected" banner), but `codex --help` documents
  -- [PROMPT] as a plain "user prompt to start the session" -- it's
  -- submitted as an ordinary chat message, not routed through the TUI's
  -- own composer-level slash-command handling the way actually typing
  -- "/ide" and pressing Enter is, and real activeFile tracking turned out
  -- to only be reliable via the latter. So auto_enable_ide instead polls
  -- the terminal buffer for the TUI's ready banner and simulates that
  -- keypress (see auto_send_ide below) once booted.
  auto_enable_ide = true,
}

M.state = {
  config = vim.deepcopy(defaults),
  terminal = nil,
}

---@param opts table|nil { cmd, split_side, split_width_percentage }
function M.setup(opts)
  M.state.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  vim.api.nvim_create_user_command("Codex", M.toggle, { desc = "Toggle the Codex terminal" })
  vim.api.nvim_create_user_command("CodexFocus", M.focus, { desc = "Focus the Codex terminal" })
  vim.api.nvim_create_user_command(
    "CodexSend",
    M.send_selection,
    { desc = "Send the current visual selection to the Codex terminal", range = true }
  )
end

---@param deps table|nil { snacks = <Snacks module> } overrides the real Snacks require for testing
---@return table|nil Snacks the resolved Snacks module, or nil if unavailable (already notified)
local function resolve_snacks(deps)
  deps = deps or {}
  local Snacks = deps.snacks
  if not Snacks then
    local ok, real_snacks = pcall(require, "snacks")
    if ok then
      Snacks = real_snacks
    end
  end
  if not (Snacks and Snacks.terminal) then
    vim.notify("codex.terminal: snacks.nvim terminal not available", vim.log.levels.ERROR)
    return nil
  end
  return Snacks
end

-- Text that shows up in the real Codex TUI's buffer once it's finished
-- booting and is ready for input.
local READY_MARKERS = { "model:", "Explain this codebase", ">_ OpenAI Codex" }

---Polls a newly-opened terminal's buffer for the Codex TUI's ready banner,
---then simulates typing "/ide" and pressing Enter -- the only path that
---reliably enables real IDE-context tracking (see defaults.auto_enable_ide
---above). Sends "/ide" and "\r" as two separate chansend calls rather than
---one combined "/ide\r": a single call delivers the whole string as one
---atomic write, which the TUI's composer treats like a paste -- the
---trailing \r lands as literal input rather than "submit", leaving "/ide"
---typed but never sent (confirmed empirically). A short defer between the
---two calls makes the \r arrive as its own distinct keypress-like event.
---Gives up silently after `max_attempts` if the banner never appears (e.g.
---`codex` failed to start), since auto-enable is a convenience, not
---something worth erroring over.
---@param term table the newly opened terminal instance
---@param deps table|nil { defer_fn = fun(cb, ms), chansend = fun(chan, data) } overrides for testing
local function auto_send_ide(term, deps)
  deps = deps or {}
  local defer_fn = deps.defer_fn or vim.defer_fn
  local chansend = deps.chansend or vim.fn.chansend

  local attempts = 0
  local max_attempts = 30 -- ~15s at 500ms

  local function check()
    attempts = attempts + 1
    if not (term.buf and vim.api.nvim_buf_is_valid(term.buf)) then
      return
    end

    local text = table.concat(vim.api.nvim_buf_get_lines(term.buf, 0, -1, false), "\n")
    local ready = false
    for _, marker in ipairs(READY_MARKERS) do
      if text:find(marker, 1, true) then
        ready = true
        break
      end
    end

    if ready then
      local chan = vim.bo[term.buf].channel
      chansend(chan, "/ide")
      defer_fn(function()
        chansend(chan, "\r")
      end, 50)
      return
    end

    if attempts < max_attempts then
      defer_fn(check, 500)
    end
  end

  defer_fn(check, 500)
end

---Ensures a terminal instance exists (opening one if needed) without
---toggling an already-open one shut. Shared by focus() and send_selection(),
---which both need the terminal open+visible, never closed as a side effect.
---@param deps table|nil { snacks = <Snacks module>, defer_fn, chansend } overrides for testing
---@return table|nil terminal the live Snacks terminal instance, or nil if unavailable
local function ensure_open(deps)
  local term = M.state.terminal
  if term and term:buf_valid() then
    if not term:win_valid() then
      term:show()
    end
    return term
  end

  local Snacks = resolve_snacks(deps)
  if not Snacks then
    return nil
  end

  local config = M.state.config
  local new_term = Snacks.terminal.open({ config.cmd }, {
    win = {
      position = config.split_side,
      width = config.split_width_percentage,
      height = 0,
    },
  })
  M.state.terminal = new_term

  if new_term and config.auto_enable_ide then
    auto_send_ide(new_term, deps)
  end

  return new_term
end

---@param deps table|nil { snacks = <Snacks module> } overrides the real Snacks require for testing
function M.toggle(_, deps)
  local Snacks = resolve_snacks(deps)
  if not Snacks then
    return
  end

  local term = M.state.terminal
  if term and term:buf_valid() then
    term:toggle()
    return
  end

  ensure_open(deps)
end

---Opens the terminal if needed and focuses it, without closing an
---already-open one (unlike toggle()).
---@param deps table|nil { snacks = <Snacks module> } overrides the real Snacks require for testing
function M.focus(_, deps)
  local term = ensure_open(deps)
  if term and term.win and vim.api.nvim_win_is_valid(term.win) then
    vim.api.nvim_set_current_win(term.win)
  end
end

---@param path string absolute file path
---@return string relative to cwd if inside it, else the path unchanged
local function relative_to_cwd(path)
  local cwd = (vim.uv or vim.loop).cwd()
  if cwd and vim.startswith(path, cwd .. "/") then
    return path:sub(#cwd + 2)
  end
  return path
end

---Sends the last visual selection into the Codex terminal's prompt as a
---native `@file:line-line ` mention (Codex resolves `@` mentions via fuzzy
---file search and attaches their content -- see the design spec's protocol
---notes), rather than pasting raw selected text. Does not press Enter: the
---user finishes typing their actual question after the mention, same as
---typing `@` manually in the Codex prompt.
---@param opts table|nil range info from nvim_create_user_command (unused;
---the range is read from the '</'> marks like context.lua does, so this
---works identically whether invoked from a visual-mode keymap or `:'<,'>CodexSend`)
---@param deps table|nil { snacks = <Snacks module> } overrides the real Snacks require for testing
function M.send_selection(opts, deps)
  local bufnr = vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path == "" then
    vim.notify("codex.terminal: current buffer has no file to reference", vim.log.levels.WARN)
    return
  end

  local start_mark = vim.api.nvim_buf_get_mark(bufnr, "<")
  local end_mark = vim.api.nvim_buf_get_mark(bufnr, ">")
  if start_mark[1] == 0 or end_mark[1] == 0 then
    vim.notify("codex.terminal: no visual selection to send", vim.log.levels.WARN)
    return
  end

  local mention
  if start_mark[1] == end_mark[1] then
    mention = string.format("@%s:%d ", relative_to_cwd(path), start_mark[1])
  else
    mention = string.format("@%s:%d-%d ", relative_to_cwd(path), start_mark[1], end_mark[1])
  end

  local term = ensure_open(deps)
  if not term then
    return
  end
  if term.win and vim.api.nvim_win_is_valid(term.win) then
    vim.api.nvim_set_current_win(term.win)
  end

  local chan = vim.bo[term.buf].channel
  vim.fn.chansend(chan, mention)
end

return M
