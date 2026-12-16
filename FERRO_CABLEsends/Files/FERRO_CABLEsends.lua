-- @description CABLEsends
-- @version 0.4.5
-- @about Stereo send and receive wiring over the REAPER mixer.

local r = reaper
local TITLE = 'CABLEsends'
local MIXER_ACTION = 40078
local WINDOWS = r.GetOS():match('^Win') ~= nil
local RACK_PROBES_PER_FRAME = WINDOWS and 40 or 96
local WINDOWS_FRAME_INTERVAL = 1 / 30
local INLINE_PAIRS = 4
local PAIR, PIN_LABEL = {}, {}
local DESTINATION_COLOR = {
  0x6FDDFBFF, 0xFFBA73FF, 0xA6EB9BFF, 0xD5ABFFFF, 0xF6DA70FF, 0xF790ADFF, 0x68E2BAFF, 0x91ACFFFF,
  0xF18868FF, 0xBDC575FF, 0xECA8E4FF, 0x83D2D4FF, 0xE8B28FFF, 0xBBD9F5FF, 0x9EC661FF, 0xC0A0DDFF,
  0xF2E9A5FF, 0xFF9D91FF, 0x73CFA6FF, 0xA2BCF1FF, 0xD1A568FF, 0xF3B4DAFF, 0xB8DFACFF, 0xA3DDF2FF,
  0xE4C188FF, 0xEF879DFF, 0x77D7D3FF, 0xBDB8F4FF, 0xD9DC8DFF, 0xF7C5ADFF, 0x90C98EFF, 0xDAB6EBFF,
}
local UNPATCHED_COLOR = 0xC0CBD5FF
local CABLE_MARGIN = 80
local FLAG_NORMAL = 0x1
local FLAG_MUTED = 0x2
local FLAG_FAINT = 0x4
local PIN_HEIGHT = 23
local WIRE_HIT_RADIUS = 6
local ESCAPE = 0x1B

for _, api in ipairs({ 'ImGui_CreateContext', 'ImGui_PointConvertNative', 'ImGui_DrawList_AddTextEx',
  'JS_Window_ArrayAllChild', 'JS_Window_ArrayAllTop', 'JS_Window_GetClientRect',
  'JS_Window_GetClassName', 'JS_Window_GetParent', 'JS_Window_GetForeground', 'JS_Window_FromPoint',
  'JS_Window_ClientToScreen', 'JS_Mouse_GetState', 'JS_VKeys_GetDown', 'JS_VKeys_Intercept',
  'JS_WindowMessage_Intercept', 'JS_WindowMessage_PassThrough', 'JS_WindowMessage_Peek',
  'JS_WindowMessage_Release', 'JS_WindowMessage_Send' }) do
  if not r.APIExists(api) then
    r.MB('Install ReaImGui and js_ReaScriptAPI through ReaPack, then run CABLEsends again.', TITLE, 0)
    return
  end
end

local script = debug.getinfo(1, 'S').source:sub(2)
local scriptDir = script:match('^(.+[\\/])') or ''
local function loadModule(name)
  local chunk, problem = loadfile(scriptDir .. 'Mixer Wiring/' .. name .. '.lua')
  if chunk then return chunk() end
  r.MB('Keep the Mixer Wiring support folder next to the action script.\n\n' .. problem, TITLE, 0)
end
local Routing = loadModule('Routing')
local Input = Routing and loadModule('Input')
if not Input then return end
local input = Input.new(r)
for pair = 1, Routing.MAX_PAIR do
  PIN_LABEL[pair] = tostring(pair * 2 - 1)
  PAIR[pair] = ('%d-%d'):format(pair * 2 - 1, pair * 2)
end

local ctx = r.ImGui_CreateContext(TITLE)
local keepAliveConfig = WINDOWS and r.ImGui_GetConfigVar and r.ImGui_ConfigVar_Flags
    and r.ImGui_ConfigVar_Flags()
local cablePoints = WINDOWS and r.ImGui_DrawList_AddPolyline and r.new_array({}, 256)
local strokePoints = {}
local topWindows, childWindows = r.new_array({}, 1024), r.new_array({}, 4096)
local viewportFlags = r.ImGui_WindowFlags_NoDecoration() | r.ImGui_WindowFlags_NoBackground()
    | r.ImGui_WindowFlags_NoDocking() | r.ImGui_WindowFlags_NoSavedSettings()
    | r.ImGui_WindowFlags_NoMove() | r.ImGui_WindowFlags_NoFocusOnAppearing()
    | r.ImGui_WindowFlags_NoNavInputs() | r.ImGui_WindowFlags_NoNavFocus()
local clickThrough = r.ImGui_WindowFlags_NoInputs()
local topMost = r.ImGui_WindowFlags_TopMost and r.ImGui_WindowFlags_TopMost() or 0
local state = { pane = nil, nextSearch = 0, nextRoutingScan = 0, revision = -1, routes = {},
  depths = {}, racks = {}, escapeOwned = false, lastFrame = r.time_precise() }

local function clamp(value, low, high)
  return math.max(low, math.min(high, value))
end

local function alpha(color, a)
  return (color & 0xFFFFFF00) | a
end

local function bounds(hwnd, now)
  if not hwnd or not r.JS_Window_IsWindow(hwnd) or not r.JS_Window_IsVisible(hwnd) then return end
  local ok, x1, y1, x2, y2 = r.JS_Window_GetClientRect(hwnd)
  if not ok or x1 == x2 or y1 == y2 then return end
  local old = state.paneBounds
  if old and old.hwnd == hwnd and old.x1 == x1 and old.x2 == x2 and old.y1 == y1
      and old.y2 == y2 and now < old.recheck then return old end
  local l, t = r.ImGui_PointConvertNative(ctx, x1, y1)
  local rr, b = r.ImGui_PointConvertNative(ctx, x2, y2)
  if rr - l < 16 or b - t < 25 then return end
  return { l = l, t = t, r = rr, b = b, sx = (rr - l) / math.abs(x2 - x1),
    sy = (b - t) / math.abs(y2 - y1), hwnd = hwnd, x1 = x1, y1 = y1, x2 = x2, y2 = y2,
    ySign = y2 > y1 and 1 or -1, recheck = now + 0.5 }
end

local function isMixerPane(hwnd)
  return r.JS_Window_GetClassName(hwnd) == 'REAPERMCPDisplay'
      and (r.JS_Window_GetTitle(hwnd) or ''):lower() ~= 'master'
end

local function findPane(now)
  local existing = bounds(state.pane, now)
  if existing then state.paneBounds = existing; return existing end
  if now < state.nextSearch then return end
  state.nextSearch = now + 0.35
  local largest, bestArea
  local function consider(hwnd)
    if not hwnd or not isMixerPane(hwnd) then return end
    local rect = bounds(hwnd, now)
    local area = rect and (rect.r - rect.l) * (rect.b - rect.t)
    if area and (not bestArea or area > bestArea) then largest, bestArea = rect, area end
  end
  topWindows.clear()
  r.JS_Window_ArrayAllTop(topWindows)
  for _, address in ipairs(topWindows.table()) do
    local top = r.JS_Window_HandleFromAddress(address)
    if top and r.JS_Window_IsVisible(top) then
      consider(top)
      childWindows.clear()
      r.JS_Window_ArrayAllChild(top, childWindows)
      for _, child in ipairs(childWindows.table()) do consider(r.JS_Window_HandleFromAddress(child)) end
    end
  end
  if largest then state.pane, state.paneBounds = largest.hwnd, largest end
  return largest
