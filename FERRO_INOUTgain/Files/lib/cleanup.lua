-- All destructive operations are user initiated. Re-read the tree after
-- prompts and before each delete because container addresses can change.
return function(M,T,links,save,helper,transaction,U,gainKey,pins)
  local R=reaper
  local function name(t,n)
    local _,value=R.TrackFX_GetFXName(t,n.i,'')
    return value and value~='' and value or ('FX '..n.pos)
  end
  local function trackLabel(t)
    local number=R.GetMediaTrackInfo_Value(t,'IP_TRACKNUMBER')
    if number<0 then return 'Master track' end
    local _,label=R.GetTrackName(t,'')
    return ('Track %d  ·  %s'):format(number,label or '')
  end
  local function path(t,n)
    local names={}
    while n do
      table.insert(names,1,n.pos..'. '..name(t,n))
      n=n.parent
    end
    return table.concat(names,'  /  ')
  end
  local function signature(n)
    local ids={}
    while n do
      ids[#ids+1]=n.id..':'..n.pos
      n=n.parent
    end
    return table.concat(ids,'/')
  end
  local function leaf(t,n)
    return n and (not n.count or n.count==0) and T.prop(t,n.i,'fx_type')~='Container'
  end
  -- The rack lists a container's contents before its next sibling. Preserve
  -- the nearest real FX by GUID, since deleting even one row changes addresses.
  local function neighbor(b,tree,target,skip)
    if b.kind~='rack' then return end
    local previous,passed
    for _,n in ipairs(tree.order) do
      if n==target then
        if previous then return previous end
        passed=true
      elseif not (skip and skip[n.id]) and leaf(b.track,n) and not helper(b.track,n.i) then
        if passed then return n.id end
        previous=n.id
      end
    end
  end
  -- Only a saved GUID pair for the direct parent can authorize a container
  -- delete. A name, a nearby empty folder or another ancestor never can.
  local wrapperKey='P_EXT:ferro_INOUTgain_wrapper_v1'
  local function wrapperData(t)
    local _,v=R.GetSetMediaTrackInfo_String(t,wrapperKey,'',false)
    return v~='-' and v or ''
  end
  local function writeWrappers(t,v)
    R.GetSetMediaTrackInfo_String(t,wrapperKey,v,true)
    if v=='' and wrapperData(t)~='' then R.GetSetMediaTrackInfo_String(t,wrapperKey,'-',true) end
    assert(wrapperData(t)==v,'Could not update the INOUTgain container links.')
  end
  local function wrapperPlan(t,target)
    local box=target.parent
    if not box then return end
    local raw=wrapperData(t)
    local found=0
    for id,owner in raw:gmatch('([^|;]+)|([^|;]+);') do
      if id==box.id and owner==target.id then found=found+1
      elseif id==box.id then return end
    end
    -- Undo or rewrapping can leave an older row for the same plug-in.
    -- Only the current direct parent and its exact owner are authoritative.
    if found==0 then return end
    return {id=box.id,raw=raw,members={[box.id]=true},extras={}}
  end
  local function possibleWrapper(t,target)
    local wrapper=wrapperPlan(t,target)
    if not wrapper and target.parent and T.prop(t,target.parent.i,'renamed_name'):match('^%[c%]%*') then
      -- A copied project may retain gain links but lose the wrapper link.
      -- Names alone never authorize deletion. Ask before including it.
      local box=target.parent
      local raw=wrapperData(t)
      local busy=false
      for id,owner in raw:gmatch('([^|;]+)|([^|;]+);') do
        if id==box.id and owner~=target.id then busy=true end
      end
      if not busy then wrapper={id=box.id,raw=raw,members={[box.id]=true},extras={},unlinked=true} end
    end
    return wrapper
  end
  function M.inWrapper(t,n)
    return wrapperPlan(t,n)~=nil
  end
  -- Moving out of a container can renumber the entire tree. Only remove the
  -- original parent after validating the moved child and every remaining FX.
  local function parentID(n) return n.parent and n.parent.id end
  local function dropLink(t,w)
    local raw=w.raw:gsub('([^|;]+)|([^|;]+);',function(box,owner)
      if box==w.id then return '' end
      return box..'|'..owner..';'
    end)
    writeWrappers(t,raw)
  end
  local function deleteBox(t,id)
    local tree=assert(T.read(t),'Cannot verify the container.')
    local box=assert(tree.ids[id],'Container changed.')
    assert(box.count and R.TrackFX_Delete(t,box.i),'Could not delete the container.')
    tree=assert(T.read(t),'Cannot verify the deletion.')
    -- A host can clear the children and leave an empty shell. Retry only
    -- that exact GUID when the tree verifies it really is empty.
    box=tree.ids[id]
    if box and box.count==0 then
      assert(R.TrackFX_Delete(t,box.i),'Could not remove the empty container.')
      tree=assert(T.read(t),'Cannot verify the empty container was removed.')
    end
    assert(not tree.ids[id],'The container is still present.')
    return tree
  end
  local function guarded(b,label,fn)
    local failed='INOUTgain - failed edit '..tostring(R.time_precise())
    R.Undo_BeginBlock2(b.project)
    R.PreventUIRefresh(1)
    local ok,msg=pcall(fn)
    R.PreventUIRefresh(-1)
    R.Undo_EndBlock2(b.project,ok and ('INOUTgain - '..label) or failed,-1)
    if not ok and R.Undo_CanUndo2(b.project)==failed then R.Undo_DoUndo2(b.project) end
    R.UpdateArrange()
    if not ok then return nil,tostring(msg)..' Check the FX chain and Undo history.' end
    return true
  end
  local function unwrap(b,w,stage)
    local t=b.track
    local tree=T.read(t)
    local n=tree and tree.ids[b.id]
    local box=n and n.parent
    if not box or box.id~=w.id or box.count~=(stage and 2 or 1) or
        not T.serial(t,box) or not T.serial(t,n) or wrapperData(t)~=w.raw then
      return nil,'The container layout changed. Nothing was removed.'
    end
    local position,outer=box.pos,parentID(box)
    local touched=U.lastParameter({track=t,index=n.i})
    local env={}
    local ok,layout=pcall(function()
      -- A custom wrapper bus cannot be discarded without changing sound.
      pins.bridge(t,box,pins.width(t,box.parent),false)
      for k=0,R.TrackFX_GetNumParams(t,box.i)-1 do
        assert(not R.GetFXEnvelope(t,box.i,k,false),'This container has automation.')
      end
      for k=0,R.TrackFX_GetNumParams(t,n.i)-1 do
        local e=R.GetFXEnvelope(t,n.i,k,false)
        if e then env[k]=R.CountEnvelopePoints(e) end
      end
      return pins.capture(t,n)
    end)
    if not ok then return nil,'Cannot safely unwrap. '..tostring(layout)..' Nothing was removed.' end
    return guarded(b,'Restore plug-in to parent chain',function()
      -- Move *before* the wrapper. The wrapper then contains at most the
      -- one helper that the user explicitly requested to remove.
      R.TrackFX_CopyToTrack(t,n.i,t,box.i,true)
      local moved=assert(T.read(t),'Cannot verify the moved plug-in.')
      local child=moved.ids[b.id]
      local shell=moved.ids[w.id]
      assert(child and parentID(child)==outer and child.pos==position and shell and
        parentID(shell)==outer and shell.pos==position+1,'Could not restore the original FX position.')
      if stage then
        local last=moved.ids[stage]
        assert(shell.count==1 and last and last.parent==shell and helper(t,last.i),'Unexpected container contents.')
      else assert(shell.count==0,'The wrapper is no longer empty.') end
      pins.apply(t,child,layout,true)
      local after=deleteBox(t,w.id)
      child=after.ids[b.id]
      assert(child and child.pos==position and parentID(child)==outer and
        (not stage or not after.ids[stage]),'Could not verify the final FX chain.')
      pins.apply(t,child,layout,true)
      pins.apply(t,child,layout,false)
      for k,count in pairs(env) do
        local e=R.GetFXEnvelope(t,child.i,k,false)
        assert(e and R.CountEnvelopePoints(e)==count,'An automation envelope changed.')
      end
      local all=links(t)
      all[b.id]=nil
      save(t,all)
      dropLink(t,w)
      U.reselect(b,after,touched)
    end)
  end
  function M.lastStage(b,side,id)
    local t=b.track
    local all=links(t)
    local pair=all[b.id]
    if not pair or pair[side]~=id or pair[side=='IN' and 'OUT' or 'IN'] then return end
    local tree=T.read(t)
    local n=tree and tree.ids[b.id]
    local w=n and possibleWrapper(t,n)
    if not w then return end
    if w.unlinked then
      if n.parent.count~=2 then return end
      local choice=R.MB(path(t,n)..'\n\nThis parent has an INOUTgain name but no saved link. Move this plug-in out and remove the parent with the last gain?\n\nNo keeps the parent. Cancel leaves everything alone.','INOUTgain',3)
      if choice==2 then return true end
      local state=M.state(b)
      if not state or state[side].id~=id or state[side=='IN' and 'OUT' or 'IN'].id then
        return false,'The link changed. Nothing removed.'
      end
      if choice~=6 then return end
    end
    for owner,l in pairs(all) do
      if owner~=b.id and (l.IN==id or l.OUT==id) then return false,'This gain has more than one owner.' end
    end
    if n.parent.count==2 then return unwrap(b,w,id) end
    -- Additional user FX stay in the rack. It becomes an ordinary
    -- container with no focus redirection after the final stage is removed.
    local before=signature(n)
    if R.MB('Other FX share this container. Remove only the '..side..' gain and keep the plug-in and other FX inside?','INOUTgain',4)~=6 then return true end
    local state=M.state(b)
    tree=state and T.read(t)
    n=tree and tree.ids[b.id]
    if not n or signature(n)~=before or state[side].id~=id or wrapperData(t)~=w.raw or
       state[side=='IN' and 'OUT' or 'IN'].id then return false,'The chain changed. Nothing removed.' end
    return guarded(b,'Remove final gain and keep other FX',function()
      assert(R.TrackFX_Delete(t,tree.ids[id].i),'Could not delete the helper.')
      local after=assert(T.read(t))
      assert(not after.ids[id] and after.ids[b.id] and after.ids[w.id],'Unexpected edit.')
      local latest=links(t)
      latest[b.id]=nil
      save(t,latest)
      dropLink(t,w)
      U.reselect(b,after,U.lastParameter({track=t,index=after.ids[b.id].i}))
    end)
  end
  -- Explicit recovery for wrappers left by older builds. Never scan or
  -- change other containers in the background.
  function M.recoverWrapper(b,boxID)
    if not M.valid(b) then return false,'Target unavailable.' end
    local t=b.track
    local tree=T.read(t)
    local box=tree and tree.ids[boxID]
    if not box or not box.count or box.count>1 then return end
    local raw=wrapperData(t)
    local owner
    for id,child in raw:gmatch('([^|;]+)|([^|;]+);') do
      if id==boxID then owner=child end
    end
    if not owner and not (box.count==0 and T.prop(t,box.i,'renamed_name'):match('^%[c%]%*')) then return end
    if box.count==1 then
      local n=tree.ids[owner]
      if not n or n.parent~=box or n.id~=b.id or links(t)[owner] then return end
      local w=wrapperPlan(t,n)
      if not w then return end
      local reply=R.MB('This wrapper has no gain helpers. Restore the plug-in to its parent chain and remove the wrapper?\n\nYes — Restore the plug-in.\nNo — Add OUT again.\nCancel — Keep it as is.','INOUTgain',3)
      if reply==7 then return end
      if reply~=6 then return true end
      if not M.valid(b) or links(t)[owner] then return false,'The links changed. Nothing removed.' end
      return unwrap(b,w)
    end
    local question=owner and 'Delete this empty INOUTgain container?' or 'This empty container has no saved link. Delete this specific empty container?'
    if R.MB(question..'\n\n'..path(t,box),'INOUTgain',4)~=6 then return true end
    tree=M.valid(b) and T.read(t)
    box=tree and tree.ids[boxID]
    if not box or box.count~=0 or wrapperData(t)~=raw then return false,'Container changed. Nothing removed.' end
    return guarded(b,'Remove empty INOUTgain container',function()
      deleteBox(t,boxID)
      dropLink(t,{id=boxID,raw=raw})
    end)
  end
  local function deletePlan(b)
    local s=M.state(b)
    if not s or not s.managed then return end
    local t=b.track
    local tree=T.read(t)
    local target=tree and tree.ids[b.id]
    if not leaf(t,target) or helper(t,target.i) then return end
    local wrapper=possibleWrapper(t,target)
    local all=links(t)
    local link=all[b.id]
    if not link then return end
    local ids,stages,owned={},{},{[target.id]=true}
    for _,side in ipairs({'OUT','IN'}) do
      local id=link[side]
      if id then
        local n=tree.ids[id]
        -- A user can add another FX between a linked stage and the
        -- original. Only accept the exact JSFX inside this same wrapper.
        if s[side].id~=id and not (wrapper and leaf(t,n) and n.parent==target.parent
          and helper(t,n.i) and T.serial(t,n)) then return end
        if owned[id] then return end
        for owner,pair in pairs(all) do
          if owner~=b.id and (pair.IN==id or pair.OUT==id) then return end
        end
        owned[id]=true
        ids[#ids+1]=id
        stages[#stages+1]=side
      end
    end
    ids[#ids+1]=target.id
    local location=trackLabel(t)..'\n'..path(t,target)
    local key={signature(target),table.concat(ids,'|'),location}
    if wrapper then
      key[#key+1]=wrapper.raw
      key[#key+1]=wrapper.unlinked and "unlinked" or "linked"
      for _,n in ipairs(tree.order) do
        if n.parent and wrapper.members[n.parent.id] then
          wrapper.members[n.id]=true
          local label=name(t,n)
          key[#key+1]=signature(n)..'='..label
          if not owned[n.id] then wrapper.extras[#wrapper.extras+1]=label end
        end
      end
      wrapper.focusID=neighbor(b,tree,target,wrapper.members)
    end
    return {ids=ids,location=location,what=table.concat(stages,' + '),focusID=neighbor(b,tree,target),
      key=table.concat(key,'|'),wrapper=wrapper}
  end
  local function confirm(plan)
    local question=plan.location..'\n\nDelete this plug-in, its '..plan.what..' gain and their automation?'
    local title='INOUTgain | Delete plugin'
    local w=plan.wrapper
    if w and w.unlinked then
      local r=R.MB(plan.location..'\n\nThe parent has an INOUTgain name but no verified wrapper link. Include this parent container in the deletion?\n\nYes — Review deleting the container.\nNo — Keep the container and delete only this plug-in and its gain stages.',title,3)
      if r==7 then return 'plugin' end
      if r~=6 then return end
    end
    if w and #w.extras>0 then
      local list=table.concat(w.extras,'\n• ')
      local choice=R.MB(plan.location..'\n\nDelete only the plug-in and '..plan.what..' gain, keeping the other FX and container?\n\nOther FX in this container\n• '..list..
        '\n\nYes — Keep the other FX and their container.\nNo — Review deleting the entire container.\nCancel — Keep everything.',title,3)
      if choice==6 then return 'plugin' end
      if choice~=7 then return end
      question=plan.location..'\n\nDelete the ENTIRE container, including all automation, the plug-in, its gain stages and these additional FX?\n\n• '..list
    elseif w then
      question=plan.location..'\n\nDelete the INOUTgain container, this plug-in, its '..plan.what..' gain and all their automation?'
    end
    if R.MB(question..'\n\nUndo will cover the entire group.',title,4)==6 then
      return w and 'container' or 'plugin'
    end
  end
  local function erase(b,current,whole)
    local t=b.track
    local w=current.wrapper
    local all=links(t)
    local removed={[b.id]=true}
    if whole then removed=w.members end
    local _,before=R.GetSetMediaTrackInfo_String(t,gainKey,'',false)
    local keep={}
    for owner,pair in pairs(all) do
      if not removed[owner] then
        assert(not (removed[pair.IN] or removed[pair.OUT]),'A helper belongs to a plug-in outside the container. Nothing deleted.')
        keep[owner]=pair
      elseif whole then
        for _,id in pairs(pair) do
          assert(removed[id],'A gain stage is outside the container. Nothing deleted.')
        end
      end
    end
    local ok,err=pcall(function()
      if w then
        local raw=w.raw:gsub('([^|;]+)|([^|;]+);',function(box,owner)
          if box==w.id or removed[box] or removed[owner] then return '' end
          return box..'|'..owner..';'
        end)
        writeWrappers(t,raw)
      end
      save(t,keep)
      if whole then
        -- One native deletion removes the verified subtree in one step.
        local tree=T.read(t)
        local box=tree and tree.ids[w.id]
        assert(box and tree.ids[b.id] and tree.ids[b.id].parent==box,'Wrapper changed.')
        local after=deleteBox(t,w.id)
        for id in pairs(w.members) do assert(not after.ids[id],'Container contents changed. Use Undo.') end
      else
        for k,id in ipairs(current.ids) do
          local tree=T.read(t)
          local n=tree and tree.ids[id]
          local rightParent=not w or (n and n.parent and n.parent.id==w.id)
          local valid=leaf(t,n) and rightParent and (helper(t,n.i)==(id~=b.id))
          if not valid or not R.TrackFX_Delete(t,n.i) then
            error(k==1 and 'REAPER could not delete this group. Nothing was deleted.'
              or 'REAPER stopped partway through deletion. Use Undo to restore the group.',0)
          end
        end
      end
    end)
    if not ok then
      if w and wrapperData(t)~=w.raw then writeWrappers(t,w.raw) end
      local _,now=R.GetSetMediaTrackInfo_String(t,gainKey,'',false)
      if now~=before then
        R.GetSetMediaTrackInfo_String(t,gainKey,before,true)
        local _,restored=R.GetSetMediaTrackInfo_String(t,gainKey,'',false)
        assert(restored==before,'Cannot restore the previous links. Use Undo.')
      end
      error(err,0)
    end
    local nextID=current.focusID
    if whole then nextID=w.focusID end
    if nextID and M.valid(b) then
      local tree=T.read(t)
      local nextFX=tree and tree.ids[nextID]
      if leaf(t,nextFX) and not helper(t,nextFX.i) then U.focusRackFX(b,nextFX) end
    end
  end
  function M.deletePlugin(b)
    local plan=deletePlan(b)
    if not plan then return nil,'Check the FX chain. A link moved or is ambiguous. Nothing was deleted.' end
    local choice=confirm(plan)
    if not choice then return true end
    local current=deletePlan(b)
    if not current or current.key~=plan.key then return nil,'The FX chain changed. Nothing was deleted.' end
    local whole=choice=='container'
    local label=whole and 'Delete container and linked FX' or 'Delete plugin and linked gain'
    local run=current.wrapper and guarded or transaction
    return run(b,label,function() erase(b,current,whole) end)
  end

  -- A missing owner on one track may have moved to another. Collect every
  -- owner before classifying any stage. An ambiguous project is left alone.
  function M.audit(project)
    if R.EnumProjects(-1,'')~=project then return end
    local known,refs,candidates={},{},{}
    for k=-1,R.CountTracks(project)-1 do
      local t=k==-1 and R.GetMasterTrack(project) or R.GetTrack(project,k)
      local tree=T.read(t)
      if not tree then return end
      for owner,pair in pairs(links(t)) do
        for side,id in pairs(pair) do
          if refs[id] then refs[id].ambiguous=true
          else refs[id]={owner=owner,track=t,side=side} end
        end
      end
      for _,n in ipairs(tree.order) do
        if known[n.id] then return end
        known[n.id]=true
        if T.prop(t,n.i,'fx_type'):match('^JS') and helper(t,n.i) then
          candidates[#candidates+1]={track=t,node=n}
        end
      end
    end
    local rows={}
    for _,candidate in ipairs(candidates) do
      local t,n=candidate.track,candidate.node
      local ref=refs[n.id]
      if not ref or (not ref.ambiguous and ref.track==t and not known[ref.owner]) then
        local status=ref and (ref.side..' gain · original plug-in missing') or 'No saved link · may be standalone'
        local row={track=t,project=project,id=n.id,owner=ref and ref.owner,side=ref and ref.side,
          trackLabel=trackLabel(t),location=path(t,n),status=status}
        row.key=table.concat({R.GetTrackGUID(t),signature(n),row.owner or '',row.side or '',row.location},'|')
        rows[#rows+1]=row
      end
    end
    return rows
  end
  local function match(row)
    if not M.valid(row) then return end
    for _,r in ipairs(M.audit(row.project) or {}) do
      if row.key==r.key and row.track==r.track and row.trackLabel==r.trackLabel then return r end
    end
  end
  function M.removeUnlinked(row)
    local stale='The project changed. This helper was left in place.'
    local live=match(row)
    if not live or R.GetPlayStateEx(row.project)~=0 then return nil,stale end
    local message=live.trackLabel..'\n'..live.location..'\n'..live.status..
      '\n\nDelete this one gain stage and its automation? This can change the sound of the track.'
    if R.MB(message,'INOUTgain | Remove unassigned gain',4)~=6 then return true end
    live=match(row)
    if not live or R.GetPlayStateEx(row.project)~=0 then return nil,stale end
    local t=live.track
    return transaction(live,'Remove unassigned gain',function()
      local all=links(t)
      if live.owner then
        assert(all[live.owner] and all[live.owner][live.side]==live.id,stale)
        all[live.owner][live.side]=nil
        save(t,all)
      end
      local tree=T.read(t)
      local n=tree and tree.ids[live.id]
      if not n or not helper(t,n.i) or not R.TrackFX_Delete(t,n.i) then
        if live.owner then all[live.owner][live.side]=live.id;save(t,all) end
        error('The gain stage could not be removed.',0)
      end
    end)
  end
end
