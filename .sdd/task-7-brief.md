## Task 7: `init.lua` — wiring it all together

**Files:**
- Create: `~/projects/codex-ide.nvim/lua/codex-ide/init.lua`
- Create: `~/projects/codex-ide.nvim/plugin/codex-ide.lua`
- Test: `~/projects/codex-ide.nvim/tests/init_spec.lua`

**Interfaces:**
- Consumes: `role.lua` (`M.acquire(path, callbacks, deps, on_result)` — async, see Task 4), `router.lua` (`M.new`, `router:register`, `router:handle_message`), `client.lua` (`M.handle_discovery_request`, `M.handle_ide_context_request`), `socket.lua` (`M.send`, used both indirectly via `role.lua`'s default and directly here to send the client-side `initialize` handshake).
- Produces:
  - `M.setup(opts: table|nil)` — `opts` may include `{ socket_paths = string[] }` to override the default two paths (for tests).
  - `M.start()` — acquires a role on every configured socket path; idempotent (calling it while already started is a no-op).
  - `M.stop()` — closes every handle acquired by `start()`.
  - `M.status() -> table[]` — one entry per socket path: `{ path, role, connected_clients }` (only meaningful when `role == "router"`).
  - User commands `:CodexIdeStart`, `:CodexIdeStop`, `:CodexIdeStatus` calling the above.

This task is glue: it wires `role.lua` + `router.lua` + `client.lua`
together over real sockets, and stays intentionally thin. Per the plan's
task-sizing guidance, its test verifies the wiring (a router instance
correctly answers a hand-crafted request arriving over a real socket end to
end) rather than re-testing logic already covered by Tasks 4–6's unit
tests.

- [ ] **Step 1: Write the failing test**

```lua
-- tests/init_spec.lua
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
```

- [ ] **Step 2: Run the test to verify it fails**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/init_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `module 'codex-ide' not found`.

- [ ] **Step 3: Implement `lua/codex-ide/init.lua`**

```lua
---@brief Plugin entry point: wires role.lua, router.lua, and client.lua
---together over real sockets on the two known Codex IDE IPC paths.
local role = require("codex-ide.role")
local router_module = require("codex-ide.router")
local client = require("codex-ide.client")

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

  vim.api.nvim_create_user_command("CodexIdeStart", M.start, { desc = "Start the Codex IDE IPC provider" })
  vim.api.nvim_create_user_command("CodexIdeStop", M.stop, { desc = "Stop the Codex IDE IPC provider" })
  vim.api.nvim_create_user_command("CodexIdeStatus", function()
    for _, entry in ipairs(M.status()) do
      vim.notify(string.format("[codex-ide] %s: %s (%d client(s))", entry.path, entry.role, entry.connected_clients))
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
      respond(client.handle_ide_context_request(message, uv.cwd()))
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
        router_instance:handle_message(conn_id, message, function(reply)
          require("codex-ide.socket").send(session.handle, conn_id, reply)
        end)
      elseif session.role == "client" then
        handle_message_as_client(message, function(reply)
          require("codex-ide.socket").send(session.handle, nil, reply)
        end)
      end
      -- If session.role is still nil here, the role hasn't settled yet.
      -- Per the real protocol, nothing arrives on a fresh connection before
      -- the far end has something to say, and the client side never gets
      -- anything before its own initialize round-trip completes (see
      -- on_result below) -- so this branch is not expected to be reachable
      -- in practice; verify under real load in Task 9.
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
      require("codex-ide.socket").send(handle, nil, {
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
      require("codex-ide.socket").close(session.handle)
    end
    M.state.sessions[path] = nil
  end
end

---@return table[] one entry per active session: { path, role, connected_clients }
function M.status()
  local result = {}
  for path, session in pairs(M.state.sessions) do
    local count = 0
    if session.role == "router" and session.handle and session.handle.conns then
      for _ in pairs(session.handle.conns) do
        count = count + 1
      end
    end
    table.insert(result, { path = path, role = session.role, connected_clients = count })
  end
  return result
end

return M
```

**On the `session.role` check inside `on_message` instead of a same-scope
local:** an earlier version of this design closed over a `local
acquired_role` that was only assigned *after* `role.acquire` returned,
which — for the client path, where the role settles asynchronously — meant
`on_message` could read a stale `nil` even after the role was really known.
Reading `session.role`/`session.handle` (fields on a table that both the
`on_message` closure and the `on_result` closure share a reference to,
mutated by `on_result` whenever it actually fires) sidesteps that: both
closures always see the current value, however the timing shakes out. This
is a plain mutable-shared-table pattern, not the same bug as the
local-scope-in-initializer gotcha noted elsewhere in this plan — the
difference is that `session` itself is never reassigned after its `local
session = { path = path }` declaration, only its fields are mutated later.

- [ ] **Step 4: Create `plugin/codex-ide.lua`**

Lazy.nvim loads `plugin/*.lua` automatically once the plugin is on the
runtimepath; this only defines the module require, actual `setup()` is
called by the user's own lazy.nvim spec (added in Task 11).

```lua
-- plugin/codex-ide.lua
if vim.g.loaded_codex_ide then
  return
end
vim.g.loaded_codex_ide = true
```

- [ ] **Step 5: Run the test to verify it passes**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/init_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `Success: 3` `Failed: 0` `Errors: 0`.

If the end-to-end test is flaky, add a longer `vim.wait` before asserting
rather than retrying the whole run — this exercises real async socket I/O
end to end for the first time in the plan, so a genuine timing bug here is
more likely than in earlier tasks and is worth chasing down properly
(`the systematic-debugging skill`) rather than working around.

- [ ] **Step 6: Commit**

```bash
cd ~/projects/codex-ide.nvim
git add lua/codex-ide/init.lua plugin/codex-ide.lua tests/init_spec.lua
git commit -m "Add init.lua: wire role/router/client together over real sockets"
```

---

