-- tests/frame_spec.lua
local frame = require("codex-ide.frame")

describe("codex-ide.frame", function()
  describe("encode", function()
    it("prefixes the JSON payload with a 4-byte little-endian length", function()
      local encoded = frame.encode({ hello = "world" })
      local json = vim.json.encode({ hello = "world" })
      local len = #json
      local expected_prefix = string.char(
        len % 256,
        math.floor(len / 256) % 256,
        math.floor(len / 65536) % 256,
        math.floor(len / 16777216) % 256
      )
      assert.are.equal(expected_prefix, encoded:sub(1, 4))
      assert.are.equal(json, encoded:sub(5))
    end)
  end)

  describe("feed", function()
    it("decodes a single complete frame delivered in one chunk", function()
      local encoded = frame.encode({ type = "request", method = "ide-context" })
      local messages, remaining = frame.feed("", encoded)
      assert.are.equal(1, #messages)
      assert.are.equal("request", messages[1].type)
      assert.are.equal("ide-context", messages[1].method)
      assert.are.equal("", remaining)
    end)

    it("decodes two frames delivered in one chunk", function()
      local a = frame.encode({ n = 1 })
      local b = frame.encode({ n = 2 })
      local messages, remaining = frame.feed("", a .. b)
      assert.are.equal(2, #messages)
      assert.are.equal(1, messages[1].n)
      assert.are.equal(2, messages[2].n)
      assert.are.equal("", remaining)
    end)

    it("buffers a frame split across two chunks", function()
      local encoded = frame.encode({ n = 42 })
      local first_chunk = encoded:sub(1, 6)
      local second_chunk = encoded:sub(7)

      local messages1, remaining1 = frame.feed("", first_chunk)
      assert.are.equal(0, #messages1)

      local messages2, remaining2 = frame.feed(remaining1, second_chunk)
      assert.are.equal(1, #messages2)
      assert.are.equal(42, messages2[1].n)
      assert.are.equal("", remaining2)
    end)

    it("leaves a trailing partial frame in the returned buffer", function()
      local a = frame.encode({ n = 1 })
      local b = frame.encode({ n = 2 })
      local partial_b = b:sub(1, 3)

      local messages, remaining = frame.feed("", a .. partial_b)
      assert.are.equal(1, #messages)
      assert.are.equal(1, messages[1].n)
      assert.are.equal(partial_b, remaining)
    end)

    it("raises on a zero-length frame", function()
      local zero_len_frame = string.char(0, 0, 0, 0)
      assert.has_error(function()
        frame.feed("", zero_len_frame)
      end)
    end)

    it("skips an unparseable frame instead of crashing", function()
      local bad_json = "not json"
      local len = #bad_json
      local bad_frame = string.char(len % 256, math.floor(len / 256) % 256, 0, 0) .. bad_json
      local good_frame = frame.encode({ ok = true })

      local messages, remaining = frame.feed("", bad_frame .. good_frame)
      assert.are.equal(1, #messages)
      assert.is_true(messages[1].ok)
      assert.are.equal("", remaining)
    end)
  end)
end)
