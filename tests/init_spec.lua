local codex_ide = require("codex-ide")

local function tmp_sock_path()
  return "/tmp/codex-ide-init-test-" .. tostring(math.random(1, 1e9)) .. ".sock"
end

describe("codex-ide.init", function()
  after_each(function()
    codex_ide.stop()
  end)

  it("start() becomes router on a fresh socket path and answers a raw ide-context request", function()
    local sock_path = tmp_sock_path()
    codex_ide.setup({ socket_paths = { sock_path } })
    codex_ide.start()

    local status = codex_ide.status()
    assert.are.equal(1, #status)
    assert.are.equal(sock_path, status[1].path)
    assert.are.equal("router", status[1].role)

    -- Simulate Codex dialing in as a one-shot external caller.
    local socket = require("codex-ide.socket")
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
    codex_ide.setup({ socket_paths = { sock_path } })
    codex_ide.start()
    codex_ide.stop()

    assert.are.equal(0, #codex_ide.status())
  end)

  it("start() becomes a client and sends initialize when the path is already bound", function()
    local sock_path = tmp_sock_path()

    -- Occupy the path first, playing the role of another Neovim instance's
    -- router, so codex_ide.start() is forced onto the client branch.
    local socket = require("codex-ide.socket")
    local received_by_fake_router = nil
    local fake_router = socket.listen(sock_path, function(conn_id, message)
      received_by_fake_router = message
    end)
    assert.is_not_nil(fake_router)

    codex_ide.setup({ socket_paths = { sock_path } })
    codex_ide.start()

    vim.wait(1000, function()
      return received_by_fake_router ~= nil
    end, 20)

    assert.is_not_nil(received_by_fake_router)
    assert.are.equal("request", received_by_fake_router.type)
    assert.are.equal("initialize", received_by_fake_router.method)
    assert.are.equal("neovim", received_by_fake_router.params.clientType)

    local status = codex_ide.status()
    assert.are.equal(1, #status)
    assert.are.equal("client", status[1].role)

    socket.close(fake_router)
  end)
end)
