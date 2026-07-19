## Task 4: `role.lua`

**Files:**
- Create: `~/projects/codex-ide.nvim/lua/codex-ide/role.lua`
- Test: `~/projects/codex-ide.nvim/tests/role_spec.lua`

**Interfaces:**
- Consumes: an injected `socket`-shaped table (in production, `lua/codex-ide/socket.lua`; in tests, a fake with the same three functions) with `listen(path, on_message, on_connect, on_disconnect) -> handle, err`, `connect(path, on_message, on_connect, on_disconnect) -> handle, err`.
- Produces: `M.acquire(path: string, callbacks: table, deps: table|nil, on_result: fun(role: "router"|"client", handle: table))` where `callbacks` is `{ on_message, on_connect, on_disconnect }` (forwarded to whichever of `listen`/`connect` is actually used) and `deps` optionally overrides `{ socket = <socket module>, delete_file = fun(path) }` for testing. `on_result` is called exactly once with the settled role and handle. On a failed connect (stale socket), `role.lua` calls `deps.delete_file(path)` and retries `listen` once before giving up.

**Design note — why `acquire` reports its result via callback, not a return value:** `socket.lua`'s real `connect` (Task 3) resolves asynchronously — `on_connect`/`on_disconnect` fire from a `vim.schedule`'d callback on a *later* event-loop tick, never before `connect()` itself returns. A synchronous "did it fail yet?" check performed immediately after calling `connect()` would therefore always see "not failed yet", making the stale-socket takeover branch permanently unreachable against the real socket module. `M.acquire` is async for exactly the branch that needs it (the client/failover path); the router branch settles synchronously since `bind`/`listen` are themselves synchronous.

- [ ] **Step 1: Write the failing tests**

```lua
-- tests/role_spec.lua
local role = require("codex-ide.role")

local function make_fake_socket(script)
  -- `script` is a list describing what listen/connect should do, consumed in order.
  local calls = { listen = {}, connect = {} }
  local fake = {}

  function fake.listen(path, on_message, on_connect, on_disconnect)
    table.insert(calls.listen, path)
    local step = table.remove(script, 1)
    if step.action == "listen_ok" then
      return { kind = "server", path = path }, nil
    else
      return nil, step.err
    end
  end

  function fake.connect(path, on_message, on_connect, on_disconnect)
    table.insert(calls.connect, path)
    local step = table.remove(script, 1)
    local handle = { kind = "client", path = path }
    -- Real socket.connect always resolves asynchronously (vim.schedule) --
    -- mirror that here so these tests actually exercise role.lua's async
    -- handling instead of masking a timing bug behind a synchronous fake.
    vim.schedule(function()
      if step.action == "connect_ok" then
        if on_connect then
          on_connect()
        end
      else
        if on_disconnect then
          on_disconnect()
        end
      end
    end)
    return handle, nil
  end

  return fake, calls
end

describe("codex-ide.role", function()
  it("becomes the router when bind succeeds", function()
    local script = { { action = "listen_ok" } }
    local fake_socket, calls = make_fake_socket(script)

    local result_role, result_handle
    role.acquire("/tmp/fake.sock", {}, { socket = fake_socket }, function(r, h)
      result_role, result_handle = r, h
    end)

    -- The router branch settles synchronously (bind/listen are sync).
    assert.are.equal("router", result_role)
    assert.are.equal("server", result_handle.kind)
    assert.are.same({ "/tmp/fake.sock" }, calls.listen)
  end)

  it("becomes a client when bind fails with EADDRINUSE and connect succeeds", function()
    local script = {
      { action = "listen_fail", err = "EADDRINUSE: address already in use" },
      { action = "connect_ok" },
    }
    local fake_socket, calls = make_fake_socket(script)

    local result_role, result_handle
    role.acquire("/tmp/fake.sock", {}, { socket = fake_socket }, function(r, h)
      result_role, result_handle = r, h
    end)

    vim.wait(1000, function()
      return result_role ~= nil
    end, 20)

    assert.are.equal("client", result_role)
    assert.are.equal("client", result_handle.kind)
    assert.are.equal(1, #calls.listen)
    assert.are.equal(1, #calls.connect)
  end)

  it("deletes a stale socket file and takes over as router when connect fails", function()
    local script = {
      { action = "listen_fail", err = "EADDRINUSE: address already in use" },
      { action = "connect_fail" }, -- stale file, nothing listening
      { action = "listen_ok" }, -- retry after deleting the stale file
    }
    local fake_socket, calls = make_fake_socket(script)

    local deleted_paths = {}
    local deps = {
      socket = fake_socket,
      delete_file = function(path)
        table.insert(deleted_paths, path)
      end,
    }

    local result_role, result_handle
    role.acquire("/tmp/fake.sock", {}, deps, function(r, h)
      result_role, result_handle = r, h
    end)

    vim.wait(1000, function()
      return result_role ~= nil
    end, 20)

    assert.are.equal("router", result_role)
    assert.are.equal("server", result_handle.kind)
    assert.are.same({ "/tmp/fake.sock" }, deleted_paths)
    assert.are.equal(2, #calls.listen)
    assert.are.equal(1, #calls.connect)
  end)
end)
```

