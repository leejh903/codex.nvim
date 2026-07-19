local terminal = require("codex.terminal")

local function make_fake_snacks(script)
  -- `script` is a list of fake terminal instances returned by successive
  -- Snacks.terminal.open() calls. Each entry should provide at least
  -- buf_valid/toggle/win_valid/show, matching the real Snacks Win/Terminal
  -- API surface (confirmed against snacks.nvim's win.lua this session).
  local opens = {}
  local fake = {
    terminal = {
      open = function(cmd, opts)
        table.insert(opens, { cmd = cmd, opts = opts })
        return table.remove(script, 1)
      end,
    },
  }
  return fake, opens
end

local function make_fake_term(overrides)
  -- .win/.buf must be real, valid ids: send_selection() reads vim.bo[term.buf]
  -- and focus()/toggle() call real nvim_win_* APIs on term.win, both of
  -- which error on a made-up number rather than silently no-oping.
  local real_buf = vim.api.nvim_create_buf(false, true)
  local term = {
    buf_valid = function() return true end,
    win_valid = function() return true end,
    toggle = function() end,
    show = function() end,
    win = vim.api.nvim_get_current_win(),
    buf = real_buf,
  }
  return vim.tbl_extend("force", term, overrides or {})
end

describe("codex.terminal", function()
  before_each(function()
    terminal.state.terminal = nil
    terminal.state.config = vim.deepcopy({
      cmd = "codex",
      split_side = "right",
      split_width_percentage = 0.30,
    })
  end)

  describe("setup", function()
    it("merges opts over defaults", function()
      terminal.setup({ split_width_percentage = 0.5 })
      assert.are.equal("codex", terminal.state.config.cmd)
      assert.are.equal("right", terminal.state.config.split_side)
      assert.are.equal(0.5, terminal.state.config.split_width_percentage)
    end)

    it("registers the :Codex, :CodexFocus, and :CodexSend user commands", function()
      terminal.setup({})
      assert.are.equal(2, vim.fn.exists(":Codex"))
      assert.are.equal(2, vim.fn.exists(":CodexFocus"))
      assert.are.equal(2, vim.fn.exists(":CodexSend"))
    end)
  end)

  describe("toggle", function()
    it("opens a new terminal with the configured cmd and right-side window opts", function()
      local toggled = false
      local fake_snacks, opens = make_fake_snacks({ make_fake_term({ toggle = function() toggled = true end }) })
      terminal.state.config = { cmd = "codex", split_side = "right", split_width_percentage = 0.3 }

      terminal.toggle(nil, { snacks = fake_snacks })

      assert.are.equal(1, #opens)
      assert.are.same({ "codex" }, opens[1].cmd)
      assert.are.equal("right", opens[1].opts.win.position)
      assert.are.equal(0.3, opens[1].opts.win.width)
      assert.is_false(toggled) -- first call opens, doesn't toggle an existing one
    end)

    it("toggles the existing terminal instead of opening a new one when it's still valid", function()
      local toggled = false
      local fake_snacks, opens = make_fake_snacks({ make_fake_term({ toggle = function() toggled = true end }) })

      terminal.toggle(nil, { snacks = fake_snacks })
      terminal.toggle(nil, { snacks = fake_snacks })

      assert.are.equal(1, #opens) -- only opened once
      assert.is_true(toggled) -- second call toggled the existing instance
    end)

    it("opens a fresh terminal when the previous instance's buffer is no longer valid", function()
      local fake_snacks, opens = make_fake_snacks({
        make_fake_term({ buf_valid = function() return false end }),
        make_fake_term({}),
      })

      terminal.toggle(nil, { snacks = fake_snacks })
      terminal.toggle(nil, { snacks = fake_snacks })

      assert.are.equal(2, #opens)
    end)

    it("notifies an error instead of erroring when snacks.terminal is unavailable", function()
      local notified = nil
      local orig_notify = vim.notify
      vim.notify = function(msg, level)
        notified = { msg = msg, level = level }
      end

      terminal.toggle(nil, { snacks = {} }) -- no .terminal field

      vim.notify = orig_notify
      assert.is_not_nil(notified)
      assert.are.equal(vim.log.levels.ERROR, notified.level)
    end)
  end)

  describe("focus", function()
    it("opens a terminal and focuses its window when none exists yet", function()
      local fake_snacks, opens = make_fake_snacks({ make_fake_term({}) })

      terminal.focus(nil, { snacks = fake_snacks })

      assert.are.equal(1, #opens)
      assert.are.equal(1000, vim.api.nvim_get_current_win() == 1000 and 1000 or vim.api.nvim_get_current_win())
    end)

    it("does not close an already-open, already-visible terminal (unlike toggle)", function()
      local shown = false
      local fake_snacks = make_fake_snacks({ make_fake_term({ show = function() shown = true end }) })

      terminal.focus(nil, { snacks = fake_snacks })
      terminal.focus(nil, { snacks = fake_snacks }) -- second call must not hide it

      assert.is_false(shown) -- win_valid() was true both times, so show() (re-open) was never needed
    end)

    it("re-shows the terminal when its window was closed but the buffer/job is still alive", function()
      local shown = false
      -- Pre-populate state.terminal directly (simulating "already opened in
      -- an earlier call") so ensure_open takes its buf_valid-but-not-
      -- win_valid branch, rather than the fresh-open branch a first-ever
      -- focus() call would take.
      terminal.state.terminal = make_fake_term({
        win_valid = function() return false end,
        show = function() shown = true end,
      })

      terminal.focus(nil, {})

      assert.is_true(shown)
    end)
  end)

  describe("send_selection", function()
    local bufnr

    before_each(function()
      -- Under the real test-time cwd (not an arbitrary /tmp path), so
      -- relative_to_cwd() actually exercises the "path is inside cwd ->
      -- made relative" branch rather than its "left unchanged" fallback.
      local cwd = (vim.uv or vim.loop).cwd()
      bufnr = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(bufnr, cwd .. "/codex-terminal-send-test.lua")
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "line one", "line two", "line three" })
      vim.api.nvim_set_current_buf(bufnr)
    end)

    after_each(function()
      if vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_delete(bufnr, { force = true })
      end
    end)

    it("sends an @file:line mention for a single-line selection", function()
      vim.api.nvim_buf_set_mark(bufnr, "<", 2, 0, {})
      vim.api.nvim_buf_set_mark(bufnr, ">", 2, 3, {})

      local sent = nil
      local fake_chansend = function(chan, data) sent = data end
      local orig_chansend = vim.fn.chansend
      vim.fn.chansend = fake_chansend

      local fake_snacks = make_fake_snacks({ make_fake_term({}) })
      terminal.send_selection(nil, { snacks = fake_snacks })

      vim.fn.chansend = orig_chansend
      assert.are.equal("@codex-terminal-send-test.lua:2 ", sent)
    end)

    it("sends an @file:start-end mention for a multi-line selection", function()
      vim.api.nvim_buf_set_mark(bufnr, "<", 1, 0, {})
      vim.api.nvim_buf_set_mark(bufnr, ">", 3, 4, {})

      local sent = nil
      local orig_chansend = vim.fn.chansend
      vim.fn.chansend = function(chan, data) sent = data end

      local fake_snacks = make_fake_snacks({ make_fake_term({}) })
      terminal.send_selection(nil, { snacks = fake_snacks })

      vim.fn.chansend = orig_chansend
      assert.are.equal("@codex-terminal-send-test.lua:1-3 ", sent)
    end)

    it("warns instead of sending when there is no visual selection", function()
      local notified = nil
      local orig_notify = vim.notify
      vim.notify = function(msg, level) notified = { msg = msg, level = level } end

      local sent = false
      local orig_chansend = vim.fn.chansend
      vim.fn.chansend = function() sent = true end

      terminal.send_selection(nil, { snacks = make_fake_snacks({}) })

      vim.notify = orig_notify
      vim.fn.chansend = orig_chansend
      assert.is_not_nil(notified)
      assert.is_false(sent)
    end)
  end)

  describe("auto_enable_ide", function()
    -- A synchronous, manually-driven fake for vim.defer_fn: queues callbacks
    -- instead of waiting on a real timer, so tests control exactly how many
    -- poll ticks (or follow-up sends) happen and can change buffer content
    -- between them.
    local function make_fake_scheduler()
      local queue = {}
      local defer_fn = function(cb) table.insert(queue, cb) end
      local function tick()
        local cb = table.remove(queue, 1)
        if cb then
          cb()
        end
      end
      return defer_fn, tick
    end

    it("launches with just the plain command regardless of auto_enable_ide", function()
      local fake_snacks, opens = make_fake_snacks({ make_fake_term({}) })
      terminal.state.config.auto_enable_ide = true

      terminal.toggle(nil, { snacks = fake_snacks, defer_fn = function() end })

      assert.are.equal(1, #opens)
      assert.are.same({ "codex" }, opens[1].cmd)
    end)

    it("sends /ide once the TUI's ready banner appears, as two separate chansend calls", function()
      local defer_fn, tick = make_fake_scheduler()
      local sent = {}
      local fake_chansend = function(chan, data) table.insert(sent, data) end

      local fake_term_buf = vim.api.nvim_create_buf(false, true)
      local fake_snacks, opens = make_fake_snacks({
        make_fake_term({ buf = fake_term_buf }),
      })

      terminal.state.config.auto_enable_ide = true
      terminal.toggle(nil, { snacks = fake_snacks, defer_fn = defer_fn, chansend = fake_chansend })
      assert.are.equal(1, #opens)

      -- First poll tick: banner hasn't rendered yet, nothing sent.
      tick()
      assert.are.equal(0, #sent)

      -- Banner appears; next tick should detect it and send "/ide" alone.
      vim.api.nvim_buf_set_lines(fake_term_buf, 0, -1, false, { "some boot output", "model:     gpt-5.6-sol" })
      tick()
      assert.are.same({ "/ide" }, sent)

      -- The deferred follow-up tick sends "\r" as its own separate call --
      -- never combined into one "/ide\r" chansend (that's the bug this
      -- split fixes: a combined call gets treated as a paste by the real
      -- TUI, so the trailing \r never submits).
      tick()
      assert.are.same({ "/ide", "\r" }, sent)
    end)

    it("does not send /ide when auto_enable_ide is disabled", function()
      local defer_fn, _ = make_fake_scheduler()
      local sent = {}
      local fake_snacks, _ = make_fake_snacks({ make_fake_term({}) })

      terminal.state.config.auto_enable_ide = false
      terminal.toggle(nil, {
        snacks = fake_snacks,
        defer_fn = defer_fn,
        chansend = function(_, data) table.insert(sent, data) end,
      })

      assert.are.equal(0, #sent) -- never even scheduled a poll
    end)

    it("gives up silently after the banner never appears", function()
      local defer_fn, tick = make_fake_scheduler()
      local sent = {}
      local fake_term_buf = vim.api.nvim_create_buf(false, true) -- stays empty the whole test
      local fake_snacks, _ = make_fake_snacks({ make_fake_term({ buf = fake_term_buf }) })

      terminal.state.config.auto_enable_ide = true
      terminal.toggle(nil, {
        snacks = fake_snacks,
        defer_fn = defer_fn,
        chansend = function(_, data) table.insert(sent, data) end,
      })

      -- Exhaust every scheduled poll; buffer never gets a ready marker.
      for _ = 1, 40 do
        tick()
      end

      assert.are.equal(0, #sent)
    end)

    it("does not re-send /ide on later poll ticks after already sending it once", function()
      local defer_fn, tick = make_fake_scheduler()
      local sent = {}
      local fake_term_buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(fake_term_buf, 0, -1, false, { "model:     gpt-5.6-sol" }) -- ready immediately
      local fake_snacks, _ = make_fake_snacks({ make_fake_term({ buf = fake_term_buf }) })

      terminal.state.config.auto_enable_ide = true
      terminal.toggle(nil, {
        snacks = fake_snacks,
        defer_fn = defer_fn,
        chansend = function(_, data) table.insert(sent, data) end,
      })

      tick() -- sends "/ide", schedules the "\r" follow-up
      tick() -- sends the "\r" follow-up
      tick() -- nothing left queued -- the poll loop stops scheduling once sent

      assert.are.same({ "/ide", "\r" }, sent)
    end)
  end)
end)
