-- tests/minimal_init.lua
local plenary_dir = vim.fn.expand("~/.local/share/nvim/lazy/plenary.nvim")
if vim.fn.isdirectory(plenary_dir) == 0 then
  error("plenary.nvim not found at " .. plenary_dir .. " -- required for tests")
end

vim.opt.runtimepath:append(plenary_dir)
vim.opt.runtimepath:append(vim.fn.getcwd())

vim.cmd("runtime plugin/plenary.vim")
