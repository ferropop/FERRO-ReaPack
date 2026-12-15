-- FX addresses change when a parent chain changes size. Never retain slot
-- numbers across structural edits. Enumerate actual children, not visible rows.
local R=reaper
local T={}
local flag=0x2000000
function T.prop(t,i,k)
  local ok,v=R.TrackFX_GetNamedConfigParm(t,i,k)
  return ok and v or ''
end
function T.read(t)
  local tree={ids={},slots={},order={}}
  local function walk(parent,count,step)
    local siblings={}
    for pos=1,count do
      local i=pos-1
      if parent then
        i=tonumber(T.prop(t,parent.i,'container_item.'..(pos-1)))
        if not i or i~=parent.base+pos*step then return false end
      end
      local id=R.TrackFX_GetFXGUID(t,i)
      if not id or id=='' or tree.ids[id] or tree.slots[i] then return false end
      local n={i=i,id=id,pos=pos,siblings=siblings,parent=parent,step=step,
        base=parent and i or flag+pos}
      tree.ids[id],tree.slots[i],siblings[pos]=n,n,n
      tree.order[#tree.order+1]=n
      n.count=tonumber(T.prop(t,i,'container_count'))
      if n.count and n.count>0 and not walk(n,n.count,step*(count+1)) then return false end
    end
    return true
  end
  if walk(nil,R.TrackFX_GetCount(t),1) then return tree end
end
function T.serial(t,node)
  if not node then return false end
  local nextNode=node.siblings[node.pos+1]
  local function parallel(n)
    return n and (tonumber(T.prop(t,n.i,'parallel')) or 0)~=0
  end
  return not parallel(node) and not parallel(nextNode)
end
function T.sibling(node,side)
  return node.siblings[node.pos+(side=='IN' and -1 or 1)]
end
function T.insertAt(node,side)
  if side=='IN' then return node.i end
  local nextNode=T.sibling(node,'OUT')
  return nextNode and nextNode.i or node.i+node.step
end
return T
