## Task 3: `socket.lua`

**Files:**
- Create: `~/projects/codex-ide.nvim/lua/codex-ide/socket.lua`
- Test: `~/projects/codex-ide.nvim/tests/socket_spec.lua`

**Interfaces:**
- Consumes: `lua/codex-ide/frame.lua` (`M.encode`, `M.feed`) for message boundaries on top of the raw byte stream.
- Produces:
  - `M.listen(path: string, on_message: fun(conn_id: string, message: table), on_connect: fun(conn_id: string), on_disconnect: fun(conn_id: string)) -> server_handle: table|nil, err: string|nil`
  - `M.connect(path: string, on_message: fun(message: table), on_connect: fun(), on_disconnect: fun()) -> conn_handle: table|nil, err: string|nil`
  - `M.send(handle: table, conn_id: string|nil, message: table)` — for a server handle, `conn_id` selects which connected client to write to; for a client handle, `conn_id` is ignored (`nil`).
  - `M.close(handle: table)`

This is the one module that talks to real OS sockets. It is tested with
real Unix domain sockets in a temp directory (verified working this
session — no mocking needed, libuv pipe round-trips are fast and
deterministic in headless Neovim).

- [ ] **Step 1: Write the failing tests**

```lua
-- tests/socket_spec.lua
local socket = require("codex-ide.socket")

local function tmp_sock_path()
  return "/tmp/codex-ide-test-" .. tostring(math.random(1, 1e9)) .. ".sock"
end

describe("codex-ide.socket", function()
  it("lets a client connect to a listening server and exchange one message each way", function()
    local sock_path = tmp_sock_path()
    local server_received, client_received = nil, nil

    -- NOTE: `server` must be forward-declared before the socket.listen()
    -- call, not combined into one `local server = socket.listen(...)`
    -- statement. Lua's `local x = expr` only brings `x` into scope *after*
    -- the statement -- a closure inside `expr` that references `x` would
    -- otherwise capture whatever `x` meant beforehand (an outer local, or
    -- nil/global), never the variable being declared. Verified empirically:
    -- this exact pattern silently captures global `server` (nil) instead.
    local server
    server = socket.listen(sock_path, function(conn_id, message)
      server_received = message
      socket.send(server, conn_id, { pong = true })
    end)
    assert.is_not_nil(server)

    local client = socket.connect(sock_path, function(message)
      client_received = message
    end)
    assert.is_not_nil(client)

    vim.wait(1000, function()
      return server_received ~= nil and client_received ~= nil
    end, 20)

    socket.send(client, nil, { ping = true })

    vim.wait(1000, function()
      return server_received ~= nil and client_received ~= nil
    end, 20)

    assert.is_true(server_received.ping)
    assert.is_true(client_received.pong)

    socket.close(client)
    socket.close(server)
  end)

  it("reports EADDRINUSE-style failure when the path is already bound", function()
    local sock_path = tmp_sock_path()
    local server1 = socket.listen(sock_path, function() end)
    assert.is_not_nil(server1)

    local server2, err = socket.listen(sock_path, function() end)
    assert.is_nil(server2)
    assert.is_not_nil(err)
    assert.is_not_nil(err:match("EADDRINUSE"))

    socket.close(server1)
  end)

  it("reports failure when connecting to a path nothing is listening on", function()
    local sock_path = tmp_sock_path() -- never bound
    local connect_failed = false
    local client, err = socket.connect(sock_path, function() end, nil, function()
      connect_failed = true
    end)

    vim.wait(500, function() return connect_failed end, 20)
    assert.is_true(connect_failed)
  end)

  it("calls on_disconnect when the peer closes", function()
    local sock_path = tmp_sock_path()
    local server_disconnected = false

    local server = socket.listen(sock_path, function() end, nil, function()
      server_disconnected = true
    end)
    local client = socket.connect(sock_path, function() end)

    vim.wait(500, function() return true end, 50) -- let the connection establish
    socket.close(client)

    vim.wait(1000, function() return server_disconnected end, 20)
    assert.is_true(server_disconnected)

    socket.close(server)
  end)
end)
```

- [ ] **Step 2: Run the tests to verify they fail**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/socket_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `module 'codex-ide.socket' not found`.

- [ ] **Step 3: Implement `lua/codex-ide/socket.lua`**

```lua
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

---@param path string socket path to bind and listen on
---@param on_message fun(conn_id: string, message: table)
---@param on_connect fun(conn_id: string)|nil
---@param on_disconnect fun(conn_id: string)|nil
---@return table|nil server_handle
---@return string|nil err
function M.listen(path, on_message, on_connect, on_disconnect)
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
```

- [ ] **Step 4: Run the tests to verify they pass**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/socket_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `Success: 4` `Failed: 0` `Errors: 0`.

If the disconnect test is flaky (timing-dependent), increase the `vim.wait`
timeout to 2000ms before concluding there's a real bug — do not paper over
a real race by retrying blindly (see `the systematic-debugging skill` if
it fails twice in a row with the longer timeout).

- [ ] **Step 5: Commit**

```bash
cd ~/projects/codex-ide.nvim
git add lua/codex-ide/socket.lua tests/socket_spec.lua
git commit -m "Add socket.lua: framed Unix domain socket server/client"
```

---

