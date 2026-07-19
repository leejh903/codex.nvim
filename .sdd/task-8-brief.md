## Task 8: `statusline.lua`

**Files:**
- Create: `~/projects/codex-ide.nvim/lua/codex-ide/statusline.lua`
- Test: `~/projects/codex-ide.nvim/tests/statusline_spec.lua`

**Interfaces:**
- Consumes: `init.lua`'s `M.status()` shape (`{path, role, connected_clients}[]`) as input, passed in directly rather than calling `require("codex-ide")` itself — keeps this module a pure formatter, easy to test.
- Produces: `M.component(status_entries: table[]) -> string` — a single-line summary for a lualine component. `M.lualine_spec(status_fn: fun(): table[]) -> table` — a ready-to-drop-in lualine component spec (`{ function() ... end, cond = ... }`), matching the pattern already used by the user's other lualine components in this config.

- [ ] **Step 1: Write the failing tests**

```lua
-- tests/statusline_spec.lua
local statusline = require("codex-ide.statusline")

describe("codex-ide.statusline", function()
  describe("component", function()
    it("returns an empty string when there are no active sessions", function()
      assert.are.equal("", statusline.component({}))
    end)

    it("summarizes a router session with connected clients", function()
      local text = statusline.component({
        { path = "/tmp/x.sock", role = "router", connected_clients = 2 },
      })
      assert.is_not_nil(text:match("router"))
      assert.is_not_nil(text:match("2"))
    end)

    it("summarizes a client session", function()
      local text = statusline.component({
        { path = "/tmp/x.sock", role = "client", connected_clients = 0 },
      })
      assert.is_not_nil(text:match("client"))
    end)

    it("summarizes multiple sessions on one line", function()
      local text = statusline.component({
        { path = "/tmp/a.sock", role = "router", connected_clients = 1 },
        { path = "/tmp/b.sock", role = "client", connected_clients = 0 },
      })
      assert.is_not_nil(text:match("router"))
      assert.is_not_nil(text:match("client"))
    end)
  end)

  describe("lualine_spec", function()
    it("produces a table whose first element is a callable returning component()'s output", function()
      local spec = statusline.lualine_spec(function()
        return { { path = "/tmp/x.sock", role = "router", connected_clients = 1 } }
      end)
      assert.are.equal("function", type(spec[1]))
      local text = spec[1]()
      assert.is_not_nil(text:match("router"))
    end)

    it("has a cond function that is false when there are no sessions", function()
      local spec = statusline.lualine_spec(function()
        return {}
      end)
      assert.is_false(spec.cond())
    end)
  end)
end)
```

- [ ] **Step 2: Run the tests to verify they fail**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/statusline_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `module 'codex-ide.statusline' not found`.

- [ ] **Step 3: Implement `lua/codex-ide/statusline.lua`**

```lua
---@brief lualine component summarizing this Neovim instance's role
---(router/client) and connected-client count for each active Codex IDE IPC
---socket session. Purely a formatter: callers pass status data in rather
---than this module reaching into codex-ide.init itself, so it stays
---trivially testable.
local M = {}

---@param status_entries table[] shape matches codex-ide.init's M.status()
---@return string
function M.component(status_entries)
  if #status_entries == 0 then
    return ""
  end

  local parts = {}
  for _, entry in ipairs(status_entries) do
    if entry.role == "router" then
      table.insert(parts, string.format("codex-ide:router(%d)", entry.connected_clients))
    else
      table.insert(parts, "codex-ide:client")
    end
  end
  return table.concat(parts, " ")
end

---@param status_fn fun(): table[] typically codex-ide's M.status
---@return table lualine component spec: { function, cond = function }
function M.lualine_spec(status_fn)
  return {
    function()
      return M.component(status_fn())
    end,
    cond = function()
      return #status_fn() > 0
    end,
  }
end

return M
```

- [ ] **Step 4: Run the tests to verify they pass**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/statusline_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `Success: 6` `Failed: 0` `Errors: 0`.

- [ ] **Step 5: Commit**

```bash
cd ~/projects/codex-ide.nvim
git add lua/codex-ide/statusline.lua tests/statusline_spec.lua
git commit -m "Add statusline.lua: lualine component for router/client status"
```

---

