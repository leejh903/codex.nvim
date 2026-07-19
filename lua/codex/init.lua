---@brief Plugin entry point: wires role.lua, router.lua, and client.lua
---together over real sockets on the two known Codex IDE IPC paths.
local role = require("codex.role")
local router_module = require("codex.router")
local client = require("codex.client")

local M = {}

local uv = vim.uv or vim.loop

local function default_socket_paths()
  local codex_home = os.getenv("CODEX_HOME") or vim.fn.expand("~/.codex")
  local primary = codex_home .. "/ipc/ipc.sock"

  local uid = uv.getuid and uv.getuid() or 0
  local tmp_dir = (os.getenv("TMPDIR") or "/tmp"):gsub("/+$", "")
  local legacy = tmp_dir .. "/codex-ipc/ipc-" .. tostring(uid) .. ".sock"

  return { primary, legacy }
end

M.state = {
  socket_paths = default_socket_paths(),
  sessions = {}, -- path -> { role, handle, router_instance, loopback_id? }
}

---@param opts table|nil { socket_paths = string[] } overrides the default two paths
function M.setup(opts)
  opts = opts or {}
  if opts.socket_paths then
    M.state.socket_paths = opts.socket_paths
  end

  vim.api.nvim_create_user_command("CodexIpcStart", M.start, { desc = "Start the Codex IDE IPC provider" })
  vim.api.nvim_create_user_command("CodexIpcStop", M.stop, { desc = "Stop the Codex IDE IPC provider" })
  vim.api.nvim_create_user_command("CodexIpcStatus", function()
    for _, entry in ipairs(M.status()) do
      vim.notify(string.format("[codex] %s: %s (%d client(s))", entry.path, entry.role, entry.connected_clients))
    end
  end, { desc = "Show Codex IDE IPC provider status" })
end

