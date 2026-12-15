-- @description FERRO_Razor Transients or Sustains
-- @version 0.1.1
-- @author FERRO
-- @about
--   Render one track's media razors to an aligned stereo track.
--   REAPER 7, ReaImGui 0.10. Uses stock JSFX by Michael Gruhn and IXix.
local r = reaper
local title = 'Razor Transients or Sustains'
local modes = {'Transients', 'Sustains'}
local tv, iv = r.GetMediaTrackInfo_Value, r.GetMediaItemInfo_Value
local function check(ok, msg)
  if not ok then error(msg, 0) end
  return ok
end

local function parse(raw)
  local zones = {}
  for entry in raw:gmatch('[^,]+') do
    local a, b, rest = entry:match('^%s*(%S+)%s+(%S+)%s*(.-)%s*$')
    a, b = tonumber(a), tonumber(b)
    if a and b and b > a then
      local guid, bounds = rest:match('^"([^"]*)"%s*(.*)$')
      if rest == '' or guid == '' then
        local y, z = (bounds or ''):match('^(%S+)%s+(%S+)')
        zones[#zones+1] = {a=a,b=b,top=tonumber(y) or 0,bot=tonumber(z) or 1}
      end
    end
  end
  table.sort(zones, function(u,v) return u.a < v.a end)
  return zones
end

local function merge(zones)
  local spans = {}
  for _,z in ipairs(zones) do
    local prev = spans[#spans]
    if prev and z.a <= prev.b + 1e-9 then
      prev.b = math.max(prev.b,z.b)
    else
      spans[#spans+1] = {a=z.a,b=z.b}
    end
  end
  return spans
end

-- A track send hears every playing lane. A partial-height razor is safe
-- only where it covers the playing material on this track.
local function laneCheck(track, zones, spans)
  local mode = tv(track,'I_FREEMODE')
  if mode == 0 then return end
  local n = math.max(1,tv(track,'I_NUMFIXEDLANES'))
  for i=0,r.CountTrackMediaItems(track)-1 do
    local it = r.GetTrackMediaItem(track,i)
    local y, h, playing = 0, 1, true
    if mode == 2 then
      local lane = math.floor(iv(it,'I_FIXEDLANE'))
      y, h = lane/n, 1/n
      playing = tv(track,'C_LANEPLAYS:'..lane) > 0
    else
      y,h = iv(it,'F_FREEMODE_Y'),iv(it,'F_FREEMODE_H')
    end
    if playing and iv(it,'B_MUTE') == 0 then
      local a = iv(it,'D_POSITION')
      local b = a + iv(it,'D_LENGTH')
      for _,s in ipairs(spans) do
        local p, stop = math.max(s.a,a), math.min(s.b,b)
        if p < stop then
          for _,z in ipairs(zones) do
            if z.a <= p+1e-8 and z.top < y+h-1e-6 and z.bot > y+1e-6 then
              p = math.max(p,z.b)
            end
          end
          check(p >= stop-1e-8, 'The razor excludes playing media. Include all playing lanes or solo the lane you want first.')
        end
      end
    end
  end
end

local function scan(project)
  local src, zones, raw
  for i=0,r.CountTracks(project)-1 do
    local t = r.GetTrack(project,i)
    local _,value = r.GetSetMediaTrackInfo_String(t,'P_RAZOREDITS_EXT','',false)
    if value and value ~= '' then
      local found = parse(value)
      if #found > 0 then
        check(not src,'Keep media razor edits on just one track.')
        src,zones,raw = t,found,value
      end
    end
  end
  check(src,'Draw a razor edit over track media first. Envelope-only areas are ignored.')
  check(tv(src,'B_MUTE') == 0,'Unmute the source track before rendering.')
  local spans = merge(zones)
  laneCheck(src,zones,spans)
  local _,name = r.GetTrackName(src)
  local duration = 0
  for _,s in ipairs(spans) do duration = duration + s.b-s.a end
  return {project=project,src=src,raw=raw,spans=spans,name=name,duration=duration}
end

-- All processing is confined to the temporary bus. Set both JSFX pins
-- explicitly so saved user defaults cannot change the routing.
local function effect(t, path, label, params, input, output)
  local fx = r.TrackFX_AddByName(t,'JS: '..path,false,-1)
  if fx < 0 then fx = r.TrackFX_AddByName(t,'JS: '..label,false,-1) end
  check(fx >= 0,'Missing stock effect: JS: '..label)
  r.TrackFX_SetEnabled(t,fx,true)
  for i,v in ipairs(params) do
    check(r.TrackFX_SetParam(t,fx,i-1,v) and math.abs(r.TrackFX_GetParam(t,fx,i-1)-v)<1e-5,
      'Could not configure JS: '..label)
  end
  for id,v in pairs({[':wet']=1,[':delta']=0}) do
    local idx = r.TrackFX_GetParamFromIdent(t,fx,id)
    if idx >= 0 then r.TrackFX_SetParamNormalized(t,fx,idx,v) end
  end
  for pin=0,1 do
    check(r.TrackFX_SetPinMappings(t,fx,0,pin,input << pin,0) and
          r.TrackFX_SetPinMappings(t,fx,1,pin,output << pin,0),'Could not route JS: '..label)
  end
end

local function configure(bus, mode)
  r.SetMediaTrackInfo_Value(bus,'I_NCHAN',6)
  local function invert(input,output)
    effect(bus,'IX/StereoPhaseInvert','Channel Polarity Control',{3},input,output)
  end
  -- Masks for the left sides of pairs 1/2, 3/4 and 5/6 are 1, 4 and 16.
  -- Keep -dry on 5/6. Each stage leaves -(shaped - input) on 1/2.
  if mode == 2 then invert(1,16) end
  for stage=1,2 do
    invert(1,4)
    for pass=1,3 do
      effect(bus,'loser/TransientController','Transient Controller',{-100,0,0},1,1)
    end
    invert(1|4,1)
  end
  if mode == 2 then invert(1|16,1) end -- dry - attacks
end

local function remember(p)
  local state = {tracks={},items={},razors={},cursor=r.GetCursorPositionEx(p)}
  state.a,state.b = r.GetSet_LoopTimeRange2(p,false,false,0,0,false)
  state.l,state.h = r.GetSet_LoopTimeRange2(p,false,true,0,0,false)
  for i=-1,r.CountTracks(p)-1 do
    local t = i==-1 and r.GetMasterTrack(p) or r.GetTrack(p,i)
    if r.IsTrackSelected(t) then state.tracks[#state.tracks+1]=t end
    local _,v = r.GetSetMediaTrackInfo_String(t,'P_RAZOREDITS_EXT','',false)
    if v and v~='' then state.razors[t]=v end
  end
  for i=0,r.CountSelectedMediaItems(p)-1 do
    state.items[#state.items+1]=r.GetSelectedMediaItem(p,i)
  end
  return state
end

local function restore(p,state)
  r.GetSet_LoopTimeRange2(p,true,false,state.a,state.b,false)
  r.GetSet_LoopTimeRange2(p,true,true,state.l,state.h,false)
  if r.GetCursorPositionEx(p) ~= state.cursor then r.SetEditCurPos2(p,state.cursor,false,false) end
  r.SelectAllMediaItems(p,false)
  for _,item in ipairs(state.items) do r.SetMediaItemSelected(item,true) end
  r.SetTrackSelected(r.GetMasterTrack(p),false)
  for i=0,r.CountTracks(p)-1 do r.SetTrackSelected(r.GetTrack(p,i),false) end
  for _,t in ipairs(state.tracks) do r.SetTrackSelected(t,true) end
  for t,raw in pairs(state.razors) do
    local _,v = r.GetSetMediaTrackInfo_String(t,'P_RAZOREDITS_EXT','',false)
    if v ~= raw then r.GetSetMediaTrackInfo_String(t,'P_RAZOREDITS_EXT',raw,true) end
  end
end

local function insert(p,idx,name,owned)
  local count = r.CountTracks(p)
  r.InsertTrackInProject(p,idx,0)
  check(r.CountTracks(p)==count+1,'REAPER could not create a track.')
  local t = r.GetTrack(p,idx)
  owned[t] = true
  r.GetSetMediaTrackInfo_String(t,'P_NAME',name,true)
  for k,v in pairs({D_VOL=1,D_PAN=0,D_PANLAW=1,I_PANMODE=3,B_MUTE=0,B_PHASE=0,
                     I_RECARM=0,I_FXEN=1,I_FREEMODE=0}) do
    r.SetMediaTrackInfo_Value(t,k,v)
  end
  return t
end

local function connect(src,bus)
  local send = r.CreateTrackSend(src,bus)
  check(send>=0,'Could not route the source to the render track.')
  for key,val in pairs({I_SENDMODE=0,I_SRCCHAN=0,I_DSTCHAN=0,I_MIDIFLAGS=31,
                         D_VOL=1,D_PAN=0,D_PANLAW=1,B_PHASE=0,B_MUTE=0,B_MONO=0}) do
    check(r.SetTrackSendInfo_Value(src,0,send,key,val),'Could not set send '..key)
  end
end

local function stem(p,bus,span,owned)
  -- Warm up the envelopes when a razor starts inside a sound.
  local start = math.min(span.a,math.max(0,span.a-0.25))
  r.SetMediaTrackInfo_Value(bus,'B_MUTE',0)
  r.SetOnlyTrackSelected(bus)
  r.SetTrackSelected(r.GetMasterTrack(p),false)
  r.GetSet_LoopTimeRange2(p,true,false,start,span.b,false)
  local a,b = r.GetSet_LoopTimeRange2(p,false,false,0,0,false)
  check(math.abs(a-start)<1e-7 and math.abs(b-span.b)<1e-7,
    'REAPER could not set the render range. Check the time selection lock.')
  local before = {}
  for i=0,r.CountTracks(p)-1 do
    local t = r.GetTrack(p,i)
    before[t]=true
    check(r.IsTrackSelected(t)==(t==bus),'Cannot isolate the temporary track for rendering.')
  end
  r.Main_OnCommandEx(41716,0,p) -- Selected area, stereo post-fader stem, mute bus
  local track
  for i=0,r.CountTracks(p)-1 do
    local t = r.GetTrack(p,i)
    if not before[t] then
      check(not track,'REAPER created multiple stem tracks unexpectedly.')
      track = t
      owned[t]=true
    end
  end
  check(track and r.CountTrackMediaItems(track)==1,'Render cancelled or no stereo stem returned.')
  local item = r.GetTrackMediaItem(track,0)
  local take = r.GetActiveTake(item)
  check(take and not r.TakeIsMIDI(take),'REAPER returned no audio take.')
  local pos,len = iv(item,'D_POSITION'),iv(item,'D_LENGTH')
  local sr = r.GetMediaSourceSampleRate(r.GetMediaItemTake_Source(take))
  local tol = 1.1/math.max(8000,sr)
  check(math.abs(pos-start)<=tol and pos+len>=span.b-tol,
    'Unexpected stem boundaries. Check the time selection lock and stem settings.')
  local offset = r.GetMediaItemTakeInfo_Value(take,'D_STARTOFFS') + math.max(0,span.a-pos)
  check(r.SetMediaItemTakeInfo_Value(take,'D_STARTOFFS',offset),
    'Could not trim the detector lead-in.')
  for k,v in pairs({B_LOOPSRC=0,D_FADEINLEN=0,D_FADEOUTLEN=0,
                     D_FADEINLEN_AUTO=-1,D_FADEOUTLEN_AUTO=-1,D_SNAPOFFSET=0}) do
    r.SetMediaItemInfo_Value(item,k,v)
  end
  check(r.SetMediaItemPosition(item,span.a,false) and
        r.SetMediaItemLength(item,span.b-span.a,false),'Could not trim the stem to the razor.')
  check(math.abs(iv(item,'D_POSITION')-span.a)<tol and
        math.abs(iv(item,'D_LENGTH')-(span.b-span.a))<tol and
        math.abs(r.GetMediaItemTakeInfo_Value(take,'D_STARTOFFS')-offset)<tol,
    'Could not verify the trimmed stem position.')
  return track,item,take
end

local function render(job,mode)
  local p,src = job.project,job.src
  check(r.EnumProjects(-1,'')==p,'The project changed. Run the action again.')
  local now = scan(p)
  check(src==now.src and now.raw==job.raw,'The razor edits changed. Run the action again.')
  check((r.GetPlayStateEx(p)&4)==0,'Finish recording before rendering.')
  local state,owned = remember(p),{}
  local name = now.name..' - '..modes[mode]
  local out, bus
  r.Undo_BeginBlock2(p)
  r.PreventUIRefresh(1)
  local ok,msg = pcall(function()
    bus = insert(p,r.CountTracks(p),name,owned)
    r.SetMediaTrackInfo_Value(bus,'B_MAINSEND',0)
    configure(bus,mode)
    connect(src,bus)
    -- Above the source keeps both tracks at the same folder depth, including
    -- when the source opens a folder or closes several nested folders.
    out = insert(p,math.floor(tv(src,'IP_TRACKNUMBER'))-1,name,owned)
    r.SetMediaTrackInfo_Value(out,'B_MAINSEND',1)
    for i,span in ipairs(job.spans) do
      local tmp,item,take = stem(p,bus,span,owned)
      check(r.MoveMediaItemToTrack(item,out),'Could not move the stem to its output track.')
      r.GetSetMediaItemTakeInfo_String(take,'P_NAME',name..(#job.spans>1 and (' '..i) or ''),true)
      r.UpdateItemInProject(item)
      r.DeleteTrack(tmp)
      owned[tmp]=nil
    end
    owned[out]=nil
  end)
  local clean,why = pcall(function()
    for t in pairs(owned) do
      if r.ValidatePtr2(p,t,'MediaTrack*') then r.DeleteTrack(t) end
    end
    restore(p,state)
  end)
  r.PreventUIRefresh(-1)
  r.TrackList_AdjustWindows(false)
  r.UpdateArrange()
  r.Undo_EndBlock2(p,ok and ('ferro [c] - Render razor '..modes[mode]) or (title..' (cancelled)'),-1)
  check(clean,'Check project state after cleanup: '..tostring(why))
  check(ok,msg)
end

local loaded,ui = pcall(function()
  return dofile(r.ImGui_GetBuiltinPath()..'/imgui.lua')('0.10')
end)
if not loaded then
  r.ShowConsoleMsg(title..' requires ReaImGui 0.10 or newer. Install it via ReaPack and restart REAPER.\n')
  return
end
local ctx = ui.CreateContext('ferro [c] - '..title)
local mx,my = r.GetMousePosition()
local valid,job = pcall(scan,r.EnumProjects(-1,''))
local flags = ui.WindowFlags_AlwaysAutoResize | ui.WindowFlags_NoDocking |
              ui.WindowFlags_NoSavedSettings | ui.WindowFlags_NoCollapse
local function choice(mode,width,unit)
  local accent = mode==1 and 0xFFB378FF or 0x6CDECCFF
  local pressed = ui.Button(ctx,'##'..modes[mode],width,unit*3.35)
  local x,y = ui.GetItemRectMin(ctx)
  local dl = ui.GetWindowDrawList(ctx)
  local mid = y+unit*1.675
  local function text(xpos,color,str)
    local _,height = ui.CalcTextSize(ctx,str)
    ui.DrawList_AddText(dl,xpos,mid-height/2,color,str)
  end
  text(x+unit,accent,tostring(mode))
  text(x+unit*2.7,0xF3F6FAFF,modes[mode])
  local x0 = x+width-unit*7.9
  for i=0,33 do
    local t = i/33
    local env = mode==1 and math.exp(-6*t) or (1-math.exp(-12*t))*math.exp(-1.6*t)
    local size = unit*(0.055+env*(0.74+0.25*math.cos(i*2.4)))
    local px = x0+unit*i*0.205
    ui.DrawList_AddLine(dl,px,mid-size,px,mid+size,accent,unit*0.112)
  end
  return pressed
end

local function frame()
  local unit = ui.GetFontSize(ctx)
  local width = unit*23
  local x,y = ui.PointConvertNative(ctx,mx,my)
  ui.SetNextWindowPos(ctx,x,y,ui.Cond_Appearing,0.5,0.5)
  ui.PushStyleVar(ctx,ui.StyleVar_WindowPadding,unit,unit*0.88)
  ui.PushStyleVar(ctx,ui.StyleVar_FrameRounding,unit*0.42)
  ui.PushStyleVar(ctx,ui.StyleVar_ItemSpacing,unit*0.5,unit*0.55)
  ui.PushStyleColor(ctx,ui.Col_WindowBg,0x16191FFF)
  ui.PushStyleColor(ctx,ui.Col_TitleBgActive,0x20252EFF)
  ui.PushStyleColor(ctx,ui.Col_Button,0x292F39FF)
  ui.PushStyleColor(ctx,ui.Col_ButtonHovered,0x3B4757FF)
  ui.PushStyleColor(ctx,ui.Col_ButtonActive,0x465567FF)
  ui.PushStyleColor(ctx,ui.Col_Text,0xF3F6FAFF)
  local visible,open = ui.Begin(ctx,title,true,flags)
  local selected
  if visible then
    local function key(k) return ui.IsKeyPressed(ctx,k,false) end
    if key(ui.Key_Escape) then open=false end
    ui.PushTextWrapPos(ctx,ui.GetCursorPosX(ctx)+width)
    if valid then
      ui.Text(ctx,job.name)
      local count = #job.spans
      ui.TextColored(ctx,0xB1BDCCFF,('%d %s    /    %.3f s    /    Stereo'):format(
        count,count==1 and 'area' or 'areas',job.duration))
      if choice(1,width,unit) or key(ui.Key_1) or key(ui.Key_Keypad1) then selected=1 end
      if choice(2,width,unit) or key(ui.Key_2) or key(ui.Key_Keypad2) then selected=2 end
      ui.TextColored(ctx,0xA2B0C1FF,'New track above source     ·     Esc to cancel')
    else
      ui.TextWrapped(ctx,tostring(job))
      if ui.Button(ctx,'Close',width,unit*2.4) or key(ui.Key_Enter) then open=false end
    end
    ui.PopTextWrapPos(ctx)
    ui.End(ctx)
  end
  ui.PopStyleColor(ctx,6)
  ui.PopStyleVar(ctx,3)
  if not open then return end
  if selected then
    -- Let ReaImGui finish this frame before REAPER opens the render dialog.
    r.defer(function()
      local success,err = pcall(render,job,selected)
      if success then return end
      valid,job=false,err
      r.defer(frame)
    end)
  else
    r.defer(frame)
  end
end
r.defer(frame)
