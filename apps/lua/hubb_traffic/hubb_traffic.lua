-- HUBB Traffic v0.8 (lane graph + obstacle sensing + parking targets + driving styles): routes cars between destinations (A*) and drives them with pure pursuit.
-- Falls back to the fast_lane seed loop if no graph file exists.
local SEED = require('nodes_seed')
local RECORDED = ac.getFolder(ac.FolderID.Documents) .. '/Assetto Corsa/hubb_graph.txt'
local STEER_SIGN, MAX_STEER_RAD, WHEELBASE = -1, 0.55, 2.85
local V_MIN, LANE_OFFSET, MAX_CARS = 3.0, 1.8, 4
local STYLES = {
  calm  = { label = 'Casual calm city driver', vcap = 13, latg = 2.0, decel = 2.0, gas = 0.40, gasRamp = 0.8, brake = 0.20, steerRate = 3.5, pace = { 0.80, 1.00 }, gap = { 8, 12 }, margin = 5.0 },
  racer = { label = 'Street racer',            vcap = 26, latg = 5.0, decel = 4.5, gas = 1.00, gasRamp = 2.5, brake = 0.50, steerRate = 6.0, pace = { 1.00, 1.15 }, gap = { 3, 5 },  margin = 2.5 },
}
local styleSel = 'calm'     -- 'calm' | 'racer' | 'mixed'
local running, pendingPlace, status = false, false, ''

local function clamp(v, a, b) return math.max(a, math.min(b, v)) end
local function fin(x, d) if type(x) == 'number' and x == x and math.abs(x) < 1e6 then return x end return d end

