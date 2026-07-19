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
