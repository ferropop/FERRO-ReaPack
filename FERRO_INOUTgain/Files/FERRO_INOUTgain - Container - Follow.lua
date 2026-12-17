-- @description FERRO_INOUTgain - Container - Follow
-- @version 0.5.0
-- @author FERRO
local root=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
local C=dofile(root..'lib/common.lua')
if not C then return end
local R=reaper
local _,_,section,cmd=R.get_action_context()
local tick=dofile(root..'lib/follow.lua')(C)
R.set_action_options(1)
local function toggle(value)
  R.SetExtState(C.title,'follow_build',value==1 and C.build or '',false)
  R.SetToggleCommandState(section,cmd,value)
  R.RefreshToolbar2(section,cmd)
end
R.atexit(function() toggle(0) end)
toggle(1)
local function run()
  tick()
  R.defer(run)
end
run()
