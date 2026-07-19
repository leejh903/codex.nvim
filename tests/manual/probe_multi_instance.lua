-- tests/manual/probe_multi_instance.lua
-- Run with: nvim --headless -c "luafile tests/manual/probe_multi_instance.lua"
-- Expects env var CODEX_IDE_TEST_LABEL ("A" or "B") and a distinct cwd per
-- instance (launch each from a different directory).

local LABEL = os.getenv("CODEX_IDE_TEST_LABEL") or "A"
local OUT = os.getenv("PROBE_OUT") or ("/tmp/codex_ide_probe_multi_" .. LABEL .. ".txt")
local log_lines = {}
local function log(s)
  table.insert(log_lines, s)
  vim.fn.writefile(log_lines, OUT)
end

vim.opt.runtimepath:append(os.getenv("CODEX_IDE_REPO") or vim.fn.getcwd())
require("codex-ide").setup()
require("codex-ide").start()

vim.wait(500, function() return false end, 50)

local status = require("codex-ide").status()
log(LABEL .. " cwd=" .. vim.loop.cwd())
log(LABEL .. " status=" .. vim.inspect(status))

-- Keep this instance alive so it can answer discovery requests routed by
-- whichever instance ended up as router.
vim.wait(30000, function() return false end, 500)

vim.cmd("qa!")
