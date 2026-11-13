-- LARC: a minimal archive format made up for this project. It shows a map
-- that jumps around the file and hands parts of it to another map.
--
--   offset  field        type    notes
--   0       magic        4 bytes "LARC"
--   4       version      u8      1
--   5       flags        u8      bit 0: the entries are encrypted
--   6       entry_count  u16le
--   8       entries      entry_count times:
--             name_length  u8
--             name         name_length bytes
--             kind         u8      0 raw data, 1 MFMT image
--             offset       u32le   position of the data, from the start
--             size         u32le
--   ..      data of the entries
--
-- Requires the "mfmt" map for the entries that hold an image.

local KIND = { [0] = "RAW", [1] = "MFMT" }
local FLAGS = { [0x01] = "ENCRYPTED" }
local FLAG_ENCRYPTED = 0x01
local KIND_MFMT = 1

lente.map("larc", { version = "1.0.0", description = "LARC sample archive" }, function(d)
  d:magic("LARC")
  local version = d:u8("version")
  d:check(version == 1, "unsupported LARC version " .. version)

  local flags = d:flags("flags", "u8", FLAGS)
  if flags & FLAG_ENCRYPTED ~= 0 then
    -- LENTE identifies protected content and stops. It never decrypts.
    d:protected("the archive declares its entries as encrypted")
  end

  d:u16le("entry_count")
  d:array("entries", d.entry_count, function(d)
    local name_length = d:u8("name_length")
    d:string("name", name_length)
    local kind = d:enum("kind", "u8", KIND)
    local offset = d:u32le("offset")
    local size = d:u32le("size")

    d:at(offset, function()
      if kind == KIND_MFMT then
        d:include("mfmt", "image", size)
      else
        d:bytes("data", size)
      end
    end)
  end)
end)
