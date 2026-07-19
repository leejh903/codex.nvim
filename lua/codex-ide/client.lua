---@brief Client-side protocol logic: workspaceRoot matching for discovery,
---and assembling the ide-context response from context.lua's snapshot.
local context = require("codex-ide.context")

local M = {}

local function is_inside(path, root)
  return path == root or vim.startswith(path, root .. "/")
end

---@param workspace_root string
---@param opts table { cwd, buffer_paths, lsp_workspace_folders } all optional
---@return boolean
function M.matches_workspace_root(workspace_root, opts)
  opts = opts or {}

  if opts.cwd and (is_inside(opts.cwd, workspace_root) or is_inside(workspace_root, opts.cwd)) then
    return true
  end

  for _, path in ipairs(opts.buffer_paths or {}) do
    if is_inside(path, workspace_root) then
      return true
    end
  end

  for _, folder in ipairs(opts.lsp_workspace_folders or {}) do
    if is_inside(folder, workspace_root) then
      return true
    end
  end

  return false
end

---@param message table a `client-discovery-request` envelope
---@param opts table workspace matching context, see matches_workspace_root
---@return table client-discovery-response envelope
function M.handle_discovery_request(message, opts)
  local workspace_root = message.request and message.request.params and message.request.params.workspaceRoot
  local can_handle = workspace_root ~= nil and M.matches_workspace_root(workspace_root, opts)

  return {
    type = "client-discovery-response",
    requestId = message.requestId,
    response = { canHandle = can_handle },
  }
end

---@param message table an `ide-context` request envelope
---@param workspace_root_for_snapshot string used to make context.snapshot's
---paths relative
---@return table response envelope wrapping context.snapshot's output
function M.handle_ide_context_request(message, workspace_root_for_snapshot)
  local snapshot = context.snapshot(workspace_root_for_snapshot)
  return {
    type = "response",
    requestId = message.requestId,
    resultType = "success",
    method = "ide-context",
    result = { ideContext = snapshot },
  }
end

return M
