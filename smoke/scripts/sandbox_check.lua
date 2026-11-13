-- Runs inside the restricted Lua state. The host provides `input` (a string).
-- Returns two integers: the byte sum of `input` and how many forbidden
-- capabilities turned out to be reachable (must be zero).

local forbidden = {
  function() return io.open("/etc/hostname", "r") end,
  function() return io.popen("id") end,
  function() return os.getenv("HOME") end,
  function() return os.execute("true") end,
  function() return os.remove("/tmp/lente-probe") end,
  function() return require("io") end,
  function() return package.loadlib("libc.so.6", "system") end,
  function() return dofile("/etc/hostname") end,
  function() return loadfile("/etc/hostname") end,
  function() return load("return 1")() end,
  function() return debug.getregistry() end,
  function() return collectgarbage("count") end,
}

local reachable = 0
for i = 1, #forbidden do
  local ok, value = pcall(forbidden[i])
  if ok and value ~= nil then
    reachable = reachable + 1
  end
end

local sum = 0
for i = 1, #input do
  sum = sum + input:byte(i)
end

return sum, reachable
