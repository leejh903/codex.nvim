---@brief lualine component summarizing this Neovim instance's role
---(router/client) and connected-client count for each active Codex IDE IPC
---socket session. Purely a formatter: callers pass status data in rather
---than this module reaching into codex.init itself, so it stays
---trivially testable.
local M = {}

---@param status_entries table[] shape matches codex.init's M.status()
---@return string
function M.component(status_entries)
  if #status_entries == 0 then
    return ""
  end

  local parts = {}
  local last_shared_file = nil
  for _, entry in ipairs(status_entries) do
    if entry.role == "router" then
      table.insert(parts, string.format("codex:router(%d)", entry.connected_clients))
    else
      table.insert(parts, "codex:client")
    end
    -- All sessions on one Neovim instance report the same live buffer state,
    -- so any entry's last_shared_file is representative -- take the first one seen.
    if not last_shared_file and entry.last_shared_file then
      last_shared_file = entry.last_shared_file
    end
  end

  if last_shared_file then
    table.insert(parts, vim.fn.fnamemodify(last_shared_file, ":t"))
  end

  return table.concat(parts, " ")
end

---@param status_fn fun(): table[] typically codex's M.status
---@return table lualine component spec: { function, cond = function }
function M.lualine_spec(status_fn)
  return {
    function()
      return M.component(status_fn())
    end,
    cond = function()
      return #status_fn() > 0
    end,
  }
end

return M
