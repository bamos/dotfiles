-- On-demand app isolation. Windows remain freely movable between hotkey presses.
local M = {}
local modifiers = {"alt"}
local widthFraction, heightFraction = 0.825, 1.0
local resizeBorder = 8
local automatic, switchTimer, moveTimer = false, nil, nil
local focusScreenID
local windowScreens = {}
local hiddenByFocus = {}
local splitTimer, splitFocusTimer, lastSplit
local movementFilter
local dragTap, dragTimer, activeDrag

-- Keep focus order even while automatic mode is off or has hidden the last app.
local recentWindows = hs.window.filter.new():setDefaultFilter({
  currentSpace = true, allowRoles = "*",
}):resume()

local function cancelPendingSwitch()
  if switchTimer then
    switchTimer:stop()
    switchTimer = nil
  end
end

local function cancelPendingSplit()
  if splitTimer then splitTimer:stop() end
  splitTimer = nil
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
      local standardWindows = {}
      for _, otherWindow in ipairs(other:allWindows()) do
        if otherWindow:isVisible() then
          local otherScreen, frame = otherWindow:screen(), otherWindow:frame()
          if otherScreen and frame.w > 0 and frame.h > 0 then
            if otherScreen:id() == focusScreenID then
              onFocusScreen = true
              -- Some apps report their standard windows as dialogs while hidden.
              local id = otherWindow:id()
              if id and otherWindow:isStandard() then standardWindows[id] = true end
            else
              onOtherScreen = true
            end
          end
        end
      end
      -- Hiding an app hides all its windows, including those on other displays.
      if onFocusScreen and not onOtherScreen then
        -- hide() can return false before macOS finishes hiding the app.
        hiddenByFocus[other:pid()] = standardWindows
        other:hide()
      end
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
  if not automatic or not app then return end
  if event == hs.application.watcher.unhidden then
    hiddenByFocus[app:pid()] = nil
  elseif event == hs.application.watcher.activated then
    attemptSwitch(app:pid(), 8)
  end
end)

function M.stopAutomatic()
  automatic = false
  watcher:stop()
  cancelPendingSplit()
  cancelPendingSwitch()
  cancelPendingMove()
  cancelPendingDrag()
  if dragTap then dragTap:stop() end
  if movementFilter then movementFilter:unsubscribeAll() end
  windowScreens = {}
  hiddenByFocus = {}
  focusScreenID = nil
  -- Leave windows and app visibility alone when stopping automatic mode.
end

function M.focus()
  cancelPendingSplit()
  cancelPendingSwitch()
  cancelPendingDrag()
  local window = hs.window.focusedWindow()
  local app = hs.application.frontmostApplication()
  local screen = window and window:screen()
  if not app or app:kind() ~= 1 or not window or not window:isStandard()
      or not screen or window:application():pid() ~= app:pid() then return false end
  focusScreenID = screen:id()
  if lastSplit and lastSplit.screen == focusScreenID then lastSplit = nil end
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

local function canSplit(window)
  local app = window and window:application()
  if not app or app:kind() ~= 1 or not window:id()
      or window:isMinimized() or window:isFullScreen() then return false end
  if not app:isHidden() then return window:isStandard() end
  local hidden = hiddenByFocus[app:pid()]
  return hidden and hidden[window:id()]
end

local function availableOn(window, screen)
  local otherScreen = window:screen()
  if not otherScreen or otherScreen:id() ~= screen:id() then return false end
  if not window:application():isHidden() then return true end

  -- The filter treats hidden windows as belonging to every Space.
  local space = hs.spaces.activeSpaceOnScreen(screen)
  for _, id in ipairs(hs.spaces.windowSpaces(window) or {}) do
    if id == space then return true end
  end
  return false
end

local function splitSide(split, id)
  for _, side in ipairs({"left", "right"}) do
    local member, above = split[side], nil
    while member do
      if member == id then return side, above end
      above, member = member, split.underneath[member]
    end
  end
