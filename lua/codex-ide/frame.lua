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
