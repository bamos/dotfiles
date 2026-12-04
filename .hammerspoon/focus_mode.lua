-- On-demand app isolation. Windows remain freely movable between hotkey presses.
local M = {}
local modifiers = {"alt"}
local widthFraction, heightFraction = 0.825, 1.0
local resizeBorder = 8
local automatic, switchTimer, moveTimer = false, nil, nil
local focusScreenID
local windowScreens = {}
local movementFilter
local dragTap, dragTimer, activeDrag

local function cancelPendingSwitch()
  if switchTimer then
    switchTimer:stop()
    switchTimer = nil
  end
end

local function cancelPendingMove()
  if moveTimer then
    moveTimer:stop()
    moveTimer = nil
  end
end

local function cancelPendingDrag()
  if dragTimer then dragTimer:stop() end
  dragTimer, activeDrag = nil, nil
end

local function rememberScreen(window)
  local id, screen = window:id(), window:screen()
  if id and screen then windowScreens[id] = screen:id() end
end

local function positionWindow(window)
  -- Record the destination before resizing so our own move events are ignored.
  rememberScreen(window)
  -- Native full-screen windows already have their own placement.
  if not window:isFullScreen() then
    local screen = window:screen():frame()
    local width = math.floor(screen.w * widthFraction)
    local height = math.floor(screen.h * heightFraction)
    window:setFrameInScreenBounds({
      x = screen.x + math.floor((screen.w - width) / 2),
      y = screen.y + math.floor((screen.h - height) / 2),
      w = width,
      h = height,
    }, 0)
  end
end

local function applyFocus()
  local app = hs.application.frontmostApplication()
  local window = hs.window.focusedWindow()
  if not app or app:kind() ~= 1 or not window
      or not window:isStandard() or window:application():pid() ~= app:pid() then
    return false
  end
  local screen = window:screen()
  if not screen then return false end
  -- Automatic focus stays on the display selected with Option-A.
  if screen:id() ~= focusScreenID then return true end

  positionWindow(window)

  for _, other in ipairs(hs.application.runningApplications()) do
    if other:pid() ~= app:pid() and other:kind() == 1 and not other:isHidden() then
      local onFocusScreen, onOtherScreen = false, false
      for _, otherWindow in ipairs(other:allWindows()) do
        if otherWindow:isVisible() then
          local otherScreen, frame = otherWindow:screen(), otherWindow:frame()
          if otherScreen and frame.w > 0 and frame.h > 0 then
            if otherScreen:id() == focusScreenID then
              onFocusScreen = true
            else
              onOtherScreen = true
            end
          end
        end
      end
      -- Hiding an app hides all its windows, including those on other displays.
      if onFocusScreen and not onOtherScreen then other:hide() end
    end
  end
  return true
end

local function finishDrag(drag)
  dragTimer = hs.timer.doAfter(0.1, function()
    dragTimer = nil
    if not automatic or activeDrag ~= drag then return end
    if hs.eventtap.checkMouseButtons().left then
      finishDrag(drag)
      return
    end
    activeDrag = nil
    -- A click can close a window or trigger an app-driven layout change.
    if not drag.didDrag then return end
    local window = drag.window
    -- Closed windows can retain their ID while reporting an empty frame.
    if not window:id() or not window:isStandard() or window:isFullScreen() then return end
    local screen, frame = window:screen(), window:frame()
    if not screen or frame.w <= 0 or frame.h <= 0 then return end
    local resized = frame.w ~= drag.frame.w or frame.h ~= drag.frame.h
    -- Moving to a smaller display can resize the window without an edge drag.
    if screen:id() ~= drag.screenID and not (drag.resizing and resized) then
      positionWindow(window)
    elseif resized or frame.x ~= drag.frame.x or frame.y ~= drag.frame.y then
      M.stopAutomatic()
    end
  end)
end

local function trackDrag(event)
  if not automatic then return false end
  if event:getType() == hs.eventtap.event.types.leftMouseDragged then
    if activeDrag then activeDrag.didDrag = true end
    return false
  end
  cancelPendingDrag()
  local drag = {point = event:location()}
  activeDrag = drag
  -- Let the click focus its window, and keep accessibility queries out of the tap.
  dragTimer = hs.timer.doAfter(0.01, function()
    dragTimer = nil
    if not automatic or activeDrag ~= drag then return end
    local window = hs.window.focusedWindow()
    local screen = window and window:screen()
    if not window or not window:isStandard() or not screen or screen:id() ~= focusScreenID then
      activeDrag = nil
      return
    end
    local frame = window:frame()
    local point = drag.point
    -- macOS also lets users grab the resize border just outside the frame.
    if point.x < frame.x - resizeBorder or point.x > frame.x + frame.w + resizeBorder
        or point.y < frame.y - resizeBorder or point.y > frame.y + frame.h + resizeBorder then
      activeDrag = nil
      return
    end
    drag.resizing = point.x <= frame.x + resizeBorder or point.x >= frame.x + frame.w - resizeBorder
      or point.y <= frame.y + resizeBorder or point.y >= frame.y + frame.h - resizeBorder
    drag.window, drag.frame, drag.screenID = window, frame, screen:id()
    finishDrag(drag)
  end)
  return false
