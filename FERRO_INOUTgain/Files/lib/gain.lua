-- INOUTgain 0.5.0. Retain existing track metadata across releases.
local R=reaper
local here=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
local T=dofile(here..'tree.lua')
local pins=dofile(here..'pins.lua')(T)
local U=dofile(here..'target.lua')
local M={}
local key='P_EXT:ferro_INOUTgain_v1'
local sides={'IN','OUT'}
local labels={IN='ɪɴᴏᴜᴛɢᴀɪɴ - ɪɴ',OUT='ɪɴᴏᴜᴛɢᴀɪɴ - ᴏᴜᴛ'}
local property=T.prop
local function helper(t,i)
  if not i then return false end
  local id = property(t,i,'fx_ident'):lower():gsub('\\','/'):gsub('^js:%s*','')
  local name = property(t,i,'fx_name'):lower():gsub('^js:%s*','')
  return (id=='ferro/ferro_inoutgain/ferro_inoutgain.jsfx' or id:match('/ferro/ferro_inoutgain/ferro_inoutgain%.jsfx$')
    or name=='ferro_inoutgain' or id=='ferro/inoutgain.jsfx' or id:match('/ferro/inoutgain%.jsfx$')
    or name=='ferro [c] - inoutgain') and property(t,i,'fx_type'):match('^JS') ~= nil
end

local function stored(t)
  local _,str = R.GetSetMediaTrackInfo_String(t,key,'',false)
  return str or ''
end
local function links(t)
  local str=stored(t)
  local all = {}
  for id,a,b in str:gmatch('([^|;]+)|([^|;]*)|([^|;]*);') do
    all[id]={IN=a~='' and a or nil, OUT=b~='' and b or nil}
  end
  return all
