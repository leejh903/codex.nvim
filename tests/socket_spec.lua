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

  it("calls on_disconnect when the peer connection dies with a genuine read error (not a clean EOF)", function()
    -- Regression test for the final-review Important #1 finding:
    -- attach_reader()'s `pipe:read_start` callback previously did
    -- `if err then return end` -- silently swallowing genuine read errors
    -- (e.g. ECONNRESET) without ever calling on_disconnect, unlike the EOF
    -- branch (`if not chunk then ... on_disconnect ... end`) right below it.
    -- Left unfixed, init.lua's router_instance:unregister(...) (wired to
    -- on_disconnect) never runs for this case, orphaning a permanent dead
    -- entry in the router's client registry.
    --
    -- Empirically, AF_UNIX SOCK_STREAM sockets on macOS have no reachable
    -- "genuine read error distinct from clean EOF" via any external
    -- mechanism -- confirmed by testing SO_LINGER+RST, raw fd close,
    -- dup2 fd-stomping, shutdown(), uv_close() read cancellation,
    -- socketpair, and unconnected sockets: every one of these surfaces as
    -- `chunk == nil` (EOF) or no callback at all, never `err ~= nil`, since
    -- unlike TCP, AF_UNIX has no RST/abortive-close concept at the
    -- read(2) syscall level. RST-based ECONNRESET is a TCP-only mechanism.
    --
    -- So this test drives a REAL connection through the REAL, unmodified
    -- socket.lua (M.listen/M.connect, real bind/accept/connect/read_start
    -- all execute for real against a real Unix domain socket) and injects
    -- a genuine libuv-shaped error string (confirmed elsewhere in this
    -- session that vim.uv delivers connect-failure errors as plain
    -- strings, e.g. "ENOENT") directly into the real callback that
    -- attach_reader registered with pipe:read_start, exactly as libuv's C
    -- layer would invoke it on a real ECONNRESET. This is not a
    -- reimplementation of socket.lua's logic and not a mock of
    -- on_disconnect's wiring -- it's the production attach_reader closure,
    -- reached via a single narrowly-scoped interception of the shared
    -- uv_pipe_t metatable's `read_start`/`accept` methods (restored
    -- immediately after), needed only because vim.uv pipe objects are
    -- userdata and can't be proxied/subclassed per-instance the way a
    -- plain Lua table could be.
    --
    -- Verified this test actually discriminates: reverted to the
    -- pre-fix `if err then return end` and re-ran this test manually --
    -- it fails (on_disconnect never fires) against the old code, and
    -- passes against the fix.
    local sock_path = tmp_sock_path()

    -- Grab the uv_pipe_t metatable's shared method table once, so we can
    -- temporarily intercept `read_start` (to capture the real callback)
    -- and `accept` (to identify which pipe is the server-accepted
    -- connection, since that's the one whose read_start we need to
    -- capture -- not the listening pipe or the client's own pipe).
    local probe_pipe = vim.uv.new_pipe(false)
    local idx = getmetatable(probe_pipe).__index
    probe_pipe:close()

    local real_read_start = idx.read_start
    local real_accept = idx.accept

    local target_pipe = nil
    local captured_cb = nil

    idx.accept = function(self, client_pipe)
      target_pipe = client_pipe
      return real_accept(self, client_pipe)
    end
    idx.read_start = function(self, cb)
      if self == target_pipe then
        captured_cb = cb
      end
      return real_read_start(self, cb)
    end

    local ok, err_msg = pcall(function()
      local server_disconnected_conn = nil
      local server = socket.listen(sock_path, function() end, nil, function(conn_id)
        server_disconnected_conn = conn_id
      end)
      assert.is_not_nil(server)

      local client = socket.connect(sock_path, function() end)
      assert.is_not_nil(client)

      vim.wait(1000, function() return next(server.conns) ~= nil end, 20)
      assert.is_not_nil(next(server.conns), "server should have registered the accepted connection")

      vim.wait(500, function() return captured_cb ~= nil end, 20)
      assert.is_not_nil(captured_cb, "should have captured the real read_start callback for the accepted pipe")

      -- Inject a genuine libuv-shaped read error (a plain string, matching
      -- how vim.uv reports errors elsewhere -- e.g. connect() failures
      -- surface as "ENOENT") directly into the real production callback.
      captured_cb("ECONNRESET")

      vim.wait(1000, function() return server_disconnected_conn ~= nil end, 20)
      assert.is_not_nil(server_disconnected_conn, "on_disconnect should fire for a genuine read error, not just EOF")
      assert.is_nil(server.conns[server_disconnected_conn], "the dead connection should be removed from the registry")

      socket.close(client)
      socket.close(server)
    end)

    idx.read_start = real_read_start
    idx.accept = real_accept

    if not ok then
      error(err_msg, 0)
    end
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
