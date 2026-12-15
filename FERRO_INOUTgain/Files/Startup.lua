-- Optional. Merge this block into Scripts/__startup.lua in the REAPER resource folder.
-- Keep other startup actions and use only one INOUTgain startup block.
-- BEGIN FERRO_INOUTgain
-- Start the hover panel only. Do not run the insert action on launch.
do
  local R=reaper
  R.defer(function()
    local file=R.GetResourcePath()..'/Scripts/FERRO/FERRO_INOUTgain/FERRO_INOUTgain - Panel.lua'
    if not R.file_exists(file) or R.GetExtState('FERRO_INOUTgain','panel_v2')~='' then return end
    local cmd=R.AddRemoveReaScript(true,0,file,true)
    if cmd>0 and R.GetToggleCommandStateEx(0,cmd)~=1 then R.Main_OnCommand(cmd,0) end
  end)
end
-- END FERRO_INOUTgain
