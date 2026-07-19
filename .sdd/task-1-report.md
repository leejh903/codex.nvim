# Task 1 Report: Repo scaffold + frame.lua

## Summary

Successfully implemented Task 1: Repo scaffold and length-prefixed JSON framing module for the codex-ide.nvim plugin.

## What was implemented

1. **Repository structure**: Created `lua/codex-ide/` and `tests/` directories in the existing git repository
2. **.gitignore**: Added with `.DS_Store` entry
3. **README.md**: Stub documentation describing the plugin purpose and status
4. **tests/minimal_init.lua**: Neovim test runtime bootstrapper that sets up plenary.nvim and the plugin's lua directory on the runtimepath
5. **tests/frame_spec.lua**: Complete test suite with 7 tests covering encode/decode functionality
6. **lua/codex-ide/frame.lua**: Length-prefixed JSON framing module implementing:
   - `M.encode(message: table) -> string`: Encodes a Lua table to a framed message (4-byte little-endian length + JSON payload)
   - `M.feed(buffer: string, chunk: string) -> (messages: table[], remaining_buffer: string)`: Incremental decoder for streaming socket data

## TDD Evidence

### RED Phase
Initial test run showed expected failure:

```
Error in command line:
E5108: Lua: ...tests/frame_spec.lua:2: module 'codex-ide.frame' not found:
  no field package.preload['codex-ide.frame']
  no file './codex-ide/frame.lua'
  ...
```

This was expected—the module didn't exist yet.

### GREEN Phase
After implementing frame.lua, all tests pass:

```
========================================
Testing: tests/frame_spec.lua
[32mSuccess[0m	||	codex-ide.frame encode prefixes the JSON payload with a 4-byte little-endian length
[32mSuccess[0m	||	codex-ide.frame feed decodes a single complete frame delivered in one chunk
[32mSuccess[0m	||	codex-ide.frame feed decodes two frames delivered in one chunk
[32mSuccess[0m	||	codex-ide.frame feed buffers a frame split across two chunks
[32mSuccess[0m	||	codex-ide.frame feed leaves a trailing partial frame in the returned buffer
[32mSuccess[0m	||	codex-ide.frame feed raises on a zero-length frame
[32mSuccess[0m	||	codex-ide.frame feed skips an unparseable frame instead of crashing

Success: 7
Failed : 0
Errors : 0
========================================
```

## Files Changed

- Created: `/Users/ivo/projects/codex-ide.nvim/.gitignore`
- Created: `/Users/ivo/projects/codex-ide.nvim/README.md`
- Created: `/Users/ivo/projects/codex-ide.nvim/tests/minimal_init.lua`
- Created: `/Users/ivo/projects/codex-ide.nvim/tests/frame_spec.lua`
- Created: `/Users/ivo/projects/codex-ide.nvim/lua/codex-ide/frame.lua`

## Implementation Notes

The frame.lua module implements a clean framing protocol for socket communication:

1. **Encoding**: Takes any Lua table, JSON-encodes it, prepends a 4-byte little-endian length field, and returns the complete frame.

2. **Decoding**: Implements an incremental decoder that:
   - Buffers partial frames across multiple `feed()` calls
   - Processes complete frames as they arrive
   - Handles malformed JSON gracefully (skips bad frames, continues with next frame)
   - Enforces max frame size (256 MiB) and zero-length frame rejection

The implementation uses manual uint32 little-endian encoding/decoding with `string.char` and `string.byte` rather than `string.pack`/`string.unpack` because Lua 5.1 (LuaJIT) doesn't have those functions in this environment.

## Self-Review

✓ All 7 tests passing (no stray warnings or noise)
✓ Implementation matches brief exactly
✓ Code is clean and follows Lua conventions
✓ Module is pure and has no external dependencies beyond vim.json
✓ Error handling is appropriate (raise on protocol violations, skip on unparseable JSON)
✓ Incremental buffering works correctly for streaming scenarios
✓ Interface is minimal and focused

## Issues or Concerns

None. The implementation is straightforward and complete. All tests pass with clean output.

## Commit

```
[master (root-commit) 3832a3c] Add frame.lua: length-prefixed JSON framing
 5 files changed, 181 insertions(+)
 create mode 100644 .gitignore
 create mode 100644 README.md
 create mode 100644 lua/codex-ide/frame.lua
 create mode 100644 tests/frame_spec.lua
 create mode 100644 tests/minimal_init.lua
```
