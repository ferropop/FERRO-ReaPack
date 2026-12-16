local Routing = { MAX_PAIR = 32 }

local mapping = { 'I_SRCCHAN', 'I_DSTCHAN' }
local properties = { 'B_MUTE', 'B_PHASE', 'B_MONO', 'D_VOL', 'D_PAN', 'D_PANLAW',
  'I_SENDMODE', 'I_AUTOMODE', 'I_MIDIFLAGS' }
local envelopes = { '<VOLENV', '<PANENV', '<MUTEENV' }

local function read(r, track, index, parm)
  return r.GetTrackSendInfo_Value(track, 0, index, parm)
end

local function validPair(value)
  return type(value) == 'number' and value >= 1 and value <= Routing.MAX_PAIR and value % 1 == 0
end

local function pair(channels)
  if channels and channels >= 0 and channels < Routing.MAX_PAIR * 2 and channels % 2 == 0 then
    return channels // 2 + 1
  end
end

function Routing.read(r, source, index)
  local dst = read(r, source, index, 'P_DESTTRACK')
  local srcPair = pair(read(r, source, index, mapping[1]))
  local dstPair = pair(read(r, source, index, mapping[2]))
  if dst and srcPair and dstPair then
    return { source = source, destination = dst, index = index, srcPair = srcPair,
      dstPair = dstPair, muted = read(r, source, index, 'B_MUTE') == 1 }
  end
end

local function receiveEnvelope(r, route)
  for _, name in ipairs(envelopes) do
    local env = read(r, route.source, route.index, 'P_ENV:' .. name)
    if env and env ~= 0 then return env end
  end
end