end
local function save(t,all)
  local rows={}
  for id,l in pairs(all) do
    if l.IN or l.OUT then rows[#rows+1]=table.concat({id,l.IN or '',l.OUT or ''},'|')..';' end
  end
  table.sort(rows)
  local desired=table.concat(rows)
  -- Clearing P_EXT can remove the field and return false. Verify the
  -- resulting value, including the absent-key case, before deleting any FX.
  R.GetSetMediaTrackInfo_String(t,key,desired,true)
  local current=stored(t)
  if desired=='' and current~='' then
    -- A nonempty empty-list marker also works with the v1 link reader.
    R.GetSetMediaTrackInfo_String(t,key,'-',true)
    current=stored(t)
    if current=='-' then return end
  end
  assert(current==desired,'REAPER did not save the FX links.')
end
function M.valid(b)
  return b and R.EnumProjects(-1,'')==b.project and R.ValidatePtr2(b.project,b.track,'MediaTrack*')
end

function M.focused()
  local b,msg=U.choose(true)
  if not b then return nil,msg end
  if helper(b.track,b.index) then return nil,'Select the plug-in itself instead of its gain stage.' end
  return b
end
function M.hover()
  local b=U.choose(false)
  if b and links(b.track)[b.id] then return b end
end
function M.window(b)
  if M.valid(b) then return U.window(b,T.read(b.track)) end
end
function M.state(b)
  if not M.valid(b) then return end
  local t=b.track
  local tree=T.read(t)
  local n=tree and tree.ids[b.id]
  if not n or helper(t,n.i) or not T.serial(t,n) then return end
  if b.kind=='rack' and U.selected(t,tree)~=n.i then return end
  if b.kind=='container' and not U.containerSelected(t,tree,n) then return end
  b.index=n.i
  local l=links(t)[b.id] or {}
  local state={managed=false}
  for _,side in ipairs(sides) do
    local near=T.sibling(n,side)
    local s={}
    if l[side] then
      if near and near.id==l[side] and helper(t,near.i) and T.serial(t,near) then
        s.id,s.index=near.id,near.i
        s.offline=R.TrackFX_GetOffline(t,near.i)
        s.bypass=not R.TrackFX_GetEnabled(t,near.i)
        state.managed=true
      elseif tree.ids[l[side]] then
        s.broken=true
        -- Keep Delete available if another FX separates a stage from its
        -- owner. The displaced knob itself remains disabled.
        local moved=tree.ids[l[side]]
        if moved.parent==n.parent and M.inWrapper(t,n) and helper(t,moved.i) then state.managed=true end
      end
    end
    state[side]=s
  end
  return state
end
local function transaction(b,label,fn)
  R.Undo_BeginBlock2(b.project)
  R.PreventUIRefresh(1)
  local ok,err=pcall(fn)
  R.PreventUIRefresh(-1)
  R.Undo_EndBlock2(b.project,'INOUTgain - '..label,-1)
  R.UpdateArrange()
  if not ok then return nil,tostring(err) end
  return true
end
local function defaultLabel(t,i,side)
  local name=property(t,i,'renamed_name'):gsub('^JS:%s*',''):match('^%s*(.-)%s*$')
  return name=='' or name=='FERRO_INOUTgain' or name=='ferro [c] - INOUTgain' or name=='INOUTgain - '..side
end
function M.add(b,mode)
  local state=M.state(b)
  if not state then return nil,'The target is unavailable or in a parallel path.' end
  local todo={}
  for _,side in ipairs(sides) do
    if mode=='BOTH' or mode==side then
      if state[side].broken then
        return nil,side..' has moved. Put the linked stage back beside the plug-in or remove it from the chain first.'
      end
      if not state[side].id then todo[#todo+1]=side end
    end
  end
  local t=b.track
  local touched=U.lastParameter(b)
  local rename={}
  for _,side in ipairs(sides) do
    local s=state[side]
    if s.id and defaultLabel(t,s.index,side) then
      rename[side]=s.id
    end
  end
  if #todo==0 and not next(rename) then
    U.reselect(b,T.read(t),touched)
    return true
  end
  local label=#todo>0 and 'Add '..table.concat(todo,' + ') or 'Update helper names'
  return transaction(b,label,function()
    local added={}
    local all=links(t)
    local l=all[b.id] or {}
    local ok,msg=pcall(function()
      for _,side in ipairs(todo) do

        local before=assert(T.read(t),'Cannot verify the FX tree.')
        local target=assert(before.ids[b.id],'Target moved to another track.')
        local pos=T.insertAt(target,side)
        local j=R.TrackFX_AddByName(t,'JS: FERRO/FERRO_INOUTgain/FERRO_INOUTgain.jsfx',false,-1000-pos)
        if j<0 then j=R.TrackFX_AddByName(t,'JS: FERRO_INOUTgain',false,-1000-pos) end
        if j<0 then error('Cannot load Effects/FERRO/FERRO_INOUTgain/FERRO_INOUTgain.jsfx. Check installation and rescan JSFX.',0) end
        -- Discover the new GUID by comparing the two trees. The return slot
        -- alone is never grounds to delete anything during rollback.
        local after=assert(T.read(t),'Cannot verify the new FX tree. Use Undo.')
        local new
        for id,node in pairs(after.ids) do
          if not before.ids[id] then
            assert(not new,'Multiple FX were inserted. Use Undo.')
            new=node
          end
        end
        assert(new and helper(t,new.i),'Unexpected gain FX. Use Undo.')
        local id=new.id
        added[#added+1]=id
        local owner=assert(after.ids[b.id],'Target unavailable.')
        assert(T.sibling(owner,side)==new and T.serial(t,new) and T.serial(t,owner),
          'REAPER inserted the gain in the wrong location. The new stage was removed.')
        j=new.i
        assert(not R.TrackFX_GetOffline(t,j),'Gain stage offline.')
        rename[side]=id
        -- Do not depend on a user-saved JSFX default preset.
        if R.TrackFX_GetParam(t,j,0)~=0 then
          assert(R.TrackFX_SetParam(t,j,0,0),'Cannot initialize gain to 0 dB.')
          R.TrackFX_EndParamEdit(t,j,0)
        end
        if R.TrackFX_GetFloatingWindow(t,j) then R.TrackFX_Show(t,j,2) end
        l[side]=id
      end
      all[b.id]=l
      if #todo>0 then save(t,all) end
    end)
    if not ok then
      for k=#added,1,-1 do

        local now=T.read(t)
        local n=now and now.ids[added[k]]
        if n and helper(t,n.i) then R.TrackFX_Delete(t,n.i) end
      end
      U.reselect(b,T.read(t),touched)
      error(msg,0)
    end
    local tree=T.read(t)
    local owner=tree and tree.ids[b.id]
    local failed
    for side,id in pairs(rename) do
      local near=owner and T.sibling(owner,side)
      if near and near.id==id and helper(t,near.i) then
        R.TrackFX_SetNamedConfigParm(t,near.i,'renamed_name',labels[side])
        if property(t,near.i,'renamed_name')~=labels[side] then
          R.TrackFX_SetNamedConfigParm(t,near.i,'renamed_name',labels[side])
          if property(t,near.i,'renamed_name')~=labels[side] then failed=side end
        end
      end
    end
    U.reselect(b,tree,touched)
    if failed then error('The '..failed..' stage is linked, but REAPER did not retain its rack label.',0) end
  end)
end
local function resolve(b,side,id)
  local state=M.state(b)
  local s=state and state[side]
  if s and id and s.id==id then return s.index,s end
end
function M.remove(b,side,id)
  local t=b.track
  local i=resolve(b,side,id)
  if not i then return nil,'The gain stage changed. Nothing was deleted.' end
  for p=0,R.TrackFX_GetNumParams(t,i)-1 do
    if R.GetFXEnvelope(t,i,p,false) then
      if R.MB('Remove '..side..' gain and its automation from this plug-in?','INOUTgain',4)~=6 then return true end
      break
    end
  end
  i=resolve(b,side,id)
  if not i then return nil,'The gain stage moved. Nothing was deleted.' end
  local handled,problem=M.lastStage(b,side,id)
  if handled~=nil or problem then return handled,problem end
  local touched=U.lastParameter(b)
  return transaction(b,'Remove '..side,function()
    local all=links(t)
    assert(all[b.id] and all[b.id][side]==id,'The FX link changed. Nothing was deleted.')
    all[b.id][side]=nil
    save(t,all)
    if R.TrackFX_GetFXGUID(t,i)~=id or not helper(t,i) or not R.TrackFX_Delete(t,i) then
      all[b.id][side]=id
      save(t,all)
      error('The gain stage could not be deleted. Its link was restored.',0)
    end
    local tree=T.read(t)
    U.reselect(b,tree,touched)
  end)
end
function M.showEnvelope(b,side,id)
  local i=resolve(b,side,id)
  if not i then return nil,'Gain stage unavailable.' end
  local ok,msg=transaction(b,'Show '..side..' envelope',function()
    local env=R.GetFXEnvelope(b.track,i,0,false) or R.GetFXEnvelope(b.track,i,0,true)
    assert(env,'Cannot create this envelope.')
    assert(R.GetSetEnvelopeInfo_String(env,'VISIBLE','1',true),'Cannot show this envelope. Use REAPER 7.86 or later.')
    R.GetSetEnvelopeInfo_String(env,'SHOWLANE','1',true)
  end)
  R.TrackList_AdjustWindows(false)
  R.UpdateArrange()
  return ok,msg
end
function M.write(b,side,id,db)
  local i,s=resolve(b,side,id)
  if not i or s.offline or db~=db then return false end
  db=math.max(-60,math.min(24,math.floor(db*100+0.5)/100))
  return R.TrackFX_SetParam(b.track,i,0,db)
end
function M.finish(b,id)
  if not b or not R.ValidatePtr2(0,b.project,'ReaProject*') or
     not R.ValidatePtr2(b.project,b.track,'MediaTrack*') then return end

  local tree=T.read(b.track)
  local n=tree and tree.ids[id]
  if n and helper(b.track,n.i) then R.TrackFX_EndParamEdit(b.track,n.i,0) end
end
dofile(here..'cleanup.lua')(M,T,links,save,helper,transaction,U,key,pins)
return M
