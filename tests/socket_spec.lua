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
