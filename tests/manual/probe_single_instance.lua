-- tests/manual/probe_single_instance.lua
-- Run with: nvim --headless -c "luafile tests/manual/probe_single_instance.lua"
-- from inside a git-trusted directory (accepts the Codex trust prompt).
-- Requires a codex.nvim-family plugin to already be installed and configured
-- (the user's config currently uses ishiooon/codex.nvim). This script only
-- depends on `:Codex` opening a real terminal buffer (buftype == "terminal")
-- running the actual `codex` CLI -- it detects that generically, not by
-- plugin name, so it works the same regardless of which codex.nvim fork
-- provides the `:Codex` command.

local OUT = os.getenv("PROBE_OUT") or "/tmp/codex_ide_probe_single.txt"
local log_lines = {}
local function log(s)
  table.insert(log_lines, s)
  vim.fn.writefile(log_lines, OUT)
end

local function buf_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

vim.opt.runtimepath:append(vim.fn.getcwd())
require("codex-ide").setup()
require("codex-ide").start()
log("codex-ide started, status=" .. vim.inspect(require("codex-ide").status()))

vim.cmd("Codex")

local termbuf
for _ = 1, 20 do
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local b = vim.api.nvim_win_get_buf(w)
    if vim.bo[b].buftype == "terminal" then
      termbuf = b
    end
  end
  if termbuf then
    break
  end
  vim.wait(300, function() return false end, 100)
end
log("termbuf=" .. tostring(termbuf))
if not termbuf then
  log("NO TERMINAL BUFFER FOUND")
  vim.cmd("qa!")
  return
end
local chan = vim.bo[termbuf].channel

local saw_trust = false
for _ = 1, 15 do
  vim.wait(1000, function() return false end, 200)
  if buf_text(termbuf):find("trust") then
    saw_trust = true
    break
  end
end
log("saw_trust=" .. tostring(saw_trust))
if saw_trust then
  vim.fn.chansend(chan, "\r")
end

local saw_main = false
for _ = 1, 15 do
  vim.wait(1000, function() return false end, 200)
  local text = buf_text(termbuf)
  if text:find("model:") or text:find("Explain this codebase") then
    saw_main = true
    break
  end
end
log("saw_main=" .. tostring(saw_main))

log("sending /ide + enter")
vim.fn.chansend(chan, "/ide")
vim.wait(700, function() return false end, 100)
vim.fn.chansend(chan, "\r")

local final_text = ""
for i = 1, 8 do
  vim.wait(2000, function() return false end, 200)
  final_text = buf_text(termbuf)
  if final_text:find("could not be enabled") or final_text:find("activeFile") or final_text:find("Active file") then
    break
  end
  log(("snapshot %d"):format(i))
end

log("--- final buffer ---")
for _, l in ipairs(vim.api.nvim_buf_get_lines(termbuf, 0, -1, false)) do
  log("| " .. l)
end

local success = not final_text:find("could not be enabled")
log("RESULT: " .. (success and "SUCCESS -- IDE context accepted" or "FAILURE -- still rejected"))

for _, path in ipairs(require("codex-ide").state.socket_paths) do
  log("socket path checked: " .. path .. " exists=" .. tostring(vim.loop.fs_stat(path) ~= nil))
end

vim.cmd("qa!")