-- The native send API can't change track endpoints or create send envelopes.
-- For an automated send, keep its complete AUXRECV block and envelope IDs.
local function scanReceives(chunk)
  local ranges, depth, open, trackClose = {}, 0, nil, nil
  for first, line, after in chunk:gmatch('()([^\n]*)\n()') do
    local body = line:match('^%s*(.-)%s*$')
    if depth == 1 then
      local trackIndex = body:match('^AUXRECV%s+(-?%d+)%s')
      if trackIndex then
        open = { first = first, after = after, index = tonumber(trackIndex) }
        ranges[#ranges + 1] = open
      elseif open and body:match('^AUXRECV_[%w_]+') then
        open.after = after
      else
        local tag = body:match('^<([%w_]+)')
        if not (tag and tag:match('^AUX%u+ENV%d*$')) then open = nil end
      end
      if body == '>' then trackClose = first end
    end
    if body:sub(1,1) == '<' then
      depth = depth + 1
    elseif body == '>' then
      depth = depth - 1
      if depth == 1 and open then open.after = after end
    end
  end
  if depth ~= 0 or not trackClose then return end
  return ranges, trackClose
end

local function moveAutomated(r, route, env, newSource, newDestination, srcChannel, dstChannel)
  local oldDestination = route.destination
  local receiveIndex = r.GetEnvelopeInfo_Value(env, 'I_RECV_IDX')
  local sourceIndex = math.floor(r.GetMediaTrackInfo_Value(route.source, 'IP_TRACKNUMBER')) - 1
  local ok, original = r.GetTrackStateChunk(oldDestination, '', false)
  if not ok then return false, 'REAPER could not read the automated receive.' end
  local ranges = scanReceives(original)
  local range = ranges and ranges[receiveIndex]
  if not range or range.index ~= sourceIndex then
    return false, 'REAPER could not identify the automated receive.'
  end

  local block = original:sub(range.first, range.after - 1)
  -- REAPER may return a placeholder envelope pointer for a send without a saved envelope.
  if not block:match('\n%s*<AUX%u+ENV') then return nil end
  local guid = block:match('\n%s*EGUID%s+(%b{})')
  if not guid then return false, 'REAPER could not identify the saved send envelope.' end
  local oldHeader, body = block:match('^([^\n]+)(\n.*)$')
  local tokens = {}
  for token in oldHeader:gmatch('%S+') do tokens[#tokens + 1] = token end
  -- AUXRECV source index, mode, gain, pan, mute, mono, polarity, source channels, destination channels.
  if #tokens < 10 or tonumber(tokens[9]) ~= (route.srcPair - 1) * 2
      or tonumber(tokens[10]) ~= (route.dstPair - 1) * 2 then
    return false, 'The automated receive uses an unsupported routing format.'
  end
  local newSourceIndex = math.floor(r.GetMediaTrackInfo_Value(newSource, 'IP_TRACKNUMBER')) - 1
  tokens[2], tokens[9], tokens[10] = newSourceIndex, srcChannel, dstChannel
  local changed = (oldHeader:match('^%s*') or '') .. table.concat(tokens, ' ') .. body
  local before, rest = original:sub(1, range.first - 1), original:sub(range.after)
  local sameDestination = newDestination == oldDestination
  local targetOriginal, targetChanged
  if not sameDestination then
    ok, targetOriginal = r.GetTrackStateChunk(newDestination, '', false)
    local targetRanges, close
    if ok then targetRanges, close = scanReceives(targetOriginal) end
    if not close then return false, 'REAPER could not read the destination receive list.' end
    local last = targetRanges[#targetRanges]
    local insert = last and last.after or close
    targetChanged = targetOriginal:sub(1, insert - 1) .. changed .. targetOriginal:sub(insert)
  end

  local originalChanged = before .. (sameDestination and changed or '') .. rest

  local sourceWritten = r.SetTrackStateChunk(oldDestination, originalChanged, false)
  local targetWritten = sourceWritten and (sameDestination or r.SetTrackStateChunk(newDestination, targetChanged, false))
  if targetWritten then
    for i = 0, r.GetTrackNumSends(newSource, 0) - 1 do
      local endpoint = Routing.read(r, newSource, i)
      if endpoint and endpoint.destination == newDestination and (endpoint.srcPair - 1) * 2 == srcChannel
          and (endpoint.dstPair - 1) * 2 == dstChannel then
        local movedEnvelope = read(r, newSource, i, 'P_ENV:' .. guid)
        if movedEnvelope and movedEnvelope ~= 0 then return true end
        for _, name in ipairs(envelopes) do
          local candidate = read(r, newSource, i, 'P_ENV:' .. name)
          if candidate and candidate ~= 0 then
            local _, id = r.GetSetEnvelopeInfo_String(candidate, 'GUID', '', false)
            if id == guid then return true end
          end
        end
      end
    end
  end

  local targetRestored = sameDestination or r.SetTrackStateChunk(newDestination, targetOriginal, false)
  local sourceRestored = r.SetTrackStateChunk(oldDestination, original, false)
  if not (sourceRestored and targetRestored) then
    return false, 'REAPER could not restore the receive. Use Undo to restore the project.', true
  end
  return false, 'REAPER did not verify the moved automation. The original receive was restored.'
end

local function set(r, track, index, parm, value)
  if read(r, track, index, parm) == value then return true end
  if not r.SetTrackSendInfo_Value(track, 0, index, parm, value) then return false end
  local stored = read(r, track, index, parm)
  return type(stored) == 'number' and math.abs(stored - value) < 1e-7
end

local function currentRoute(r, project, route)
  if not (r.ValidatePtr2(project, route.source, 'MediaTrack*')
      and r.ValidatePtr2(project, route.destination, 'MediaTrack*')) then return false end
  local current = Routing.read(r, route.source, route.index)
  return current and current.destination == route.destination and current.srcPair == route.srcPair
      and current.dstPair == route.dstPair
end

local function updateRouting(r)
  r.TrackList_AdjustWindows(false)
  r.UpdateArrange()
end

function Routing.create(r, project, source, srcPair, dest, dstPair)
  if not (validPair(srcPair) and validPair(dstPair)) then return false, 'Choose a stereo pair within channels 1–64.' end
  if source == dest or project ~= r.EnumProjects(-1)
      or not r.ValidatePtr2(project, source, 'MediaTrack*')
      or not r.ValidatePtr2(project, dest, 'MediaTrack*') then
    return false, 'Choose an IN and an OUT on different tracks.'
  end
  local srcCount, dstCount = r.GetMediaTrackInfo_Value(source, 'I_NCHAN'), r.GetMediaTrackInfo_Value(dest, 'I_NCHAN')
  local function openPair(track, count, needed)
    return count >= needed or (r.SetMediaTrackInfo_Value(track, 'I_NCHAN', needed)
      and r.GetMediaTrackInfo_Value(track, 'I_NCHAN') >= needed)
  end
  r.Undo_BeginBlock2(project)
  r.PreventUIRefresh(1)
  local index, completed, partial
  local ok = pcall(function()
    if openPair(source, srcCount, srcPair * 2) and openPair(dest, dstCount, dstPair * 2) then
      index = r.CreateTrackSend(source, dest)
      if index >= 0 then
        local mute = read(r, source, index, 'B_MUTE')
        local midi = math.floor(read(r, source, index, 'I_MIDIFLAGS'))
        completed = set(r, source, index, 'B_MUTE', 1)
            and set(r, source, index, mapping[1], (srcPair - 1) * 2)
            and set(r, source, index, mapping[2], (dstPair - 1) * 2)
            and set(r, source, index, 'I_MIDIFLAGS', (midi & ~31) | 31)
            and set(r, source, index, 'B_MUTE', mute)
      end
    end
  end)
  if not completed then
    local restored, clean = pcall(function()
      if index and index >= 0 and not r.RemoveTrackSend(source, 0, index) then return false end
      local srcRestored = srcPair * 2 <= srcCount or r.SetMediaTrackInfo_Value(source, 'I_NCHAN', srcCount)
      local dstRestored = dstPair * 2 <= dstCount or r.SetMediaTrackInfo_Value(dest, 'I_NCHAN', dstCount)
      return srcRestored and dstRestored
    end)
    partial = not (restored and clean)
  end
  r.PreventUIRefresh(-1)
  updateRouting(r)
  r.Undo_EndBlock2(project, 'CABLEsends: Create stereo send', (completed or partial) and -1 or 0)
  if completed then return true end
  if partial then return false, 'REAPER could not clean up the new send. Use Undo to restore the project.' end
  return false, ok and 'REAPER rejected the new stereo send.' or 'REAPER hit an error creating the stereo send.'
end

local function deleteRoutes(r, project, routes, description)
  if project ~= r.EnumProjects(-1) then return false, 'The active project changed.' end
  for _, route in ipairs(routes) do
    if not currentRoute(r, project, route) then return false, 'A send changed before it could be deleted.' end
  end
  if #routes == 0 then return true end
  -- Removing a send shifts every greater index on the same source track.
  -- Descending order also works when equal indices belong to different tracks.
  table.sort(routes, function(a, b) return a.index > b.index end)
  r.Undo_BeginBlock2(project)
  r.PreventUIRefresh(1)
  local removed = 0
  for _, route in ipairs(routes) do
    local ok, didRemove = pcall(r.RemoveTrackSend, route.source, 0, route.index)
    if not ok or not didRemove then break end
    removed = removed + 1
  end
  r.PreventUIRefresh(-1)
  if removed > 0 then updateRouting(r) end
  r.Undo_EndBlock2(project, description, removed > 0 and -1 or 0)
  if removed == #routes then return true end
  if removed > 0 then return false, 'REAPER removed some sends. Undo restores the group.' end
  return false, 'REAPER could not delete the send.'
end

function Routing.delete(r, project, route)
  return deleteRoutes(r, project, {route}, 'CABLEsends: Delete stereo send')
end

function Routing.matchesPin(route, track, endName, pairIndex)
  if endName == 'source' then return route.source == track and route.srcPair == pairIndex end
  return route.destination == track and route.dstPair == pairIndex
end

function Routing.deletePin(r, project, track, endName, pairIndex)
  if project ~= r.EnumProjects(-1) or not r.ValidatePtr2(project, track, 'MediaTrack*')
      or not validPair(pairIndex) then return false, 'The pin is no longer available.' end
  local routes = {}
  local function collect(source)
    for index = 0, r.GetTrackNumSends(source, 0) - 1 do
      local route = Routing.read(r, source, index)
      if route and Routing.matchesPin(route, track, endName, pairIndex) then routes[#routes + 1] = route end
    end
  end
  if endName == 'source' then
    collect(track)
  else
    for i = 0, r.CountTracks(project) - 1 do collect(r.GetTrack(project, i)) end
  end
  return deleteRoutes(r, project, routes, 'CABLEsends: Delete pin connections')
end

-- Leave the receive slot and its automation in place while both signal paths
-- are disabled. Finish or cancel by restoring those exact channel settings.
function Routing.hold(r, project, route)
  if project ~= r.EnumProjects(-1) or not currentRoute(r, project, route) then
    return nil, 'The send changed before it could be picked up.'
  end
  local source, index = route.source, route.index
  local midi = math.floor(read(r, source, index, 'I_MIDIFLAGS'))
  local disabledMidi = (midi & ~31) | 31
  local src = (route.srcPair - 1) * 2
  local held = { project = project, route = route, midi = midi, disabledMidi = disabledMidi,
    sourceChan = src, token = receiveEnvelope(r, route), count = r.GetTrackNumSends(source, 0) }
  if set(r, source, index, 'I_MIDIFLAGS', disabledMidi) and set(r, source, index, mapping[1], -1) then
    updateRouting(r)
    return held
  end
  local restoredMIDI = set(r, source, index, 'I_MIDIFLAGS', midi)
  local restoredAudio = set(r, source, index, mapping[1], src)
  updateRouting(r)
  if not (restoredMIDI and restoredAudio) then
    return held, 'REAPER needs another attempt to restore this send. Press Escape to retry.'
  end
  return nil, 'REAPER could not disconnect the send.'
end

function Routing.restore(r, held)
  local route, project = held.route, held.project
  local source = route.source
  if not (r.ValidatePtr2(project, source, 'MediaTrack*')
      and r.ValidatePtr2(project, route.destination, 'MediaTrack*')) then
    return false, 'The original tracks are no longer available.'
  end
  local count = r.GetTrackNumSends(source, 0)
  local function matches(i)
    if i < 0 or i >= count then return false end
    local audio = read(r, source, i, mapping[1])
    local midi = read(r, source, i, 'I_MIDIFLAGS')
    if read(r, source, i, 'P_DESTTRACK') ~= route.destination
        or read(r, source, i, mapping[2]) ~= (route.dstPair - 1) * 2
        or (audio ~= -1 and audio ~= held.sourceChan)
        or (midi ~= held.disabledMidi and midi ~= held.midi) then return false end
    return not held.token or receiveEnvelope(r, { source = source, index = i }) == held.token
  end
  local index
  if matches(route.index) and (held.token or count == held.count) then
    index = route.index
  elseif held.token then
    for i = 0, count - 1 do
      if matches(i) then index = i; break end
    end
  end
  if not index then return false, 'The detached send changed in REAPER.' end
  local midi = set(r, source, index, 'I_MIDIFLAGS', held.midi)
  local audio = set(r, source, index, mapping[1], held.sourceChan)
  updateRouting(r)
  if not (midi and audio) then return false, 'REAPER could not reconnect the send.' end
  route.index = index
  return true
end

local function changeRouting(r, route, source, dest, srcChannel, dstChannel, endName)
  local index = route.index
  if source == route.source and dest == route.destination then
    local field = endName == 'source' and mapping[1] or mapping[2]
    local channel = endName == 'source' and srcChannel or dstChannel
    if set(r, source, index, field, channel) then return true end
    local original = ((endName == 'source' and route.srcPair or route.dstPair) - 1) * 2
    if set(r, source, index, field, original) then return false, 'REAPER rejected the stereo pair.' end
    return false, 'REAPER could not restore the channel mapping. Use Undo to restore it.', true
  end

  local env = receiveEnvelope(r, route)
  if env then
    local changed, detail, incomplete = moveAutomated(r, route, env, source, dest, srcChannel, dstChannel)
    if changed ~= nil then return changed, detail, incomplete end
  end

  local original = {}
  for _, parm in ipairs(properties) do original[parm] = read(r, route.source, index, parm) end
  local newIndex = r.CreateTrackSend(source, dest)
  if newIndex < 0 then return false, 'REAPER could not create the replacement send.' end

  -- Silence the replacement until its channel map and settings are ready.
  local copied = set(r, source, newIndex, 'B_MUTE', 1)
      and set(r, source, newIndex, mapping[1], srcChannel)
      and set(r, source, newIndex, mapping[2], dstChannel)
  for _, parm in ipairs(properties) do
    if parm ~= 'B_MUTE' and copied then copied = set(r, source, newIndex, parm, original[parm]) end
  end
  local oldIndex = index
  if source == route.source then
    -- CreateTrackSend may insert a send before the original in source order.
    -- The target track changed, so the index returned for the new send is distinct.
    if newIndex <= oldIndex then oldIndex = oldIndex + 1 end
  end
  if copied then
    local old = Routing.read(r, route.source, oldIndex)
    copied = old and old.destination == route.destination and old.srcPair == route.srcPair
        and old.dstPair == route.dstPair and set(r, source, newIndex, 'B_MUTE', original.B_MUTE)
  end
  if copied and r.RemoveTrackSend(route.source, 0, oldIndex) then return true end

  if not r.RemoveTrackSend(source, 0, newIndex) then
    return false, 'REAPER could not clean up the replacement send. Use Undo to restore the project.', true
  end
  return false, 'REAPER could not copy the send settings. The original send is still in place.'
end

function Routing.move(r, project, route, endName, target, targetPair)
  if not validPair(targetPair) then return false, 'Choose a stereo pair within channels 1–64.' end
  if project ~= r.EnumProjects(-1) then return false, 'The active project changed.' end
  if not r.ValidatePtr2(project, target, 'MediaTrack*') or not currentRoute(r, project, route) then
    return false, 'The send or one of its tracks changed while it was detached.'
  end

  local isSource = endName == 'source'
  if (isSource and target == route.destination) or (not isSource and target == route.source) then
    return false, 'Choose a pin on a different track from the fixed end.'
  end
  local originalPair = isSource and route.srcPair or route.dstPair
  if target == route[endName] and targetPair == originalPair then return true end

  local source = isSource and target or route.source
  local dest = isSource and route.destination or target
  local srcChannel = ((isSource and targetPair or route.srcPair) - 1) * 2
  local dstChannel = ((isSource and route.dstPair or targetPair) - 1) * 2
  local oldChannels = r.GetMediaTrackInfo_Value(target, 'I_NCHAN')
  local needsChannels = oldChannels < targetPair * 2

  r.Undo_BeginBlock2(project)
  r.PreventUIRefresh(1)
  local callOK, ok, message, incomplete = pcall(function()
    local changed, detail, partial
    if needsChannels and (not r.SetMediaTrackInfo_Value(target, 'I_NCHAN', targetPair * 2)
        or r.GetMediaTrackInfo_Value(target, 'I_NCHAN') < targetPair * 2) then
      changed, detail = false, 'REAPER could not open that stereo pair.'
    else
      changed, detail, partial = changeRouting(r, route, source, dest, srcChannel, dstChannel, endName)
    end
    if not changed and needsChannels and not partial
        and not r.SetMediaTrackInfo_Value(target, 'I_NCHAN', oldChannels) then
      detail, partial = 'REAPER could not restore the track channel count. Use Undo to restore it.', true
    end
    return changed, detail, partial
  end)
  r.PreventUIRefresh(-1)
  updateRouting(r)
  r.Undo_EndBlock2(project, 'CABLEsends: Move stereo send', (not callOK or ok or incomplete) and -1 or 0)
  if not callOK then return false, 'REAPER hit a routing error. Use Undo to restore the project.' end
  return ok, message
end

return Routing
