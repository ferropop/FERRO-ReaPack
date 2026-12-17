-- INOUTgain / two independent gain stages
return function(I,ctx,G)
  local R=reaper
  local V={}
  local here=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
  local strip=dofile(here..'strip.lua')(I,ctx)
  local drag,pressed
  local flags=I.WindowFlags_NoDecoration | I.WindowFlags_NoMove | I.WindowFlags_NoDocking |
    I.WindowFlags_NoSavedSettings | I.WindowFlags_NoNav | I.WindowFlags_NoFocusOnAppearing |
    I.WindowFlags_TopMost | I.WindowFlags_NoScrollWithMouse
  local white,muted,base,line=0xf2f4f6ff,0xaebac5ff,0x191e25ff,0x333d48ff
  local pi=math.pi
  local function report(ok,err)
    if not ok and err then R.MB(err,'INOUTgain',0) end
  end
  local function single(b,side,id,value)
    if G.write(b,side,id,value) then G.finish(b,id) end
  end
  local function exact(b,side,id,value)
    local ok,s=R.GetUserInputs('INOUTgain - '..side,1,'Gain (dB)',('%.2f'):format(value))
    if not ok then return end
    local n=tonumber((s:gsub(',','.')))
    if n and n>=-60 and n<=24 then single(b,side,id,n)
    else R.MB('Enter a value between -60 and +24 dB.','INOUTgain',0) end
  end
  local function finish()
    if drag and drag.changed then G.finish(drag.b,drag.id) end
    drag=nil
  end
  function V.release() finish(); strip.release(); pressed=false end
  function V.captured() return drag~=nil or strip.captured() or pressed end
  local unit,w,h
  function V.size()
    unit=math.max(12,I.GetFontSize(ctx))
    w,h=math.ceil(13.6*unit),math.ceil(26.9*unit)
    return w,h
  end
  function V.draw(b,state,x,y)
    I.SetNextWindowPos(ctx,x,y)
    I.SetNextWindowSize(ctx,w,h)
    I.PushStyleVar(ctx,I.StyleVar_WindowPadding,0,0)
    I.PushStyleVar(ctx,I.StyleVar_WindowBorderSize,0)
    I.PushStyleVar(ctx,I.StyleVar_WindowRounding,0)
    I.PushStyleColor(ctx,I.Col_WindowBg,base)
    local after
    pressed=false
    if I.Begin(ctx,'INOUTgain##ferro_buddy',nil,flags) then
      local dl=I.GetWindowDrawList(ctx)
      local X,Y=I.GetWindowPos(ctx)
      local u=unit
      local function label(cx,cy,text,color)
        local tw,th=I.CalcTextSize(ctx,text)
        I.DrawList_AddText(dl,math.floor(cx-tw/2),math.floor(cy-th/2),color,text)
      end
      local function rect(l,t,r,bottom,c,round)
        I.DrawList_AddRectFilled(dl,l,t,r,bottom,c,round or 0)
      end
      local function region(id,cx,cy,bw,bh)
        I.SetCursorScreenPos(ctx,cx-bw/2,cy-bh/2)
        local click=I.InvisibleButton(ctx,id,bw,bh)
        local hover,active=I.IsItemHovered(ctx),I.IsItemActive(ctx)
        if active then pressed=true end
        return click,hover,active
      end
      local function arc(cx,cy,radius,a,z,c,th)
        I.DrawList_PathArcTo(dl,cx,cy,radius,a,z,46)
        I.DrawList_PathStroke(dl,c,0,th)
      end
      rect(X,Y,X+w,Y+1.95*u,0x222933ff)
      label(X+w/2,Y+0.98*u,'INOUTgain',white)
      rect(X+w/2,Y+2.38*u,X+w/2+1,Y+10.91*u,line)
      if drag and (state[drag.side].id~=drag.id or state[drag.side].offline) then finish() end
      local function column(side,cx,accent)
        local s=state[side]
        local cy=Y+5.61*u
        local id=s.id
        label(cx,Y+2.99*u,side,id and accent or muted)
        local prefix=b.id..side..(id or '')
        if not id then
          if s.broken then
            label(cx,cy,'Moved',muted)
            label(cx,cy+1.28*u,'Check FX',muted)
          else
            local click,hover=region(prefix..'add',cx,cy+u,5.78*u,6.9*u)
            I.SetItemTooltip(ctx,'Insert '..side..' gain at 0 dB')
            local color=hover and accent or muted
            I.DrawList_AddCircle(dl,cx,cy,1.55*u,hover and accent or line,40,1.7)
            I.DrawList_AddLine(dl,cx-.53*u,cy,cx+.53*u,cy,color,2)
            I.DrawList_AddLine(dl,cx,cy-.53*u,cx,cy+.53*u,color,2)
            label(cx,Y+8.21*u,'Add '..side,color)
            if click then after=function() report(G.add(b,side)) end end
          end
          return
        end
        if s.offline then label(cx,cy,'Offline',muted)
        else
          local value=R.TrackFX_GetParam(b.track,s.index,0)
          local _,hover,active=region(prefix..'knob',cx,Y+6.26*u,5.82*u,5.38*u)
          I.SetItemTooltip(ctx,'Drag or scroll   •   Shift for fine control\nDouble-click to type   •   Cmd/Ctrl-click to reset\nRight-click to show the automation envelope')
          local fine=I.IsKeyDown(ctx,I.Mod_Shift)
          if I.IsItemClicked(ctx,1) then
            after=function() report(G.showEnvelope(b,side,id)) end
          elseif I.IsItemClicked(ctx,0) then
            if I.IsKeyDown(ctx,I.Mod_Ctrl) then single(b,side,id,0)
            elseif I.IsMouseDoubleClicked(ctx,0) then
              after=function() exact(b,side,id,value) end
            else drag={b=b,id=id,side=side,value=value} end
          elseif drag and drag.id==id then
            if active then
              local _,dy=I.GetMouseDelta(ctx)
              if dy~=0 then
                drag.value=math.max(-60,math.min(24,drag.value-dy*(fine and .01 or .1)))
                drag.changed=G.write(b,side,id,drag.value) or drag.changed
              end
            else finish() end
          elseif hover and not drag and not strip.captured() then
            local wheel=I.GetMouseWheel(ctx)
            if wheel~=0 then single(b,side,id,value+wheel*(fine and .05 or .5)) end
          end
          value=R.TrackFX_GetParam(b.track,s.index,0)
          local angle=-pi/2+(value/(value<0 and 60 or 24))*pi*.78
          local c=s.bypass and muted or accent
          local r=1.6*u
          arc(cx,cy,r,-1.28*pi,.28*pi,line,.19*u)
          if math.abs(value)>.004 then arc(cx,cy,r,math.min(angle,-pi/2),math.max(angle,-pi/2),c,.19*u) end
          I.DrawList_AddCircleFilled(dl,cx,cy,1.28*u,(hover or active) and 0x455261ff or 0x303b48ff,48)
          I.DrawList_AddLine(dl,cx+.46*u*math.cos(angle),cy+.46*u*math.sin(angle),
            cx+1.12*u*math.cos(angle),cy+1.12*u*math.sin(angle),c,.18*u)
          label(cx,Y+8.21*u,s.bypass and 'Bypassed' or (value==0 and '0.00 dB' or ('%+.2f dB'):format(value)),s.bypass and muted or white)
        end
        local ry=Y+10.03*u
        local click,hover=region(prefix..'remove',cx,ry,5.69*u,1.76*u)
        I.SetItemTooltip(ctx,'Remove '..side..' gain. Removing the last stage also unwraps an otherwise empty INOUTgain container.')
        rect(cx-2.84*u,ry-.88*u,cx+2.84*u,ry+.88*u,hover and 0x753e43ff or 0x29313cff,.35*u)
        label(cx,ry,'Remove',hover and 0xffedeaff or 0xd5dde5ff)
        if click then after=function() report(G.remove(b,side,id)) end end
      end
      column('IN',X+w*.25,0x55ddc1ff)
      column('OUT',X+w*.75,0xffb173ff)
      strip.draw(b,X,Y+11.42*u,w,u,dl,region,rect,label,drag~=nil)
      local cx,cy=X+w*.5,Y+25.39*u
      local click,hot=region(b.id..'deletePlugin',cx,cy,w-1.1*u,1.92*u)
      I.SetItemTooltip(ctx,'Delete the original plug-in and all linked gain stages together')
      rect(X+.55*u,cy-.96*u,X+w-.55*u,cy+.96*u,hot and 0x853d48ff or 0x39292fff,.35*u)
      label(cx,cy,'Delete plugin',hot and white or 0xffaaa8ff)
      if click then after=function() report(G.deletePlugin(b)) end end
      I.End(ctx)
    else V.release() end
    I.PopStyleColor(ctx)
    I.PopStyleVar(ctx,3)
    if after then after() end
  end
  return V
end
