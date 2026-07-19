local codex = require("codex")

local function tmp_sock_path()
  return "/tmp/codex-init-test-" .. tostring(math.random(1, 1e9)) .. ".sock"
end

describe("codex.init", function()
  after_each(function()
    codex.stop()
  end)

  it("start() becomes router on a fresh socket path and answers a raw ide-context request", function()
    local sock_path = tmp_sock_path()
    codex.setup({ socket_paths = { sock_path } })
    codex.start()

    local status = codex.status()
    assert.are.equal(1, #status)
    assert.are.equal(sock_path, status[1].path)
    assert.are.equal("router", status[1].role)

    -- Simulate Codex dialing in as a one-shot external caller.
    local socket = require("codex.socket")
    local received = nil
    local ext = socket.connect(sock_path, function(message)
      received = message
    end)

    vim.wait(500, function() return true end, 50) -- let the connection establish

    socket.send(ext, nil, {
      type = "request",
      requestId = "e2e-1",
      method = "ide-context",
      params = { workspaceRoot = vim.loop.cwd() },
    })

    vim.wait(1000, function() return received ~= nil end, 20)

    assert.is_not_nil(received)
    assert.are.equal("response", received.type)
    assert.are.equal("e2e-1", received.requestId)
    assert.are.equal("success", received.resultType)
    assert.is_not_nil(received.result.ideContext)

    socket.close(ext)
  end)

  it("stop() closes all handles and clears status", function()
    local sock_path = tmp_sock_path()
    codex.setup({ socket_paths = { sock_path } })
    codex.start()
    codex.stop()

    assert.are.equal(0, #codex.status())
  end)

  it("registers a second real socket-connected client and routes to it via discovery, alongside the loopback", function()
    -- Regression test for Task 10's Bug 2 and Bug 3, found together via two
    -- real Neovim processes and only reproducible with a genuine second
    -- socket connection participating in discovery alongside the router's
    -- own loopback client -- router_spec.lua's fakes never register a
    -- second target without the test doing it explicitly, and never have
    -- a target answer asynchronously after a synchronous loopback response,
    -- so neither bug was reachable from the existing suite.
    --
    -- Bug 2: init.lua never wired on_connect/on_disconnect into
    -- role.acquire's callbacks, so a real accepted socket connection was
    -- never registered with router_instance -- it got a success reply to
    -- its own `initialize` request (so it never noticed) but was
    -- permanently excluded from `_registered_clients()` and thus from
    -- every future discovery broadcast.
    --
    -- Bug 3: router.lua's _handle_incoming_request built `awaiting` and
    -- sent to each discovery target in one interleaved loop. The router's
    -- own loopback client answers .send() synchronously (same-process call,
    -- not a real round trip), so when it was the only target in `awaiting`
    -- so far, its synchronous non-matching response emptied `awaiting`
    -- before the loop added the next (real) target, made the pending
    -- request look fully resolved, and deleted it -- crashing on the next
    -- loop iteration and never delivering the broadcast to the real target.
    --
    -- This test's own workspaceRoot ("/tmp/codex-second-client-workspace")
    -- deliberately doesn't match this process's own cwd (the plugin repo),
    -- so only the second, scripted client can legitimately answer
    -- canHandle=true -- if the loopback were asked first and its
    -- synchronous "no" corrupted `awaiting` (Bug 3), or if the second
    -- client were never registered at all (Bug 2), this request would come
    -- back as `no-client-found` or the router would error, not succeed
    -- with the second client's own state.
    local sock_path = tmp_sock_path()
    codex.setup({ socket_paths = { sock_path } })
    codex.start()

    local status = codex.status()
    assert.are.equal("router", status[1].role)

    local socket = require("codex.socket")
    local second_client_workspace_root = "/tmp/codex-second-client-workspace"

    -- A second, genuinely separate socket connection to the same path the
    -- router is listening on -- this is what exercises socket.lua's real
    -- accept/on_connect path a second time (the first being the router's
    -- own bind), which is what Bug 2's fix (on_connect -> register) must
    -- handle correctly.
    local second_client
    second_client = socket.connect(sock_path, function(message)
      if message.type == "client-discovery-request" then
        local workspace_root = message.request and message.request.params and message.request.params.workspaceRoot
        socket.send(second_client, nil, {
          type = "client-discovery-response",
          requestId = message.requestId,
          response = { canHandle = workspace_root == second_client_workspace_root },
        })
      elseif message.type == "request" and message.method == "ide-context" then
        socket.send(second_client, nil, {
          type = "response",
          requestId = message.requestId,
          resultType = "success",
          method = "ide-context",
          result = { ideContext = { activeFile = vim.NIL, openTabs = { { label = "second-client-marker.lua" } } } },
        })
      end
    end)

    vim.wait(500, function() return true end, 50) -- let the connection establish

    socket.send(second_client, nil, {
      type = "request",
      requestId = "second-client-init",
      method = "initialize",
      params = { clientType = "neovim" },
    })

    vim.wait(500, function() return true end, 50) -- let initialize round-trip and register

    -- One-shot external caller, scoped to a workspaceRoot only the second
    -- client can answer for (not this process's own loopback cwd).
    local received = nil
    local ext = socket.connect(sock_path, function(message)
      received = message
    end)

    vim.wait(500, function() return true end, 50)

    socket.send(ext, nil, {
      type = "request",
      requestId = "route-to-second-client",
      method = "ide-context",
      params = { workspaceRoot = second_client_workspace_root },
    })

    vim.wait(1500, function() return received ~= nil end, 50)

    assert.is_not_nil(received)
    assert.are.equal("response", received.type)
    assert.are.equal("route-to-second-client", received.requestId)
    assert.are.equal("success", received.resultType)
    assert.is_not_nil(received.result)
    assert.are.equal("second-client-marker.lua", received.result.ideContext.openTabs[1].label)

    socket.close(ext)
    socket.close(second_client)
  end)

  it("start() becomes a client and sends initialize when the path is already bound", function()
    local sock_path = tmp_sock_path()

    -- Occupy the path first, playing the role of another Neovim instance's
    -- router, so codex.start() is forced onto the client branch.
    local socket = require("codex.socket")
    local received_by_fake_router = nil
    local fake_router = socket.listen(sock_path, function(conn_id, message)
      received_by_fake_router = message
    end)
    assert.is_not_nil(fake_router)

    codex.setup({ socket_paths = { sock_path } })
    codex.start()

    vim.wait(1000, function()
      return received_by_fake_router ~= nil
    end, 20)

    assert.is_not_nil(received_by_fake_router)
    assert.are.equal("request", received_by_fake_router.type)
    assert.are.equal("initialize", received_by_fake_router.method)
    assert.are.equal("neovim", received_by_fake_router.params.clientType)

    local status = codex.status()
    assert.are.equal(1, #status)
    assert.are.equal("client", status[1].role)

    socket.close(fake_router)
  end)

  it("records the last file it actually reported in an ide-context response", function()
    local sock_path = tmp_sock_path()
    codex.setup({ socket_paths = { sock_path } })
    codex.start()

    -- Before any ide-context request has been answered, no file is recorded.
    local status_before = codex.status()
    assert.is_nil(status_before[1].last_shared_file)

    -- Use vim.fn.resolve so this matches macOS's /tmp -> /private/tmp
    -- symlink the same way the plugin's own nvim_buf_get_name does.
    local expected_path = vim.fn.resolve("/tmp") .. "/codex-last-shared-test.lua"
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, expected_path)
    vim.api.nvim_set_current_buf(bufnr)

    local socket = require("codex.socket")
    local received = nil
    local ext = socket.connect(sock_path, function(message)
      received = message
    end)
    vim.wait(500, function() return true end, 50)

    socket.send(ext, nil, {
      type = "request",
      requestId = "last-shared-1",
      method = "ide-context",
      params = { workspaceRoot = vim.loop.cwd() },
    })
    vim.wait(1000, function() return received ~= nil end, 20)
    assert.is_not_nil(received)
    assert.are.equal("success", received.resultType)

    local status_after = codex.status()
    assert.are.equal(expected_path, status_after[1].last_shared_file)

    socket.close(ext)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end)
