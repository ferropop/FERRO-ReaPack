-- Keep the speaker/channel numbers of the source chain. Each FX pin
-- has two banks of 64 channels. The API returns two signed words per bank.
return function(T)
  local R=reaper
  local P={}
  local second=0x1000000
  local function signed(v) return v>=0x80000000 and v-0x100000000 or v end
  local function read(t,i,d,p)
    local a,b=R.TrackFX_GetPinMappings(t,i,d,p)
    assert(math.tointeger(a) and math.tointeger(b),'Cannot read all FX pin mappings.')
    return a & 0xffffffff,b & 0xffffffff
  end
  local function match(t,i,d,p,a,b,repair)
    local x,y=read(t,i,d,p)
    if a==x and b==y then return end
    if repair and R.TrackFX_SetPinMappings(t,i,d,p,signed(a),signed(b)) then
      x,y=read(t,i,d,p)
      if a==x and b==y then return end
    end
    error(('Could not preserve FX %s pin %d (channels %s).'):format(
      d==0 and 'input' or 'output',p%second+1,p>=second and '65–128' or '1–64'),0)
  end
  local function layout(t,i)
    assert(not R.TrackFX_GetOffline(t,i),'An offline FX cannot be checked for pin changes.')
    local kind,ins,outs=R.TrackFX_GetIOSize(t,i)
    assert(kind and kind>=0 and ins and ins>=0 and outs and outs>=0,'Cannot determine FX pin counts.')
    return {kind=kind,[0]=ins,[1]=outs,config=T.prop(t,i,'channel_config')}
  end
  function P.capture(t,n)
    local data=layout(t,n.i)
    data.pins={}
    for d=0,1 do
      for p=0,data[d]-1 do
        for bank=0,second,second do
          local index=p+bank
          local lo,hi=read(t,n.i,d,index)
          data.pins[#data.pins+1]={d,index,lo,hi}
        end
      end
    end
    return data
  end
  function P.apply(t,n,saved,repair)
    local current=layout(t,n.i)
    assert(current.kind==saved.kind and current[0]==saved[0] and current[1]==saved[1]
      and current.config==saved.config,'FX channel configuration or pin count changed.')
    for _,pin in ipairs(saved.pins) do
      match(t,n.i,pin[1],pin[2],pin[3],pin[4],repair)
    end
  end
  function P.width(t,parent)
    local channels
    if parent then channels=tonumber(T.prop(t,parent.i,'container_nch'))
    else channels=R.GetMediaTrackInfo_Value(t,'I_NCHAN') end
    assert(channels and channels>=2 and channels<=128 and channels%2==0,
      'Cannot determine the original chain channel count.')
    return math.floor(channels)
  end
  function P.bridge(t,box,channels,repair)
    assert(P.width(t,box.parent)==channels,'Parent channel count changed.')
    for _,key in ipairs({'container_nch','container_nch_in','container_nch_out'}) do
      if repair and tonumber(T.prop(t,box.i,key))~=channels then
        R.TrackFX_SetNamedConfigParm(t,box.i,key,tostring(channels))
      end
      assert(tonumber(T.prop(t,box.i,key))==channels,'Cannot match the original channel width.')
    end
    -- Also clear any unexpected mapping in the other bank. Copying the
    -- plug-in's own masks here would route its audio twice.
    for d=0,1 do
      for p=0,channels-1 do
        for bank=0,1 do
          local bit=p-64*bank
          local a=bit>=0 and bit<32 and 1<<bit or 0
          local b=bit>=32 and bit<64 and 1<<(bit-32) or 0
          match(t,box.i,d,p+bank*second,a,b,repair)
        end
      end
    end
  end
  return P
end