end

local function splitWindowResized(split, window)
  local size = split.sizes[window:id()]
  if not size or not window:isVisible() then return false end
  local frame = window:frame()
  if frame.w <= 0 or frame.h <= 0 then return false end
  if frame.w == size.w and frame.h == size.h then return false end
  lastSplit = nil
  return true
end

-- Some apps keep closed windows in the filter with an empty frame and never
-- send a destroy event. Look for the window underneath on the next use.
local function splitPair(split, windows)
  local byID, pair = {}, {}
  for _, window in ipairs(windows) do
    local id = window:id()
    if id then byID[id] = window end
  end
  for _, side in ipairs({"left", "right"}) do
    local id = split[side]
    while split.underneath[id] and (not byID[id] or byID[id]:frame().w == 0) do
      local closed = id
      id = split.underneath[closed]
      split.underneath[closed] = nil
    end
    split[side] = id
    local window = byID[id]
    if not window or not window:isVisible() or not canSplit(window) then return end
    local screen = window:screen()
    if not screen or screen:id() ~= split.screen then return end
    pair[side] = window
  end
  return pair
end

local function previousWindow(current, screen)
  local windows = recentWindows:getWindows(hs.window.filter.sortByFocusedLast)
  -- After opening a window, the previous focus is the window underneath it.
  -- Option-S should still flip the two windows that are now side by side.
  local side = lastSplit and splitSide(lastSplit, current:id())
  if side then
    local split = lastSplit
    local pair = splitPair(split, windows)
    if pair and not splitWindowResized(split, pair.left)
        and not splitWindowResized(split, pair.right) then
      return side == "left" and pair.right or pair.left
    end
  end
  for _, window in ipairs(windows) do
    if window:id() ~= current:id() and canSplit(window) and availableOn(window, screen) then
      return window
    end
  end
end

local function fitSplit(first, second, bounds, vertical)
  local position, size = "x", "w"
  if vertical then position, size = "y", "h" end
  local span = bounds[size]
  local function place(window, offset, length)
    local frame = {x = bounds.x, y = bounds.y, w = bounds.w, h = bounds.h}
    frame[position], frame[size] = bounds[position] + offset, length
    window:setFrame(frame, 0)
  end

  local half = math.floor(span / 2)
  place(first, 0, half)
  local divider = math.min(span - 1, math.max(half, first:frame()[size]))
  place(second, divider, span - divider)
  local secondSize = second:frame()[size]
  local remaining = span - secondSize
  if remaining <= 0 then return end
  if remaining ~= divider then
    place(second, remaining, secondSize)
    if remaining < divider then
      place(first, 0, remaining)
    end
  end

  local firstFrame, secondFrame = first:frame(), second:frame()
  local function fits(frame)
    return frame.w > 0 and frame.h > 0
      and frame.x >= bounds.x and frame.x + frame.w <= bounds.x + bounds.w
      and frame.y >= bounds.y and frame.y + frame.h <= bounds.y + bounds.h
  end
  if fits(firstFrame) and fits(secondFrame)
      and firstFrame[position] + firstFrame[size] <= secondFrame[position] then
    return {[first:id()] = firstFrame, [second:id()] = secondFrame}
  end
end

local function layoutSplit(left, right, screen)
  local originalLeft, originalRight = left:frame(), right:frame()
  local bounds = screen:frame()
  -- Stack the panes if the apps' minimum widths exceed the display width.
  local sizes = fitSplit(left, right, bounds, false) or fitSplit(left, right, bounds, true)
  if sizes then return sizes end
  left:setFrame(originalLeft, 0)
  right:setFrame(originalRight, 0)
end

