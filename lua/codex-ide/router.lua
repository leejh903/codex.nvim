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

  -- Resolve any in-flight pending request that can no longer complete
  -- because the disconnecting client was the one we were waiting on —
  -- either still in the discovery-broadcast phase, or already the sole
  -- target the real request was forwarded to. Snapshot the keys first
  -- since we mutate self.pending while iterating.
  local keys = {}
  for key in pairs(self.pending) do
    table.insert(keys, key)
  end

  for _, key in ipairs(keys) do
    local pending = self.pending[key]
    if pending then
      local should_resolve = false

      if pending.forwarded_to == conn_id then
        should_resolve = true
      elseif pending.awaiting and pending.awaiting[conn_id] then
        pending.awaiting[conn_id] = nil
        if next(pending.awaiting) == nil then
          should_resolve = true
        end
      end

      if should_resolve then
        self.pending[key] = nil
        pending.respond({
          type = "response",
          requestId = pending.original.requestId,
          resultType = "error",
          error = "no-client-found",
        })
      end
    end
  end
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
