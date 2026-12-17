-- @description FERRO_INOUTgain - Enable on focused FX
-- @version 0.5.0
-- @author FERRO
local root=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
dofile(root..'lib/start.lua').enable('BOTH')
