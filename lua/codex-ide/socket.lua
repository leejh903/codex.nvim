---@brief Thin wrapper over vim.uv Unix domain sockets, framing every
---message through codex-ide.frame. One module handles both the "server"
---(listening) and "client" (connecting) roles since both just read/write
---framed JSON once a pipe is open.
local uv = vim.uv or vim.loop
local frame = require("codex-ide.frame")

local M = {}

local next_conn_id = 1
local function new_conn_id()
  local id = "conn-" .. tostring(next_conn_id)
  next_conn_id = next_conn_id + 1
  return id
end

local function attach_reader(pipe, buffer_state, on_message, on_disconnect)
  pipe:read_start(function(err, chunk)
    if err then
      if on_disconnect then
        vim.schedule(on_disconnect)
      end
      return
    end
    if not chunk then
      if on_disconnect then
        vim.schedule(on_disconnect)
      end
      return
    end
    local messages
    messages, buffer_state.data = frame.feed(buffer_state.data, chunk)
    for _, message in ipairs(messages) do
      vim.schedule(function()
        on_message(message)
      end)
    end
  end)
end

---Ensures the socket's parent directory exists with mode 0700 before
---bind(2). The real Codex TUI (the IPC client) never creates this
---directory itself -- see openai/codex's
---`tui/src/ide_context/ipc.rs::validate_unix_socket_path`, which requires
---the parent to already exist, be owned by the current user, and not be
---group/world-writable (`mode & 0o022 == 0`), and errors out otherwise
---without ever attempting to create it. Whichever side binds the socket
---(the "router"/IDE-extension role, i.e. us) is the side responsible for
---creating it. Confirmed empirically in Task 9: with neither
---`~/.codex/ipc/` nor `$TMPDIR/codex-ipc/` pre-existing, `uv.new_pipe():bind()`
---fails with EACCES (libuv's mapping for a missing parent directory on
---macOS), role.lua's stale-socket-cleanup retry hits the same failure, and
---codex-ide.nvim silently never binds either path -- so the real `codex`
---client has nothing to connect to and reports its generic
---"IDE context could not be enabled" error.
---@param path string
local function ensure_parent_dir(path)
  local parent = vim.fn.fnamemodify(path, ":h")
  if vim.fn.isdirectory(parent) == 0 then
    vim.fn.mkdir(parent, "p", "0700")
  end
end

---@param path string socket path to bind and listen on
---@param on_message fun(conn_id: string, message: table)
---@param on_connect fun(conn_id: string)|nil
---@param on_disconnect fun(conn_id: string)|nil
---@return table|nil server_handle
---@return string|nil err
function M.listen(path, on_message, on_connect, on_disconnect)
  ensure_parent_dir(path)

  local server = uv.new_pipe(false)
  local bind_ok, bind_err = server:bind(path)
  if not bind_ok then
    server:close()
    return nil, tostring(bind_err)
  end

  local handle = { kind = "server", pipe = server, path = path, conns = {} }

  local listen_ok, listen_err = server:listen(128, function(err)
    if err then
      return
    end
    local client_pipe = uv.new_pipe(false)
    server:accept(client_pipe)

    local conn_id = new_conn_id()
    handle.conns[conn_id] = { pipe = client_pipe, buffer = { data = "" } }

    attach_reader(client_pipe, handle.conns[conn_id].buffer, function(message)
      on_message(conn_id, message)
    end, function()
      handle.conns[conn_id] = nil
      if on_disconnect then
        on_disconnect(conn_id)
      end
    end)

    if on_connect then
      vim.schedule(function()
        on_connect(conn_id)
      end)
    end
  end)

  if not listen_ok then
    server:close()
    return nil, tostring(listen_err)
  end

  return handle, nil
end

---@param path string socket path to connect to
---@param on_message fun(message: table)
---@param on_connect fun()|nil
---@param on_disconnect fun()|nil called on either disconnect or connect failure
---@return table|nil client_handle
---@return string|nil err only set for *synchronous* failures; async connect
---failures are reported via on_disconnect since vim.uv connects
---asynchronously
function M.connect(path, on_message, on_connect, on_disconnect)
  local pipe = uv.new_pipe(false)
  local handle = { kind = "client", pipe = pipe, path = path, buffer = { data = "" } }

  pipe:connect(path, function(err)
    if err then
      if on_disconnect then
        vim.schedule(on_disconnect)
      end
      return
    end

    attach_reader(pipe, handle.buffer, on_message, on_disconnect)

    if on_connect then
      vim.schedule(on_connect)
    end
  end)

  return handle, nil
end

---@param handle table returned by M.listen or M.connect
---@param conn_id string|nil required for a server handle, ignored for a client handle
---@param message table
function M.send(handle, conn_id, message)
  local bytes = frame.encode(message)
  if handle.kind == "server" then
    local conn = handle.conns[conn_id]
    if conn then
      conn.pipe:write(bytes)
    end
  else
    handle.pipe:write(bytes)
  end
end

---@param handle table returned by M.listen or M.connect
function M.close(handle)
  if handle.kind == "server" then
    for _, conn in pairs(handle.conns) do
      conn.pipe:close()
    end
    handle.pipe:close()
  else
    handle.pipe:close()
  end
end

return M