end

local function readTracks(project)
  local tracks, ordered = {}, {}
  for i = 0, r.CountTracks(project) - 1 do
    local track = r.GetTrack(project, i)
    local entry = { track = track, number = i + 1, guid = r.GetTrackGUID(track), parent = r.GetParentTrack(track) }
    tracks[track] = entry
    ordered[#ordered + 1] = entry
  end
  return tracks, ordered
end

local function refreshRouting(project, now)
  local revision = r.GetProjectStateChangeCount(project)
  if state.project ~= project then
    state.project, state.revision, state.depths, state.racks = project, -1, {}, {}
    state.laneGeometry, state.nextLaneLayout = nil, nil
  end
  if revision == state.revision and now < state.nextRoutingScan then return end
  state.revision, state.nextRoutingScan = revision, now + 1.5
  state.tracks, state.ordered = readTracks(project)
  for track in pairs(state.racks) do if not state.tracks[track] then state.racks[track] = nil end end
  local routes, byKey = {}, {}
  for _, entry in ipairs(state.ordered) do
    for index = 0, r.GetTrackNumSends(entry.track, 0) - 1 do
      local route = Routing.read(r, entry.track, index)
      local dest = route and state.tracks[route.destination]
      if dest then
        route.key = ('%s:%d:%d:%s:%d'):format(entry.guid, index, route.srcPair, dest.guid, route.dstPair)
        local hash = 0
        for ch = 1, #route.key do hash = (hash * 31 + route.key:byte(ch)) % 65521 end
        route.color, route.phase = DESTINATION_COLOR[route.dstPair], hash % 59
        routes[#routes + 1] = route
        byKey[route.key] = route
      end
    end
  end
  state.routes = routes
  for key in pairs(state.depths) do if not byKey[key] then state.depths[key] = nil end end
end

local function rackTag(tag)
  if not tag then return false end
  local kind = tag:match('^mcp%.([%a]+)')
  return kind == 'fxlist' or kind == 'sendlist' or kind == 'fxparm' or kind == 'fxparam'
      or kind == 'fxparmlist' or kind == 'extmix' or kind == 'extmixer'
end

local RACK_COLUMNS = { 0.50, 0.22, 0.80 }

local function probeRack(query, guess)
  -- Check the previously measured boundary before doing a full search.
  if guess and guess.edge then
    local fraction = guess.fraction or RACK_COLUMNS[1]
    if query(fraction, guess.edge - 2) and not query(fraction, guess.edge + 2) then
      return guess.edge, fraction
    end
  end
  local bottom, column
  for _, fraction in ipairs(RACK_COLUMNS) do
    local offset = coroutine.yield('searchStart')
    while offset >= (bottom or 1) do
      if query(fraction, offset) then
        local edge = offset + 1
        while edge <= offset + 8 and query(fraction, edge) do edge = edge + 1 end
        if not bottom or edge > bottom then bottom, column = edge, fraction end
        break
      end
      offset = offset - 8
    end
  end
  return bottom, column
end

local function resumeRack(job, ...)
  job.ok, job.result, job.fraction, job.offset = coroutine.resume(job.scan, ...)
  if not job.ok then error(job.result) end
end

local function rackBottom(pane, strip, now, height, peer)
  local track = strip.track
  local cache = state.racks[track]
  local h, width, scale = strip.b - strip.t, strip.r - strip.l, strip.rackScale
  if not cache or cache.h ~= h or cache.w ~= width or cache.scale ~= scale or cache.hwnd ~= pane.hwnd then
    cache = { h = h, w = width, scale = scale, hwnd = pane.hwnd, next = 0 }
    state.racks[track] = cache
  end
  if cache.offset and now < cache.next then return strip.t + cache.offset end

  -- Resume unfinished searches against the latest screen coordinates.
  local left, right = math.max(strip.l, pane.l), math.min(strip.r, pane.r)
  local visibleWidth = right - left
  local minOffset, maxOffset = math.max(strip.t, pane.t) - strip.t, math.min(strip.b, pane.b) - strip.t
  local job = cache.work
  if job and (math.abs(job.width - visibleWidth) > 1 or job.top ~= minOffset or job.bottom ~= maxOffset) then
    cache.work, job = nil, nil
  end
  if not job and state.rackBudget > 0 then
    job = { scan = coroutine.create(probeRack), width = visibleWidth, top = minOffset, bottom = maxOffset }
    cache.work = job
    job.full = not cache.nextFull or now >= cache.nextFull
    local guess
    if not cache.offset then guess = peer
    elseif not job.full and cache.edge then guess = cache end
    resumeRack(job, function(fraction, offset) return coroutine.yield('probe', fraction, offset) end, guess)
    job.full = job.full and not guess
  end
  while job and coroutine.status(job.scan) ~= 'dead' and state.rackBudget > 0 do
    if job.result == 'searchStart' then
      resumeRack(job, maxOffset - 2)
    else
      local hit = false
      if job.offset >= minOffset + 1 and job.offset < maxOffset and visibleWidth >= 2 then
        state.rackBudget = state.rackBudget - 1
        local nativeX = pane.x1 + (left + visibleWidth * job.fraction - pane.l) / pane.sx
        local nativeY = pane.y1 + pane.ySign * (strip.t + job.offset - pane.t) / pane.sy
        local hitTrack, tag = r.GetThingFromPoint(math.floor(nativeX), math.floor(nativeY))
        hit = hitTrack == track and rackTag(tag)
      end
      resumeRack(job, hit)
    end
  end
  if job and coroutine.status(job.scan) == 'dead' then
    cache.work = nil
    if job.result or (minOffset == 0 and maxOffset == h and visibleWidth >= width - 1) then
      cache.edge, cache.fraction = job.result, job.fraction
    end
    cache.offset = clamp((cache.edge and cache.edge + 1) or height * 2 + 12, height * 2 + 7, h - 2)
    cache.next = now + (cache.edge and 2 or 4) + strip.number % 11 * 0.066
    if job.full then cache.nextFull = now + 12 + strip.number % 11 * 0.51 end
  end
  local offset = cache.offset or (peer and peer.edge and peer.edge + 1) or height * 2 + 12
  return strip.t + clamp(offset, height * 2 + 7, h - 2)
end

local function makePin(strip, endName, pair, left, width, top, bottom)
  local isOut = endName == 'source'
  local height = bottom - top
  local labelH = math.min(12, height * 0.55)
  return { row = strip, endName = endName, pair = pair, l = left, r = left + width,
    x = left + width * 0.5, y = isOut and top + height * 0.23 or bottom - height * 0.23,
    labelTop = isOut and bottom - labelH or top, labelBottom = isOut and bottom or top + labelH,
    portRadius = math.min(4.7, height * 0.22) }
end

local function buildPinRow(strip, endName, top, bottom)
  local bank = { t = top, b = bottom, pins = {} }
  for pair = 1, INLINE_PAIRS do
    bank.pins[pair] = makePin(strip, endName, pair, strip.l + (pair - 1) * strip.w, strip.w, top, bottom)
  end
  bank.overflow = makePin(strip, endName, nil, strip.l + INLINE_PAIRS * strip.w, strip.w, top, bottom)
  bank.overflow.overflow = true
  bank.overflow.y = (bank.overflow.labelTop + bank.overflow.labelBottom) * 0.5
  bank.pins[INLINE_PAIRS + 1] = bank.overflow
  return bank
end

local function buildPicker(spec, pane, byTrack)
  local strip = spec and byTrack[spec.track]
  if not strip or not strip.shown then return end
  local bank = strip[spec.endName]
  local isOut = spec.endName == 'source'
  local columns = 7
  local rows = math.ceil((Routing.MAX_PAIR - INLINE_PAIRS) / columns)
  local width = math.min(306, pane.r - pane.l - 4)
  local height = math.min(124, pane.b - pane.t - 4)
  local padding = math.min(5, width / 12, height / 8)
  local header = math.min(20, height * 0.22)
  local left = clamp(bank.overflow.x - width * 0.5, pane.l + 2, pane.r - width - 2)
  local y = isOut and bank.t - height - 5 or bank.b + 5
  local top = clamp(y, pane.t + 2, pane.b - height - 2)
  local stepX, stepY = (width - 2 * padding) / columns, (height - header - padding) / rows
  local picker = { track = strip.track, endName = spec.endName, pins = {}, l = left, t = top,
    r = left + width, b = top + height, header = header }
  picker.headerTop = isOut and picker.b - header or top
  local cellLeft, cellTop = left + padding, top + (isOut and padding or header)
  local gutter = math.min(22, stepX * 0.5)
  for slot = 0, Routing.MAX_PAIR - INLINE_PAIRS - 1 do
    local pair = INLINE_PAIRS + 1 + slot
    local row = slot // columns
    local x = cellLeft + (slot % columns) * stepX
    local y1 = cellTop + row * stepY
    local pin = makePin(strip, spec.endName, pair, x, stepX, y1, y1 + stepY)
    pin.cellTop, pin.cellBottom = y1, y1 + stepY
    local labelH = math.min(15, stepY * 0.78)
    pin.y = y1 + stepY * 0.5
    local connectorOffset = gutter * 0.78
    pin.x = x + connectorOffset
    pin.labelLeft, pin.labelRight = x + gutter, x + stepX
    pin.labelTop, pin.labelBottom = pin.y - labelH * 0.5, pin.y + labelH * 0.5
    -- Keep connector centers on the grid and stagger only the cable lanes.
    -- Rows nearer the entry edge use the rightmost lanes, so turns stay clear.
    local lane = isOut and rows - row or row + 1
    pin.gate = { x = x + connectorOffset * lane / (rows + 1), y = isOut and picker.t or picker.b }
    picker.pins[pair] = pin
  end
  return picker
end

local function buildStrips(pane, now)
  local byTrack, shown, scrollable, peerRacks = {}, {}, {}, {}
  state.rackBudget = RACK_PROBES_PER_FRAME
  local info = r.GetMediaTrackInfo_Value
  for _, item in ipairs(state.ordered) do
    local track = item.track
    if r.IsTrackVisible(track, true) then
      local w, h = info(track, 'I_MCPW') * pane.sx, info(track, 'I_MCPH') * pane.sy
      if w >= 8 and h >= 18 then
        local left = pane.l + info(track, 'I_MCPX') * pane.sx
        local top = pane.t + info(track, 'I_MCPY') * pane.sy
        local strip = { track = track, l = left, r = left + w, t = top, b = top + h,
          w = w / (INLINE_PAIRS + 1), number = item.number, pinHeight = math.min(PIN_HEIGHT, (h - 9) / 2),
          rackScale = info(track, 'F_MCP_FXSEND_SCALE') }
        strip.rackKey = ('%.3f:%.3f:%.4f'):format(w, h, strip.rackScale)
        strip.shown = strip.r > pane.l and strip.l < pane.r and strip.b > pane.t and strip.t < pane.b
        byTrack[track] = strip
        scrollable[#scrollable + 1] = strip
        if strip.shown then
          strip.outBottom = rackBottom(pane, strip, now, strip.pinHeight, peerRacks[strip.rackKey])
          if state.racks[track].edge then peerRacks[strip.rackKey] = state.racks[track] end
          shown[#shown + 1] = strip
        end
      end
    end
  end

  -- Keep real mixer coordinates for offscreen strips. Rack hit testing only
  -- works onscreen, so carry its last measured height across the scroll.
  for _, strip in ipairs(scrollable) do
    local height = strip.pinHeight
    if not strip.outBottom then
      local cache = state.racks[strip.track]
      local compatible = cache and cache.h == strip.b - strip.t and cache.w == strip.r - strip.l
          and cache.scale == strip.rackScale
      local peer = peerRacks[strip.rackKey]
      local offset = compatible and cache.offset or (peer and peer.offset) or height * 2 + 12
      strip.outBottom = strip.t + clamp(offset, height * 2 + 7, strip.b - strip.t - 2)
    end
    strip.destination = buildPinRow(strip, 'destination', strip.t + 3, strip.t + 3 + height)
    strip.source = buildPinRow(strip, 'source', strip.outBottom - height, strip.outBottom)
    strip.banks = { strip.destination, strip.source }
  end
  table.sort(scrollable, function(a,b) return a.t == b.t and a.l < b.l or a.t < b.t end)
  return byTrack, shown, scrollable
end

local function endpoint(byTrack, track, pair, endName, picker, mark)
  local strip = byTrack[track]
  if strip then
    local bank = strip[endName]
    local pin = bank.pins[pair]
    if pair > INLINE_PAIRS then
      if picker and picker.track == track and picker.endName == endName then
        pin = picker.pins[pair]
      else
        pin = bank.overflow
      end
    end
    if mark then pin.connected = true end
    return pin
  end

  local entry = state.tracks[track]
  local parent = entry and entry.parent
  while parent do
    local visible = byTrack[parent]
    if visible then
      local bank = visible[endName]
      if not bank.folderArrow then
        bank.folderArrow = { row = visible, endName = endName, x = visible.l + (visible.r - visible.l) * 0.5,
          y = endName == 'source' and bank.t - 10 or bank.b + 10 }
      end
      return bank.folderArrow
    end
    local ancestor = state.tracks[parent]
    parent = ancestor and ancestor.parent
  end
end

local function layoutWires(pane, byTrack, picker)
  local wires = {}
  for _, route in ipairs(state.routes) do
    local source = endpoint(byTrack, route.source, route.srcPair, 'source', picker, true)
    local dest = endpoint(byTrack, route.destination, route.dstPair, 'destination', picker, true)
    if source and dest then
      local left, right = math.min(source.x, dest.x), math.max(source.x, dest.x)
      local top, bottom = math.min(source.y, dest.y), math.max(source.y, dest.y)
      if right >= pane.l - CABLE_MARGIN and left <= pane.r + CABLE_MARGIN
          and bottom >= pane.t - CABLE_MARGIN and top <= pane.b + CABLE_MARGIN then
        wires[#wires + 1] = { route = route, source = source, destination = dest }
      end
    elseif (source and source.row.shown) or (dest and dest.row.shown) then
      wires[#wires + 1] = { route = route, source = source, destination = dest }
    end
  end

  for _, wire in ipairs(wires) do
    local fixed = wire.source or wire.destination
    local missing = wire.source and 'destination' or 'source'
    if not wire[missing] then
      -- A track explicitly hidden from the mixer has no strip coordinates.
      local route = wire.route
      local number = state.tracks[route[missing]].number
      local offset = number < fixed.row.number and -1 or 1
      local x = clamp(fixed.x + offset * (29 + route.phase % 10), pane.l + 3, pane.r - 3)
      local direction = fixed.endName == 'source' and -1 or 1
      local y = clamp(fixed.y + direction * (36 + route.phase % 8), pane.t + 4, pane.b - 4)
      wire[missing] = { x = x, y = y, stub = true }
    end
    wire.l = math.min(wire.source.x, wire.destination.x)
    wire.r = math.max(wire.source.x, wire.destination.x)
    wire.base = (wire.source.y + wire.destination.y) * 0.5
  end
  table.sort(wires, function(a,b)
    local aw, bw = a.r - a.l, b.r - b.l
    if aw ~= bw then return aw < bw end
    return a.route.key < b.route.key
  end)
  return wires
end

-- Both ends leave their anchors vertically. Gravity bows the middle downward
-- while lateral tension separates cables that would otherwise follow one line.
local function curve(a, b, depth, side, time, phase, t)
  local arch = math.sin(math.pi * t)^2
  local slide = t * t * (3 - 2 * t)
  local lead = math.min(64, 16 + math.abs(b.x - a.x) * 0.13 + math.abs(b.y - a.y) * 0.055)
  local verticalLead = 3 * lead * t * (1 - t) * (2 * t - 1)
  local wave = math.sin(time * 2.35 + phase + t * 5.2) * 1.45
  return a.x + (b.x - a.x) * slide + arch * (side + wave * 0.65),
    a.y + (b.y - a.y) * slide + verticalLead + arch * (depth + wave)
end

local function settle(current, velocity, target, dt)
  local speed = 13
  local offset = current - target
  local momentum = velocity + speed * offset
  local decay = math.exp(-speed * dt)
  return target + (offset + momentum * dt) * decay, (velocity - speed * momentum * dt) * decay
end

local function packDepths(wires, pane)
  local bins = {}
  local samples = { 0.24, 0.5, 0.76 }
  for _, wire in ipairs(wires) do
    local a, b = wire.source, wire.destination
    local span = wire.r - wire.l
    local stub = a.stub or b.stub
    local idealDepth = stub and 8 or clamp(13 + math.sqrt(span) * 1.5, 14, 66)
    local maxDepth = math.max(4, math.min(85, (pane.b - a.y) * 0.5 + math.abs(b.y - a.y) * 0.24))
    local baseDepth = math.min(idealDepth, maxDepth)
    local chosenDepth, chosenSide, chosenPoints, bestScore = baseDepth, 0, nil, math.huge

    local bucket = math.floor(wire.base / 48)
    for option = 0, 14 do
      local shift = option == 0 and 0 or math.ceil(option / 2) * (option % 2 == 1 and 11 or -11)
      local depth = clamp(baseDepth + shift * 0.20, 3, maxDepth)
      local side = shift
      local score, points = math.abs(shift) * 0.035, {}
      for i, t in ipairs(samples) do
        local x, y = curve(a, b, depth, side, 0, 0, t)
        points[i] = { x, y }
      end
      for lane = bucket - 1, bucket + 1 do
        for _, previous in ipairs(bins[lane] or {}) do
          for i, point in ipairs(points) do
            local dx, dy = point[1] - previous[i][1], point[2] - previous[i][2]
            local distanceSquared = dx * dx + dy * dy
            if distanceSquared < 144 then score = score + (144 - distanceSquared) / 30 end
          end
        end
      end
      if score < bestScore then
        chosenDepth, chosenSide, chosenPoints, bestScore = depth, side, points, score
      end
      if score == 0 then break end
    end
    bins[bucket] = bins[bucket] or {}
    bins[bucket][#bins[bucket] + 1] = chosenPoints

    local shape = state.depths[wire.route.key]
    if not shape then
      shape = { depth = chosenDepth, depthSpeed = 0, side = chosenSide, sideSpeed = 0 }
      state.depths[wire.route.key] = shape
    end
    shape.targetDepth, shape.targetSide = chosenDepth, chosenSide
  end
end

local function layoutMatches(wires, pane)
  local previous = state.laneGeometry
  if not previous or previous.bottom ~= pane.b or #previous ~= #wires then return false end
  for i, wire in ipairs(wires) do
    local old, a, b = previous[i], wire.source, wire.destination
    if old.key ~= wire.route.key or old.ax ~= a.x or old.ay ~= a.y or old.bx ~= b.x or old.by ~= b.y
        or old.stub ~= (a.stub or b.stub) then return false end
  end
  return true
end

local function allocateDepths(wires, pane, dt, now)
  if now >= (state.nextLaneLayout or 0) and not layoutMatches(wires, pane) then
    packDepths(wires, pane)
    local geometry = { bottom = pane.b }
    for i, wire in ipairs(wires) do
      local a, b = wire.source, wire.destination
      geometry[i] = { key = wire.route.key, ax = a.x, ay = a.y, bx = b.x, by = b.y, stub = a.stub or b.stub }
    end
    state.laneGeometry, state.nextLaneLayout = geometry, now + 0.12
  end
  for _, wire in ipairs(wires) do
    local shape = state.depths[wire.route.key]
    if shape then
      shape.depth, shape.depthSpeed = settle(shape.depth, shape.depthSpeed, shape.targetDepth, dt)
      shape.side, shape.sideSpeed = settle(shape.side, shape.sideSpeed, shape.targetSide, dt)
      wire.depth, wire.side = shape.depth, shape.side
    else
      wire.depth, wire.side = 13, 0
    end
    local a, b = wire.source, wire.destination
    local maxDepth = math.max(4, math.min(85, (pane.b - a.y) * 0.5 + math.abs(b.y - a.y) * 0.24))
    wire.depth = clamp(wire.depth, 3, maxDepth)
  end
end

local function traceWire(wire, time)
  local a, b = wire.source, wire.destination
  local from, to = a.gate or a, b.gate or b
  local span = math.abs(from.x - to.x) + math.abs(from.y - to.y)
  local n = math.floor(clamp(span / 14, 15, 72))
  local path, length = {}, 0
  local left, right, top, bottom = a.x, a.x, a.y, a.y
  local px, py = a.x, a.y
  local function append(x, y)
    length = length + math.sqrt((x - px)^2 + (y - py)^2)
    path[#path + 1] = { x, y, length }
    left, right = math.min(left, x), math.max(right, x)
    top, bottom = math.min(top, y), math.max(bottom, y)
    px, py = x, y
  end
  if a.gate then
    append(a.x, a.y)
    append(a.gate.x, a.y)
  end
  for i = 0, n do
    append(curve(from, to, wire.depth, wire.side, time, wire.route.phase, i / n))
  end
  if a.gate then wire.pickerFirst, wire.pickerLast = 1, 3 end
  if b.gate then
    wire.pickerFirst = #path
    append(b.gate.x, b.y)
    append(b.x, b.y)
    wire.pickerLast = #path
  end
  wire.path, wire.length = path, length
  wire.pathLeft, wire.pathRight, wire.pathTop, wire.pathBottom = left, right, top, bottom
end

local function drawWire(draw, wire, time, flags, selected, pane, pickerOnly)
  local a, b, route = wire.source, wire.destination, wire.route
  if not wire.path then traceWire(wire, time) end
  if pickerOnly and not wire.pickerFirst then return end
  local path, length = wire.path, wire.length
  local firstPoint = pickerOnly and wire.pickerFirst or 1
  local lastPoint = pickerOnly and wire.pickerLast or #path
  local faded = flags == FLAG_FAINT
  local muted = flags == FLAG_MUTED
  local color = alpha(route.color, faded and 72 or muted and 110 or 217)
  local weight = selected and 2.25 or 1.65
  local outline = faded and 0x10121784 or 0x0B1119E5
  if cablePoints then
    local count, previous = 0, nil
    for i = firstPoint, lastPoint do
      local pt = path[i]
      if not previous or pt[1] ~= previous[1] or pt[2] ~= previous[2] then
        strokePoints[count + 1], strokePoints[count + 2] = pt[1], pt[2]
        count, previous = count + 2, pt
      end
    end
    if count >= 4 then
      cablePoints.resize(count)
      cablePoints.copy(strokePoints, 1, count, 1)
      r.ImGui_DrawList_AddPolyline(draw, cablePoints, outline, 0, weight + 2.5)
      r.ImGui_DrawList_AddPolyline(draw, cablePoints, color, 0, weight)
    end
  else
    local function stroke(ink, width)
      for i = firstPoint, lastPoint do
        local pt = path[i]
        r.ImGui_DrawList_PathLineTo(draw, pt[1], pt[2])
      end
      r.ImGui_DrawList_PathStroke(draw, ink, 0, width)
    end
    stroke(outline, weight + 2.5)
    stroke(color, weight)
  end
  if not pickerOnly and a.stub then r.ImGui_DrawList_AddCircle(draw, a.x, a.y, 2.8, color, 10, 1) end
  if not pickerOnly and b.stub then r.ImGui_DrawList_AddCircle(draw, b.x, b.y, 2.8, color, 10, 1) end
  if faded or length < 17 then return end

  local first, last
  for i = firstPoint + 1, lastPoint do
    local p, q = path[i - 1], path[i]
    if math.max(p[1], q[1]) >= pane.l - 4 and math.min(p[1], q[1]) <= pane.r + 4
        and math.max(p[2], q[2]) >= pane.t - 4 and math.min(p[2], q[2]) <= pane.b + 4 then
      first, last = first or i, i
    end
  end
  if not first then return end
  local spacing = selected and 22 or 26
  local start = (time * (selected and 68 or muted and 31 or 51) + route.phase) % spacing
  local minTravel = math.max(6, path[first - 1][3])
  local maxTravel = math.min(length - 5, path[last][3])
  start = start + math.max(0, math.ceil((minTravel - start) / spacing)) * spacing
  local early = first
  for travel = start, maxTravel, spacing do
    while path[early][3] < travel do early = early + 1 end
    local p, q = path[early - 1], path[early]
    local segment = q[3] - p[3]
    if segment > 0 then
      local ux, uy = (q[1] - p[1]) / segment, (q[2] - p[2]) / segment
      local step = travel - p[3]
      local x, y = p[1] + ux * step, p[2] + uy * step
      local bright = muted and 0xCED8E18A or 0xF4FCFFFF
      r.ImGui_DrawList_AddLine(draw, x-ux*3-uy*1.8, y-uy*3+ux*1.8, x+ux*2, y+uy*2, bright, 1.05)
      r.ImGui_DrawList_AddLine(draw, x-ux*3+uy*1.8, y-uy*3-ux*1.8, x+ux*2, y+uy*2, bright, 1.05)
    end
  end
end

local function inside(pane, x, y)
  return x >= pane.l and x < pane.r and y >= pane.t and y < pane.b
end

local function findPin(pane, shown, x, y)
  if not inside(pane, x, y) then return end
  for _, strip in ipairs(shown) do
    if x >= strip.l and x < strip.r then
      for _, bank in ipairs(strip.banks) do
        if y >= bank.t and y < bank.b then
          local pin = bank.pins[math.floor((x - strip.l) / strip.w) + 1]
          if pin.overflow then return pin, 'overflow' end
          if y >= pin.labelTop and y < pin.labelBottom then return pin, 'label' end
          if math.abs(y - pin.y) <= pin.portRadius then return pin, 'port' end
        end
        local arrow = bank.folderArrow
        if arrow and math.abs(x - arrow.x) < 9 and math.abs(y - arrow.y) < 7 then return nil, 'arrow' end
      end
    end
  end
end

local function wireAt(pane, wires, x, y)
  if not inside(pane, x, y) then return end
  local best, distance = nil, WIRE_HIT_RADIUS^2
  for _, wire in ipairs(wires) do
    if x >= wire.pathLeft - WIRE_HIT_RADIUS and x <= wire.pathRight + WIRE_HIT_RADIUS
        and y >= wire.pathTop - WIRE_HIT_RADIUS and y <= wire.pathBottom + WIRE_HIT_RADIUS then
      local path = wire.path
      for i = 2, #path do
        local a, b = path[i - 1], path[i]
        local dx, dy = b[1] - a[1], b[2] - a[2]
        local length = dx * dx + dy * dy
        if length > 0 then
          local t = clamp(((x - a[1]) * dx + (y - a[2]) * dy) / length, 0, 1)
          local d = (x - a[1] - t * dx)^2 + (y - a[2] - t * dy)^2
          if d <= distance then best, distance = wire, d end
        end
      end
    end
  end
  if best then
    local a, b = best.source, best.destination
    local aDistance = (x - a.x)^2 + (y - a.y)^2
    local bDistance = (x - b.x)^2 + (y - b.y)^2
    return best, aDistance <= bDistance and 'source' or 'destination'
  end
end

local function drawPin(draw, font, fontSize, pin, hover, hoverKind, target, canDrop)
  local isOut = pin.endName == 'source'
  local active = pin == hover and not state.gesture
  local isTarget = pin == target
  local fill = isOut and 0x282236FF or 0x1A2C36FF
  local rim = isOut and 0xA68DBA90 or 0x85B4C390
  if pin.overflow and pin.connected then fill = 0x334256FF end
  if (active and hoverKind ~= 'port') or (pin.overflow and pin.open) then fill, rim = 0x355367FF, 0x8DDFF3EA end
  local portColor = isOut and (pin.connected and 0xDFD1EEFF or 0xB2A0C4DA)
    or (pin.connected and DESTINATION_COLOR[pin.pair] or 0xA2C4CFDA)
  if isTarget then
    portColor = canDrop and 0xB8FBC7FF or 0xFFA0A1FF
    rim = portColor
  end
  local left, right = pin.labelLeft or pin.l, pin.labelRight or pin.r
  local inset = math.min(0.75, (right - left) * 0.2)
  local x1, x2 = left + inset, right - inset
  local y1, y2 = pin.labelTop, pin.labelBottom
  r.ImGui_DrawList_AddRectFilled(draw, x1, y1, x2, y2, fill, 2)
  r.ImGui_DrawList_AddRect(draw, x1, y1, x2, y2, rim, 2, 0, 1)
  local text = pin.overflow and '+' or PIN_LABEL[pin.pair]
  local tx, ty = r.ImGui_CalcTextSize(ctx, text)
  local scale = math.min(0.77, math.max(0.30, (x2 - x1 - 2) / tx),
    math.max(0.30, (y2 - y1 - 1) / ty))
  r.ImGui_DrawList_PushClipRect(draw, x1, y1, x2, y2, true)
  r.ImGui_DrawList_AddTextEx(draw, font, fontSize * scale, (left + right - tx * scale) * 0.5,
    (y1 + y2 - ty * scale) * 0.5, 0xF2F7FCFF, text)
  r.ImGui_DrawList_PopClipRect(draw)

  if pin.overflow then return end
  local radius = math.min(pin.portRadius, isTarget and 3.8 or 3)
  if isOut then
    r.ImGui_DrawList_AddCircleFilled(draw, pin.x, pin.y, radius, portColor, 10)
  else
    r.ImGui_DrawList_AddCircleFilled(draw, pin.x, pin.y, radius, 0x101823FF, 10)
    r.ImGui_DrawList_AddCircle(draw, pin.x, pin.y, radius, portColor, 10, 1.35)
  end
end

local function drawPinBackgrounds(draw, shown)
  for _, strip in ipairs(shown) do
    for _, bank in ipairs(strip.banks) do
      r.ImGui_DrawList_AddRectFilled(draw, strip.l, bank.t, strip.r, bank.b, 0x141D26FF)
    end
  end
end

local function drawPins(draw, shown, hover, hoverKind, target, canDrop)
  local font, fontSize = r.ImGui_GetFont(ctx), r.ImGui_GetFontSize(ctx)
  for _, strip in ipairs(shown) do
    for _, bank in ipairs(strip.banks) do
      for _, pin in ipairs(bank.pins) do
        drawPin(draw, font, fontSize, pin, hover, hoverKind, target, canDrop)
      end
      local arrow = bank.folderArrow
      if arrow then
        local label = '→'
        local w, h = r.ImGui_CalcTextSize(ctx, label)
        r.ImGui_DrawList_AddRectFilled(draw, arrow.x - w * 0.5 - 3, arrow.y - h * 0.5,
          arrow.x + w * 0.5 + 3, arrow.y + h * 0.5, 0x18232DFF, 3)
        r.ImGui_DrawList_AddText(draw, arrow.x - w * 0.5, arrow.y - h * 0.5, 0xCCDBEBFF, label)
      end
    end
  end
end

local function pickerHit(picker, x, y)
  if not picker or not inside(picker, x, y) then return end
  if y >= picker.headerTop and y < picker.headerTop + picker.header and x >= picker.r - 22 then
    return nil, 'closePicker'
  end
  for pair = INLINE_PAIRS + 1, Routing.MAX_PAIR do
    local pin = picker.pins[pair]
    if x >= pin.l and x < pin.r and y >= pin.cellTop and y < pin.cellBottom then
      return pin, 'choice'
    end
  end
  return nil, 'pickerPanel'
end

local function trackName(track)
  local ok, name = r.GetTrackName(track)
  return ok and name or 'Track'
end

local function drawPickerPanel(draw, picker)
  r.ImGui_DrawList_AddRectFilled(draw, picker.l, picker.t, picker.r, picker.b, 0x131C27FF, 6)
  r.ImGui_DrawList_AddRect(draw, picker.l, picker.t, picker.r, picker.b, 0x6B8AA8DA, 6, 0, 1)
  r.ImGui_DrawList_PushClipRect(draw, picker.l + 5, picker.headerTop, picker.r - 23, picker.headerTop + picker.header, true)
  local direction = picker.endName == 'source' and 'OUT' or 'IN'
  r.ImGui_DrawList_AddText(draw, picker.l + 7, picker.headerTop + 2, 0xDFE9F3FF, direction .. '  ·  ' .. trackName(picker.track))
  r.ImGui_DrawList_PopClipRect(draw)
  r.ImGui_DrawList_AddText(draw, picker.r - 16, picker.headerTop + 2, 0xC3D2E0FF, '×')
end

local function drawPickerPins(draw, picker, hover, target, canDrop)
  local font, fontSize = r.ImGui_GetFont(ctx), r.ImGui_GetFontSize(ctx)
  for pair = INLINE_PAIRS + 1, Routing.MAX_PAIR do
    drawPin(draw, font, fontSize, picker.pins[pair], hover, 'choice', target, canDrop)
  end
end

local function routeName(route)
  local sourceNumber = state.tracks[route.source].number
  local destNumber = state.tracks[route.destination].number
  return ('#%d %s %s  →  #%d %s %s%s'):format(sourceNumber, trackName(route.source), PAIR[route.srcPair],
    destNumber, trackName(route.destination), PAIR[route.dstPair], route.muted and '  (muted)' or '')
end

local function displayStatus(message, now)
  state.status = { message = message, expires = now + 3.3 }
end

local function fixedEnd(gesture)
  return gesture.endName == 'source' and 'destination' or 'source'
end

local function accepts(pin, gesture)
  return pin and pin.pair and pin.endName == gesture.endName and pin.row.track ~= gesture.anchor
end

local function syncEscape(now)
  local wanted = state.gesture ~= nil or state.picker ~= nil
  if wanted == state.escapeOwned then return end
  r.JS_VKeys_Intercept(ESCAPE, wanted and 1 or -1)
  state.escapeOwned, state.keyRead = wanted, now
end

local function setPicker(spec, now)
  state.picker = spec
  syncEscape(now)
end

local function clearGesture(now)
  state.gesture = nil
  state.nextRoutingScan = 0
  syncEscape(now)
end

local function restoreHeld(gesture, now)
  if not gesture.held then return true end
  local ok, restored, message = pcall(Routing.restore, r, gesture.held)
  if not ok or not restored then
    displayStatus(ok and message or 'The original project is unavailable.', now)
    return false
  end
  gesture.held = nil
  state.nextRoutingScan = 0
  return true
end

local function cancelGesture(now)
  local gesture = state.gesture
  if gesture and restoreHeld(gesture, now) then clearGesture(now) end
end

local function openGesture(gesture, now)
  gesture.project = state.project
  state.gesture = gesture
  state.keyRead = now
  state.nextRoutingScan = 0
  syncEscape(now)
end

local function startCreate(pin, now)
  local endName = pin.endName == 'source' and 'destination' or 'source'
  openGesture({ endName = endName, anchor = pin.row.track, pair = pin.pair,
    style = { phase = pin.pair * 11,
      color = endName == 'source' and DESTINATION_COLOR[pin.pair] or UNPATCHED_COLOR } }, now)
end

local function startMove(route, endName, now)
  local held, message = Routing.hold(r, state.project, route)
  if message then displayStatus(message, now) end
  if not held then return end
  local fixed = endName == 'source' and 'destination' or 'source'
  openGesture({ endName = endName, anchor = route[fixed], held = held,
    pair = fixed == 'source' and route.srcPair or route.dstPair, style = route,
    route = route }, now)
end

local function finishGesture(target, now, repeatPatch)
  local g = state.gesture
  if not accepts(target, g) then
    local message = g.endName == 'source' and 'Choose an OUT pin on another track.'
      or 'Choose an IN pin on another track.'
    displayStatus(message, now)
    return
  end
  if not restoreHeld(g, now) then return end
  local ok, message
  if g.route then
    clearGesture(now)
    ok, message = Routing.move(r, g.project, g.route, g.endName, target.row.track, target.pair)
  elseif g.endName == 'source' then
    ok, message = Routing.create(r, g.project, target.row.track, target.pair, g.anchor, g.pair)
  else
    ok, message = Routing.create(r, g.project, g.anchor, g.pair, target.row.track, target.pair)
  end
  if ok then
    state.nextRoutingScan = 0
    if not g.route and not repeatPatch then clearGesture(now) end
  else
    displayStatus(message or 'REAPER could not patch the send.', now)
  end
end

local function deleteRoute(route, now)
  local ok, message = Routing.delete(r, state.project, route)
  if ok then state.nextRoutingScan = 0 else displayStatus(message, now) end
end

local function deletePin(pin, now)
  local gesture = state.gesture
  if gesture and gesture.route then
    if not restoreHeld(gesture, now) then return end
    clearGesture(now)
  end
  local ok, message = Routing.deletePin(r, state.project, pin.row.track, pin.endName, pin.pair)
  state.nextRoutingScan = 0
  if not ok then displayStatus(message, now) end
end

local function hoverRoutes(pin, wire)
  if pin and pin.pair then
    local related = {}
    for _, route in ipairs(state.routes) do
      if Routing.matchesPin(route, pin.row.track, pin.endName, pin.pair) then
        related[#related + 1] = route
      end
    end
    return related
  end
  if wire then return { wire.route } end
  return {}
end

local function routeHint(routes, pane)
  if #routes == 0 then return end
  local _, height = r.ImGui_CalcTextSize(ctx, 'M')
  local limit = math.max(1, math.min(8, math.floor((pane.b - pane.t - 44) / height)))
  local count = #routes > limit and math.max(1, limit - 1) or #routes
  local lines = {}
  for i = 1, count do lines[i] = routeName(routes[i]) end
  if #routes > count then
    local more = ('+%d more'):format(#routes - count)
    if limit > 1 then lines[#lines + 1] = more
    else lines[1] = lines[1] .. '   ' .. more end
  end
  return table.concat(lines, '\n')
end

local function scrollWhenPatching(pane, scrollable, x, y, now, overPin)
  local direction
  if state.gesture and not overPin and y >= pane.t and y <= pane.b then
    if x >= pane.l - 10 and x <= pane.l + 8 then direction = -1 end
    if x >= pane.r - 8 and x <= pane.r + 10 then direction = 1 end
  end
  if not direction then state.scroll = nil; return end
  local anchor = r.GetMixerScroll()
  local scroll = state.scroll
  if not scroll or scroll.direction ~= direction or scroll.anchor ~= anchor then
    state.scroll = { direction = direction, anchor = anchor, ready = now + 0.40 }
    return
  end
  if now < scroll.ready then return end
  for i, row in ipairs(scrollable) do
    if row.track == anchor then
      local adjacent = scrollable[i + direction]
      local edge = scrollable[#scrollable]
      if adjacent and (direction < 0 or edge.r > pane.r + 2) then
        r.SetMixerScroll(adjacent.track)
        scroll.anchor, scroll.ready = r.GetMixerScroll(), now + 0.23
      end
      return
    end
  end
end

local function previewWire(g, pane, byTrack, shown, x, y, target, picker)
  local fixed = fixedEnd(g)
  local anchor = endpoint(byTrack, g.anchor, g.pair, fixed, picker)
  if not anchor then
    local edge = pane.l + 4
    local known = state.tracks[g.anchor]
    if known and #shown > 0 and known.number > shown[1].number then
      edge = pane.r - 4
    end
    local direction = fixed == 'source' and 1 or -1
    anchor = { x = edge, y = clamp(y + direction * 38, pane.t + 8, pane.b - 5), stub = true }
  end
  local holder = { x = clamp(x, pane.l + 2, pane.r - 2), y = clamp(y, pane.t + 2, pane.b - 2) }
  if accepts(target, g) then holder.x, holder.y = target.x, target.y end
  local a, b = anchor, holder
  if g.endName == 'source' then a, b = holder, anchor end
  local depth = math.min(52, 8 + math.abs(a.x - b.x) * 0.10,
    math.max(5, (pane.b - math.min(a.y, b.y)) * 0.25))
  local style = g.style
  if g.endName == 'destination' and accepts(target, g) then
    style = { color = DESTINATION_COLOR[target.pair], phase = g.style.phase }
  end
  return { source = a, destination = b, route = style, depth = depth, side = 0 }
end

local function overlayCanCapture(mx, my)
  local pointed = r.JS_Window_FromPoint(mx, my)
  for _ = 1, 7 do
    if not pointed then break end
    if pointed == state.pane then return true end
    if (r.JS_Window_GetTitle(pointed) or ''):find(TITLE, 1, true) then return true end
    pointed = r.JS_Window_GetParent(pointed)
  end
  return false
end

local function mixerHasFocus()
  local foreground = r.JS_Window_GetForeground()
  if not foreground then return false end
  local function root(window)
    for _ = 1, 12 do
      local parent = r.JS_Window_GetParent(window)
      if not parent then break end
      window = parent
    end
    return window
  end
  local focusedRoot = root(foreground)
  if focusedRoot == root(state.pane) then return true end
  local title = r.JS_Window_GetTitle(focusedRoot) or ''
  return title:find(TITLE, 1, true) == 1
end

local function overlayBottom(pane, shown, wires, picker, hint)
  if not WINDOWS or state.gesture then return pane.b end
  local bottom = picker and picker.b or pane.t + 26
  if hint then
    local _, lineHeight = r.ImGui_CalcTextSize(ctx, 'M')
    bottom = math.max(bottom, pane.t + 42 + 8 * lineHeight)
  end
  for _, strip in ipairs(shown) do
    bottom = math.max(bottom, strip.source.b + 12, strip.destination.b + 14)
  end
  for _, wire in ipairs(wires) do bottom = math.max(bottom, wire.pathBottom + 10) end
  -- Keep the native surface size stable through small changes in wire sag.
  return math.min(pane.b, pane.t + math.ceil((bottom - pane.t) / 64) * 64)
end

local function frame(now)
  local dt = clamp(now - state.lastFrame, 0, 0.12)
  state.lastFrame = now
  local mx, my = r.GetMousePosition()
  local x, y = r.ImGui_PointConvertNative(ctx, mx, my)
  local mouse = r.JS_Mouse_GetState(1 | 2 | 8 | 16)
  local alt = ((state.previousMouse or 0) | mouse) & 16 ~= 0
  state.previousMouse = mouse

  local pane = r.GetToggleCommandState(MIXER_ACTION) == 1 and findPane(now)
  local project = r.EnumProjects(-1)
  if state.gesture and (not pane or state.gesture.project ~= project) then
    cancelGesture(now)
    if state.gesture and state.gesture.project ~= project then clearGesture(now) end
  end
  if not pane or state.project ~= project then setPicker(nil, now) end
  if not pane then
    input:release()
    return
  end
  refreshRouting(project, now)
  if state.gesture and not state.tracks[state.gesture.anchor] then
    cancelGesture(now)
    if state.gesture then clearGesture(now) end
  end
  if state.escapeOwned then
    local keys = r.JS_VKeys_GetDown(state.keyRead or now)
    state.keyRead = now
    if keys and keys:byte(ESCAPE) == 1 then
      cancelGesture(now)
      setPicker(nil, now)
    end
  end

  local byTrack, shown, scrollable = buildStrips(pane, now)
  local picker = buildPicker(state.picker, pane, byTrack)
  if picker then
    byTrack[picker.track][picker.endName].overflow.open = true
  elseif state.picker then
    setPicker(nil, now)
  end
  local wires = layoutWires(pane, byTrack, picker)
  allocateDepths(wires, pane, dt, now)
  for _, wire in ipairs(wires) do
    traceWire(wire, now)
  end

  local function hit(px, py)
    local pin, kind = pickerHit(picker, px, py)
    if kind then return pin, kind end
    pin, kind = findPin(pane, shown, px, py)
    local onConnector = kind == 'port'
      and (px - pin.x)^2 + (py - pin.y)^2 <= (pin.portRadius + 0.8)^2
    local wire, endName
    if (not kind or kind == 'port') and not onConnector then wire, endName = wireAt(pane, wires, px, py) end
    return pin, kind, wire, endName
  end

  local function handle(button, down, cx, cy, modifiers)
    if not down then return end
    local nx, ny = r.JS_Window_ClientToScreen(state.pane, cx, cy)
    local px, py = r.ImGui_PointConvertNative(ctx, nx, ny)
    local pin, kind, cable, endName = hit(px, py)
    local gesture = state.gesture
    if button == 'right' then
      if not gesture and not state.picker then return false end
      cancelGesture(now)
      setPicker(nil, now)
      return true
    end
    if kind == 'overflow' then
      local open = state.picker
      if open and open.track == pin.row.track and open.endName == pin.endName then
        setPicker(nil, now)
      else
        setPicker({ track = pin.row.track, endName = pin.endName }, now)
      end
      return true
    end
    if kind == 'closePicker' then
      setPicker(nil, now)
      return true
    end
    if kind == 'pickerPanel' then return true end
    if kind ~= 'choice' then setPicker(nil, now) end
    if alt and pin and pin.pair and (kind ~= 'port' or not cable) then
      deletePin(pin, now)
      return true
    end

    if gesture then
      if alt and gesture.route and inside(pane, px, py) then
        if restoreHeld(gesture, now) then
          clearGesture(now)
          deleteRoute(gesture.route, now)
        end
        return true
      elseif pin then
        local shift = mouse & 8 ~= 0 or (modifiers or 0) & 4 ~= 0
        finishGesture(pin, now, shift and not gesture.route)
        return true
      end
      return false
    end
    if (kind == 'label' or kind == 'choice') and not alt then
      startCreate(pin, now)
      return true
    end
    if cable then
      if alt then deleteRoute(cable.route, now)
      else startMove(cable.route, endName, now) end
      return true
    end
    return kind == 'choice'
  end

  local pin, kind, hoveredWire = hit(x, y)
  local onMixer = overlayCanCapture(mx, my)
  if input.window ~= state.pane and now >= (state.nextAttach or 0) then
    if not input:attach(state.pane) then
      state.nextAttach = now + 1.5
      displayStatus('Mixer mouse input is in use by another REAPER action.', now)
    end
  end
  if input.window == state.pane then
    input:dispatch(handle)
    local g = state.gesture
    local left = onMixer and (state.picker and inside(pane, x, y) or kind == 'overflow'
      or g and (pin or g.route and alt and inside(pane, x, y))
      or not g and (kind == 'label' or hoveredWire or alt and pin and pin.pair))
    local right = onMixer and (g or state.picker) and inside(pane, x, y)
    if not input:arm(left, right, mouse) then state.nextAttach = now + 1.5 end
  end

  local gesture = state.gesture
  local hoverPin = onMixer and (kind ~= 'port' or not hoveredWire) and pin
  local related = not gesture and onMixer and hoverRoutes(hoverPin, hoveredWire) or {}
  r.ImGui_SetNextWindowPos(ctx, pane.l, pane.t)
  r.ImGui_SetNextWindowSize(ctx, pane.r - pane.l, overlayBottom(pane, shown, wires, picker, #related > 0 or state.status and now < state.status.expires) - pane.t)
  r.ImGui_PushStyleVar(ctx, r.ImGui_StyleVar_WindowBorderSize(), 0)
  r.ImGui_PushStyleVar(ctx, r.ImGui_StyleVar_WindowPadding(), 0, 0)
  local zOrder = mixerHasFocus() and topMost or 0
  local visible = r.ImGui_Begin(ctx, TITLE .. '##MCP', nil, viewportFlags | zOrder | clickThrough)
  if not visible then
    r.ImGui_PopStyleVar(ctx, 2)
    return
  end

  local selectedKeys = {}
  for _, route in ipairs(related) do selectedKeys[route.key] = true end
  local hasSelection = #related > 0
  local removedKey = gesture and gesture.route and gesture.route.key
  local draw = r.ImGui_GetWindowDrawList(ctx)
  r.ImGui_DrawList_PushClipRect(draw, pane.l, pane.t, pane.r, pane.b, true)
  local function paintWires(pickerOnly)
    local highlighted = {}
    for _, wire in ipairs(wires) do
      if (not pickerOnly or wire.pickerFirst) and wire.route.key ~= removedKey then
        if selectedKeys[wire.route.key] then
          highlighted[#highlighted + 1] = wire
        else
          local flags = hasSelection and FLAG_FAINT or wire.route.muted and FLAG_MUTED or FLAG_NORMAL
          drawWire(draw, wire, now, flags, false, pane, pickerOnly)
        end
      end
    end
    for _, wire in ipairs(highlighted) do
      local flags = wire.route.muted and FLAG_MUTED or FLAG_NORMAL
      drawWire(draw, wire, now, flags, true, pane, pickerOnly)
    end
  end
  local target = gesture and onMixer and pin and pin.pair and pin
  local canDrop = target and accepts(target, gesture)
  local preview = gesture and previewWire(gesture, pane, byTrack, shown, x, y, target, picker)
  drawPinBackgrounds(draw, shown)
  paintWires(false)
  if preview and not picker then drawWire(draw, preview, now, FLAG_NORMAL, true, pane) end
  drawPins(draw, shown, hoverPin, kind, target, canDrop)
  if picker then
    drawPickerPanel(draw, picker)
    r.ImGui_DrawList_PushClipRect(draw, picker.l, picker.t, picker.r, picker.b, true)
    -- Only the short, label-free terminal legs are visible inside the picker.
    paintWires(true)
    drawPickerPins(draw, picker, hoverPin, target, canDrop)
    r.ImGui_DrawList_PopClipRect(draw)
    if preview then drawWire(draw, preview, now, FLAG_NORMAL, true, pane) end
  end

  local status = state.status and now < state.status.expires and state.status.message
  local hint = status or routeHint(related, pane)
  if hint then
    local w, h = r.ImGui_CalcTextSize(ctx, hint)
    local sx, sy = math.max(pane.l + 8, pane.r - w - 12), pane.t + 32
    r.ImGui_DrawList_AddRectFilled(draw, sx - 6, sy - 4, sx + w + 6, sy + h + 4, 0x151B24F5, 4)
    r.ImGui_DrawList_AddText(draw, sx, sy, 0xF4E7DBFF, hint)
  end
  r.ImGui_DrawList_PopClipRect(draw)

  scrollWhenPatching(pane, scrollable, x, y, now, pin or picker and inside(picker, x, y))
  r.ImGui_End(ctx)
  r.ImGui_PopStyleVar(ctx, 2)
end

r.atexit(function()
  input:release()
  if state.gesture then
    local gesture = state.gesture
    if gesture.held then pcall(Routing.restore, r, gesture.held) end
    clearGesture(r.time_precise())
  end
  setPicker(nil, r.time_precise())
end)

local _, _, section, command = r.get_action_context()
if r.set_action_options then r.set_action_options(1) end
if command and command > 0 then
  r.SetToggleCommandState(section, command, 1)
  r.RefreshToolbar2(section, command)
  r.atexit(function()
    r.SetToggleCommandState(section, command, 0)
    r.RefreshToolbar2(section, command)
  end)
end
if r.GetToggleCommandState(MIXER_ACTION) ~= 1 then r.Main_OnCommand(MIXER_ACTION, 0) end

local nextFrame
local function loop()
  local now = r.time_precise()
  if not keepAliveConfig or not nextFrame or now + 0.001 >= nextFrame then
    if keepAliveConfig then
      nextFrame = math.max(now - WINDOWS_FRAME_INTERVAL / 2, nextFrame or now) + WINDOWS_FRAME_INTERVAL
    end
    frame(now)
  else
    -- Touch the context without starting a new ImGui frame.
    r.ImGui_GetConfigVar(ctx, keepAliveConfig)
  end
  r.defer(loop)
end
r.defer(loop)
