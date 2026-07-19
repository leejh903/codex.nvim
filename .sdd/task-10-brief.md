## Task 10: Manual multi-instance router/client + failover verification

**Files:**
- Create: `~/projects/codex-ide.nvim/tests/manual/probe_multi_instance.lua`

**Interfaces:**
- Consumes: same as Task 9, run twice concurrently with different `cwd`s.

- [ ] **Step 1: Write the probe script**

```lua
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
```

- [ ] **Step 2: Launch two instances against different directories**

```bash
mkdir -p /tmp/codex-ide-test-project-a /tmp/codex-ide-test-project-b

cd /tmp/codex-ide-test-project-a
CODEX_IDE_REPO=~/projects/codex-ide.nvim CODEX_IDE_TEST_LABEL=A PROBE_OUT=/tmp/codex_ide_probe_multi_A.txt \
  nohup nvim --headless -c "luafile $HOME/projects/codex-ide.nvim/tests/manual/probe_multi_instance.lua" \
  > /tmp/probe_multi_A_stdout.txt 2>&1 &
echo "instance A pid $!"

sleep 2 # ensure A binds first, deterministically making it the router

cd /tmp/codex-ide-test-project-b
CODEX_IDE_REPO=~/projects/codex-ide.nvim CODEX_IDE_TEST_LABEL=B PROBE_OUT=/tmp/codex_ide_probe_multi_B.txt \
  nohup nvim --headless -c "luafile $HOME/projects/codex-ide.nvim/tests/manual/probe_multi_instance.lua" \
  > /tmp/probe_multi_B_stdout.txt 2>&1 &
echo "instance B pid $!"

sleep 3
cat /tmp/codex_ide_probe_multi_A.txt
echo "---"
cat /tmp/codex_ide_probe_multi_B.txt
```

Expected: A's status shows `role = "router"` on both socket paths, B's
status shows `role = "client"`.

- [ ] **Step 3: Verify workspaceRoot routing picks the right instance**

While both are running, connect a throwaway client and send an
`ide-context` request for each project root in turn, confirming the
response's `activeFile`/`openTabs` reflect that instance's buffers (not the
other one's):

```bash
nvim --headless -c "lua
package.path = package.path .. ';' .. vim.fn.expand('~/projects/codex-ide.nvim/lua/?.lua')
local socket = require('codex-ide.socket')
local sock_path = os.getenv('SOCK_PATH')
local target_root = os.getenv('TARGET_ROOT')
local received
local h = socket.connect(sock_path, function(m) received = m end)
vim.wait(500, function() return true end, 50)
socket.send(h, nil, { type='request', requestId='route-check', method='ide-context', params={ workspaceRoot = target_root } })
vim.wait(2000, function() return received ~= nil end, 50)
print(vim.inspect(received))
" -c "qa!" 2>&1
```

Run this once with `SOCK_PATH=<A's primary path from its status log>
TARGET_ROOT=/tmp/codex-ide-test-project-a`, and once with
`TARGET_ROOT=/tmp/codex-ide-test-project-b`. Confirm the two responses
report different `openTabs`/buffer state (or at minimum don't error), since
A and B were launched from different `cwd`s.

- [ ] **Step 4: Verify failover**

```bash
# find and kill instance A (the router), leaving its socket file orphaned
pkill -9 -f "CODEX_IDE_TEST_LABEL=A"
sleep 1

# instance B should still be running; send it a request — it should detect
# the dead router next time it tries to act as a client and self-promote.
# (Note: v1's role.acquire only re-checks on the *next* attempted
# listen/connect, so this may require calling require("codex-ide").stop()
# then .start() again inside B's process to observe the takeover in this
# manual test — if that's needed, note it as a real gap for a v1.1 task:
# automatic reconnect-on-disconnect rather than only on next start().)
```

- [ ] **Step 5: Kill both test instances and clean up**

```bash
pkill -9 -f "CODEX_IDE_TEST_LABEL"
rm -rf /tmp/codex-ide-test-project-a /tmp/codex-ide-test-project-b
rm -f /tmp/codex_ide_probe_multi_*.txt /tmp/probe_multi_*_stdout.txt
```

- [ ] **Step 6: Commit the probe script and record findings**

```bash
cd ~/projects/codex-ide.nvim
git add tests/manual/probe_multi_instance.lua
git commit -m "Add multi-instance manual verification probe"
```

If Step 4 revealed that failover only works on an explicit
`stop()`/`start()` rather than automatically, add a one-line note to
`README.md` under a new "Known limitations" section documenting it — do not
silently leave this undocumented.

---

