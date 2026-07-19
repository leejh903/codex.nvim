## Task 6: `client.lua`

**Files:**
- Create: `~/projects/codex-ide.nvim/lua/codex-ide/client.lua`
- Test: `~/projects/codex-ide.nvim/tests/client_spec.lua`

**Interfaces:**
- Consumes: `lua/codex-ide/context.lua` (`M.snapshot`).
- Produces:
  - `M.matches_workspace_root(workspace_root: string, opts: table) -> boolean` where `opts = { cwd = string, buffer_paths = string[], lsp_workspace_folders = string[] }` (all optional; injected so the function is pure and testable without real buffers/LSP clients).
  - `M.handle_discovery_request(message: table, workspace_ctx: table) -> response: table` — builds the `{type="client-discovery-response", requestId=.., response={canHandle=...}}` reply.
  - `M.handle_ide_context_request(message: table, workspace_root_for_snapshot: string) -> response: table` — builds the `{type="response", requestId=.., resultType="success", method="ide-context", result={ideContext=...}}` reply using `context.snapshot`.

- [ ] **Step 1: Write the failing tests**

```lua
-- tests/client_spec.lua
local client = require("codex-ide.client")

describe("codex-ide.client", function()
  describe("matches_workspace_root", function()
    it("matches when workspace_root equals cwd", function()
      assert.is_true(client.matches_workspace_root("/home/me/project", { cwd = "/home/me/project" }))
    end)

    it("matches when cwd is inside workspace_root", function()
      assert.is_true(client.matches_workspace_root("/home/me/project", { cwd = "/home/me/project/sub" }))
    end)

    it("matches when a buffer path is inside workspace_root", function()
      assert.is_true(client.matches_workspace_root("/home/me/project", {
        cwd = "/somewhere/else",
        buffer_paths = { "/home/me/project/src/a.lua" },
      }))
    end)

    it("matches when an LSP workspace folder is inside workspace_root", function()
      assert.is_true(client.matches_workspace_root("/home/me/project", {
        cwd = "/somewhere/else",
        lsp_workspace_folders = { "/home/me/project" },
      }))
    end)

    it("does not match unrelated paths", function()
      assert.is_false(client.matches_workspace_root("/home/me/project", {
        cwd = "/somewhere/else",
        buffer_paths = { "/another/place/x.lua" },
        lsp_workspace_folders = { "/yet/another" },
      }))
    end)
  end)

  describe("handle_discovery_request", function()
    it("answers canHandle true when the workspaceRoot matches", function()
      local message = {
        type = "client-discovery-request",
        requestId = "disc-1",
        request = { method = "ide-context", params = { workspaceRoot = "/home/me/project" } },
      }
      local response = client.handle_discovery_request(message, { cwd = "/home/me/project" })
      assert.are.equal("client-discovery-response", response.type)
      assert.are.equal("disc-1", response.requestId)
      assert.is_true(response.response.canHandle)
    end)

    it("answers canHandle false when the workspaceRoot does not match", function()
      local message = {
        type = "client-discovery-request",
        requestId = "disc-2",
        request = { method = "ide-context", params = { workspaceRoot = "/other/project" } },
      }
      local response = client.handle_discovery_request(message, { cwd = "/home/me/project" })
      assert.is_false(response.response.canHandle)
    end)
  end)

  describe("handle_ide_context_request", function()
    it("wraps context.snapshot in the protocol response shape", function()
      local bufnr = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(bufnr, "/home/me/project/a.lua")
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "hello" })
      vim.api.nvim_set_current_buf(bufnr)

      local message = {
        type = "request",
        requestId = "req-99",
        method = "ide-context",
        params = { workspaceRoot = "/home/me/project" },
      }
      local response = client.handle_ide_context_request(message, "/home/me/project")

      assert.are.equal("response", response.type)
      assert.are.equal("req-99", response.requestId)
      assert.are.equal("success", response.resultType)
      assert.are.equal("ide-context", response.method)
      assert.are.equal("/home/me/project/a.lua", response.result.ideContext.activeFile.fsPath)

      vim.api.nvim_buf_delete(bufnr, { force = true })
    end)
  end)
end)
```

- [ ] **Step 2: Run the tests to verify they fail**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/client_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `module 'codex-ide.client' not found`.

- [ ] **Step 3: Implement `lua/codex-ide/client.lua`**

```lua
---@brief Client-side protocol logic: workspaceRoot matching for discovery,
---and assembling the ide-context response from context.lua's snapshot.
local context = require("codex-ide.context")

local M = {}

local function is_inside(path, root)
  return path == root or vim.startswith(path, root .. "/")
end

---@param workspace_root string
---@param opts table { cwd, buffer_paths, lsp_workspace_folders } all optional
---@return boolean
function M.matches_workspace_root(workspace_root, opts)
  opts = opts or {}

  if opts.cwd and (is_inside(opts.cwd, workspace_root) or is_inside(workspace_root, opts.cwd)) then
    return true
  end

  for _, path in ipairs(opts.buffer_paths or {}) do
    if is_inside(path, workspace_root) then
      return true
    end
  end

  for _, folder in ipairs(opts.lsp_workspace_folders or {}) do
    if is_inside(folder, workspace_root) then
      return true
    end
  end

  return false
end

---@param message table a `client-discovery-request` envelope
---@param opts table workspace matching context, see matches_workspace_root
---@return table client-discovery-response envelope
function M.handle_discovery_request(message, opts)
  local workspace_root = message.request and message.request.params and message.request.params.workspaceRoot
  local can_handle = workspace_root ~= nil and M.matches_workspace_root(workspace_root, opts)

  return {
    type = "client-discovery-response",
    requestId = message.requestId,
    response = { canHandle = can_handle },
  }
end

---@param message table an `ide-context` request envelope
---@param workspace_root_for_snapshot string used to make context.snapshot's
---paths relative
---@return table response envelope wrapping context.snapshot's output
function M.handle_ide_context_request(message, workspace_root_for_snapshot)
  local snapshot = context.snapshot(workspace_root_for_snapshot)
  return {
    type = "response",
    requestId = message.requestId,
    resultType = "success",
    method = "ide-context",
    result = { ideContext = snapshot },
  }
end

return M
```

- [ ] **Step 4: Run the tests to verify they pass**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/client_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `Success: 8` `Failed: 0` `Errors: 0`.

- [ ] **Step 5: Commit**

```bash
cd ~/projects/codex-ide.nvim
git add lua/codex-ide/client.lua tests/client_spec.lua
git commit -m "Add client.lua: workspaceRoot matching and ide-context response assembly"
```

---

