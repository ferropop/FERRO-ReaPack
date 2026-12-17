-- Use the existing INOUTgain installation and its single, normal gain panel.
local R=reaper
local C={build='0.5.0',title='FERRO_INOUTgain - Container'}
local scripts=R.GetResourcePath()..'/Scripts/'
local manual='ferro [c] - INOUTgain'
local packaged='FERRO_INOUTgain'
-- Use the controller and JSFX shipped with this action.
C.name=packaged
C.base=scripts..(C.name==packaged and 'FERRO/' or '')..C.name..'/'
C.effect='FERRO/FERRO_INOUTgain/FERRO_INOUTgain.jsfx'
local function lib(n) return dofile(C.base..'lib/'..n..'.lua') end
C.T,C.U,C.G,C.app=lib('tree'),lib('target'),lib('gain'),lib('start')
-- Bind the container GUID to a direct child GUID. Names are cosmetic.
local key='P_EXT:ferro_INOUTgain_wrapper_v1'
function C.read(t)
  local _,raw=R.GetSetMediaTrackInfo_String(t,key,'',false)
  return raw~='-' and raw or ''
end
function C.owner(raw,id)
  for box,owner in raw:gmatch('([^|;]+)|([^|;]+);') do
    if box==id then return owner end
  end
end
function C.bind(t,box,owner)
  local raw=C.read(t):gsub('([^|;]+)|([^|;]+);',function(id,child)
    if id==box or child==owner then return '' end
    return id..'|'..child..';'
  end)..box..'|'..owner..';'
  R.GetSetMediaTrackInfo_String(t,key,raw,true)
  assert(C.read(t)==raw,'Cannot save the container link.')
end
function C.child(tree,raw,box)
  if not box or not box.count then return end
  local n=tree.ids[C.owner(raw,box.id)]
  if n and n.parent==box and not n.count then return n end
end
-- On a fresh session the redirector may be off and the heading itself
-- selected. Reuse target.lua's floating/rack resolver on this private copy.
local make=C.U.make
function C.U.make(t,tree,i,kind,h)
  local box=tree and tree.slots[i]
  if box and box.count==0 and (C.owner(C.read(t),box.id) or C.T.prop(t,box.i,'renamed_name'):match('^%[c%]%*')) then
    return {id=box.id,index=i,track=t,project=R.EnumProjects(-1,''),empty=true,fromBox=box.id,kind=kind,hwnd=h}
  end
  if box and box.count then
    local n=C.child(tree,C.read(t),box)
    if n then
      local b=make(t,tree,n.i,kind,h)
      if b then b.fromBox=box.id;return b end
    end
  end
  return make(t,tree,i,kind,h)
end
function C.target()
  local b,msg=C.G.focused()
  if not b then
    local other=C.U.choose(true)
    if other and other.fromBox then b=other end
  end
  if b and not b.fromBox then
    local tree=C.T.read(b.track)
    local n=tree and tree.ids[b.id]
    if n and n.parent and C.child(tree,C.read(b.track),n.parent)==n then b.fromBox=n.parent.id end
  end
  return b,msg
end
function C.live(h)
  return h and R.JS_Window_IsWindow(h) and R.JS_Window_IsVisible(h)
end
function C.panel()
  -- Startup and a shortcut may have launched different installations.
  -- Retire a duplicate only if its registered script path matches exactly.
  local alt=C.name==manual and packaged or manual
  local other=scripts..(alt==packaged and 'FERRO/' or '')..alt..'/'
  if R.GetExtState(alt,'panel_v2')==other and R.file_exists(other..alt..' - Panel.lua') then
    local duplicate=R.AddRemoveReaScript(true,0,other..alt..' - Panel.lua',true)
    if duplicate>0 and R.GetToggleCommandStateEx(0,duplicate)==1 then R.Main_OnCommand(duplicate,0) end
  end
  local function current()
    return R.GetExtState(C.name,'panel_v2')==C.base and R.GetExtState(C.name,'panel_build')==C.app.build
  end
  if current() then return end
  local cmd=R.AddRemoveReaScript(true,0,C.base..C.name..' - Panel.lua',true)
  if cmd==0 then R.MB('Could not register the INOUTgain panel.',C.title,0);return end
  local function active() return R.GetToggleCommandStateEx(0,cmd)==1 end
  if active() and R.GetExtState(C.name,'panel_v2')==C.base then
    -- The old deferred controller still has its previous Delete callback.
    R.Main_OnCommand(cmd,0)
    return function()
      if current() then return true end
      if not active() then R.Main_OnCommand(cmd,0);return true end
    end
  elseif not active() then R.Main_OnCommand(cmd,0) end
end
-- Only a shortcut that started on a separate editor may restore it.
-- An observed container opening selects once, without changing window mode.
function C.show(b,tree,parameter,box,originalEditor)
  local t=b.track
  local n=tree.ids[b.id]
  if not n or not box or n.parent~=box then return end
  b.index=n.i
  local editor=C.U.editorFloat(t,n)
  if originalEditor and not editor then
    R.TrackFX_Show(t,n.i,3)
    editor=C.U.editorFloat(t,n)
  end
  local shell=R.TrackFX_GetFloatingWindow(t,box.i)
  if editor or originalEditor then
    b.kind,b.hwnd='float',editor
    if originalEditor then
      C.U.remember(t,n.i,parameter)
    else
      C.U.selectInside(t,n,parameter)
    end
  elseif C.live(shell) or b.kind=='container' then
    b.kind,b.hwnd='container',shell
    C.U.selectInside(t,n,parameter)
  elseif R.TrackFX_GetChainVisible(t)~=-1 then
    b.kind='rack'
    R.TrackFX_Show(t,n.i,1)
    C.U.remember(t,n.i,parameter)
    if not C.live(b.hwnd) then
      local hit=C.U.choose(false)
      if hit and hit.id==b.id and hit.track==t and hit.kind=='rack' then b.hwnd=hit.hwnd end
    end
  else
    return
  end
  if C.live(b.hwnd) then C.reveal(b) end
end
function C.reveal(b)
  local address=b.hwnd and R.JS_Window_AddressFromHandle(b.hwnd) or 0
  R.SetExtState(C.name,'reveal_v2',table.concat({R.GetTrackGUID(b.track),b.id,b.kind,
    ('%.0f'):format(address)},'|'),false)
end
return C
