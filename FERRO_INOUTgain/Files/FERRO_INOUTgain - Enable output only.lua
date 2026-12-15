-- @description FERRO_INOUTgain - Enable output only
-- @version 0.3.2
-- @author FERRO
local root=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
dofile(root..'lib/start.lua').enable('OUT')
