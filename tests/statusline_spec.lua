-- tests/statusline_spec.lua
local statusline = require("codex.statusline")

describe("codex.statusline", function()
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

    it("appends the last shared file's basename when present", function()
      local text = statusline.component({
        { path = "/tmp/x.sock", role = "router", connected_clients = 1, last_shared_file = "/home/me/project/lua/init.lua" },
      })
      assert.is_not_nil(text:match("init%.lua"))
      assert.is_nil(text:match("/home/me"))
    end)

    it("omits the file segment entirely when no session has shared a file yet", function()
      local text = statusline.component({
        { path = "/tmp/x.sock", role = "router", connected_clients = 0 },
      })
      assert.are.equal("codex:router(0)", text)
    end)

    it("shows the file only once even when multiple sessions report the same one", function()
      local text = statusline.component({
        { path = "/tmp/a.sock", role = "router", connected_clients = 1, last_shared_file = "/x/main.lua" },
        { path = "/tmp/b.sock", role = "router", connected_clients = 1, last_shared_file = "/x/main.lua" },
      })
      local _, count = text:gsub("main%.lua", "")
      assert.are.equal(1, count)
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