- [ ] **Step 2: Run the tests to verify they fail**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/role_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `module 'codex-ide.role' not found`.

- [ ] **Step 3: Implement `lua/codex-ide/role.lua`**

```lua
---@brief Decides whether this Neovim instance is the router (bound the
---socket first) or a client (connects to an existing router), with
---failover: if connecting to an existing socket path fails outright (a
---stale file left by a crashed former router), delete it and take over as
---router. Reports its result via `on_result` rather than a return value
---because socket.connect's real implementation only settles
---asynchronously -- see the design note above Step 1.
local M = {}

---@param path string socket path to acquire a role on
---@param callbacks table { on_message, on_connect, on_disconnect } forwarded
---to socket.listen/socket.connect
---@param deps table|nil { socket = <socket module>, delete_file = fun(path) }
---@param on_result fun(role: "router"|"client", handle: table) called
---exactly once with the settled role and handle
function M.acquire(path, callbacks, deps, on_result)
  deps = deps or {}
  local socket = deps.socket or require("codex-ide.socket")
  local delete_file = deps.delete_file or function(p)
    vim.fn.delete(p)
  end

  local server_handle, listen_err = socket.listen(path, callbacks.on_message, callbacks.on_connect, callbacks.on_disconnect)
  if server_handle then
    on_result("router", server_handle)
    return
  end

  -- Bind failed (most likely EADDRINUSE): try connecting as a client. The
  -- real outcome is only known once socket.connect's callback fires
  -- (asynchronously), so `settled` guards against double-handling and
  -- `client_handle` is read only after socket.connect has assigned it.
  local settled = false
  local client_handle

  local wrapped_on_connect = function()
    if settled then
      return
    end
    settled = true
    if callbacks.on_connect then
      callbacks.on_connect()
    end
    on_result("client", client_handle)
  end

  local wrapped_on_disconnect = function()
    if settled then
      if callbacks.on_disconnect then
        callbacks.on_disconnect()
      end
      return
    end
    settled = true

    -- Stale socket file: nothing was listening. Clean up and take over.
    delete_file(path)
    local retry_handle, retry_err = socket.listen(path, callbacks.on_message, callbacks.on_connect, callbacks.on_disconnect)
    if not retry_handle then
      error("codex-ide.role: failed to become router after clearing stale socket at " .. path .. ": " .. tostring(retry_err))
    end
    on_result("router", retry_handle)
  end

  client_handle = socket.connect(path, callbacks.on_message, wrapped_on_connect, wrapped_on_disconnect)
end

return M
```

- [ ] **Step 4: Run the tests to verify they pass**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/role_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `Success: 3` `Failed: 0` `Errors: 0`.

- [ ] **Step 5: Commit**

```bash
cd ~/projects/codex-ide.nvim
git add lua/codex-ide/role.lua tests/role_spec.lua
git commit -m "Add role.lua: router/client acquisition with stale-socket failover"
```

---

