-- All destructive operations are user initiated. Re-read the tree after
-- prompts and before each delete because container addresses can change.
return function(M,T,links,save,helper,transaction,U)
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
  local function neighbor(b,tree,target)
    if b.kind~='rack' then return end
    local previous,passed
    for _,n in ipairs(tree.order) do
      if n==target then
        if previous then return previous end
        passed=true
      elseif leaf(b.track,n) and not helper(b.track,n.i) then
        if passed then return n.id end
        previous=n.id
      end
    end
  end
  local function deletePlan(b)
    local s=M.state(b)
    if not s or not s.managed or s.IN.broken or s.OUT.broken then return end
    local t=b.track
    local tree=T.read(t)
    local target=tree and tree.ids[b.id]
    if not leaf(t,target) or helper(t,target.i) then return end
    local all=links(t)
    local link=all[b.id]
    if not link then return end
    local ids={}
    local stages={}
    for _,side in ipairs({'OUT','IN'}) do
      local id=s[side].id
      if id then
        if link[side]~=id then return end
        for owner,pair in pairs(all) do
          if owner~=b.id and (pair.IN==id or pair.OUT==id) then return end
        end
        ids[#ids+1]=id
        stages[#stages+1]=side
      end
    end
    ids[#ids+1]=target.id
    local location=trackLabel(t)..'\n'..path(t,target)
    return {ids=ids,location=location,what=table.concat(stages,' + '),focusID=neighbor(b,tree,target),
      key=signature(target)..'|'..table.concat(ids,'|')..'|'..location}
  end
  function M.deletePlugin(b)
    local plan=deletePlan(b)
    if not plan then return nil,'Check the FX chain. A link moved or is ambiguous. Nothing was deleted.' end
    local question=plan.location..'\n\nDelete this plug-in, its '..plan.what..
      ' gain and their automation?\n\nUndo will cover the entire group.'
    if R.MB(question,'INOUTgain | Delete plugin',4)~=6 then return true end
    local current=deletePlan(b)
    if not current or current.key~=plan.key then return nil,'The FX chain changed. Nothing was deleted.' end
    local t=b.track
    return transaction(b,'Delete plugin and linked gain',function()
      local all=links(t)
      local previous=all[b.id]
      all[b.id]=nil
      save(t,all)
      for k,id in ipairs(current.ids) do
        local tree=T.read(t)
        local n=tree and tree.ids[id]
        local isTarget=id==b.id
        local valid=leaf(t,n) and (isTarget and not helper(t,n.i) or not isTarget and helper(t,n.i))
        if not valid or not R.TrackFX_Delete(t,n.i) then
          all[b.id]=previous
          save(t,all)
          error(k==1 and 'REAPER could not delete this group. Nothing was deleted.'
            or 'REAPER stopped partway through deletion. Use Undo to restore the group.',0)
        end
      end
      if current.focusID and M.valid(b) then
        local tree=T.read(t)
        local nextFX=tree and tree.ids[current.focusID]
        if leaf(t,nextFX) and not helper(t,nextFX.i) then
          U.focusRackFX(b,nextFX)
        end
      end
    end)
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
