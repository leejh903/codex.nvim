-- tests/role_spec.lua
local role = require("codex-ide.role")

local function make_fake_socket(script)
  -- `script` is a list describing what listen/connect should do, consumed in order.
  local calls = { listen = {}, connect = {} }
  local fake = {}

  function fake.listen(path, on_message, on_connect, on_disconnect)
    table.insert(calls.listen, path)
    local step = table.remove(script, 1)
    if step.action == "listen_ok" then
      return { kind = "server", path = path }, nil
    else
      return nil, step.err
    end
  end

  function fake.connect(path, on_message, on_connect, on_disconnect)
    table.insert(calls.connect, path)
    local step = table.remove(script, 1)
    local handle = { kind = "client", path = path }
    -- Real socket.connect always resolves asynchronously (vim.schedule) --
    -- mirror that here so these tests actually exercise role.lua's async
    -- handling instead of masking a timing bug behind a synchronous fake.
    vim.schedule(function()
      if step.action == "connect_ok" then
        if on_connect then
          on_connect()
        end
      else
        if on_disconnect then
          on_disconnect()
        end
      end
    end)
    return handle, nil
  end

  return fake, calls
end

describe("codex-ide.role", function()
  it("becomes the router when bind succeeds", function()
    local script = { { action = "listen_ok" } }
    local fake_socket, calls = make_fake_socket(script)

    local result_role, result_handle
    role.acquire("/tmp/fake.sock", {}, { socket = fake_socket }, function(r, h)
      result_role, result_handle = r, h
    end)

    -- The router branch settles synchronously (bind/listen are sync).
    assert.are.equal("router", result_role)
    assert.are.equal("server", result_handle.kind)
    assert.are.same({ "/tmp/fake.sock" }, calls.listen)
  end)

  it("becomes a client when bind fails with EADDRINUSE and connect succeeds", function()
    local script = {
      { action = "listen_fail", err = "EADDRINUSE: address already in use" },
      { action = "connect_ok" },
    }
    local fake_socket, calls = make_fake_socket(script)

    local result_role, result_handle
    role.acquire("/tmp/fake.sock", {}, { socket = fake_socket }, function(r, h)
      result_role, result_handle = r, h
    end)

    vim.wait(1000, function()
      return result_role ~= nil
    end, 20)

    assert.are.equal("client", result_role)
    assert.are.equal("client", result_handle.kind)
    assert.are.equal(1, #calls.listen)
    assert.are.equal(1, #calls.connect)
  end)

  it("deletes a stale socket file and takes over as router when connect fails", function()
    local script = {
      { action = "listen_fail", err = "EADDRINUSE: address already in use" },
      { action = "connect_fail" }, -- stale file, nothing listening
      { action = "listen_ok" }, -- retry after deleting the stale file
    }
    local fake_socket, calls = make_fake_socket(script)

    local deleted_paths = {}
    local deps = {
      socket = fake_socket,
      delete_file = function(path)
        table.insert(deleted_paths, path)
      end,
    }

    local result_role, result_handle
    role.acquire("/tmp/fake.sock", {}, deps, function(r, h)
      result_role, result_handle = r, h
    end)

    vim.wait(1000, function()
      return result_role ~= nil
    end, 20)

    assert.are.equal("router", result_role)
    assert.are.equal("server", result_handle.kind)
    assert.are.same({ "/tmp/fake.sock" }, deleted_paths)
    assert.are.equal(2, #calls.listen)
    assert.are.equal(1, #calls.connect)
  end)
end)
