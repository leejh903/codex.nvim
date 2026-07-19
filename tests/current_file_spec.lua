local current_file = require("codex.current_file")

-- A real, normal file buffer has buftype == "" (unlike a scratch buffer
-- created with scratch=true, which Neovim auto-sets to "nofile" -- verified
-- empirically this session). Use scratch=false so these test buffers
-- actually match what `:e file.lua` produces.
local function make_real_file_buf(name)
  local bufnr = vim.api.nvim_create_buf(false, false)
  vim.api.nvim_buf_set_name(bufnr, name)
  return bufnr
end

-- vim.fn.resolve so this matches macOS's /tmp -> /private/tmp symlink the
-- same way the plugin's own nvim_buf_get_name does.
local tmp = vim.fn.resolve("/tmp")

describe("codex.current_file", function()
  before_each(function()
    current_file.state.current_file = nil
  end)

  it("has no current file before setup or any buffer entry", function()
    assert.is_nil(current_file.get())
  end)

  it("captures the buffer already active at setup() time", function()
    local path = tmp .. "/codex-current-file-setup-test.lua"
    local bufnr = make_real_file_buf(path)
    vim.api.nvim_set_current_buf(bufnr)

    current_file.setup()

    assert.are.equal(path, current_file.get())

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("updates when entering a new named, real buffer", function()
    current_file.setup()

    local path = tmp .. "/codex-current-file-enter-test.lua"
    local bufnr = make_real_file_buf(path)
    vim.api.nvim_set_current_buf(bufnr)

    assert.are.equal(path, current_file.get())

    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it("stays sticky on the last real file when entering an unnamed scratch buffer", function()
    current_file.setup()

    local path = tmp .. "/codex-current-file-sticky-test.lua"
    local real_buf = make_real_file_buf(path)
    vim.api.nvim_set_current_buf(real_buf)
    assert.are.equal(path, current_file.get())

    local scratch_buf = vim.api.nvim_create_buf(false, true) -- unnamed, buftype=nofile
    vim.api.nvim_set_current_buf(scratch_buf)

    assert.are.equal(path, current_file.get())

    vim.api.nvim_buf_delete(real_buf, { force = true })
    vim.api.nvim_buf_delete(scratch_buf, { force = true })
  end)

  it("stays sticky on the last real file when entering a terminal buffer", function()
    current_file.setup()

    local path = tmp .. "/codex-current-file-terminal-test.lua"
    local real_buf = make_real_file_buf(path)
    vim.api.nvim_set_current_buf(real_buf)
    assert.are.equal(path, current_file.get())

    -- buftype=="terminal" can only be set by actually opening a terminal
    -- (vim.bo[buf].buftype = "terminal" is rejected with E474 -- verified
    -- empirically this session), so use a real one rather than faking it.
    -- Real terminal buffers always get a non-empty auto-generated
    -- (term://...) name too, exercising the buftype check specifically,
    -- not an incidental empty-name check.
    vim.cmd("botright new")
    local term_win = vim.api.nvim_get_current_win()
    local term_buf = vim.api.nvim_get_current_buf()
    vim.fn.termopen({ "sleep", "60" })
    vim.api.nvim_set_current_buf(term_buf) -- termopen() may already be current; be explicit

    assert.are.equal(path, current_file.get())

    vim.fn.jobstop(vim.bo[term_buf].channel)
    vim.api.nvim_win_close(term_win, true)
    vim.api.nvim_buf_delete(real_buf, { force = true })
    vim.api.nvim_buf_delete(term_buf, { force = true })
  end)
end)
