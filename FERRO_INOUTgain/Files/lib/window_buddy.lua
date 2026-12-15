-- Window Buddies / floating window follower. No FX-specific state here.
-- A provider supplies hover(), window(target), state(target).
-- A view supplies size(), draw(target,state,x,y), captured() and release().
return function(I,ctx,provider,view)
  local R=reaper
  local project,current,window,box
  local untilTime=0
  local releaseDelay=2.0
  local function reset()
    view.release()
    current,window,box=nil,nil,nil
    untilTime=0
  end
  local function rect(h)
    if not h or not R.JS_Window_IsWindow(h) or not R.JS_Window_IsVisible(h) then return end
    local ok,l,t,r,b=R.JS_Window_GetRect(h)
    if not ok or r<=l or math.abs(t-b)<10 or l < -30000 then return end
    return {l,t,r,b}
  end
  local function inside(x,y,l,t,r,b)
    return x>=l and x<r and y>=math.min(t,b) and y<math.max(t,b)
  end
  local function place(bounds,w,h)
    local l,t,r,b=table.unpack(bounds)
    local ml,mt,mr,mb=R.JS_Window_GetViewportFromRect(l,t,r,b,true)
    local L,T=I.PointConvertNative(ctx,l,t)
    local F,B=I.PointConvertNative(ctx,r,b)
    local left,top=I.PointConvertNative(ctx,ml,mt)
    local right,bottom=I.PointConvertNative(ctx,mr,mb)
    top,bottom=math.min(top,bottom),math.max(top,bottom)
    local x,y=F+2,math.min(T,B)
    if x+w>right then
      if L-w-2>=left then x=L-w-2
      else
        x=F-w
        if y-h-2>=top then y=y-h-2
        elseif math.max(T,B)+h+2<=bottom then y=math.max(T,B)+2 end
      end
    end
    return math.max(left,math.min(x,right-w)),math.max(top,math.min(y,bottom-h))
  end

  local function tick(request)
    I.GetTime(ctx)
    local now=R.time_precise()
    local p=R.EnumProjects(-1,'')
    if p~=project then reset(); project=p end
    local mx,my=R.GetMousePosition()
    local x,y=I.PointConvertNative(ctx,mx,my)
    local overPanel=box and inside(x,y,box[1]-2,box[2]-1,box[3]+2,box[4]+1)
    local captured=view.captured()
    local candidate=request
    if not candidate and not captured and not overPanel then candidate=provider.hover() end
    local state,bounds
    if candidate then
      local h=provider.window(candidate)
      local area=rect(h)
      local candidateState=area and provider.state(candidate)
      if candidateState and candidateState.managed then
        if not current or window~=h or current.id~=candidate.id or current.track~=candidate.track then reset() end
        current,window,state,bounds=candidate,h,candidateState,area
        untilTime=now+releaseDelay
      end
    end
    if not current then return end
    if not bounds then
      if provider.window(current)~=window then reset(); return end
      bounds=rect(window)
      if captured or overPanel then untilTime=now+releaseDelay end
      if not bounds or now>=untilTime then reset(); return end
      state=provider.state(current)
    end
    if not state or not state.managed then reset(); return end
    local width,height=view.size()
    local px,py=place(bounds,width,height)
    box={px,py,px+width,py+height}
    view.draw(current,state,px,py)
  end
  return tick,reset
end
