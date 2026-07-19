---@brief Tracks the most recently entered "real" file buffer (buftype == ""
---with a non-empty name) -- i.e. what /ide would currently report as the
---active file (mirrors context.lua's own snapshot() semantics: an unnamed
---or special buffer has no activeFile). Stays "sticky" on the last real
---file while focus is in a special buffer, e.g. the :Codex terminal itself
----- exactly the moment a live "what does Codex see" indicator matters most.
local M = {}

M.state = {
  current_file = nil,
}

---@param bufnr number
local function track(bufnr)
  if vim.bo[bufnr].buftype == "" then
    local name = vim.api.nvim_buf_get_name(bufnr)
    if name ~= "" then
      M.state.current_file = name
    end
  end
end

function M.setup()
  -- Named, cleared augroup: setup() is idempotent (calling it again, e.g.
  -- from repeated test runs, replaces rather than stacks the autocmd).
  local group = vim.api.nvim_create_augroup("codex_current_file", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
    group = group,
    callback = function(args)
      track(args.buf)
    end,
  })
  -- Catch whatever buffer is already active at setup time (e.g. a
  -- lazy=false plugin's config() runs at VimEnter, before any BufEnter
  -- fires for the buffer Neovim opened at startup).
  track(vim.api.nvim_get_current_buf())
end

---@return string|nil the last real file entered, or nil if none yet
function M.get()
  return M.state.current_file
end

return M
