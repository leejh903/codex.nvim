---@brief Tracks the most recently entered "real" file buffer (buftype == ""
---with a non-empty name) -- i.e. what /ide would currently report as the
---active file (mirrors context.lua's own snapshot() semantics: an unnamed
---or special buffer has no activeFile). Stays "sticky" on the last real
---file (and its last cursor position) while focus is in a special buffer,
---e.g. the :Codex terminal itself -- exactly the moment a live "what does
---Codex see" indicator matters most. context.lua's snapshot() consults this
---module as a fallback when the current buffer isn't a usable activeFile.
local M = {}

M.state = {
  current_file = nil,
  current_bufnr = nil,
  -- { line, character }, 0-indexed like context.lua's convention -- the
  -- cursor position in current_bufnr as of the last time we left it.
  last_cursor = nil,
}

---@param bufnr number
---@return boolean true if bufnr is a real, named file buffer
local function is_real_buf(bufnr)
  return vim.bo[bufnr].buftype == "" and vim.api.nvim_buf_get_name(bufnr) ~= ""
end

---@param bufnr number
local function track_enter(bufnr)
  if is_real_buf(bufnr) then
    M.state.current_file = vim.api.nvim_buf_get_name(bufnr)
    M.state.current_bufnr = bufnr
  end
end

-- Snapshot the cursor position of the file we're about to leave. Uses
-- BufLeave/WinLeave rather than CursorMoved: it fires deterministically on
-- every buffer/window switch (even if the cursor never moved since entry),
-- and the leaving window/buffer are still current when the callback runs.
---@param bufnr number
local function track_leave(bufnr)
  if bufnr == M.state.current_bufnr and is_real_buf(bufnr) then
    local cursor = vim.api.nvim_win_get_cursor(0)
    M.state.last_cursor = { line = cursor[1] - 1, character = cursor[2] }
  end
end

function M.setup()
  -- Named, cleared augroup: setup() is idempotent (calling it again, e.g.
  -- from repeated test runs, replaces rather than stacks the autocmd).
  local group = vim.api.nvim_create_augroup("codex_current_file", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
    group = group,
    callback = function(args)
      track_enter(args.buf)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave" }, {
    group = group,
    callback = function(args)
      track_leave(args.buf)
    end,
  })
  -- Catch whatever buffer is already active at setup time (e.g. a
  -- lazy=false plugin's config() runs at VimEnter, before any BufEnter
  -- fires for the buffer Neovim opened at startup).
  track_enter(vim.api.nvim_get_current_buf())
end

---@return string|nil the last real file entered, or nil if none yet
function M.get()
  return M.state.current_file
end

---@return number|nil bufnr of the last real file entered, or nil if none yet
function M.get_bufnr()
  return M.state.current_bufnr
end

---@return table|nil { line, character } cursor position as of the last
---time the tracked file was left, or nil if it's never been left yet
function M.get_cursor()
  return M.state.last_cursor
end

return M
