-- Review is non-modal. Closing it snoozes the list for a minute.
return function(I,ctx,G)
  local R=reaper
  local project,due,rows,revision,refresh
  local ignored={}
  local function scan(now)
    rows={}
    for _,item in ipairs(G.audit(project) or {}) do
      if not ignored[item.key] then rows[#rows+1]=item end
    end
    revision=R.GetProjectStateChangeCount(project)
    due,refresh=now+60,now+1
  end
  return function(busy)
    local p,now=R.EnumProjects(-1,''),R.time_precise()
    if p~=project then project,due,rows,ignored=p,now+60,{},{} end
    if busy or (now<due and #rows==0) then return end
    if R.GetPlayStateEx(project)~=0 then return end
    if now>=due or (#rows>0 and now>=refresh and revision~=R.GetProjectStateChangeCount(project)) then
      scan(now)
    end
    if #rows==0 then return end
    local u=I.GetFontSize(ctx)
    I.SetNextWindowSize(ctx,34*u,math.min(29,10+#rows*5.5)*u,I.Cond_Appearing)
    local visible,open=I.Begin(ctx,'INOUTgain | Unassigned helpers',true,
      I.WindowFlags_NoDocking | I.WindowFlags_NoFocusOnAppearing | I.WindowFlags_NoSavedSettings)
    local chosen,ignore
    if visible then
      I.TextWrapped(ctx,'These gain stages may still affect your sound. Review each one before removing it.')
      if I.Button(ctx,'Remind in 1 min') then open=false end
      I.SameLine(ctx)
      if I.Button(ctx,'Dismiss these for now') then ignore=true;open=false end
      I.SetItemTooltip(ctx,'Hide these entries until you switch projects or restart the panel.')
      for _,row in ipairs(rows) do
        I.Separator(ctx)
        I.PushID(ctx,row.id)
        if I.Button(ctx,'Remove...') then chosen=row end
        I.SameLine(ctx)
        I.TextWrapped(ctx,row.trackLabel)
        I.TextWrapped(ctx,row.location)
        I.TextDisabled(ctx,row.status)
        I.PopID(ctx)
      end
      I.End(ctx)
    end
    if not open then
      if ignore then for _,row in ipairs(rows) do ignored[row.key]=true end end
      due,rows=now+60,{}
    elseif chosen then
      local ok,msg=G.removeUnlinked(chosen)
      if not ok then R.MB(msg,'INOUTgain',0) end
      rows,due={},0
    end
  end
end
