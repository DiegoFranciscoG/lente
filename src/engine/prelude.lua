-- Builds the map API on top of the primitives the host passes in.
--
-- This chunk runs once per engine with the complete Lua environment. Maps run
-- later inside the restricted environment returned at the end, which has no
-- way to load code, reach the host or observe anything that changes between
-- two runs (clock, random numbers, table addresses, hash iteration order).

local core = ...
local types = core.types

local type, tostring, error, select, pairs, setmetatable = type, tostring, error, select, pairs, setmetatable
local string_byte, string_find, string_format = string.byte, string.find, string.format
local table_concat, math_tointeger = table.concat, math.tointeger

local registry = {} -- map name -> { parse = fn }
local scopes = {} -- stack of tables holding the values read so far
local Decoder = {}

local function is_primitive(value)
  local kind = type(value)
  return kind == "string" or kind == "number" or kind == "boolean" or kind == "nil"
end

-- tostring() without addresses: "table: 0x55d0..." would differ on every run.
local function safe_tostring(value)
  if is_primitive(value) then
    return tostring(value)
  end
  return type(value)
end

local function safe_format(template, ...)
  if type(template) ~= "string" then
    error("string.format needs a string template", 2)
  end
  if string_find(template, "%p", 1, true) then
    error("string.format does not accept %p here", 2)
  end
  for i = 1, select("#", ...) do
    if not is_primitive((select(i, ...))) then
      error("string.format only accepts strings, numbers, booleans and nil here", 2)
    end
  end
  return string_format(template, ...)
end

