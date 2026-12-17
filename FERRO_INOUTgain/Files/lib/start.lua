local R=reaper
local root=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])lib[\\/]')
local title='FERRO_INOUTgain'
local build='0.5.0'
local A={build=build}
function A.active(on)
  if on then
    R.SetExtState(title,'panel_v2',root,false)
    R.SetExtState(title,'panel_build',build,false)
    R.SetExtState('ferro_window_buddies','inout_panel',title,false)
  else
    R.DeleteExtState(title,'panel_v2',false)
    R.DeleteExtState(title,'panel_build',false)
    if R.GetExtState('ferro_window_buddies','inout_panel')==title then
      R.DeleteExtState('ferro_window_buddies','inout_panel',false)
    end
  end
end
function A.check()
  if not R.GetThingFromPoint or not R.JS_Window_AddressFromHandle or not R.JS_Window_HandleFromAddress or not R.ImGui_GetBuiltinPath or not R.JS_Window_GetRect or not R.JS_Window_GetViewportFromRect or
     not R.JS_Window_IsChild or not R.JS_Window_FromPoint or not R.JS_Window_IsWindow or not R.JS_Window_IsVisible then
    R.MB('Install ReaImGui and js_ReaScriptAPI via ReaPack, then restart REAPER.',title,0)
    return
  end
  local ok,I=pcall(function() return dofile(R.ImGui_GetBuiltinPath()..'/imgui.lua')('0.10') end)
  if not ok then R.MB('Update ReaImGui to 0.10 or later.\n'..tostring(I),title,0); return end
  if not R.file_exists(R.GetResourcePath()..'/Effects/FERRO/FERRO_INOUTgain/FERRO_INOUTgain.jsfx') then
    R.MB('Reinstall FERRO_INOUTgain in ReaPack. Its bundled JSFX is missing.',title,0)
    return
  end
  return I
end

-- The shortcut is a one-shot action, independent of the deferred controller.
-- Pass identity across script instances, never a cached FX index.
local function send(b,panel)
  local address=b.hwnd and R.JS_Window_AddressFromHandle(b.hwnd) or 0
  R.SetExtState(panel,'reveal_v2',table.concat({R.GetTrackGUID(b.track),b.id,b.kind,
    ('%.0f'):format(address)},'|'),false)
end
function A.request()
  local raw=R.GetExtState(title,'reveal_v2')
  if raw=='' then return end
  R.DeleteExtState(title,'reveal_v2',false)
  local tid,id,kind,address=raw:match('^([^|]+)|([^|]+)|([^|]+)|(.+)$')
  if not tid then return end
  for k=-1,R.CountTracks(0)-1 do
    local t=k==-1 and R.GetMasterTrack(0) or R.GetTrack(0,k)
    if R.GetTrackGUID(t)==tid then
      local h=tonumber(address)
      return {project=R.EnumProjects(-1,''),track=t,id=id,kind=kind,
        hwnd=h and h~=0 and R.JS_Window_HandleFromAddress(h) or nil}
    end
  end
end
function A.enable(mode)
  if not A.check() then return end
  local G=dofile(root..'lib/gain.lua')
  local b,err=G.focused()
  if not b then R.MB(err,title,0);return end
  local cmd
  local running=R.GetExtState(title,'panel_v2')==root
  local stale=running and R.GetExtState(title,'panel_build')~=build
  -- The manual startup panel and the FERRO shortcut can share the same
  -- controller. Avoid starting a competing copy over the same editor.
  local peer=R.GetExtState('ferro_window_buddies','inout_panel')
  if not running and peer~='' and peer~=title and R.GetExtState(peer,'panel_build')==build
      and R.GetExtState(peer,'panel_v2')~='' then
    local ok,msg=G.add(b,mode)
    if ok then send(b,peer) else R.MB(msg,title,0) end
    return
  end
  if not running or stale then
    cmd=R.AddRemoveReaScript(true,0,root..title..' - Panel.lua',true)
    if cmd==0 then R.MB('Cannot register the INOUTgain panel.',title,0);return end
  end
  local ok,msg=G.add(b,mode)
  if not ok then R.MB(msg,title,0);return end
  -- A deferred Lua action retains its original modules even after an update.
  -- Relaunch only this installation's old panel, once its exit handler ran.
  local function reveal()
    send(b,title)
    if cmd and R.GetToggleCommandStateEx(0,cmd)~=1 then R.Main_OnCommand(cmd,0) end
  end
  if stale and R.GetToggleCommandStateEx(0,cmd)==1 then
    R.Main_OnCommand(cmd,0)
    local deadline=R.time_precise()+1
    local function resume()
      if R.GetToggleCommandStateEx(0,cmd)~=1 or R.GetExtState(title,'panel_build')==build then
        if G.valid(b) then reveal() end
      elseif R.time_precise()<deadline then R.defer(resume)
      else R.MB('Stop INOUTgain - Panel once and press your shortcut again.',title,0) end
    end
    R.defer(resume)
  else reveal() end
end
return A
