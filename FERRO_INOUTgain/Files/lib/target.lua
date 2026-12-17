-- Resolve the user-facing FX. For a chain window the selected editor owns
-- the panel. A tree row number is never interpreted as an FX address.
local R=reaper
local here=debug.getinfo(1,'S').source:sub(2):match('^(.*[\\/])')
local T=dofile(here..'tree.lua')
local U={}
local function focus()
  local ok,ti,item,_,i,flags=R.GetTouchedOrFocusedFX(1)
  if not ok or item~=-1 or i<0 or (i&0x1000000)~=0 or ((flags or 0)&1)~=0 then return end
  return ti==-1 and R.GetMasterTrack(0) or R.GetTrack(0,ti),i
end
local function rackHandle(h,knownRack)
  local last
  local main=R.GetMainHwnd()
  for _=1,18 do
    if not h or h==main then break end
    local title=R.JS_Window_GetTitle(h) or ''
    if title:match('^FX: ') or R.JS_Window_FindChildByID(h,1076) then return h end
    last=h
    local p=R.JS_Window_GetParent(h)
    if p==h then break end
    h=p
  end
  if knownRack then return last end
end
local function live(h)
  return h and R.JS_Window_IsWindow(h) and R.JS_Window_IsVisible(h)
end
local function descendant(tree,i,parent)
  local n=tree.slots[i]
  while n and n.parent do
    if n.parent.i==parent then return true end
    n=n.parent
  end
end
function U.selected(t,tree)
  local i=R.TrackFX_GetChainVisible(t)
  if i<0 then return end
  local n=tree.slots[i]
  if n and n.count and n.count>0 then
    local ft,fi=focus()
    if ft==t and descendant(tree,fi,i) and not R.TrackFX_GetFloatingWindow(t,fi) then return fi end
    local selected=tonumber(T.prop(t,i,'chain_sel'))
    if selected and descendant(tree,selected,i) then return selected end
  end
  return i
end
function U.wrapperChild(t,tree,box)
  if not box or not box.count or box.count==0 then return end
  local _,raw=R.GetSetMediaTrackInfo_String(t,'P_EXT:ferro_INOUTgain_wrapper_v1','',false)
  for id,owner in (raw or ''):gmatch('([^|;]+)|([^|;]+);') do
    if id==box.id then
      local n=tree.ids[owner]
      if n and n.parent==box then return n end
    end
  end
end
function U.containerSelected(t,tree,n)
  if not n or U.wrapperChild(t,tree,n.parent)~=n then return false end
  local ft,fi=focus()
  local active=ft==t and tree.slots[fi]
  if active and active.parent==n.parent then return active==n end
  local other=n.siblings[n.pos+1] or n.siblings[n.pos-1]
  local value=tonumber(T.prop(t,n.i,'chain_sel'))
  if value and other then
    local adjacent=tonumber(T.prop(t,other.i,'chain_sel'))
    if adjacent~=nil and adjacent==value then return value==n.i or value==n.pos-1 end
    if value==0 or value==1 then return value==1 end
  end
  return true
end
-- A container's own FX chain and a separate child editor may coexist.
-- Always resolve the editor from the current child address after a move.
function U.editorFloat(t,n)
  local h=R.TrackFX_GetFloatingWindow(t,n.i)
  if live(h) and (not n.parent or h~=R.TrackFX_GetFloatingWindow(t,n.parent.i)) then return h end
end
local function wrappedFloat(t,tree,n)
  if n.parent and U.wrapperChild(t,tree,n.parent)==n then return U.editorFloat(t,n) end
end
function U.make(t,tree,i,kind,h)
  local n=tree and tree.slots[i]
  if not n then return nil,'Select a track plug-in in the FX chain.' end
  if kind=='float' and n.count then
    local child=U.wrapperChild(t,tree,n)
    if child and U.containerSelected(t,tree,child) then n,i,kind=child,child.i,'container' end
  end
  if (n.count and n.count>0) or T.prop(t,i,'fx_type')=='Container' then
    return nil,'Select the plug-in inside the container first.'
  end
  if not T.serial(t,n) then return nil,'Select a serial plug-in. Parallel lanes are unsupported.' end
  if kind~='float' then
    local editor=wrappedFloat(t,tree,n)
    if editor then kind,h='float',editor end
  end
  return {project=R.EnumProjects(-1,''),track=t,id=n.id,index=i,kind=kind,hwnd=h}
end
local function fromRack(t,hit,knownRack)
  local tree=T.read(t)
  if not tree then return nil,'Could not verify this track’s FX structure.' end
  local i=U.selected(t,tree)
  local h=rackHandle(hit,knownRack)
  if not h then
    local ft=focus()
    if ft==t then h=rackHandle(R.JS_Window_GetFocus()) end
  end
  return U.make(t,tree,i,'rack',h)