local function arrangeSplit(current, previous, screen)
  -- A new pair starts with the focused window on the left. For the same
  -- pair, move the left window to the right regardless of which has focus.
  local left, right = current, previous
  if lastSplit and lastSplit.screen == screen:id()
      and lastSplit.left == current:id() and lastSplit.right == previous:id() then
    left, right = previous, current
  end

  local sizes = layoutSplit(left, right, screen)
  if not sizes then return false end
  -- Cancel pending focus callbacks before they can undo the split.
  if screen:id() == focusScreenID then M.stopAutomatic() end

  lastSplit = {
    screen = screen:id(), left = left:id(), right = right:id(),
    active = current:id() == left:id() and "left" or "right",
    underneath = {}, sizes = sizes,
  }
  previous:raise()
  current:focus()
  return true
end

-- Follow focus for both newly opened windows and windows that already exist.
local splitEvents = hs.window.filter.new():setDefaultFilter({allowRoles = "*"})
splitEvents:subscribe(hs.window.filter.windowMoved, function(window)
  if lastSplit then splitWindowResized(lastSplit, window) end
end)

splitEvents:subscribe(hs.window.filter.windowFocused, function(window)
  if splitFocusTimer then splitFocusTimer:stop() end
  splitFocusTimer = nil
  local split, id = lastSplit, window:id()
  if not split or not id then return end
  if split.left == id then split.active = "left" end
  if split.right == id then split.active = "right" end

  local function placeFocusedWindow()
    splitFocusTimer = nil
    if lastSplit ~= split then return end
    local focused = hs.window.focusedWindow()
    if not focused or focused:id() ~= id then return end
    -- A click that focuses a window can also start a resize.
    if hs.eventtap.checkMouseButtons().left then
      splitFocusTimer = hs.timer.doAfter(0.1, placeFocusedWindow)
      return
    end
    local screen = focused:screen()
    if not screen or screen:id() ~= split.screen or not canSplit(focused) then return end
    local pair = splitPair(split, recentWindows:getWindows())
    if not pair then return end
    -- Move events are debounced, so check sizes before a switch can reset them.
    if splitWindowResized(split, pair.left) or splitWindowResized(split, pair.right) then return end

    local side, above = splitSide(split, id)
    side = side or split.active
    split.active = side
    if split[side] == id and split.sizes[split.left] and split.sizes[split.right] then
      return
    end

    pair[side] = focused
    local sizes = layoutSplit(pair.left, pair.right, screen)
    if not sizes then return end
    split.sizes = sizes
    if split[side] ~= id then
      -- Promote a window already underneath this pane without duplicating it.
      if above then split.underneath[above] = split.underneath[id] end
      split.underneath[id] = split[side]
      split[side] = id
    end

    local opposite = side == "left" and pair.right or pair.left
    opposite:raise()
    focused:raise()
  end
  splitFocusTimer = hs.timer.doAfter(0.1, placeFocusedWindow)
end)

function M.split()
  cancelPendingSplit()
  local current = hs.window.focusedWindow()
  if not canSplit(current) then return false end
  local screen = current:screen()
  local previous = screen and previousWindow(current, screen)
  if not previous then return false end

  if previous:isVisible() then
    return arrangeSplit(current, previous, screen)
  else
    -- unhide() is asynchronous. Don't resize either window if the user moved on.
    previous:application():unhide()
    local attempts = 10
    local function whenVisible()
      splitTimer = nil
      local focused = hs.window.focusedWindow()
      if not focused or (focused:id() ~= current:id() and focused:id() ~= previous:id()) then return end
      if previous:isVisible() and previous:isStandard() then
        if canSplit(current) and canSplit(previous) and current:screen() == screen
            and previous:screen() == screen then
          arrangeSplit(current, previous, screen)
        end
      elseif attempts > 0 then
        attempts = attempts - 1
        splitTimer = hs.timer.doAfter(0.04, whenVisible)
      end
    end
    whenVisible()
  end
  return true
end

M.hotkeys = {
  hs.hotkey.bind(modifiers, "a", M.enableAutomatic),
  hs.hotkey.bind(modifiers, "s", M.split),
}

return M
