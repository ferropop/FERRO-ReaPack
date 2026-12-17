return function(C)
  local R,T,G,U=reaper,C.T,C.G,C.U
  local here=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
  local pins=dofile(here..'pins.lua')(T)
  local gainKey='P_EXT:ferro_INOUTgain_v1'
  local function ext(t)
    local _,v=R.GetSetMediaTrackInfo_String(t,gainKey,'',false)
    return v or ''
  end
  local function title(t,n)
    local name=T.prop(t,n.i,'renamed_name')
    if name=='' then
      local _,shown=R.TrackFX_GetFXName(t,n.i,'')
      name=(shown or ''):gsub('^%s*[%w]+:%s*',''):gsub('%s+%([^()]*%)%s*$','')
    end
    return '[c]*'..(name~='' and name or 'Plugin')
  end
  local function read(t) return assert(T.read(t),'Cannot verify the FX chain.') end
  local function parent(n) return n.parent and n.parent.id end
  local function insert(t,at,name)
    assert(at>=0 and at<0x4000000,'FX nesting exceeds the supported address range.')
    local old=read(t)
    local result=R.TrackFX_AddByName(t,name,false,-1000-at)
    assert(result>=0,'Cannot insert '..name)
    local tree=read(t)
    local new
    for id,n in pairs(tree.ids) do
      if not old.ids[id] then
        assert(not new,'Unexpected extra FX appeared.')
        new=n
      end
    end
    assert(new and new.i==at and T.serial(t,new),'Unexpected FX insertion position.')
    return new,tree
  end
  local function firstSlot(box)
    return box.base+box.step*(#box.siblings+1)
  end
  local function saveOut(t,id,input,out)
    local rows={}
    local raw=ext(t)
    for owner,a,z in raw:gmatch('([^|;]+)|([^|;]*)|([^|;]*);') do
      if owner~=id then rows[#rows+1]=owner..'|'..a..'|'..z..';' end
    end
    rows[#rows+1]=id..'|'..(input or '')..'|'..out..';'
    local value=table.concat(rows)
    R.GetSetMediaTrackInfo_String(t,gainKey,value,true)
    assert(ext(t)==value,'Could not save the OUT helper link.')
  end
  local function addOutput(t,box,b,input)
    local at=box.base+(box.count+1)*box.step*(#box.siblings+1)
    local out=insert(t,at,'JS: '..C.effect)
    local i=out.i
    assert(parent(out)==box.id and not R.TrackFX_GetOffline(t,i),'Output gain unavailable.')
    local ident=T.prop(t,i,'fx_ident'):gsub('\\','/'):lower()
    local expected=C.effect:lower()
    assert(ident:sub(-#expected)==expected and T.prop(t,i,'fx_type'):match('^JS'),'Unexpected helper identity.')
    if R.TrackFX_GetParam(t,i,0)~=0 then
      assert(R.TrackFX_SetParam(t,i,0,0),'Cannot set unity gain.')
      R.TrackFX_EndParamEdit(t,i,0)
    end
    R.TrackFX_SetNamedConfigParm(t,i,'renamed_name','ɪɴᴏᴜᴛɢᴀɪɴ - ᴏᴜᴛ')
    if R.TrackFX_GetFloatingWindow(t,i) then R.TrackFX_Show(t,i,2) end
    saveOut(t,b.id,input,out.id)
    return out.id
  end
  local function envelopes(t,n)
    local map={}
    for k=0,R.TrackFX_GetNumParams(t,n.i)-1 do
      local e=R.GetFXEnvelope(t,n.i,k,false)
      if e then map[k]=R.CountEnvelopePoints(e) end
    end
    return map
  end
  local function validate(t,tree,box,group,env)
    assert(box and box.count==#group,'Unexpected container contents.')
    for pos,id in ipairs(group) do
      local n=tree.ids[id]
      assert(n and n.parent==box and n.pos==pos and T.serial(t,n),'Plug-in or helper moved unexpectedly.')
      for k,count in pairs(env[id] or {}) do
        local e=R.GetFXEnvelope(t,n.i,k,false)
        assert(e and R.CountEnvelopePoints(e)==count,'REAPER did not preserve an FX envelope.')
      end
    end
  end
  local function wrap(b)
    local state=G.state(b.fromBox and {project=b.project,track=b.track,id=b.id,kind='float'} or b)
    if not state or state.IN.broken or state.OUT.broken then return nil,'Check the target and its INOUTgain links first.' end
    local t=b.track
    local tree=read(t)
    local n=tree.ids[b.id]
    local raw=C.read(t)
    local box=n.parent
    local existing=box and C.child(tree,raw,box)==n
    if b.fromBox and (not existing or box.id~=b.fromBox) then return nil,'Container link changed.' end
    local originalEditor=U.editorFloat(t,n)
    local touched=U.lastParameter(b)
    local inID,outID=state.IN.id,state.OUT.id
    local group={}
    if inID then group[#group+1]=inID end
    group[#group+1]=b.id
    if outID then group[#group+1]=outID end
    if existing and outID then
      C.show(b,tree,touched,box,originalEditor)
      return true
    end
    if existing and box.count~=#group then return nil,'This wrapper contains additional FX. Leave the chain intact and check its contents.' end
    if box and C.owner(raw,box.id) and not existing then return nil,'Select the original plug-in belonging to this wrapper.' end
    local gain=ext(t)
    if gain~='-' and gain:gsub('[^|;]+|[^|;]*|[^|;]*;','')~='' then return nil,'Unrecognized INOUTgain link data.' end
    for owner,a,z in gain:gmatch('([^|;]+)|([^|;]*)|([^|;]*);') do
      if owner==b.id and (a~=(inID or '') or z~=(outID or '')) then
        return nil,'A linked gain stage is missing. Check this plug-in before wrapping it.'
      end
      if owner~=b.id and (a==inID or z==inID or a==outID or z==outID) then return nil,'A gain stage has more than one owner.' end
    end
    local env,mapping={},{}
    local width=pins.width(t,n.parent)
    for _,id in ipairs(group) do
      local item=tree.ids[id]
      if not T.serial(t,item) then return nil,'Parallel FX cannot be wrapped.' end
      mapping[id]=pins.capture(t,item)
      env[id]=envelopes(t,item)
    end
    local label=title(t,n)
    local first=tree.ids[group[1]]
    local location,position=parent(first),first.pos
    local boxID=existing and box.id
    local priorWrapper=C.read(t)
    local failLabel='INOUTgain - Failed wrap '..tostring(R.time_precise())
    R.Undo_BeginBlock2(b.project)
    R.PreventUIRefresh(1)
    local ok,err=pcall(function()
      if not existing then
        box,tree=insert(t,first.i,'Container')
        assert(box.count==0 and parent(box)==location and box.pos==position,'Container appeared in the wrong chain.')
        boxID=box.id
        -- Auto-float preferences can show a newly inserted Container.
        -- Only dismiss that brand new empty shell during this shortcut.
        if originalEditor then
          local shell=R.TrackFX_GetFloatingWindow(t,box.i)
          if shell and shell~=originalEditor then R.TrackFX_Show(t,box.i,2) end
        end
        pins.bridge(t,box,width,true)
        R.TrackFX_SetNamedConfigParm(t,box.i,'renamed_name',label)
        assert(T.prop(t,box.i,'renamed_name')==label,'Could not rename the new container.')
        -- The shell precedes the original block. Move the block back-to-front
        -- into slot one. Every move can change the address of every child.
        for j=#group,1,-1 do
          local src=tree.ids[group[j]]
          assert(src and parent(src)==location and src.pos==position+j,'The original FX order changed.')
          local dest=firstSlot(box)
          assert(dest<0x4000000,'Container nesting is too deep.')
          R.TrackFX_CopyToTrack(t,src.i,t,dest,true)
          tree=read(t)
          box=tree.ids[boxID]
          local moved=tree.ids[group[j]]
          assert(box and moved and moved.parent==box and moved.pos==1 and box.count==#group-j+1,
            'REAPER could not move an FX with its original identity.')
        end
        C.bind(t,boxID,b.id)
      end
      validate(t,tree,box,group,env)
      if not outID then
        outID=addOutput(t,box,b,inID)
        group[#group+1]=outID
      end
      tree=read(t)
      box=tree.ids[boxID]
      validate(t,tree,box,group,env)
      -- Some hosts reset pins when moving into a container. Repair only
      -- the moved FX, then make an independent read-only verification pass.
      if not existing then
        pins.bridge(t,box,width,true)
        for id,snapshot in pairs(mapping) do pins.apply(t,tree.ids[id],snapshot,true) end
        pins.bridge(t,box,width,false)
      end
      for id,snapshot in pairs(mapping) do pins.apply(t,tree.ids[id],snapshot,false) end
      local s=G.state({track=t,id=b.id,project=b.project,kind='float'})
      assert(s and s.OUT.id==outID and s.IN.id==inID,'The gain links could not be verified.')
      assert(C.child(tree,C.read(t),box)==tree.ids[b.id],'Container identity changed.')
    end)
    R.PreventUIRefresh(-1)
    R.Undo_EndBlock2(b.project,ok and ('INOUTgain - Wrap '..label) or failLabel,-1)
    R.UpdateArrange()
    if not ok then
      -- Never undo an unrelated edit if an insertion failed before mutation.
      if R.Undo_CanUndo2(b.project)==failLabel then
        R.Undo_DoUndo2(b.project)
        local restored=pcall(function()
          assert(R.Undo_CanUndo2(b.project)~=failLabel and G.valid(b))
          local original=read(t)
          assert(C.read(t)==priorWrapper and ext(t)==gain)
          for id,snapshot in pairs(mapping) do
            local item=assert(original.ids[id])
            assert(parent(item)==location)
            pins.apply(t,item,snapshot,false)
          end
        end)
        if restored then return nil,tostring(err)..' The wrap was undone and original pin mappings verified.' end
        return nil,tostring(err)..' Could not verify rollback. Check the FX chain and Undo history.'
      end
      return nil,tostring(err)..' Check the FX chain before continuing.'
    end
    C.show(b,tree,touched,box,originalEditor)
    return true
  end
  return wrap
end
