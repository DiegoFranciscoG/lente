-- A map that never finishes. The host must abort it through the instruction
-- budget instead of hanging.
local n = 0
while true do
  n = n + 1
end
