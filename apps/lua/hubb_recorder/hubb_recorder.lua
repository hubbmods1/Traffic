-- HUBB Recorder v0.1: drive roads once (side streets, parking lots, gas stations); mark parking spots and destinations.
-- Output text file (one record per line):  S segIndex x y z | P x y z dirX dirZ | D type name x y z
local STEP = 4                   -- metres between recorded points
local segs, cur = {}, nil        -- list of polylines
local spots, dests = {}, {}
local recording, last = false, nil
local destName, destType = 'Gas station 1', 1
local TYPES = { 'gas', 'parking', 'home', 'other' }
local msg = ''
local FILE = ac.getFolder(ac.FolderID.Documents) .. '/Assetto Corsa/hubb_graph.txt'

local function player() return ac.getCar(0) end

local function serialize()
  local t = { '# HUBB graph v1' }
  for si, s in ipairs(segs) do for _, p in ipairs(s) do t[#t + 1] = string.format('S %d %.2f %.2f %.2f', si, p.x, p.y, p.z) end end
  for _, p in ipairs(spots) do t[#t + 1] = string.format('P %.2f %.2f %.2f %.3f %.3f', p.pos.x, p.pos.y, p.pos.z, p.dir.x, p.dir.z) end
  for _, d in ipairs(dests) do t[#t + 1] = string.format('D %s %s %.2f %.2f %.2f', d.type, d.name:gsub(' ', '_'), d.pos.x, d.pos.y, d.pos.z) end
  return table.concat(t, '\n')
end

local function save()
  local data = serialize()
  local ok = io.save(FILE, data)
  if ok then msg = 'Saved: ' .. FILE else ac.setClipboardText(data); msg = 'Could not write file - copied to clipboard' end
end

function script.update(dt)
  if not recording then return end
  local c = player(); if not c then return end
  if not last or c.position:distance(last) >= STEP then
    cur[#cur + 1] = vec3(c.position.x, c.position.y, c.position.z)
    last = vec3(c.position.x, c.position.y, c.position.z)
  end
end

function script.draw3D()
  for _, s in ipairs(segs) do for i = 2, #s do render.debugLine(s[i - 1] + vec3(0, 0.3, 0), s[i] + vec3(0, 0.3, 0), rgbm(0, 1, 0, 1)) end end
  for _, p in ipairs(spots) do render.debugCross(p.pos + vec3(0, 0.3, 0), 1, rgbm(1, 1, 0, 1)) end
  for _, d in ipairs(dests) do render.debugSphere(d.pos + vec3(0, 1, 0), 1, rgbm(1, 0, 1, 1)) end
end

function script.windowMain(dt)
  local npts = 0; for _, s in ipairs(segs) do npts = npts + #s end
  ui.text(string.format('segments %d  points %d  spots %d  destinations %d', #segs, npts, #spots, #dests))
  if ui.button(recording and 'STOP recording segment' or 'START recording segment', vec2(-0.1, 32)) then
    recording = not recording
    if recording then cur = {}; segs[#segs + 1] = cur; last = nil end
  end
  if ui.button('Mark PARKING SPOT here (car heading)', vec2(-0.1, 26)) then
    local c = player(); if c then spots[#spots + 1] = { pos = vec3(c.position.x, c.position.y, c.position.z), dir = vec3(c.look.x, 0, c.look.z) } end
  end
  ui.separator()
  destName = ui.inputText('Name', destName)
  if ui.button('Type: ' .. TYPES[destType], vec2(150, 24)) then destType = destType % #TYPES + 1 end
  ui.sameLine()
  if ui.button('Mark DESTINATION', vec2(-0.1, 24)) then
    local c = player(); if c then dests[#dests + 1] = { name = destName, type = TYPES[destType], pos = vec3(c.position.x, c.position.y, c.position.z) } end
  end
  ui.separator()
  if ui.button('Undo last segment', vec2(150, 24)) and not recording then table.remove(segs) end
  ui.sameLine()
  if ui.button('SAVE', vec2(-0.1, 24)) then save() end
  ui.textWrapped(msg)
end