end

local function finishScreenMove(id)
  cancelPendingMove()
  moveTimer = hs.timer.doAfter(0.15, function()
    moveTimer = nil
    if not automatic then return end
    local window = hs.window.focusedWindow()
    if not window or window:id() ~= id or not window:isStandard() then return end
    if activeDrag or hs.eventtap.checkMouseButtons().left then
      finishScreenMove(id)
      return
    end
    local screen = window:screen()
    if screen and windowScreens[id] and screen:id() ~= windowScreens[id] then
      if screen:id() == focusScreenID then applyFocus() else positionWindow(window) end
    end
  end)
end

local function windowMoved(window)
  if not automatic then return end
  local focused = hs.window.focusedWindow()
  if not focused or window:id() ~= focused:id() then return end
  local id, screen = window:id(), window:screen()
  if not id or not screen then return end
  if screen:id() ~= focusScreenID and windowScreens[id] ~= focusScreenID then return end
  if not windowScreens[id] then
    rememberScreen(window)
  elseif screen:id() ~= windowScreens[id] then
    finishScreenMove(id)
  end
end

local function attemptSwitch(pid, attempts, windowID)
  cancelPendingSwitch()
  switchTimer = hs.timer.doAfter(0.12, function()
    switchTimer = nil
    if not automatic then return end
    local app = hs.application.frontmostApplication()
    if not app or app:pid() ~= pid then return end
    -- Clicking an inactive window's title bar can start a drag and an app switch.
    if activeDrag or hs.eventtap.checkMouseButtons().left then
      attemptSwitch(pid, attempts, windowID)
      return
    end
    -- Apps can announce a new window before it becomes the focused window.
    if windowID then
      local window = hs.window.focusedWindow()
      if not window or window:id() ~= windowID then
        if attempts > 1 then attemptSwitch(pid, attempts - 1, windowID) end
        return
      end
    end
    -- Newly launched or unhidden apps may not have a focused window yet.
    if not applyFocus() and attempts > 1 then
      attemptSwitch(pid, attempts - 1, windowID)
    end
  end)
end

local function windowCreated(window)
  if not automatic or not window:isStandard() then return end
  local screen = window:screen()
  if not screen or screen:id() ~= focusScreenID then return end
  local app, id = window:application(), window:id()
  if app and id and app:kind() == 1 then
    attemptSwitch(app:pid(), 8, id)
  end
end

local function windowFocused(window)
  rememberScreen(window)
  -- Switching between two windows of one app does not activate the app again.
  windowCreated(window)
end

local watcher = hs.application.watcher.new(function(_, event, app)
  if automatic and app
      and event == hs.application.watcher.activated then
    attemptSwitch(app:pid(), 8)
  end
end)

function M.stopAutomatic()
  automatic = false
  watcher:stop()
  cancelPendingSwitch()
  cancelPendingMove()
  cancelPendingDrag()
  if dragTap then dragTap:stop() end
  if movementFilter then movementFilter:unsubscribeAll() end
  windowScreens = {}
  focusScreenID = nil
  -- Leave windows and app visibility alone when stopping automatic mode.
end

function M.focus()
  cancelPendingSwitch()
  cancelPendingDrag()
  local window = hs.window.focusedWindow()
  local app = hs.application.frontmostApplication()
  local screen = window and window:screen()
  if not app or app:kind() ~= 1 or not window or not window:isStandard()
      or not screen or window:application():pid() ~= app:pid() then return false end
  focusScreenID = screen:id()
  return applyFocus()
end

function M.enableAutomatic()
  if not M.focus() then return end
  if not automatic then
    automatic = true
    movementFilter = movementFilter or hs.window.filter.new()
    movementFilter:subscribe(hs.window.filter.windowFocused, windowFocused)
    movementFilter:subscribe(hs.window.filter.windowMoved, windowMoved)
    movementFilter:subscribe(hs.window.filter.windowCreated, windowCreated)
    dragTap = dragTap or hs.eventtap.new({
      hs.eventtap.event.types.leftMouseDown,
      hs.eventtap.event.types.leftMouseDragged,
    }, trackDrag)
    dragTap:start()
    watcher:start()
  end
end

function M.status()
  return automatic and "automatic" or "manual"
end

M.hotkeys = {
  hs.hotkey.bind(modifiers, "a", M.enableAutomatic),
}

return M
