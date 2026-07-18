-- tests/context_spec.lua
local context = require("codex-ide.context")

describe("codex-ide.context", function()
  local bufnr

  before_each(function()
    bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
      "line one",
      "line two",
      "line three",
    })
  end)

  after_each(function()
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_delete(bufnr, { force = true })
    end
  end)

  describe("relative_path", function()
    it("strips the workspace root prefix", function()
      local result = context.relative_path("/home/me/project/src/init.lua", "/home/me/project")
      assert.are.equal("src/init.lua", result)
    end)

    it("returns the path unchanged when it is not under the workspace root", function()
      local result = context.relative_path("/other/place/init.lua", "/home/me/project")
      assert.are.equal("/other/place/init.lua", result)
    end)

    it("returns the path unchanged when workspace_root is nil", function()
      local result = context.relative_path("/home/me/project/init.lua", nil)
      assert.are.equal("/home/me/project/init.lua", result)
    end)
  end)

  describe("visual_selection", function()
    it("returns nil when no visual marks are set on the buffer", function()
      local content, start_pos, end_pos = context.visual_selection(bufnr)
      assert.is_nil(content)
      assert.is_nil(start_pos)
      assert.is_nil(end_pos)
    end)

    it("extracts text between the '< and '> marks, zero-based", function()
      -- select "one" on line 1 through "two" on line 2 (1-indexed marks, 0-indexed cols)
      vim.api.nvim_buf_set_mark(bufnr, "<", 1, 5, {})
      vim.api.nvim_buf_set_mark(bufnr, ">", 2, 7, {})

      local content, start_pos, end_pos = context.visual_selection(bufnr)
      assert.are.equal("one\nline two", content)
      assert.are.same({ line = 0, character = 5 }, start_pos)
      assert.are.same({ line = 1, character = 7 }, end_pos)
    end)

    it("truncates selections longer than 200000 bytes", function()
      local long_line = string.rep("x", 300000)
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { long_line })
      vim.api.nvim_buf_set_mark(bufnr, "<", 1, 0, {})
      vim.api.nvim_buf_set_mark(bufnr, ">", 1, 299999, {})

      local content = context.visual_selection(bufnr)
      assert.are.equal(200000, #content)
    end)
  end)

  describe("open_tabs", function()
    it("lists only loaded, listed buffers with a real file path", function()
      vim.api.nvim_buf_set_name(bufnr, "/private/tmp/codex-ide-test-buf.lua")
      vim.bo[bufnr].buflisted = true

      local scratch = vim.api.nvim_create_buf(false, true) -- unnamed, should be excluded
      vim.bo[scratch].buflisted = true

      local tabs = context.open_tabs("/private/tmp")
      local found = false
      for _, tab in ipairs(tabs) do
        if tab.fsPath == "/private/tmp/codex-ide-test-buf.lua" then
          found = true
          assert.are.equal("codex-ide-test-buf.lua", tab.label)
          assert.are.equal("codex-ide-test-buf.lua", tab.path)
        end
      end
      assert.is_true(found)

      vim.api.nvim_buf_delete(scratch, { force = true })
    end)
  end)

  describe("snapshot", function()
    it("reports activeFile as vim.NIL when the current buffer is unnamed", function()
      vim.api.nvim_set_current_buf(bufnr) -- bufnr is unnamed scratch buffer here
      local snap = context.snapshot("/private/tmp")
      assert.are.equal(vim.NIL, snap.activeFile)
    end)

    it("reports activeFile with cursor position when there is no visual selection", function()
      vim.api.nvim_buf_set_name(bufnr, "/private/tmp/codex-ide-snapshot-test.lua")
      vim.api.nvim_set_current_buf(bufnr)
      vim.api.nvim_win_set_cursor(0, { 2, 3 }) -- line 2 (1-indexed), col 3 (0-indexed)

      local snap = context.snapshot("/private/tmp")
      assert.are.equal("codex-ide-snapshot-test.lua", snap.activeFile.label)
      assert.are.equal("/private/tmp/codex-ide-snapshot-test.lua", snap.activeFile.fsPath)
      assert.are.same({ line = 1, character = 3 }, snap.activeFile.selection.start)
      assert.are.same({ line = 1, character = 3 }, snap.activeFile.selection["end"])
      assert.are.equal("", snap.activeFile.activeSelectionContent)
    end)
  end)
end)