local function remember(name, value)
  scopes[#scopes][name] = value
  return value
end

local function type_code(type_name, level)
  local code = types[type_name]
  if code == nil then
    error("unknown type '" .. safe_tostring(type_name) .. "'", level + 1)
  end
  return code
end

local function to_count(value, what, level)
  local count = math_tointeger(value)
  if count == nil or count < 0 then
    error(what .. " must be a non-negative integer", level + 1)
  end
  return count
end

-- Runs `body` with a fresh scope and returns the values it read.
local function scoped(self, body, ...)
  local values = {}
  scopes[#scopes + 1] = values
  body(self, ...)
  scopes[#scopes] = nil
  return values
end

---------------------------------------------------------------------------
-- Fields
---------------------------------------------------------------------------

-- One method per primitive type: d:u8(name), d:u16le(name), d:f64be(name)...
for type_name, code in pairs(types) do
  Decoder[type_name] = function(_, name)
    return remember(name, core.int(name, code))
  end
end

function Decoder:magic(a, b)
  local name, expected = "magic", a
  if b ~= nil then
    name, expected = a, b
  end
  core.magic(name, expected)
  return remember(name, expected)
end

function Decoder:bytes(name, length)
  core.bytes(name, to_count(length, "a byte count", 2))
end

function Decoder:string(name, length)
  return remember(name, core.str(name, to_count(length, "a string length", 2)))
end

function Decoder:cstring(name, max_length)
  if max_length ~= nil then
    max_length = to_count(max_length, "a maximum length", 2)
  end
  return remember(name, core.cstr(name, max_length))
end

function Decoder:enum(name, type_name, labels)
  local value = core.int(name, type_code(type_name, 2))
  local label = labels[value]
  if label ~= nil then
    core.label(safe_tostring(label))
  end
  remember(name, value)
  return value, label
end

function Decoder:flags(name, type_name, bits)
  local value = core.int(name, type_code(type_name, 2))
  local names, count, mask = {}, 0, 1
  -- Bits are visited in ascending order so the label never depends on the
  -- iteration order of the `bits` table.
  for _ = 1, 64 do
    if value & mask ~= 0 and bits[mask] ~= nil then
      count = count + 1
      names[count] = safe_tostring(bits[mask])
    end
    mask = mask << 1
  end
  if count > 0 then
    core.label(table_concat(names, " "))
  end
  return remember(name, value)
end

-- Attaches a human-readable label to the field that was read last.
function Decoder:label(text)
  core.label(safe_tostring(text))
end

-- Marks a byte range as machine code so the disassembler can find it.
function Decoder:code(name, length, arch, address)
  core.code(name, to_count(length, "a code length", 2), arch, address)
end

---------------------------------------------------------------------------
-- Structure
---------------------------------------------------------------------------

function Decoder:struct(name, body)
  core.open_struct(name)
  local values = scoped(self, body)
  core.close()
  return remember(name, values)
end

function Decoder:array(name, count, element)
  count = to_count(count, "an array count", 2)
  if type(element) == "string" then
    -- Primitive elements become one lazy node, however large the array is.
    core.array(name, count, type_code(element, 2))
    return nil
  end
  if type(element) ~= "function" then
    error("an array element is a type name or a function", 2)
  end
  core.open_array(name)
  local items = {}
  for index = 1, count do
    core.open_element(index - 1)
    items[index] = scoped(self, element, index)
    core.close()
  end
  core.close()
  return remember(name, items)
end

function Decoder:when(condition, body)
  if condition then
    return body(self)
  end
end

-- Parses part of the file with another map. With a length, the other map
-- only sees that many bytes and its offsets start again at zero.
function Decoder:include(map_name, name, length)
  local map = registry[map_name]
  if map == nil then
    error("unknown map '" .. safe_tostring(map_name) .. "'", 2)
  end
  if name == nil then
    name = map_name
  end
  if length ~= nil then
    length = to_count(length, "an include length", 2)
  end
  core.open_include(name, map_name, length)
  local values = scoped(self, map.parse)
  core.close()
  return remember(name, values)
end

---------------------------------------------------------------------------
-- Position
---------------------------------------------------------------------------

function Decoder:tell()
  return core.tell()
end

function Decoder:size()
  return core.size()
end

function Decoder:remaining()
  return core.size() - core.tell()
end

function Decoder:seek(offset)
  core.seek(offset)
end

function Decoder:skip(count)
  core.seek(core.tell() + to_count(count, "a skip count", 2))
end

-- Runs `body` at another position and comes back.
function Decoder:at(offset, body)
  local saved = core.tell()
  core.seek(offset)
  local result = body(self)
  core.seek(saved)
  return result
end

-- Reads a value without creating a field. Without an offset, at the cursor.
function Decoder:peek(type_name, offset)
  return core.peek(type_code(type_name, 2), offset)
end

---------------------------------------------------------------------------
-- Values and failures
---------------------------------------------------------------------------

-- Explicit lookup, for fields whose name collides with a method.
function Decoder:get(name)
  for index = #scopes, 1, -1 do
    local value = scopes[index][name]
    if value ~= nil then
      return value
    end
  end
  return nil
end

function Decoder:fail(message)
  core.fail(safe_tostring(message))
end

function Decoder:check(condition, message)
  if not condition then
    core.fail(safe_tostring(message or "check failed"))
  end
  return condition
end

-- Declares the target as encrypted or protected: the analysis stops here.
function Decoder:protected(reason)
  core.protected(safe_tostring(reason or "the map declared the target as protected"))
end

local decoder = setmetatable({}, {
  __index = function(_, key)
    local method = Decoder[key]
    if method ~= nil then
      return method
    end
    return Decoder.get(nil, key)
  end,
  __newindex = function()
    error("the decoder is read-only", 2)
  end,
  __metatable = false,
})

---------------------------------------------------------------------------
-- The `lente` table and the restricted environment
---------------------------------------------------------------------------

local function is_map_name(name)
  if type(name) ~= "string" or #name == 0 or #name > 32 then
    return false
  end
  for index = 1, #name do
    local byte = string_byte(name, index)
    local lower = byte >= 97 and byte <= 122
    local digit = byte >= 48 and byte <= 57
    if not (lower or byte == 95 or (digit and index > 1)) then
      return false
    end
  end
  return true
end

local lente = { version = core.version }

function lente.map(name, a, b)
  local meta, parse = {}, a
  if b ~= nil then
    meta, parse = a, b
  end
  if not is_map_name(name) then
    error("a map name uses lowercase letters, digits and '_' (at most 32)", 2)
  end
  if type(meta) ~= "table" then
    error("the map metadata must be a table", 2)
  end
  if type(parse) ~= "function" then
    error("lente.map needs the function that describes the format", 2)
  end
  if registry[name] ~= nil then
    error("map '" .. name .. "' is already defined", 2)
  end
  core.register(name, safe_tostring(meta.version or "0"), safe_tostring(meta.description or ""))
  registry[name] = { parse = parse }
end

-- Strings have a metatable whose __index is the `string` library itself, so
-- pruning a copy would not be enough: ("x"):rep(n) would still reach it.
-- Pattern functions and rep run inside C, where the instruction budget cannot
-- interrupt them.
local string_allowed = { byte = true, char = true, len = true, lower = true, upper = true, sub = true }
for key in pairs(string) do
  if not string_allowed[key] then
    string[key] = nil
  end
end
string.format = safe_format

local environment = {
  lente = lente,
  assert = assert,
  error = error,
  ipairs = ipairs,
  select = select,
  tonumber = tonumber,
  tostring = safe_tostring,
  type = type,
  string = string,
  table = { concat = table.concat, insert = table.insert, remove = table.remove, unpack = table.unpack },
  math = {
    abs = math.abs,
    ceil = math.ceil,
    floor = math.floor,
    max = math.max,
    min = math.min,
    tointeger = math.tointeger,
    type = math.type,
    ult = math.ult,
    huge = math.huge,
    maxinteger = math.maxinteger,
    mininteger = math.mininteger,
  },
}

local function run(map_name)
  local map = registry[map_name]
  if map == nil then
    error("unknown map '" .. safe_tostring(map_name) .. "'", 0)
  end
  scopes = { {} }
  map.parse(decoder)
end

return environment, run
