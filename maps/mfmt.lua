-- MFMT: a minimal raster image format made up for this project. It exists
-- to show the map API on something small enough to read in one sitting.
--
--   offset  field     type    notes
--   0       magic     4 bytes "MFMT"
--   4       version   u16le   1 or 2
--   6       width     u32le
--   10      height    u32le
--   14      channels  u8      only when version >= 2; version 1 has 1 channel
--   ..      pixels    u8[]    width * height * channels bytes

local MAX_SIDE = 65535

lente.map("mfmt", { version = "1.0.0", description = "MFMT sample image" }, function(d)
  d:magic("MFMT")
  local version = d:u16le("version")
  d:check(version == 1 or version == 2, "unsupported MFMT version " .. version)

  d:u32le("width")
  d:u32le("height")
  -- Without this the product below could wrap around and look small.
  d:check(d.width <= MAX_SIDE and d.height <= MAX_SIDE, "an MFMT image is at most 65535 pixels per side")

  local channels = 1
  d:when(version >= 2, function()
    channels = d:u8("channels")
    d:check(channels >= 1 and channels <= 4, "channels must be between 1 and 4")
  end)

  d:array("pixels", d.width * d.height * channels, "u8")
end)
