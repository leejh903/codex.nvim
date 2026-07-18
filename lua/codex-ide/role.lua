---@brief Decides whether this Neovim instance is the router (bound the
---socket first) or a client (connects to an existing router), with
---failover: if connecting to an existing socket path fails outright (a
---stale file left by a crashed former router), delete it and take over as
---router.
local M = {}

---@param path string socket path to acquire a role on
---@param callbacks table { on_message, on_connect, on_disconnect } forwarded
---to socket.listen/socket.connect
---@param deps table|nil { socket = <socket module>, delete_file = fun(path) }
---@return "router"|"client" role
---@return table handle the listen()/connect() handle for this role
function M.acquire(path, callbacks, deps)
  deps = deps or {}
  local socket = deps.socket or require("codex-ide.socket")
  local delete_file = deps.delete_file or function(p)
    vim.fn.delete(p)
  end

  local server_handle, listen_err = socket.listen(path, callbacks.on_message, callbacks.on_connect, callbacks.on_disconnect)
  if server_handle then
    return "router", server_handle
  end

  -- Bind failed (most likely EADDRINUSE): try connecting as a client.
  local connect_failed = false
  local wrapped_on_disconnect = function()
    connect_failed = true
    if callbacks.on_disconnect then
      callbacks.on_disconnect()
    end
  end

  local client_handle = socket.connect(path, callbacks.on_message, callbacks.on_connect, wrapped_on_disconnect)

  if not connect_failed then
    return "client", client_handle
  end

  -- Stale socket file: nothing was listening. Clean up and take over.
  delete_file(path)
  local retry_handle, retry_err = socket.listen(path, callbacks.on_message, callbacks.on_connect, callbacks.on_disconnect)
  if not retry_handle then
    error("codex-ide.role: failed to become router after clearing stale socket at " .. path .. ": " .. tostring(retry_err))
  end
  return "router", retry_handle
end

return M
