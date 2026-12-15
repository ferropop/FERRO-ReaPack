-- @description FERRO_INOUTgain - Panel
-- @version 0.3.1
-- @author FERRO
-- Background panel. The main hotkey starts this automatically.
local root=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
local R=reaper
local app=dofile(root..'lib/start.lua')
local I=app.check()
if not I then return end
local _,_,section,cmd=R.get_action_context()
if R.set_action_options then R.set_action_options(1) end
local ctx=I.CreateContext('FERRO_INOUTgain',I.ConfigFlags_NoSavedSettings)
local G=dofile(root..'lib/gain.lua')
local V=dofile(root..'lib/panel.lua')(I,ctx,G)
local tick,release=dofile(root..'lib/window_buddy.lua')(I,ctx,G,V)
local review=dofile(root..'lib/review.lua')(I,ctx,G)
local function toggle(value)
  app.active(value==1)
  R.SetToggleCommandState(section,cmd,value)
  R.RefreshToolbar2(section,cmd)
end
R.atexit(function()
  toggle(0)
  release()
end)
toggle(1)
local function run()
  tick(app.request())
  review(V.captured())
  R.defer(run)
end
run()
