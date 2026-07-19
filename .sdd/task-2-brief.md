## Task 2: `context.lua`

**Files:**
- Create: `~/projects/codex-ide.nvim/lua/codex-ide/context.lua`
- Test: `~/projects/codex-ide.nvim/tests/context_spec.lua`

**Interfaces:**
- Consumes: nothing from other plugin modules (reads live Neovim buffer/window state directly).
- Produces:
  - `M.relative_path(path: string, workspace_root: string|nil) -> string`
  - `M.open_tabs(workspace_root: string|nil) -> table[]` (list of `{label, path, fsPath}`)
  - `M.visual_selection(bufnr: number) -> content: string|nil, start_pos: table|nil, end_pos: table|nil` (positions are `{line, character}`, zero-based; `nil, nil, nil` if no marks are set)
  - `M.snapshot(workspace_root: string|nil) -> table` matching the `ideContext` shape from the spec: `{ activeFile = {...} | vim.NIL, openTabs = {...} }`

- [ ] **Step 1: Write the failing tests**

```lua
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
      vim.api.nvim_buf_set_name(bufnr, "/tmp/codex-ide-test-buf.lua")
      vim.bo[bufnr].buflisted = true

      local scratch = vim.api.nvim_create_buf(false, true) -- unnamed, should be excluded
      vim.bo[scratch].buflisted = true

      local tabs = context.open_tabs("/tmp")
      local found = false
      for _, tab in ipairs(tabs) do
        if tab.fsPath == "/tmp/codex-ide-test-buf.lua" then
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
      local snap = context.snapshot("/tmp")
      assert.are.equal(vim.NIL, snap.activeFile)
    end)

    it("reports activeFile with cursor position when there is no visual selection", function()
      vim.api.nvim_buf_set_name(bufnr, "/tmp/codex-ide-snapshot-test.lua")
      vim.api.nvim_set_current_buf(bufnr)
      vim.api.nvim_win_set_cursor(0, { 2, 3 }) -- line 2 (1-indexed), col 3 (0-indexed)

      local snap = context.snapshot("/tmp")
      assert.are.equal("codex-ide-snapshot-test.lua", snap.activeFile.label)
      assert.are.equal("/tmp/codex-ide-snapshot-test.lua", snap.activeFile.fsPath)
      assert.are.same({ line = 1, character = 3 }, snap.activeFile.selection.start)
      assert.are.same({ line = 1, character = 3 }, snap.activeFile.selection["end"])
      assert.are.equal("", snap.activeFile.activeSelectionContent)
    end)
  end)
end)
```

- [ ] **Step 2: Run the tests to verify they fail**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/context_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `module 'codex-ide.context' not found`.

- [ ] **Step 3: Implement `lua/codex-ide/context.lua`**

```lua
---@brief Builds an on-demand snapshot of Neovim's current editor state in
---the shape Codex's `ide-context` response expects. Pull-based: nothing in
---this module tracks state continuously: it reads live buffer/window state
---each time `snapshot()` is called.
local M = {}

local MAX_SELECTION_BYTES = 200000

---@param path string absolute file path
---@param workspace_root string|nil
---@return string relative path if inside workspace_root, else path unchanged
function M.relative_path(path, workspace_root)
  if workspace_root and vim.startswith(path, workspace_root .. "/") then
    return path:sub(#workspace_root + 2)
  end
  return path
end

---@param bufnr number
---@return string|nil content, table|nil start_pos, table|nil end_pos
function M.visual_selection(bufnr)
  local start_mark = vim.api.nvim_buf_get_mark(bufnr, "<")
  local end_mark = vim.api.nvim_buf_get_mark(bufnr, ">")
  if start_mark[1] == 0 or end_mark[1] == 0 then
    return nil, nil, nil
  end

  local start_line, start_col = start_mark[1] - 1, start_mark[2]
  local end_line, end_col = end_mark[1] - 1, end_mark[2]

  local ok, lines = pcall(vim.api.nvim_buf_get_text, bufnr, start_line, start_col, end_line, end_col + 1, {})
  if not ok or not lines or #lines == 0 then
    return nil, nil, nil
  end

  local content = table.concat(lines, "\n")
  if #content > MAX_SELECTION_BYTES then
    content = content:sub(1, MAX_SELECTION_BYTES)
  end

  return content, { line = start_line, character = start_col }, { line = end_line, character = end_col }
end

---@param workspace_root string|nil
---@return table[] list of { label, path, fsPath } for every loaded, listed,
---named buffer
function M.open_tabs(workspace_root)
  local tabs = {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].buflisted then
      local path = vim.api.nvim_buf_get_name(bufnr)
      if path ~= "" then
        table.insert(tabs, {
          label = vim.fn.fnamemodify(path, ":t"),
          path = M.relative_path(path, workspace_root),
          fsPath = path,
        })
      end
    end
  end
  return tabs
end

---@param workspace_root string|nil
---@return table matching the spec's `ideContext` shape:
---{ activeFile = {...} | vim.NIL, openTabs = {...} }
function M.snapshot(workspace_root)
  local bufnr = vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(bufnr)

  if path == "" then
    return { activeFile = vim.NIL, openTabs = M.open_tabs(workspace_root) }
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local cursor_pos = { line = cursor[1] - 1, character = cursor[2] }

  local selection_content, sel_start, sel_end = M.visual_selection(bufnr)
  local start_pos = sel_start or cursor_pos
  local end_pos = sel_end or cursor_pos

  local active_file = {
    label = vim.fn.fnamemodify(path, ":t"),
    path = M.relative_path(path, workspace_root),
    fsPath = path,
    selection = {
      start = start_pos,
      ["end"] = end_pos,
      anchor = start_pos,
      active = end_pos,
    },
    activeSelectionContent = selection_content or "",
    selections = {},
  }

  return { activeFile = active_file, openTabs = M.open_tabs(workspace_root) }
end

return M
```

- [ ] **Step 4: Run the tests to verify they pass**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/context_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `Success: 8` `Failed: 0` `Errors: 0`.

- [ ] **Step 5: Commit**

```bash
cd ~/projects/codex-ide.nvim
git add lua/codex-ide/context.lua tests/context_spec.lua
git commit -m "Add context.lua: on-demand editor state snapshot"
```

---

