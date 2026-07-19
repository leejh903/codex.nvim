-- tests/statusline_spec.lua
local statusline = require("codex.statusline")

describe("codex.statusline", function()
  describe("component", function()
    it("returns an empty string when there is no current file", function()
      assert.are.equal("", statusline.component(nil))
    end)

    it("returns just the basename of the current file", function()
      local text = statusline.component("/home/me/project/lua/init.lua")
      assert.are.equal("init.lua", text)
    end)

    it("strips the full directory, not just one level", function()
      local text = statusline.component("/a/b/c/d/deep.lua")
      assert.are.equal("deep.lua", text)
    end)
  end)

  describe("lualine_spec", function()
    it("produces a table whose first element is a callable returning component()'s output", function()
      local spec = statusline.lualine_spec(function()
        return "/tmp/main.lua"
      end)
      assert.are.equal("function", type(spec[1]))
      assert.are.equal("main.lua", spec[1]())
    end)

    it("has a cond function that is false when there is no current file", function()
      local spec = statusline.lualine_spec(function()
        return nil
      end)
      assert.is_false(spec.cond())
    end)

    it("has a cond function that is true when there is a current file", function()
      local spec = statusline.lualine_spec(function()
        return "/tmp/main.lua"
      end)
      assert.is_true(spec.cond())
    end)
  end)
end)
