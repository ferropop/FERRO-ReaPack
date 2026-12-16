local Input = {}
Input.__index = Input

local messages = {
  { name = 'WM_LBUTTONDOWN', button = 'left', down = true },
  { name = 'WM_LBUTTONUP', button = 'left', down = false },
  { name = 'WM_RBUTTONDOWN', button = 'right', down = true },
  { name = 'WM_RBUTTONUP', button = 'right', down = false },
}

function Input.new(reaperAPI)
  return setmetatable({ r = reaperAPI, seen = {}, owned = {}, pass = {}, held = {} }, Input)
end

function Input:release()
  local r, window = self.r, self.window
  if window and r.JS_Window_IsWindow(window) then
    for name in pairs(self.owned) do r.JS_WindowMessage_Release(window, name) end
  end
  self.window, self.seen, self.owned, self.pass, self.held = nil, {}, {}, {}, {}
end

function Input:attach(window)
  if self.window == window then return true end
  self:release()
  self.window = window
  for _, event in ipairs(messages) do
    if self.r.JS_WindowMessage_Intercept(window, event.name, true) ~= 1 then
      self:release()
      return false
    end
    self.owned[event.name] = true
    self.pass[event.name] = true
  end
  return true
end

function Input:dispatch(handle)
  local r, window = self.r, self.window
  local events = {}
  for _, event in ipairs(messages) do
    local ok, passed, time, low, high, x, y = r.JS_WindowMessage_Peek(window, event.name)
    if ok and time > (self.seen[event.name] or 0) then
      self.seen[event.name] = time
      if not passed then
        events[#events + 1] = { spec = event, time = time, low = low, high = high, x = x, y = y }
      end
    end
  end
  table.sort(events, function(a,b) return a.time < b.time end)
  for _, item in ipairs(events) do
    local event = item.spec
    local consumed
    if event.down then
      consumed = handle(event.button, true, item.x, item.y, item.low)
      self.held[event.button] = consumed
    elseif self.held[event.button] then
      self.held[event.button] = nil
      handle(event.button, false, item.x, item.y, item.low)
      consumed = true
    end
    if not consumed then
      -- The pointer can cross into a native control between polling cycles.
      r.JS_WindowMessage_Send(window, event.name, item.low, item.high, item.x, item.y)
    end
  end
end

function Input:arm(left, right, mouse)
  if mouse & 1 == 0 then self.held.left = nil end
  if mouse & 2 == 0 then self.held.right = nil end
  local leftArmed = self.held.left or (left and mouse & 1 == 0)
  local rightArmed = self.held.right or (right and mouse & 2 == 0)
  for _, event in ipairs(messages) do
    local pass = not (event.button == 'left' and leftArmed or event.button == 'right' and rightArmed)
    if pass ~= self.pass[event.name] then
      if self.r.JS_WindowMessage_PassThrough(self.window, event.name, pass) ~= 1 then
        self:release()
        return false
      end
      self.pass[event.name] = pass
    end
  end
  return true
end

return Input
