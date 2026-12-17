-- @description FERRO_INOUTgain
-- @version 0.5.0
-- @author FERRO
-- Bind this action. Add OUT once and reveal the panel on subsequent presses.
local root=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
dofile(root..'lib/start.lua').enable('OUT')
