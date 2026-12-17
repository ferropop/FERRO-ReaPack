-- A window opening or a new wrapper selection is an entry event. Remaining
-- inside that container never overrides the user's choice of another child.
return function(C)
  local R,T=reaper,C.T
  local project,tracks
  local function inspect(t,p,ft,fi)
    if not t or not R.ValidatePtr2(p,t,'MediaTrack*') then return end
    local raw=C.read(t)
    if raw=='' then tracks[t]=nil;return end
    local s=tracks[t] or {windows={}}
    tracks[t]=s
    local rev=R.GetProjectStateChangeCount(p)
    if s.rev~=rev or s.raw~=raw then
      s.tree=T.read(t)
      s.rev,s.raw=rev,raw
    end
    local tree=s.tree
    if not tree then return end
    local function enter(boxID,kind)
      local fresh=T.read(t)
      local box=fresh and fresh.ids[boxID]
      local n=box and C.child(fresh,C.read(t),box)
      if not n or box.count<2 then return end
      local b={project=p,track=t,id=n.id,index=n.i,kind=kind}
      C.show(b,fresh,C.U.lastParameter(b),box)
    end
    local visible=R.TrackFX_GetChainVisible(t)
    local node=tree.slots[visible]
    local active=t==ft and tree.slots[fi]
    if node and node.count and not C.owner(raw,node.id) and active then
      local parent=active.parent
      while parent and parent~=node do parent=parent.parent end
      if parent then node=active end
    end
    local heading=node and node.count and C.owner(raw,node.id) and node.id
    local boxID=heading or node and node.parent and C.owner(raw,node.parent.id) and node.parent.id
    local changed=boxID~=s.rack
    local opened=visible>=0 and not s.open
    s.rack,s.open=boxID,visible~=-1
    for id in raw:gmatch('([^|;]+)|[^|;]+;') do
      local box=tree.ids[id]
      if box and box.count and R.TrackFX_GetFXGUID(t,box.i)==id then
        local h=R.TrackFX_GetFloatingWindow(t,box.i)
        if C.live(h) then
          if s.windows[id]~=h then
            s.windows[id]=h
            enter(id,'container')
            return
          end
        else s.windows[id]=nil end
      end
    end
    -- A fresh rack can initially report the last helper as selected.
    -- Once open, only entering a wrapper heading triggers selection.
    if changed and boxID and (heading or opened) and not s.windows[boxID] then enter(boxID,'rack') end
  end
  return function()
    local p=R.EnumProjects(-1,'')
    if project~=p then project,tracks=p,{} end
    local ok,ti,item,_,i,flags=R.GetTouchedOrFocusedFX(1)
    local ft
    if ok and item==-1 and i and i>=0 and i~=0x2000000 and (i&0x1000000)==0 and ((flags or 0)&1)==0 then
      ft=ti==-1 and R.GetMasterTrack(p) or R.GetTrack(p,ti)
    end
    local hover=R.GetThingFromPoint(R.GetMousePosition())
    inspect(ft,p,ft,i)
    if hover and hover~=ft then inspect(hover,p,ft,i) end
    -- Observe closes even when the mouse and keyboard left the track.
    for t,s in pairs(tracks) do
      if t~=ft and t~=hover then
        if not R.ValidatePtr2(p,t,'MediaTrack*') then tracks[t]=nil
        else
          if s.rack and R.TrackFX_GetChainVisible(t)==-1 then s.rack,s.open=nil,false end
          for id,h in pairs(s.windows) do if not C.live(h) then s.windows[id]=nil end end
        end
      end
    end
  end
end
