local router_module = require("codex-ide.router")

local function capture()
  local sent = {}
  local fn = function(message)
    table.insert(sent, message)
  end
  return fn, sent
end

describe("codex-ide.router", function()
  it("assigns a clientId on initialize", function()
    local router = router_module.new()
    local send, sent = capture()
    local conn_id = router:register(send)

    router:handle_message(conn_id, {
      type = "request",
      requestId = "req-1",
      method = "initialize",
      params = { clientType = "neovim" },
    }, send)

    assert.are.equal(1, #sent)
    assert.are.equal("response", sent[1].type)
    assert.are.equal("req-1", sent[1].requestId)
    assert.are.equal("success", sent[1].resultType)
    assert.are.equal(conn_id, sent[1].result.clientId)
  end)

  it("replies no-client-found when no client can handle the workspaceRoot", function()
    local router = router_module.new()
    local respond, sent = capture()

    -- external caller, never registered/initialized
    router:handle_message("ext-1", {
      type = "request",
      requestId = "req-2",
      method = "ide-context",
      params = { workspaceRoot = "/some/project" },
    }, respond)

    assert.are.equal(1, #sent)
    assert.are.equal("response", sent[1].type)
    assert.are.equal("error", sent[1].resultType)
    assert.are.equal("no-client-found", sent[1].error)
  end)

  it("broadcasts discovery to registered clients and forwards to the one that can handle it", function()
    local router = router_module.new()

    local client_a_send, client_a_sent = capture()
    local client_a_id = router:register(client_a_send)
    router:handle_message(client_a_id, {
      type = "request", requestId = "init-a", method = "initialize", params = { clientType = "neovim" },
    }, client_a_send)

    local client_b_send, client_b_sent = capture()
    local client_b_id = router:register(client_b_send)
    router:handle_message(client_b_id, {
      type = "request", requestId = "init-b", method = "initialize", params = { clientType = "neovim" },
    }, client_b_send)

    local ext_respond, ext_sent = capture()
    router:handle_message("ext-1", {
      type = "request", requestId = "req-3", method = "ide-context",
      params = { workspaceRoot = "/project-b" },
    }, ext_respond)

    -- both clients should have received a discovery request
    local function find_discovery(sent)
      for _, msg in ipairs(sent) do
        if msg.type == "client-discovery-request" then
          return msg
        end
      end
      return nil
    end
    local discovery_a = find_discovery(client_a_sent)
    local discovery_b = find_discovery(client_b_sent)
    assert.is_not_nil(discovery_a)
    assert.is_not_nil(discovery_b)
    assert.are.equal("ide-context", discovery_a.request.method)

    -- A says no, B says yes
    router:handle_message(client_a_id, {
      type = "client-discovery-response", requestId = discovery_a.requestId,
      response = { canHandle = false },
    }, client_a_send)
    router:handle_message(client_b_id, {
      type = "client-discovery-response", requestId = discovery_b.requestId,
      response = { canHandle = true },
    }, client_b_send)

    -- router should now forward the real request to B
    local forwarded
    for _, msg in ipairs(client_b_sent) do
      if msg.type == "request" and msg.method == "ide-context" then
        forwarded = msg
      end
    end
    assert.is_not_nil(forwarded)
    assert.are.equal("/project-b", forwarded.params.workspaceRoot)

    -- B answers, router relays back to the external caller (not to A)
    router:handle_message(client_b_id, {
      type = "response", requestId = forwarded.requestId, resultType = "success",
      method = "ide-context", handledByClientId = client_b_id,
      result = { ideContext = { activeFile = vim.NIL, openTabs = {} } },
    }, client_b_send)

    assert.are.equal(1, #ext_sent)
    assert.are.equal("success", ext_sent[1].resultType)
    assert.are.equal("req-3", ext_sent[1].requestId)
  end)

  it("resolves the pending request with no-client-found when the last awaited client disconnects mid-discovery", function()
    local router = router_module.new()

    local client_a_send, client_a_sent = capture()
    local client_a_id = router:register(client_a_send)
    router:handle_message(client_a_id, {
      type = "request", requestId = "init-a", method = "initialize", params = { clientType = "neovim" },
    }, client_a_send)

    local client_b_send, client_b_sent = capture()
    local client_b_id = router:register(client_b_send)
    router:handle_message(client_b_id, {
      type = "request", requestId = "init-b", method = "initialize", params = { clientType = "neovim" },
    }, client_b_send)

    local ext_respond, ext_sent = capture()
    router:handle_message("ext-1", {
      type = "request", requestId = "req-4", method = "ide-context",
      params = { workspaceRoot = "/project-x" },
    }, ext_respond)

    local function find_discovery(sent)
      for _, msg in ipairs(sent) do
        if msg.type == "client-discovery-request" then
          return msg
        end
      end
      return nil
    end
    local discovery_a = find_discovery(client_a_sent)
    local discovery_b = find_discovery(client_b_sent)
    assert.is_not_nil(discovery_a)
    assert.is_not_nil(discovery_b)

    -- A answers "no"; B is now the sole remaining awaited client.
    router:handle_message(client_a_id, {
      type = "client-discovery-response", requestId = discovery_a.requestId,
      response = { canHandle = false },
    }, client_a_send)

    -- B disconnects before ever answering.
    router:unregister(client_b_id)

    assert.are.equal(1, #ext_sent)
    assert.are.equal("response", ext_sent[1].type)
    assert.are.equal("error", ext_sent[1].resultType)
    assert.are.equal("no-client-found", ext_sent[1].error)
    assert.are.equal("req-4", ext_sent[1].requestId)
  end)

  it("resolves the pending request with no-client-found when the client disconnects after being forwarded the request", function()
    local router = router_module.new()

    local client_send, client_sent = capture()
    local client_id = router:register(client_send)
    router:handle_message(client_id, {
      type = "request", requestId = "init-c", method = "initialize", params = { clientType = "neovim" },
    }, client_send)

    local ext_respond, ext_sent = capture()
    router:handle_message("ext-1", {
      type = "request", requestId = "req-5", method = "ide-context",
      params = { workspaceRoot = "/project-y" },
    }, ext_respond)

    local discovery
    for _, msg in ipairs(client_sent) do
      if msg.type == "client-discovery-request" then
        discovery = msg
      end
    end
    assert.is_not_nil(discovery)

    -- Client says it can handle it, so the router forwards the real request.
    router:handle_message(client_id, {
      type = "client-discovery-response", requestId = discovery.requestId,
      response = { canHandle = true },
    }, client_send)

    local forwarded
    for _, msg in ipairs(client_sent) do
      if msg.type == "request" and msg.method == "ide-context" then
        forwarded = msg
      end
    end
    assert.is_not_nil(forwarded)

    -- Client disconnects before ever answering the forwarded request.
    router:unregister(client_id)

    assert.are.equal(1, #ext_sent)
    assert.are.equal("response", ext_sent[1].type)
    assert.are.equal("error", ext_sent[1].resultType)
    assert.are.equal("no-client-found", ext_sent[1].error)
    assert.are.equal("req-5", ext_sent[1].requestId)
  end)
end)
