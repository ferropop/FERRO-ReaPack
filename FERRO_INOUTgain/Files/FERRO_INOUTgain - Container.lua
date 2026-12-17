-- @description FERRO_INOUTgain - Container
-- @version 0.5.0
-- @author FERRO
local root=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
local C=dofile(root..'lib/common.lua')
if not C or not C.app.check() then return end
local R=reaper
local function fail(msg) R.MB(tostring(msg),C.title,0) end
if not C.U.editorFloat then return fail('Update INOUTgain to 0.5.0 for floating editor support.') end
local cmd=R.AddRemoveReaScript(true,0,root..C.title..' - Follow.lua',true)
if cmd==0 then return fail('Could not register the container focus action.') end
local resumePanel=C.panel()
-- A deferred Follow action keeps its old code across a disk upgrade.
-- Reload an older observer once when the main action runs.
local function running() return R.GetToggleCommandStateEx(0,cmd)==1 end
local function stale() return R.GetExtState(C.title,'follow_build')~=C.build end
if running() and stale() then R.Main_OnCommand(cmd,0) end
local deadline=R.time_precise()+1
local started=false
local function finish(initial)
  if not started and not running() then
    started=true
    R.Main_OnCommand(cmd,0)
  end
  if resumePanel and resumePanel() then resumePanel=nil end
  local waiting=resumePanel or (not started and stale())
  if waiting and R.time_precise()<deadline then R.defer(finish)
  elseif initial then R.defer(function() end) end
end
-- Update Follow even on an empty wrapper. The previous build actively
-- closed the native window, so it must stop before any focus commands.
local b,msg=C.target()
local function engage()
  if not b then return fail(msg) end
  if b.fromBox then
    local done,err=C.G.recoverWrapper(b,b.fromBox)
    if done~=nil or err then
      if not done then fail(err) end
      return
    end
    if b.empty then return end
  end
  local wrap=dofile(root..'lib/wrap.lua')(C)
  local success,result,why=pcall(wrap,b)
  if not success or not result then fail(success and why or result) end
end
engage()
finish(true)