---Acquires a role on one socket path and wires router/client message
---handling for it. Idempotent per path.
local function start_session(path)
  if M.state.sessions[path] then
    return
  end

  local session = { path = path }
  M.state.sessions[path] = session

  local router_instance = router_module.new()
  session.router_instance = router_instance

  -- router.lua's Router:register() mints its own "nvim-N" id and hands it
  -- back -- it does not accept an externally chosen id (see router.lua's
  -- contract, exercised as-is by router_spec.lua). socket.lua separately
  -- mints its own "conn-N" id per accepted connection, and on_message
  -- below is invoked with *that* id. The two id spaces are unrelated, so
  -- this map translates socket-level conn_id -> router-level conn_id for
  -- every connection accepted while acting as router.
  local router_conn_id_by_socket_conn_id = {}

  local function workspace_ctx()
    local buffer_paths = {}
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
      local name = vim.api.nvim_buf_get_name(bufnr)
      if name ~= "" then
        table.insert(buffer_paths, name)
      end
    end

    local lsp_workspace_folders = {}
    for _, lsp_client in ipairs(vim.lsp.get_clients()) do
      for _, folder in ipairs(lsp_client.workspace_folders or {}) do
        table.insert(lsp_workspace_folders, folder.name)
      end
    end

    return { cwd = uv.cwd(), buffer_paths = buffer_paths, lsp_workspace_folders = lsp_workspace_folders }
  end

  local function handle_message_as_client(message, respond)
    if message.type == "client-discovery-request" then
      respond(client.handle_discovery_request(message, workspace_ctx()))
    elseif message.type == "request" and message.method == "ide-context" then
      local response = client.handle_ide_context_request(message, uv.cwd())
      -- Record which file we actually reported, for the statusline component.
      -- activeFile is `vim.NIL` (userdata), not a table, when there was no
      -- named current buffer -- only record a real fsPath.
      local active_file = response.result and response.result.ideContext and response.result.ideContext.activeFile
      if type(active_file) == "table" and active_file.fsPath then
        session.last_shared_file = active_file.fsPath
      end
      respond(response)
    end
    -- Anything else (e.g. the router's "response" to our own initialize
    -- request) needs no reply and no other handling -- we never use the
    -- assigned clientId for anything, so it's fine to silently ignore.
  end

  -- `on_message` reads `session.role`/`session.handle` rather than closing
  -- over a same-statement local, so it works correctly regardless of
  -- whether the role settles synchronously (router) or asynchronously
  -- (client) relative to when this callback might first fire -- see Task
  -- 4's design note on why role.acquire itself is async.
  role.acquire(path, {
    on_message = function(conn_id, message)
      if session.role == "router" then
        local router_conn_id = router_conn_id_by_socket_conn_id[conn_id]
        if router_conn_id then
          router_instance:handle_message(router_conn_id, message, function(reply)
            require("codex.socket").send(session.handle, conn_id, reply)
          end)
        end
        -- No router_conn_id means on_connect hasn't registered this
        -- connection yet (or it already disconnected) -- drop the message
        -- rather than erroring; a legitimate client always waits for the
        -- connection to be established before sending, so on_connect will
        -- have already run by the time any real message arrives.
      elseif session.role == "client" then
        handle_message_as_client(message, function(reply)
          require("codex.socket").send(session.handle, nil, reply)
        end)
      end
      -- If session.role is still nil here, the role hasn't settled yet.
      -- Per the real protocol, nothing arrives on a fresh connection before
      -- the far end has something to say, and the client side never gets
      -- anything before its own initialize round-trip completes (see
      -- on_result below) -- so this branch is not expected to be reachable
      -- in practice; verify under real load in Task 9.
    end,
    -- Register every real socket connection accepted while we're the
    -- router, mirroring the loopback registration below. Without this, a
    -- second real Neovim instance connecting as a client sends
    -- `initialize` over the socket, and router.lua's _handle_initialize
    -- silently no-ops (`if self.clients[conn_id] then ... end` with no
    -- else) because conn_id was never registered -- the connecting
    -- instance gets a success response and never notices, but the router's
    -- registry never learns about it, so it's permanently excluded from
    -- `_registered_clients()` and therefore from every future discovery
    -- broadcast. Confirmed in Task 10: two real Neovim instances, A as
    -- router and B as client, reproduced this exactly -- routing an
    -- ide-context request scoped to B's own workspaceRoot always returned
    -- `no-client-found`, while the same request scoped to A's (the
    -- router's loopback) workspaceRoot succeeded, because only the
    -- loopback path ever called router_instance:register(). No unit test
    -- caught this: router_spec.lua always calls router:register() itself
    -- before simulating messages, and init_spec.lua only ever exercises
    -- the router's own loopback client, never a second real connection.
    -- `on_connect` is only invoked for the router's socket.listen (per
    -- socket.lua's contract; socket.connect never receives a conn_id at
    -- all), so `session.role == "router"` here is not a race -- it's set
    -- synchronously before role.acquire's own bind succeeds and on_result
    -- fires, and on_connect can't fire before that for a listen handle.
    on_connect = function(conn_id)
      if session.role == "router" then
        local router_conn_id = router_instance:register(function(message)
          require("codex.socket").send(session.handle, conn_id, message)
        end)
        router_conn_id_by_socket_conn_id[conn_id] = router_conn_id
      end
    end,
    on_disconnect = function(conn_id)
      if session.role == "router" then
        local router_conn_id = router_conn_id_by_socket_conn_id[conn_id]
        if router_conn_id then
          router_conn_id_by_socket_conn_id[conn_id] = nil
          router_instance:unregister(router_conn_id)
        end
      end
    end,
  }, nil, function(acquired_role, handle)
    session.role = acquired_role
    session.handle = handle

    if acquired_role == "router" then
      -- Register the router's own Neovim instance as an implicit client so
      -- a single-instance setup (no other Neovim connected) still answers.
      -- NOTE: `loopback_id` must be forward-declared before register() is
      -- called -- same Lua local-scope-in-initializer gotcha as Task 3's
      -- Test 1 (see that task's fix note). A closure defined inside the
      -- initializer of `local loopback_id = ...` that references
      -- `loopback_id` would otherwise capture the pre-existing (nil/global)
      -- binding, not the local being declared, even though the callback
      -- only fires later.
      local loopback_id
      loopback_id = router_instance:register(function(message)
        handle_message_as_client(message, function(reply)
          router_instance:handle_message(loopback_id, reply, function() end)
        end)
      end)
      router_instance:handle_message(loopback_id, {
        type = "request", requestId = "loopback-init", method = "initialize", params = { clientType = "neovim" },
      }, function() end)
      session.loopback_id = loopback_id
    else
      -- Client role: announce ourselves to the real router over the socket
      -- so it registers us and includes us in future discovery broadcasts.
      -- We never use the router's response (the assigned clientId), so no
      -- requestId bookkeeping is needed beyond a unique-enough string.
      require("codex.socket").send(handle, nil, {
        type = "request",
        requestId = "init-" .. path,
        method = "initialize",
        params = { clientType = "neovim" },
      })
    end
  end)
end

function M.start()
  for _, path in ipairs(M.state.socket_paths) do
    start_session(path)
  end
end

function M.stop()
  for path, session in pairs(M.state.sessions) do
    if session.handle then
      require("codex.socket").close(session.handle)
    end
    M.state.sessions[path] = nil
  end
end

---@return table[] one entry per active session: { path, role, connected_clients, last_shared_file? }
function M.status()
  local result = {}
  for path, session in pairs(M.state.sessions) do
    local count = 0
    if session.role == "router" and session.handle and session.handle.conns then
      for _ in pairs(session.handle.conns) do
        count = count + 1
      end
    end
    table.insert(result, {
      path = path,
      role = session.role,
      connected_clients = count,
      last_shared_file = session.last_shared_file,
    })
  end
  return result
end

return M
