## Task 1: Repo scaffold + `frame.lua`

**Files:**
- Create: `~/projects/codex-ide.nvim/lua/codex-ide/frame.lua`
- Create: `~/projects/codex-ide.nvim/tests/minimal_init.lua`
- Test: `~/projects/codex-ide.nvim/tests/frame_spec.lua`
- Create: `~/projects/codex-ide.nvim/README.md` (stub, expanded in Task 11)
- Create: `~/projects/codex-ide.nvim/.gitignore`

**Interfaces:**
- Produces: `M.encode(message: table) -> string` (one complete framed message, ready to write to a socket). `M.feed(buffer: string, chunk: string) -> messages: table[], remaining_buffer: string` (incremental decoder; `messages` is a list of decoded Lua tables found in `chunk`, in arrival order; `remaining_buffer` is the leftover bytes to pass into the next call).

- [ ] **Step 1: Create the repo and directory layout**

```bash
mkdir -p ~/projects/codex-ide.nvim/lua/codex-ide
mkdir -p ~/projects/codex-ide.nvim/tests
cd ~/projects/codex-ide.nvim
git init -q
```

- [ ] **Step 2: Add `.gitignore` and a stub `README.md`**

```bash
cat > .gitignore << 'EOF'
.DS_Store
EOF

cat > README.md << 'EOF'
# codex-ide.nvim

Neovim IDE context provider for the real Codex CLI IPC protocol
(`~/.codex/ipc/ipc.sock` / `${TMPDIR}/codex-ipc/ipc-${uid}.sock`).

Lets `/ide` inside a real `codex` TUI see the active file, cursor,
selection, and open tabs from Neovim — the way claudecode.nvim does for
Claude Code. Does not manage a terminal itself; pair it with any plugin
that launches the real `codex` binary (this was built against
`johnseth97/codex.nvim`).

See `docs/protocol-notes.md` for the wire protocol this implements.

## Status

Under active development. Not yet ready for general use.
EOF
```

- [ ] **Step 3: Create `tests/minimal_init.lua`**

This bootstraps a minimal Neovim runtime for the test runner: it needs
`plenary.nvim` on the runtimepath (reused from the user's existing lazy.nvim
install rather than vendored) and the plugin's own `lua/` directory.

```lua
-- tests/minimal_init.lua
local plenary_dir = vim.fn.expand("~/.local/share/nvim/lazy/plenary.nvim")
if vim.fn.isdirectory(plenary_dir) == 0 then
  error("plenary.nvim not found at " .. plenary_dir .. " -- required for tests")
end

vim.opt.runtimepath:append(plenary_dir)
vim.opt.runtimepath:append(vim.fn.getcwd())

vim.cmd("runtime plugin/plenary.vim")
```

- [ ] **Step 4: Write the failing tests for `frame.lua`**

```lua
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
```

- [ ] **Step 5: Run the tests to verify they fail (module doesn't exist yet)**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/frame_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: errors like `module 'codex-ide.frame' not found`.

- [ ] **Step 6: Implement `lua/codex-ide/frame.lua`**

```lua
---@brief Length-prefixed JSON framing for the Codex IDE IPC socket.
---Frame = uint32_le payload_byte_length ++ utf8_json_payload. Max 256 MiB.
local M = {}

local MAX_FRAME_BYTES = 256 * 1024 * 1024

local function encode_u32le(n)
  return string.char(
    n % 256,
    math.floor(n / 256) % 256,
    math.floor(n / 65536) % 256,
    math.floor(n / 16777216) % 256
  )
end

local function decode_u32le(s, pos)
  local b1, b2, b3, b4 = s:byte(pos, pos + 3)
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

---@param message table
---@return string bytes one complete frame, ready to write to the socket
function M.encode(message)
  local json = vim.json.encode(message)
  if #json > MAX_FRAME_BYTES then
    error("codex-ide.frame: payload exceeds max frame size (" .. #json .. " bytes)")
  end
  return encode_u32le(#json) .. json
end

---Incremental frame decoder. Feed it raw bytes as they arrive.
---@param buffer string leftover bytes from a previous call ("" initially)
---@param chunk string newly received bytes
---@return table[] messages decoded tables found in this call, in arrival order
---@return string remaining_buffer bytes not yet forming a complete frame
function M.feed(buffer, chunk)
  local data = buffer .. (chunk or "")
  local messages = {}

  while true do
    if #data < 4 then
      break
    end

    local len = decode_u32le(data, 1)
    if len == 0 then
      error("codex-ide.frame: zero-length frame")
    end
    if len > MAX_FRAME_BYTES then
      error("codex-ide.frame: frame exceeds max size (" .. len .. " bytes)")
    end

    if #data < 4 + len then
      break
    end

    local json = data:sub(5, 4 + len)
    local ok, decoded = pcall(vim.json.decode, json)
    if ok then
      table.insert(messages, decoded)
    end

    data = data:sub(5 + len)
  end

  return messages, data
end

return M
```

- [ ] **Step 7: Run the tests to verify they pass**

Run:
```bash
cd ~/projects/codex-ide.nvim
nvim --headless --noplugin -u tests/minimal_init.lua \
  -c "lua require('plenary.busted').run('tests/frame_spec.lua')" \
  -c "qa!" 2>&1
```
Expected: `Success: 6` `Failed: 0` `Errors: 0`.

- [ ] **Step 8: Commit**

```bash
cd ~/projects/codex-ide.nvim
git add .gitignore README.md tests/minimal_init.lua tests/frame_spec.lua lua/codex-ide/frame.lua
git commit -m "Add frame.lua: length-prefixed JSON framing"
```

---

