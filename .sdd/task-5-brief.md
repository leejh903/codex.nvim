## Task 5: `router.lua`

**Files:**
- Create: `~/projects/codex-ide.nvim/lua/codex-ide/router.lua`
- Test: `~/projects/codex-ide.nvim/tests/router_spec.lua`

**Interfaces:**
- Consumes: nothing from other modules directly — operates purely on parsed message tables and injected `send` callbacks, so it has no socket/frame dependency and is fully unit-testable without any real I/O.
- Produces:
  - `M.new() -> router: table` (a fresh router instance; state lives on the returned table, not module-level, so multiple sockets/paths can each have their own router instance)
  - `router:register(send: fun(message: table)) -> conn_id: string`
  - `router:unregister(conn_id: string)`
  - `router:handle_message(conn_id: string, message: table, respond: fun(message: table))` — `respond` is how the router replies to whoever sent `message`; for a request coming from the router's own listening socket, this is `socket.send(handle, conn_id, ...)` in production, or a plain capturing function in tests.

**Design decision (documented per spec's open question):** the router does
not require a connection to send `initialize` before it can send a
`request`. A request with `method ~= "initialize"` arriving from an
unregistered connection is treated as an external one-shot caller (this is
how the real Codex TUI dials in per the Rust source read this session: one
connect, one request, one response, done) — the router runs discovery
against its currently-registered clients and forwards the answer straight
back to that connection via `respond`, without ever registering it.
Connections that *do* send `initialize` first are long-lived peers (other
Neovim instances) added to the discovery pool.

- [ ] **Step 1: Write the failing tests**

```lua
-- tests/router_spec.lua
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
end)
```

- [ ] **Step 2: Run the tests to verify they fail**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/router_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `module 'codex-ide.router' not found`.

- [ ] **Step 3: Implement `lua/codex-ide/router.lua`**

```lua
---@brief In-process router logic: client registry, discovery
---broadcast/collection, request forwarding. No socket/frame dependency —
---operates on parsed message tables via injected `send`/`respond`
---callbacks so it's testable without real I/O.
local M = {}
local Router = {}
Router.__index = Router

local function new_uuid()
  return string.format(
    "%08x-%04x-%04x-%04x-%012x",
    math.random(0, 0xffffffff),
    math.random(0, 0xffff),
    math.random(0, 0xffff),
    math.random(0, 0xffff),
    math.random(0, 0xffffffffffff)
  )
end

function M.new()
  local next_id = 1
  return setmetatable({
    clients = {}, -- conn_id -> { send = fun(message), initialized = bool }
    pending = {}, -- discovery_request_id -> { external_respond, original, awaiting = {conn_id=true,...}, forwarded_request_id }
    next_client_num = function()
      local n = next_id
      next_id = next_id + 1
      return n
    end,
  }, Router)
end

---@param send fun(message: table)
---@return string conn_id
function Router:register(send)
  local conn_id = "nvim-" .. self.next_client_num()
  self.clients[conn_id] = { send = send, initialized = false }
  return conn_id
end

function Router:unregister(conn_id)
  self.clients[conn_id] = nil
end

function Router:_handle_initialize(conn_id, message, respond)
  if self.clients[conn_id] then
    self.clients[conn_id].initialized = true
  end
  respond({
    type = "response",
    requestId = message.requestId,
    resultType = "success",
    method = "initialize",
    handledByClientId = conn_id,
    result = { clientId = conn_id },
  })
end

function Router:_registered_clients()
  local list = {}
  for conn_id, client in pairs(self.clients) do
    if client.initialized then
      table.insert(list, conn_id)
    end
  end
  return list
end

function Router:_handle_incoming_request(conn_id, message, respond)
  local targets = self:_registered_clients()

  if #targets == 0 then
    respond({
      type = "response",
      requestId = message.requestId,
      resultType = "error",
      error = "no-client-found",
    })
    return
  end

  local discovery_request_id = new_uuid()
  self.pending[discovery_request_id] = {
    respond = respond,
    original = message,
    awaiting = {},
  }

  for _, target_id in ipairs(targets) do
    self.pending[discovery_request_id].awaiting[target_id] = true
    self.clients[target_id].send({
      type = "client-discovery-request",
      requestId = discovery_request_id,
      request = message,
    })
  end
end

function Router:_handle_discovery_response(conn_id, message)
  local pending = self.pending[message.requestId]
  if not pending then
    return
  end
  pending.awaiting[conn_id] = nil

  if message.response and message.response.canHandle then
    -- Forward the real request to this client, remember how to relay its answer.
    local forward_id = new_uuid()
    pending.forwarded_request_id = forward_id
    pending.forwarded_to = conn_id
    self.pending[forward_id] = pending
    self.pending[message.requestId] = nil

    local forwarded = vim.deepcopy(pending.original)
    forwarded.requestId = forward_id
    self.clients[conn_id].send(forwarded)
    return
  end

  if next(pending.awaiting) == nil then
    -- Nobody could handle it.
    pending.respond({
      type = "response",
      requestId = pending.original.requestId,
      resultType = "error",
      error = "no-client-found",
    })
    self.pending[message.requestId] = nil
  end
end

function Router:_handle_forwarded_response(conn_id, message)
  local pending = self.pending[message.requestId]
  if not pending then
    return
  end
  self.pending[message.requestId] = nil

  local reply = vim.deepcopy(message)
  reply.requestId = pending.original.requestId
  pending.respond(reply)
end

---@param conn_id string
---@param message table parsed protocol message
---@param respond fun(message: table) how to reply to whoever sent `message`
function Router:handle_message(conn_id, message, respond)
  if message.type == "request" and message.method == "initialize" then
    self:_handle_initialize(conn_id, message, respond)
  elseif message.type == "request" then
    self:_handle_incoming_request(conn_id, message, respond)
  elseif message.type == "client-discovery-response" then
    self:_handle_discovery_response(conn_id, message)
  elseif message.type == "response" then
    self:_handle_forwarded_response(conn_id, message)
  end
end

return M
```

- [ ] **Step 4: Run the tests to verify they pass**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/router_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `Success: 3` `Failed: 0` `Errors: 0`.

- [ ] **Step 5: Commit**

```bash
cd ~/projects/codex-ide.nvim
git add lua/codex-ide/router.lua tests/router_spec.lua
git commit -m "Add router.lua: client registry, discovery, request forwarding"
```

---

