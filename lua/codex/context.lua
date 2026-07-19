---@brief Builds an on-demand snapshot of Neovim's current editor state in
---the shape Codex's `ide-context` response expects. Pull-based: nothing in
---this module tracks state continuously: it reads live buffer/window state
---each time `snapshot()` is called -- except for activeFile's fallback,
---which consults codex.current_file's own continuously-tracked state (see
---that module) when the current buffer itself isn't a usable activeFile.
local M = {}

local current_file = require("codex.current_file")

local MAX_SELECTION_BYTES = 200000

---@param path string absolute file path
---@param workspace_root string|nil
---@return string relative path if inside workspace_root, else path unchanged
function M.relative_path(path, workspace_root)
  if workspace_root and vim.startswith(path, workspace_root .. "/") then
    return path:sub(#workspace_root + 2)
  end
  return path
end

---@param bufnr number
---@return string|nil content, table|nil start_pos, table|nil end_pos
function M.visual_selection(bufnr)
  local start_mark = vim.api.nvim_buf_get_mark(bufnr, "<")
  local end_mark = vim.api.nvim_buf_get_mark(bufnr, ">")
  if start_mark[1] == 0 or end_mark[1] == 0 then
    return nil, nil, nil
  end

  local start_line, start_col = start_mark[1] - 1, start_mark[2]
  local end_line, end_col = end_mark[1] - 1, end_mark[2]

  local ok, lines = pcall(vim.api.nvim_buf_get_text, bufnr, start_line, start_col, end_line, end_col + 1, {})
  if not ok or not lines or #lines == 0 then
    return nil, nil, nil
  end

  local content = table.concat(lines, "\n")
  if #content > MAX_SELECTION_BYTES then
    content = content:sub(1, MAX_SELECTION_BYTES)
  end

  return content, { line = start_line, character = start_col }, { line = end_line, character = end_col }
end

---@param workspace_root string|nil
---@return table[] list of { label, path, fsPath } for every loaded, listed,
---named buffer
function M.open_tabs(workspace_root)
  local tabs = {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].buflisted then
      local path = vim.api.nvim_buf_get_name(bufnr)
      if path ~= "" then
        table.insert(tabs, {
          label = vim.fn.fnamemodify(path, ":t"),
          path = M.relative_path(path, workspace_root),
          fsPath = path,
        })
      end
    end
  end
  return tabs
end

---@param workspace_root string|nil
---@return table matching the spec's `ideContext` shape:
---{ activeFile = {...} | vim.NIL, openTabs = {...} }
function M.snapshot(workspace_root)
  local bufnr = vim.api.nvim_get_current_buf()
  local cursor_pos

  if vim.bo[bufnr].buftype == "" and vim.api.nvim_buf_get_name(bufnr) ~= "" then
    local cursor = vim.api.nvim_win_get_cursor(0)
    cursor_pos = { line = cursor[1] - 1, character = cursor[2] }
  else
    -- Current buffer isn't a usable activeFile -- either unnamed, or a
    -- special buffer like the :Codex terminal (whose buftype=="terminal"
    -- but whose name is a non-empty term://... URI, so a plain path==""
    -- check wouldn't catch it). Fall back to the last real file
    -- codex.current_file tracked, plus the cursor position it was left at.
    local fallback_bufnr = current_file.get_bufnr()
    if not fallback_bufnr or not vim.api.nvim_buf_is_valid(fallback_bufnr) then
      return { activeFile = vim.NIL, openTabs = M.open_tabs(workspace_root) }
    end
    bufnr = fallback_bufnr
    cursor_pos = current_file.get_cursor() or { line = 0, character = 0 }
  end

  local path = vim.api.nvim_buf_get_name(bufnr)

  local selection_content, sel_start, sel_end = M.visual_selection(bufnr)
  local start_pos = sel_start or cursor_pos
  local end_pos = sel_end or cursor_pos

  local active_file = {
    label = vim.fn.fnamemodify(path, ":t"),
    path = M.relative_path(path, workspace_root),
    fsPath = path,
    selection = {
      start = start_pos,
      ["end"] = end_pos,
      anchor = start_pos,
      active = end_pos,
    },
    activeSelectionContent = selection_content or "",
    selections = {},
  }

  return { activeFile = active_file, openTabs = M.open_tabs(workspace_root) }
end

return M
