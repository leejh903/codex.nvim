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

  it("creates a missing parent directory (mode 0700) before binding, and stays idempotent on retry", function()
    -- Regression test for Task 9: the real Codex TUI is always the IPC
    -- *client* and never creates the socket's parent directory itself --
    -- see openai/codex's tui/src/ide_context/ipc.rs::validate_unix_socket_path,
    -- which requires the parent to already exist (owned by the current
    -- user, not group/world-writable) before it will even attempt to
    -- connect. Whichever side binds (us, playing router) must create that
    -- directory first. socket.lua's M.listen() previously called
    -- uv pipe:bind() directly, which fails with EACCES when the parent
    -- doesn't exist -- true on a fresh machine, and never caught here
    -- before because every other test in this file binds a flat path
    -- directly under /tmp, which always exists.
    --
    -- NOTE on uniqueness: `math.random` is unseeded per-process, so plain
    -- `math.random(1, 1e9)` returns the *same* value across separate
    -- `nvim --headless` invocations (verified empirically) -- harmless for
    -- the other tests' flat, self-closed `.sock` files, but this test's
    -- precondition assertion needs the parent directory to genuinely not
    -- exist yet, so mix in `vim.loop.hrtime()` (real per-process wall
    -- time) for actual uniqueness, and remove the directory tree
    -- afterwards so reruns never depend on luck either way.
    local unique = tostring(math.random(1, 1e9)) .. "-" .. tostring(vim.loop.hrtime())
    local parent_dir = "/tmp/codex-ide-test-" .. unique .. "/nested/sub"
    local sock_path = parent_dir .. "/test.sock"

    assert.are.equal(0, vim.fn.isdirectory(parent_dir), "precondition: parent dir must not exist yet")

    local ok, err_msg = pcall(function()
      local server1, err1 = socket.listen(sock_path, function() end)
      assert.is_not_nil(server1)
      assert.is_nil(err1)
      assert.are.equal(1, vim.fn.isdirectory(parent_dir), "parent dir should now exist")

      local mode = vim.fn.getfperm(parent_dir)
      assert.are.equal("rwx------", mode, "parent dir should be owner-only (0700), not group/world-writable")

      socket.close(server1)

      -- Idempotency: listening again after the parent dir already exists
      -- (e.g. a second start_session/role.acquire on a subsequent run) must
      -- not error or attempt to double-create it.
      local sock_path2 = parent_dir .. "/test2.sock"
      local server2, err2 = socket.listen(sock_path2, function() end)
      assert.is_not_nil(server2)
      assert.is_nil(err2)

      socket.close(server2)
    end)

    vim.fn.delete("/tmp/codex-ide-test-" .. unique, "rf")

    if not ok then
      error(err_msg, 0)
    end
  end)
end)
