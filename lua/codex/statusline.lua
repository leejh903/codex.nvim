---@brief lualine component showing the current/last-viewed real file --
---i.e. what codex.current_file tracks, mirroring the file Codex's own
---/ide would report as activeFile. Purely a formatter: callers pass the
---file path in rather than this module reaching into codex.current_file
---itself, so it stays trivially testable.
local M = {}

---@param current_file string|nil path from codex.current_file's M.get()
---@return string basename of current_file, or "" if nil
function M.component(current_file)
  if not current_file then
    return ""
  end
  return vim.fn.fnamemodify(current_file, ":t")
end

---@param current_file_fn fun(): string|nil typically codex.current_file's M.get
---@return table lualine component spec: { function, cond = function }
function M.lualine_spec(current_file_fn)
  return {
    function()
      return M.component(current_file_fn())
    end,
    cond = function()
      return current_file_fn() ~= nil
    end,
  }
end

return M
