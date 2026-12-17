-- Track controls for the FX owner's channel. Never infer it from track selection.
return function(I,ctx)
  local R=reaper
  local strip={}
  local gesture
  local isolated=3 -- ignore grouping and selection ganging
  local blue,white,muted=0x89c7ffff,0xf2f4f6ff,0xaebac5ff
  local osName=R.GetOS()
  local mac=osName:match('OSX') or osName:match('macOS')
  local function resetClick()
    -- ReaImGui swaps Ctrl and Cmd on Mac. A physical Ctrl-click can
    -- also arrive as an emulated right-click with ImGui's modifier cleared.
    return I.IsKeyDown(ctx,I.Mod_Ctrl) or
      (mac and (I.IsKeyDown(ctx,I.Mod_Super) or (R.JS_Mouse_GetState(32)&32)~=0))
  end
  local maxSlider=R.DB2SLIDER(12)
  local function clamp(n,a,b) return math.max(a,math.min(n,b)) end
  local function db(v) return v>0 and 20*math.log(v,10) or -math.huge end
  local function amplitude(n) return n<=-90 and 0 or 10^(n/20) end
  local function undo(b,name)
    R.Undo_OnStateChangeEx2(b.project,'INOUTgain - Track '..name,1,-1)
  end
  local function write(g,done)
    local t=g.b.track
    if g.key=='volume' then R.SetTrackUIVolume(t,g.value,false,done,isolated)
    elseif g.key=='pan' then R.SetTrackUIPan(t,g.value,false,done,isolated)
    else
      -- Dual pan has two independent positions. Leave the stereo width alone.
      if not R.SetMediaTrackInfo_Value(t,g.key,g.value) then return end
    end
    if done then undo(g.b,g.key=='volume' and 'volume' or 'pan') end
  end
  function strip.release()
    local g=gesture
    gesture=nil
    if not g or not g.changed then return end
    local b=g.b
    if not R.ValidatePtr2(0,b.project,'ReaProject*') or
       not R.ValidatePtr2(b.project,b.track,'MediaTrack*') or R.GetTrackGUID(b.track)~=g.guid then return end
    -- Finish only the original native gesture. Never replay an old position
    -- over an external edit when the window closes or the project switches.
    if g.key=='volume' then R.SetTrackUIVolume(b.track,0,true,true,isolated)
    elseif g.key=='pan' then R.SetTrackUIPan(b.track,0,true,true,isolated) end
    undo(b,g.key=='volume' and 'volume' or 'pan')
  end
  function strip.captured() return gesture~=nil end

  function strip.draw(b,X,Y,w,u,dl,region,rect,label,otherDrag)
    local t=b.track
    local ok,vol=R.GetTrackUIVolPan(t)
    local havePan,p1,p2,mode=R.GetTrackUIPan(t)
    local haveMute,mute=R.GetTrackUIMute(t)
    if not (ok and havePan and haveMute) then strip.release();return end
    local guid=R.GetTrackGUID(t)
    if gesture and (gesture.guid~=guid or gesture.mode~=mode) then strip.release() end
    local prefix=b.id..'strip'
    local master=t==R.GetMasterTrack(b.project)
    local _,name=R.GetTrackName(t)
    local n=math.floor(R.GetMediaTrackInfo_Value(t,'IP_TRACKNUMBER'))
    local title=master and 'Master' or ('%02d  %s'):format(n,name or '')
    local left,right=X+.72*u,X+w-.72*u
    local function text(x,y,s,c)
      local _,th=I.CalcTextSize(ctx,s)
      I.DrawList_AddText(dl,math.floor(x),math.floor(y-th/2),c,s)
    end
    local function line(x1,y1,x2,y2,c,th)
      I.DrawList_AddLine(dl,x1,y1,x2,y2,c,th)
    end
    rect(X,Y,X+w,Y+12.62*u,0x202833ff)
    rect(X,Y,X+w,Y+1,0x354150ff)
    local mid=Y+10.95*u
    local function toggle(id,x,on,color,action,setter)
      local click,hot=region(prefix..id,x,mid,2.42*u,2.12*u)
      I.SetItemTooltip(ctx,action..' track • '..title)
      if click then
        local result=setter(t,-1,isolated)
        if result>=0 then on=result~=0;undo(b,action:lower()) end
      end
      rect(x-1.21*u,mid-1.06*u,x+1.21*u,mid+1.06*u,on and color or hot and 0x475868ff or 0x303c4aff,.31*u)
      label(x,mid,id,on and 0x141a21ff or white)
    end
    toggle('M',X+(master and 10.03 or 8.63)*u,mute,0xff817fff,'Mute',R.SetTrackUIMute)
    if not master then
      toggle('S',X+11.43*u,(R.GetMediaTrackInfo_Value(t,'I_SOLO')&3)~=0,0xffcf67ff,'Solo',R.SetTrackUISolo)
    end
    local available=right-left
    local short=title
    if I.CalcTextSize(ctx,title)>available then
      local a,z=0,utf8.len(title) or 0
      while a<z do
        local m=(a+z+1)//2
        if I.CalcTextSize(ctx,title:sub(1,utf8.offset(title,m+1)-1)..'…')<=available then a=m
        else z=m-1 end
      end
      short=title:sub(1,utf8.offset(title,a+1)-1)..'…'
    end
    region(prefix..'title',left+available/2,Y+1.02*u,available,1.95*u)
    I.SetItemTooltip(ctx,'Track • '..title)
    text(left,Y+1.02*u,short,blue)
    rect(X,Y+2*u,X+w,Y+2*u+1,0x354150ff)
    rect(X+6.56*u,Y+2.5*u,X+6.56*u+1,Y+12*u,0x354150ff)

    local function slider(key,caption,value,reset,cx,cy,bw,bh)
      local volume=key=='volume'
      local function position(v)
        if volume then return v<=0 and 0 or clamp(R.DB2SLIDER(db(v))/maxSlider,0,1) end
        return (v+1)/2
      end
      local top,bottom=Y+2.98*u,Y+10.33*u
      local span=bottom-top
      local center=position(volume and 1 or 0)
      local _,hot,active=region(prefix..key,cx,cy,bw,bh)
      I.SetItemTooltip(ctx,'Track '..caption:lower()..' • '..title..'\nDrag up/down or scroll • Shift for fine control\nCtrl-click or double-click to reset')
      local fine=I.IsKeyDown(ctx,I.Mod_Shift)
      if gesture and gesture.key==key then
        if active then
          local dx,dy=I.GetMouseDelta(ctx)
          local delta=(not volume and math.abs(dx)>math.abs(dy)) and dx or -dy
          if delta~=0 then
            local g=gesture
            g.pos=clamp(g.pos+delta/span*(fine and .1 or 1),0,1)
            local pos=g.pos
            if not fine and math.abs(pos-center)*span<2 then pos=center end
            if volume then value=pos==center and 1 or amplitude(R.SLIDER2DB(pos*maxSlider))
            else value=pos*2-1 end
            if g.value~=value then
              g.changed,g.value=true,value
              write(g,false)
            end
          end
        else strip.release() end
      elseif not gesture and not otherDrag then
        local wheel=hot and I.GetMouseWheel(ctx) or 0
        local leftClick=I.IsItemClicked(ctx,0)
        local controlClick=(leftClick or (mac and I.IsItemClicked(ctx,1))) and resetClick()
        if leftClick or controlClick then
          if controlClick or I.IsMouseDoubleClicked(ctx,0) then
            if value~=reset then
              value=reset
              write({b=b,key=key,value=value},true)
            end
          else
            gesture={b=b,guid=guid,key=key,mode=mode,pos=position(value),value=value}
          end
        elseif wheel~=0 then
          local prior=value
          if volume then
            local now=math.max(-90,db(value))
            value=amplitude(math.min(math.max(12,now),now+wheel*(fine and .05 or .5)))
          else value=clamp(value+wheel*(fine and .002 or .02),-1,1) end
          if value~=prior then write({b=b,key=key,value=value},true) end
        end
      end
      local readout
      if volume then
        local d=db(value)
        readout=value<=0 and '−∞ dB' or math.abs(d)<.005 and '0.00 dB' or ('%+.2f dB'):format(d)
      else
        local pct=math.floor(math.abs(value)*100+.5)
        readout=pct==0 and 'C' or pct..(mode==6 and '' or '% ')..(value<0 and 'L' or 'R')
      end
      local bright=hot or active
      if volume then
        local x=X+2.05*u
        local fy=bottom-position(value)*span
        local function mark(d,s,major)
          local y=d and bottom-position(10^(d/20))*span or bottom
          local color=major and blue or muted
          line(x+(major and .45 or .86)*u,y,x+1.32*u,y,color,major and 1.8 or 1)
          if major then line(x-1.36*u,y,x-.45*u,y,color,1.8) end
          text(x+1.73*u,y,s,color)
        end
        mark(12,'+12')
        mark(0,'0',true)
        local last=bottom-center*span
        for _,d in ipairs({-6,-12,-18,-24,-36,-48,-60}) do
          local y=bottom-position(10^(d/20))*span
          if y-last>1.09*u and bottom-y>1.09*u then
            mark(d,tostring(d))
            last=y
          end
        end
        mark(nil,'−∞')
        rect(x-.19*u,top,x+.19*u,bottom,0x10151cff,.16*u)
        if fy<bottom then rect(x-.105*u,fy,x+.105*u,bottom,blue,.1*u) end
        -- A wide cap, with a hairline aligned to the actual dB position.
        rect(x-1.05*u,fy-.55*u,x+1.05*u,fy+.72*u,0x10151cff,.18*u)
        rect(x-1.02*u,fy-.63*u,x+1.02*u,fy+.59*u,bright and white or 0xc7d4dfff,.16*u)
        rect(x-.94*u,fy+.13*u,x+.94*u,fy+.49*u,bright and 0xc7d4dfff or 0x91a5baff,.09*u)
        line(x-.98*u,fy,x+.98*u,fy,0x233244ff,1.7)
        label(X+3.28*u,Y+11.73*u,readout,bright and blue or white)
      else
        local dual=mode==6
        local r=(dual and 1.18 or 1.87)*u
        local y=Y+5.94*u
        local angle=-math.pi/2+value*math.pi*.78
        local function arc(a,z,color)
          I.DrawList_PathArcTo(dl,cx,y,r,a,z,46)
          I.DrawList_PathStroke(dl,color,0,.18*u)
        end
        label(cx,Y+3.03*u,caption,muted)
        arc(-1.28*math.pi,.28*math.pi,0x445567ff)
        if value~=0 then arc(math.min(-math.pi/2,angle),math.max(-math.pi/2,angle),blue) end
        line(cx,y-r-.22*u,cx,y-r+.15*u,white,1.5)
        I.DrawList_AddCircleFilled(dl,cx,y,r*.79,bright and 0x506277ff or 0x354455ff,48)
        line(cx+.25*r*math.cos(angle),y+.25*r*math.sin(angle),
          cx+.68*r*math.cos(angle),y+.68*r*math.sin(angle),blue,.18*u)
        label(cx,Y+8.6*u,readout,bright and blue or white)
      end
    end
    slider('volume','Volume',vol,1,X+3.28*u,Y+7.3*u,6.42*u,10.38*u)
    if mode==6 then
      slider('D_DUALPANL','L',p1,-1,X+8.35*u,Y+5.83*u,3.38*u,7.25*u)
      slider('D_DUALPANR','R',p2,1,X+11.77*u,Y+5.83*u,3.38*u,7.25*u)
    else
      slider('pan','Pan',p1,0,X+10.03*u,Y+5.83*u,6.7*u,7.25*u)
    end
  end
  return strip
end