-- ---------- graph ----------
-- Prefer the user's recorded graph so recorder output can extend or replace the bundled map.
-- Fall back to the bundled whole-map lane graph, then the small seed loop.
local AUTO = ac.getFolder(ac.FolderID.ScriptOrigin) .. '/graph_auto.txt'
local G = { pts = {}, adj = {}, dests = {}, spots = {}, spacing = 6, main = {}, cell = {} }
local CELL = 60
local function addEdge(a, b) G.adj[a][#G.adj[a] + 1] = b end
local function addBoth(a, b) addEdge(a, b); addEdge(b, a) end

local function indexGraph()
  G.cell = {}
  for i, p in ipairs(G.pts) do
    local k = math.floor(p.x / CELL) * 100000 + math.floor(p.z / CELL)
    local c = G.cell[k]; if not c then c = {}; G.cell[k] = c end; c[#c + 1] = i
  end
  local comp, best, bestN = {}, 0, 0           -- largest connected component: cars only spawn / route inside it
  for s = 1, #G.pts do
    if not comp[s] then
      local stack, n = { s }, 0; comp[s] = s
      while #stack > 0 do
        local u = table.remove(stack); n = n + 1
        for _, v in ipairs(G.adj[u]) do if not comp[v] then comp[v] = s; stack[#stack + 1] = v end end
      end
      if n > bestN then bestN, best = n, s end
    end
  end
  G.main, G.isMain = {}, {}
  for i = 1, #G.pts do if comp[i] == best then G.main[#G.main + 1] = i; G.isMain[i] = true end end
  local sum, cnt = 0, 0
  for i = 2, math.min(#G.pts, 3000) do local d = G.pts[i]:distance(G.pts[i - 1]); if d < 20 then sum = sum + d; cnt = cnt + 1 end end
  G.spacing = cnt > 0 and sum / cnt or 6
end

local function loadAuto(txt)
  for line in txt:gmatch('[^\r\n]+') do
    local c = line:sub(1, 1)
    if c == 'N' then
      local x, y, z = line:match('^N %d+ (%S+) (%S+) (%S+)')
      G.pts[#G.pts + 1] = vec3(tonumber(x), tonumber(y), tonumber(z)); G.adj[#G.pts] = {}
    elseif c == 'E' then
      local a, b = line:match('^E (%d+) (%d+)'); addBoth(tonumber(a) + 1, tonumber(b) + 1)
    elseif c == 'L' then
      local a, b = line:match('^L (%d+) (%d+)'); addEdge(tonumber(a) + 1, tonumber(b) + 1)       -- one-way lane arc
    elseif c == 'H' then
      if line:find('lanes 1') then G.lanes = true end
    elseif c == 'D' then
      local kind, name, n = line:match('^D (%S+) (%S+) (%d+)')
      G.dests[#G.dests + 1] = { type = kind, name = name, node = tonumber(n) + 1 }
    end
  end
end

local function loadRecorded(txt)
  local segs, order = {}, {}
  for line in txt:gmatch('[^\r\n]+') do
    local t = {}; for w in line:gmatch('%S+') do t[#t + 1] = w end
    if t[1] == 'S' then
      local si = tonumber(t[2]); if not segs[si] then segs[si] = {}; order[#order + 1] = si end
      G.pts[#G.pts + 1] = vec3(tonumber(t[3]), tonumber(t[4]), tonumber(t[5])); G.adj[#G.pts] = {}
      local list = segs[si]; list[#list + 1] = #G.pts
      if #list > 1 then addEdge(list[#list - 1], #G.pts) end
    elseif t[1] == 'D' then
      G.dests[#G.dests + 1] = { type = t[2], name = t[3], pos = vec3(tonumber(t[4]), tonumber(t[5]), tonumber(t[6])) }
    elseif t[1] == 'P' then
      G.spots[#G.spots + 1] = {
        type = 'parking', name = 'Spot' .. (#G.spots + 1),
        pos = vec3(tonumber(t[2]), tonumber(t[3]), tonumber(t[4])),
        dir = vec3(tonumber(t[5]), 0, tonumber(t[6]))
      }
    end
  end
  for _, si in ipairs(order) do
    local list = segs[si]
    local function near(e)
      local best, bd = nil, 14
      for _, sj in ipairs(order) do for k, n in ipairs(segs[sj]) do
        if not (sj == si and math.abs(k - (e == list[1] and 1 or #list)) < 12) then
          local d = G.pts[e]:distance(G.pts[n]); if d < bd then bd, best = d, n end
        end
      end end
      return best
    end
    local b1 = near(list[#list]); if b1 then addEdge(list[#list], b1) end
    local b2 = near(list[1]); if b2 then addEdge(b2, list[1]) end
  end
end

local function nearestGraphNode(pos, mainOnly)
  local cx, cz = math.floor(pos.x / CELL), math.floor(pos.z / CELL)
  local best, bd = nil, 1e12
  for r = 0, 6 do
    for dx = -r, r do for dz = -r, r do
      if math.max(math.abs(dx), math.abs(dz)) == r then
        local c = G.cell[(cx + dx) * 100000 + (cz + dz)]
        if c then for _, i in ipairs(c) do
          if not (mainOnly and G.isMain and not G.isMain[i]) then
            local d = G.pts[i]:distanceSquared(pos); if d < bd then bd, best = d, i end
          end
        end end
      end
    end end
    if best and bd < (r * CELL) ^ 2 then break end
  end
  if best then return best end
  best, bd = 1, 1e12
  for i, p in ipairs(G.pts) do local d = p:distanceSquared(pos); if d < bd then bd, best = d, i end end
  return best
end

local function buildGraph()
  G = { pts = {}, adj = {}, dests = {}, spots = {}, spacing = 6, main = {}, cell = {} }
  local src
  local txt = io.load(RECORDED)
  if txt and #txt > 100 then loadRecorded(txt); src = 'recorded hubb_graph.txt (one-way)'
  else
    txt = io.load(AUTO)
    if txt and #txt > 100 then loadAuto(txt); src = G.lanes and 'graph_auto.txt (lane graph)' or 'graph_auto.txt' end
  end
  if #G.pts == 0 then
    G.dests, G.spots = {}, {}
    for i, n in ipairs(SEED) do G.pts[i] = vec3(n[1], n[2], n[3]); G.adj[i] = {} end
    for i = 1, #SEED do addEdge(i, i % #SEED + 1) end
    src = 'fast_lane loop (no graph file found)'
  end
  indexGraph()
  for _, p in ipairs(G.spots) do
    local node = nearestGraphNode(p.pos, true)
    if node and G.isMain[node] then G.dests[#G.dests + 1] = { type = p.type, name = p.name, node = node, pos = p.pos, dir = p.dir } end
  end
  if G.lanes then LANE_OFFSET = 0 end        -- lane graph already sits in the right-hand lane
  for _, d in ipairs(G.dests) do if not d.node then d.node = nearestGraphNode(d.pos, true) end end
  local good = {}
  for _, d in ipairs(G.dests) do if G.isMain[d.node] then good[#good + 1] = d end end
  G.dests = good
  if #G.dests == 0 then for k = 1, 8 do local i = G.main[math.random(#G.main)]; G.dests[k] = { type = 'random', name = 'node' .. i, node = i } end end
  status = string.format('%s: %d nodes (%d drivable), %d destinations', src, #G.pts, #G.main, #G.dests)
end

-- binary-heap A*
local function astar(s, g)
  local heap, hn = {}, 0
  local function push(f, n)
    hn = hn + 1; heap[hn] = { f, n }; local i = hn
    while i > 1 do
      local p = math.floor(i / 2)
      if heap[p][1] <= heap[i][1] then break end
      heap[p], heap[i] = heap[i], heap[p]; i = p
    end
  end
  local function pop()
    local top = heap[1]; heap[1] = heap[hn]; heap[hn] = nil; hn = hn - 1
    local i = 1
    while true do
      local l, r, m = i * 2, i * 2 + 1, i
      if l <= hn and heap[l][1] < heap[m][1] then m = l end
      if r <= hn and heap[r][1] < heap[m][1] then m = r end
      if m == i then break end
      heap[m], heap[i] = heap[i], heap[m]; i = m
    end
    return top
  end
  local came, gs, closed, goal, expanded = {}, { [s] = 0 }, {}, G.pts[g], 0
  push(G.pts[s]:distance(goal), s)
  while hn > 0 do
    local cur = pop()[2]
    if cur == g then
      local path = { cur }
      while came[cur] do cur = came[cur]; table.insert(path, 1, cur) end
      return path
    end
    if not closed[cur] then
      closed[cur] = true; expanded = expanded + 1
      if expanded > 30000 then return nil end
      for _, nb in ipairs(G.adj[cur]) do
        if not closed[nb] then
          local ng = gs[cur] + G.pts[cur]:distance(G.pts[nb])
          if not gs[nb] or ng < gs[nb] then gs[nb] = ng; came[nb] = cur; push(ng + G.pts[nb]:distance(goal), nb) end
        end
      end
    end
  end
end

-- ---------- bots ----------
local bots = {}
local function applyStyle(b)
  b.style = styleSel == 'mixed' and (math.random() < 0.5 and 'calm' or 'racer') or styleSel
  local st = STYLES[b.style]
  b.pace = st.pace[1] + math.random() * (st.pace[2] - st.pace[1])
  b.gap = st.gap[1] + math.random() * (st.gap[2] - st.gap[1])
end
local function newBrain() local b = { path = nil, idx = 1, state = 'drive', wait = 0 }; applyStyle(b); return b end

-- obstacle sensing: raycasts against the track's solid geometry (fences, sheds, parked cars, poles...)
local UP, RAY_P, RAY_N = vec3(0, 0.55, 0), vec3(), vec3()
local function scan(c, v)
  local L = clamp(8 + v * 1.8, 8, 45)
  local fwd = vec3(c.look.x, 0, c.look.z):normalize()
  local side = vec3(c.side.x, 0, c.side.z):normalize()
  local base = c.position + fwd * 2.3 + UP
  local front, plus, minus = L, L, L
  local function cast(origin, a, role)
    local dir = fwd * math.cos(a) + side * math.sin(a)
    local d = physics.raycastTrack(origin, dir, L, RAY_P, RAY_N)
    if d and d > 0 and d < L and RAY_N.y < 0.6 then      -- ignore ground / gentle slopes
      if role == 0 then front = math.min(front, d) elseif role > 0 then plus = math.min(plus, d) else minus = math.min(minus, d) end
    end
  end
  cast(base, 0, 0); cast(base - side * 0.95, 0, 0); cast(base + side * 0.95, 0, 0)   -- swept width: these cause braking
  cast(base + side * 0.95, 0.4, 1); cast(base + side * 0.95, 0.8, 1)                 -- angled rays: these cause steering away
  cast(base - side * 0.95, -0.4, -1); cast(base - side * 0.95, -0.8, -1)
  return front, plus, minus, L
end


local function planRoute(b, fromNode)
  for _ = 1, 8 do
    local d = G.dests[math.random(#G.dests)]
    local gn = d.node
    if gn ~= fromNode then
      local nodes = astar(fromNode, gn)
      if nodes and #nodes > 3 then
        b.path = {}; for _, n in ipairs(nodes) do b.path[#b.path + 1] = G.pts[n] end
        local P, N = b.path, #b.path
        if d.pos and d.pos:distance(P[#P]) <= 16 then
          if d.dir and d.dir:length() > 0.01 then
            local approach = d.pos - d.dir:normalize() * 4
            if approach:distance(P[#P]) > 1 then P[#P + 1] = approach end
          end
          if d.pos:distance(P[#P]) > 1 then P[#P + 1] = d.pos end
          N = #P
        end
        b.curv, b.cum = {}, { 0 }
        for k = 1, N do
          local a, m, e = P[math.max(1, k - 2)], P[k], P[math.min(N, k + 2)]
          local l1, l2, l3 = a:distance(m), m:distance(e), a:distance(e)
          b.curv[k] = (l1 * l2 * l3 > 0.01) and math.abs((m - a):cross(e - m).y) / (l1 * l2 * l3) or 0
          if k > 1 then b.cum[k] = b.cum[k - 1] + P[k - 1]:distance(P[k]) end
        end
        b.idx, b.state, b.dest, b.lastNode = 1, 'drive', d.name, gn
        return true
      end
    end
  end
  return false
end

local function pth(b, i) return b.path[clamp(i, 1, #b.path)] end

local function driveCar(i, dt)
  local c, ctl = ac.getCar(i), ac.overrideCarControls(i)
  if not c or not ctl then return end
  local b = bots[i]; if not b then b = newBrain(); bots[i] = b end
  if b.skip and b.skip > 0 then b.skip = b.skip - dt; return end
  if not (fin(c.position.x, nil) and fin(c.position.z, nil) and fin(c.look.x, nil) and fin(c.speedKmh, nil)) then return end
  local v = c.speedKmh / 3.6
  local function respawn()
    local n = G.main[math.random(#G.main)]
    local d = G.pts[G.adj[n][1] or n] - G.pts[n]
    if d:length() > 0.01 then physics.setCarPosition(i, G.pts[n], d:normalize()) end
    b.path, b.skip = nil, 1.5
  end
  if not b.path then if not planRoute(b, nearestGraphNode(c.position, true)) then respawn(); return end end

  -- progress along path
  local best, bd = b.idx, 1e12
  for k = math.max(1, b.idx - 3), math.min(#b.path, b.idx + 30) do
    local d = b.path[k]:distanceSquared(c.position); if d < bd then bd, best = d, k end
  end
  b.idx = best
  b.dist = math.sqrt(bd)
  local last = b.path[#b.path]
  local toEnd = last:distance(c.position)

  -- arrival: stop, wait, choose a new destination
  if b.state == 'drive' and b.idx >= #b.path - 1 and toEnd < 8 then b.state, b.wait = 'wait', 4 + math.random() * 14 end
  if b.state == 'wait' then
    b.wait = b.wait - dt
    ctl.combineAxis = false; ctl.gas = 0; ctl.brake = v > 0.5 and 0.6 or 0.2; ctl.handbrake = v < 1 and 1 or 0; ctl.steer = 0
    if b.wait <= 0 then ctl.handbrake = 0; if not planRoute(b, nearestGraphNode(c.position, true)) then respawn() end end
    return
  end

  -- pure pursuit
  local target
  if b.dist > 8 then target = pth(b, b.idx + 2)
  else
    local look, acc, k = clamp(4 + v * 0.5, 4, 25), 0, b.idx
    while acc < look and k < #b.path do acc = acc + pth(b, k):distance(pth(b, k + 1)); k = k + 1 end
    target = pth(b, k)
    local d = pth(b, k + 1) - pth(b, k)
    if LANE_OFFSET ~= 0 and d:length() > 0.01 then local dn = d:normalize(); target = target + vec3(-dn.z, 0, dn.x) * LANE_OFFSET end
  end
  local rel = target - c.position
  local ld = math.max(rel:length(), 1)
  local alpha = math.atan2(rel:dot(c.side), rel:dot(c.look))
  local delta = math.atan(2 * WHEELBASE * math.sin(alpha) / ld)
  local steerT = clamp(STEER_SIGN * delta / MAX_STEER_RAD, -1, 1)
  local st = STYLES[b.style]
  local front, plus, minus, Lr = scan(c, v)
  local pp, pm = clamp(1 - plus / Lr, 0, 1) ^ 2, clamp(1 - minus / Lr, 0, 1) ^ 2
  steerT = clamp(steerT - STEER_SIGN * 0.6 * (pp - pm), -1, 1)       -- obstacle on one side -> steer toward the other
  b.steer = (b.steer or 0) + clamp(steerT - (b.steer or 0), -dt * st.steerRate, dt * st.steerRate)

  -- speed: curvature, braking for the end of the route, other cars, being off the line / facing away
  local vt, here = st.vcap, b.cum[b.idx]
  for k = b.idx, math.min(#b.path, b.idx + math.floor((v * v / (2 * st.decel) + 40) / G.spacing) + 2) do
    local vk = clamp(math.sqrt(st.latg / math.max(b.curv[k], 1e-3)), V_MIN, st.vcap)
    vt = math.min(vt, math.sqrt(vk * vk + 2 * st.decel * math.max(b.cum[k] - here, 0)))
  end
  vt = vt * b.pace
  vt = math.min(vt, math.sqrt(2 * st.decel * math.max(front - st.margin, 0)))        -- stop before anything solid in our way
  b.blocked = front < st.margin + 2
  vt = math.min(vt, math.sqrt(2 * 3.0 * math.max(toEnd - 3, 0)) + 0.5)       -- slow to a stop at the destination
  if b.dist > 20 or math.abs(alpha) > 1.8 then vt = math.min(vt, 3) end
  for j = 0, ac.getSim().carsCount - 1 do
    if j ~= i then
      local o = ac.getCar(j)
      if o then
        local d = o.position - c.position
        local f, s = d:dot(c.look), d:dot(c.side)
        if f > 0 and f < 8 + v * 1.5 and math.abs(s) < 2.4 then
          local room = f - b.gap
          vt = math.min(vt, room <= 0 and 0 or o.speedKmh / 3.6 + room * 0.5)
        end
      end
    end
  end

  -- rescue: far from the graph for too long, or stuck while it should be moving -> put the car back on the road
  if b.dist > 30 then b.offT = (b.offT or 0) + dt else b.offT = 0 end
  if v < 0.7 and (vt > 1.5 or b.blocked) then b.stuckT = (b.stuckT or 0) + dt else b.stuckT = 0 end
  if b.offT > 6 or b.stuckT > (b.blocked and 6 or 10) then
    local n = clamp(b.idx, 1, #b.path - 1)
    physics.setCarPosition(i, b.path[n], (b.path[n + 1] - b.path[n]):normalize())
    b.offT, b.stuckT, b.skip = 0, 0, 1.5
    b.rescues = (b.rescues or 0) + 1
    return
  end
  local err = vt - v
  local gasT = clamp(err * 0.25, 0, st.gas)
  b.gas = fin((b.gas or 0) + clamp(gasT - (b.gas or 0), -dt * 3, dt * st.gasRamp), 0)
  ctl.combineAxis = false
  ctl.steer = fin(b.steer, 0)
  ctl.gas = b.gas
  ctl.brake = fin(clamp(-err * st.brake, 0, 0.9), 0)
  ctl.handbrake = 0
end

function script.update(dt)
  if pendingPlace then
    pendingPlace = false
    for i = 1, ac.getSim().carsCount - 1 do
      local n = G.main[math.random(#G.main)]
      local d = G.pts[G.adj[n][1] or n] - G.pts[n]
      if d:length() > 0.01 then physics.setCarPosition(i, G.pts[n], d:normalize()) end
      bots[i] = newBrain(); bots[i].skip = 1.5
    end
    return
  end
  if not running then return end
  for i = 1, math.min(ac.getSim().carsCount - 1, MAX_CARS) do driveCar(i, dt) end
end

buildGraph()

function script.windowMain(dt)
  ui.text('AI cars available: ' .. math.max(0, ac.getSim().carsCount - 1))
  ui.textWrapped(status)
  if ui.button(running and 'STOP traffic' or 'START traffic', vec2(-0.1, 36)) then running = not running end
  if ui.button('Place AI cars on the graph', vec2(-0.1, 26)) then pendingPlace = true end
  if ui.button('Reload graph file', vec2(-0.1, 22)) then buildGraph() end
  ui.separator()
  local flipSteering, flipChanged = ui.checkbox('Flip steering sign (ticked = default)', STEER_SIGN < 0)
  if flipChanged then STEER_SIGN = flipSteering and -1 or 1 end
  MAX_STEER_RAD = ui.slider('Steer lock (rad)', MAX_STEER_RAD, 0.1, 0.8, '%.2f')
  LANE_OFFSET = ui.slider('Lane offset right (m)', LANE_OFFSET, -3, 3, '%.1f')
  MAX_CARS = math.floor(ui.slider('Controlled AI cars', MAX_CARS, 1, 8, '%.0f') + 0.5)
  ui.separator()
  ui.text('Driving style:')
  for _, key in ipairs({ 'calm', 'racer', 'mixed' }) do
    if ui.radioButton((key == 'mixed' and 'Mixed (random per car)' or STYLES[key].label), styleSel == key) then
      styleSel = key; for _, b in pairs(bots) do applyStyle(b) end
    end
  end
  local es = STYLES[styleSel == 'racer' and 'racer' or 'calm']
  es.vcap = ui.slider('Max speed (m/s)', es.vcap, 5, 40, '%.0f')
  es.latg = ui.slider('Cornering (m/s²)', es.latg, 1, 8, '%.1f')
  es.decel = ui.slider('Braking (m/s²)', es.decel, 1, 8, '%.1f')
  for i = 1, 3 do local b = bots[i]; if b and b.dest then ui.text(string.format('car%d -> %s (%s, %.0f m off, %d rescues)', i, b.dest, b.state, b.dist or 0, b.rescues or 0)) end end
end