end
function U.choose(allowFocus)
  local x,y=R.GetMousePosition()
  local hit=R.JS_Window_FromPoint(x,y)
  local t,info=R.GetThingFromPoint(x,y)
  info=info or ''
  if t and info:match('^fx_chain') then return fromRack(t,hit,true) end
  local index=tonumber(info:match('^fx_(%d+)'))
  if t and index then
    if (index&0x1000000)~=0 then return nil,'Input and monitoring FX are unsupported.' end
    local tree=T.read(t)
    if tree then
      -- The floating HWND is authoritative when REAPER reports an ancestor.
      for _,n in ipairs(tree.order) do
        local h=R.TrackFX_GetFloatingWindow(t,n.i)
        if h and hit and (h==hit or R.JS_Window_IsChild(h,hit)) then
          return U.make(t,tree,n.i,'float',h)
        end
      end
      local h=tree.slots[index] and R.TrackFX_GetFloatingWindow(t,index)
      if live(h) then return U.make(t,tree,index,'float',h) end
    end
    return nil,'Could not verify the floating FX under the pointer.'
  end
  if not allowFocus and (info:match('^arrange') or info:match('^[tm]cp')) then return end
  local ft,fi=focus()
  if ft then
    if fi==0x2000000 or (fi<0x2000000 and fi>=R.TrackFX_GetCount(ft)) then return nil,'Invalid FX selection.' end
    local h=R.TrackFX_GetFloatingWindow(ft,fi)
    if live(h) and (allowFocus or (hit and (hit==h or R.JS_Window_IsChild(h,hit)))) then
      return U.make(ft,T.read(ft),fi,'float',h)
    end
    local rack=rackHandle(R.JS_Window_GetFocus())
    if allowFocus or (rack and hit and (hit==rack or R.JS_Window_IsChild(rack,hit))) then
      return fromRack(ft,rack)
    end
  end
  return nil,'Click a plug-in in the FX chain or point at its floating window, then press the shortcut.'
end
function U.window(b,tree)
  local n=tree and tree.ids[b.id]
  if not n then return end
  b.index=n.i
  -- A queued reveal or hover can still carry the old rack handle.
  if b.kind~='float' then
    local editor=wrappedFloat(b.track,tree,n)
    if editor then
      b.kind,b.hwnd='float',editor
      return editor
    end
  end
  if b.kind=='container' then
    if not U.containerSelected(b.track,tree,n) then return end
    return R.TrackFX_GetFloatingWindow(b.track,n.parent.i)
  end
  if b.kind=='rack' then
    if U.selected(b.track,tree)~=n.i then return end
    if not live(b.hwnd) then return end
    return b.hwnd
  end
  return R.TrackFX_GetFloatingWindow(b.track,n.i)
end
-- Remember the target's parameter before REAPER touches the inserted JSFX.
function U.lastParameter(b)
  local value=T.prop(b.track,b.index,'last_touched')
  local param=tonumber(value:match('^%s*%-?%d+[%s,]+(%-?%d+)%s*$'))
  return param and param>=0 and param or 0
end
function U.remember(t,i,touched)
  R.TrackFX_SetNamedConfigParm(t,i,'focused','1')
  local count=R.TrackFX_GetNumParams(t,i)
  if count>0 then
    local p=touched and touched>=0 and touched<count and touched or 0
    R.TrackFX_SetNamedConfigParm(t,i,'last_touched',tostring(p))
  end
end
function U.focusRackFX(b,n)
  local t,i=b.track,n.i
  -- A chain with no current selection (-2) is still open. Never reopen a
  -- closed chain or activate a different window after a floating delete.
  if b.kind~='rack' or R.TrackFX_GetChainVisible(t)==-1 then return end
  if b.hwnd and not live(b.hwnd) then return end
  if R.TrackFX_GetFXGUID(t,i)~=n.id then return end
  local touched=U.lastParameter({track=t,index=i})
  R.TrackFX_Show(t,i,1)
  if live(b.hwnd) and R.JS_Window_SetFocus then
    local list=R.JS_Window_FindChildByID(b.hwnd,1076)
    if live(list) then R.JS_Window_SetFocus(list) end
  end
  U.remember(t,i,touched)
end
-- Select the child in its own native container window. Showing the
-- child with TrackFX_Show(...,1) would open a separate full track rack.
function U.selectInside(t,n,touched)
  local other=n.siblings[n.pos+1] or n.siblings[n.pos-1]
  local value=tonumber(T.prop(t,n.i,'chain_sel'))
  local adjacent=other and tonumber(T.prop(t,other.i,'chain_sel'))
  local which=1
  -- If only the heading is selected, both children can report a
  -- cleared per-FX flag. Zero here need not mean shared slot zero.
  local heading=value==0 and adjacent==0 and n.parent and T.prop(t,n.parent.i,'chain_sel')=='1'
  if not heading and value and value==adjacent then
    which=value>=0x2000000 and n.i or n.pos-1
  end
  R.TrackFX_SetNamedConfigParm(t,n.i,'chain_sel',tostring(which))
  U.remember(t,n.i,touched)
end
function U.reselect(b,tree,touched)
  local n=tree and tree.ids[b.id]
  if not n then return end
  local t,i=b.track,n.i
  b.index=i
  local editor=wrappedFloat(t,tree,n)
  if editor then
    b.kind,b.hwnd='float',editor
    U.remember(t,i,touched)
    return
  end
  if b.kind=='container' and n.parent and live(R.TrackFX_GetFloatingWindow(t,n.parent.i)) then
    U.selectInside(t,n,touched)
    return
  end
  local visible=R.TrackFX_GetChainVisible(t)~=-1
  -- Set the saved chain selection even when the rack is closed. Do not
  -- show the chain just to restore its selection for a floating editor.
  R.TrackFX_SetNamedConfigParm(t,i,'chain_sel','1')
  -- If selection is reported as a shared chain index instead of a
  -- per-instance flag, resolve it using the freshly enumerated FX address.
  local other=n.siblings[n.pos+1] or n.siblings[n.pos-1]
  if other and i~=1 and T.prop(t,i,'chain_sel')=='1' and
      T.prop(t,other.i,'chain_sel')=='1' then
    R.TrackFX_SetNamedConfigParm(t,i,'chain_sel',tostring(i))
  end
  if visible and U.selected(t,tree)~=i then R.TrackFX_Show(t,i,1) end
  U.remember(t,i,touched)
end
return U
