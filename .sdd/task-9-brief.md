## Task 9: Manual end-to-end verification against the real `codex` binary (single instance)

**Files:**
- Create: `~/projects/codex-ide.nvim/tests/manual/probe_single_instance.lua` (a throwaway-but-committed verification script, not a busted spec — it drives a real `codex` subprocess, matching the methodology already validated earlier this session)

This task has no unit test of its own — it *is* the test, run against the
real Codex binary, and its job is to either confirm the whole stack works
end to end or surface exactly which protocol assumption from the spec's
"Open Questions" was wrong.

**Interfaces:**
- Consumes: `lua/codex-ide/init.lua` (`M.setup`, `M.start`), the real, already-installed `johnseth97/codex.nvim` plugin (for opening a real terminal running `codex`), the real `codex` CLI on `$PATH`.

- [ ] **Step 1: Write the probe script**

```lua
-- tests/manual/probe_single_instance.lua
-- Run with: nvim --headless -c "luafile tests/manual/probe_single_instance.lua"
-- from inside a git-trusted directory (accepts the Codex trust prompt).
-- Requires johnseth97/codex.nvim to already be installed and configured
-- with `panel = true` (as in the user's existing nvim config).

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
```

- [ ] **Step 2: Run it against the real Codex binary**

```bash
cd ~/projects/codex-ide.nvim
export PROBE_OUT=/tmp/codex_ide_probe_single.txt
rm -f "$PROBE_OUT"
nohup nvim --headless -c "luafile tests/manual/probe_single_instance.lua" > /tmp/codex_ide_probe_single_stdout.txt 2>&1 &
echo "started pid $!"
```

Wait ~60 seconds (trust prompt + TUI banner + `/ide` round trip), matching
the timings already validated earlier this session, then read the result:

```bash
sleep 60
cat /tmp/codex_ide_probe_single.txt
```

Kill any leftover `nvim --headless .../probe_single_instance.lua` and its
child `codex` process by PID once done — **do not** kill unrelated `codex`
processes the user may already have running interactively (check with
`ps aux | grep codex` and match against the PID this script printed before
killing).

- [ ] **Step 3: Interpret the result and iterate if it fails**

If `RESULT: SUCCESS` — Task 9 is done, move to Task 10.

If `RESULT: FAILURE`, the transcript log tells you which assumption from
the spec's "Open Questions" broke:
- If the log shows `codex-ide` started as `router` on both paths but the
  Codex TUI's error persists, the socket path Codex actually dials might
  differ from both paths tried — check `strace`/`dtruss` on the `codex`
  process (`sudo dtrace` on macOS requires disabling SIP for the target, or
  use `fs_usage -w -f filesys codex` as a lighter alternative) to see which
  socket path it actually opens, and add it to `default_socket_paths()` in
  `init.lua`.
- If the log shows the connection was accepted but the response was
  malformed, compare the exact bytes sent (add a temporary `log(vim.inspect(message))`
  in `router.lua`'s `_handle_incoming_request`) against the envelope shape
  in the spec — Codex's real request may include fields (e.g. `version`,
  `sourceClientId`) this plan's router didn't account for needing to be
  echoed back.

This is exactly the kind of surprise the spec's "Open Questions" section
flagged as likely; do not skip straight to guessing a fix — re-read the
actual bytes on the wire first (`the systematic-debugging skill`).

- [ ] **Step 4: Commit the probe script (and any fixes made while debugging it)**

```bash
cd ~/projects/codex-ide.nvim
mkdir -p tests/manual
git add tests/manual/probe_single_instance.lua
# also add any lua/codex-ide/*.lua files touched while fixing issues found above
git commit -m "Add single-instance manual verification probe against real codex CLI"
```

---

