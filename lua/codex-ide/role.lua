---@brief Decides whether this Neovim instance is the router (bound the
---socket first) or a client (connects to an existing router), with
---failover: if connecting to an existing socket path fails outright (a
---stale file left by a crashed former router), delete it and take over as
---router. Reports its result via `on_result` rather than a return value
---because socket.connect's real implementation only settles
---asynchronously -- see the design note above Step 1.
local M = {}

---@param path string socket path to acquire a role on
---@param callbacks table { on_message, on_connect, on_disconnect } forwarded
---to socket.listen/socket.connect
---@param deps table|nil { socket = <socket module>, delete_file = fun(path) }
---@param on_result fun(role: "router"|"client", handle: table) called
---exactly once with the settled role and handle
function M.acquire(path, callbacks, deps, on_result)
  deps = deps or {}
  local socket = deps.socket or require("codex-ide.socket")
  local delete_file = deps.delete_file or function(p)
    vim.fn.delete(p)
  end

  local server_handle, listen_err = socket.listen(path, callbacks.on_message, callbacks.on_connect, callbacks.on_disconnect)
  if server_handle then
    on_result("router", server_handle)
    return
  end

  -- Bind failed (most likely EADDRINUSE): try connecting as a client. The
  -- real outcome is only known once socket.connect's callback fires
  -- (asynchronously), so `settled` guards against double-handling and
  -- `client_handle` is read only after socket.connect has assigned it.
  local settled = false
  local client_handle

  -- socket.listen's reader invokes on_message(conn_id, message) (there can
  -- be many connections on a server handle) but socket.connect's reader
  -- invokes on_message(message) (a client handle only ever has the one
  -- connection to the router, so there's no conn_id to report). callbacks.on_message
  -- is written to the 2-arg (conn_id, message) shape shared with the router
  -- path -- see init.lua's on_message, which ignores conn_id whenever
  -- session.role == "client" -- so adapt the 1-arg client callback to that
  -- shape here rather than forcing every caller to branch on which socket
  -- role it ended up with. Confirmed missing in Task 10: two real Neovim
  -- instances reproduced `attempt to index local 'message' (a nil value)`
  -- in init.lua's handle_message_as_client, because the client-role branch
  -- was receiving the real message table in the `conn_id` parameter slot
  -- and nil in `message`. No existing unit test caught this: role_spec.lua's
  -- fake socket.connect never invokes on_message at all, and init_spec.lua's
  -- client-role test never delivers an inbound message to the client.
  local function client_on_message(message)
    callbacks.on_message(nil, message)
  end

  local wrapped_on_connect = function()
    if settled then
      return
    end
    settled = true
    if callbacks.on_connect then
      callbacks.on_connect()
    end
    on_result("client", client_handle)
  end

  local wrapped_on_disconnect = function()
    if settled then
      if callbacks.on_disconnect then
        callbacks.on_disconnect()
      end
      return
    end
    settled = true

    -- Stale socket file: nothing was listening. Clean up and take over.
    delete_file(path)
    local retry_handle, retry_err = socket.listen(path, callbacks.on_message, callbacks.on_connect, callbacks.on_disconnect)
    if not retry_handle then
      error("codex-ide.role: failed to become router after clearing stale socket at " .. path .. ": " .. tostring(retry_err))
    end
    on_result("router", retry_handle)
  end

  client_handle = socket.connect(path, client_on_message, wrapped_on_connect, wrapped_on_disconnect)
end

return M
