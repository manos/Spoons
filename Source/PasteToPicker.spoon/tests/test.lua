local source = assert(arg[1], "Pass the Spoon init.lua path")
local failures = 0

local function fixture(options)
  options = options or {}
  local world = {now = 0, timers = {}, alerts = {}, keys = {}, typed = 0, stray = 0, selected = false, presses = 0, submitted = false, syntheticMods = {}}
  world.go = options.alreadyOpen or false
  world.readyAt = world.go and 0 or math.huge
  local function copyMods(mods)
    local flags = {}
    for _, mod in ipairs(mods or {}) do flags[mod] = true end
    return flags
  end
  local function element(attributes)
    local timeout = 1
    return {
      setTimeout = function(_, seconds) timeout = seconds; return true end,
      getTimeout = function() return timeout end,
      attributeValue = function(_, key)
        local value = attributes[key]
        if type(value) == "function" then return value() end
        return value
      end,
    }
  end
  local button = element({AXIdentifier = "OKButton", AXEnabled = function() return world.selected and not options.disabled end})
  button.performAction = function(self, action)
    assert(action == "AXPress", "must press the picker button")
    assert(world.selected and world.text == world.savedPath, "must select the exact image first")
    world.presses = world.presses + 1
    if options.pressFails then return nil end
    if options.pressDuration and self:getTimeout() < options.pressDuration then return false end
    if not options.stuck then world.closeAt = world.now + (options.closeDelay or 0.2) end
    return self
  end
  local field = element({AXIdentifier = "PathTextField", AXRole = "AXTextField", AXEnabled = true,
    AXValue = function() return world.text or "" end})
  local panel = element({AXIdentifier = options.noPicker and "ordinary-window" or "open-panel",
    AXDefaultButton = options.noPicker and nil or button, AXChildren = {button}})
  local go = element({AXIdentifier = "GoToWindow", AXChildren = {field}})
  local function currentWindow()
    if world.submitted then return nil end
    if world.go then return world.now >= world.readyAt and go or nil end
    return panel
  end
  local app = {bundleID = function() return options.finder and "com.apple.finder" or "test.app" end, pid = function() return 10 end, isRunning = function() return true end}
  local other = {pid = function() return 20 end}
  local ax = element({AXFocusedWindow = currentWindow,
    AXFocusedUIElement = function() return world.go and world.now >= world.readyAt and field or nil end})
  local function dispatchKey(mods, key)
    world.keys[#world.keys + 1] = {key = key, mods = copyMods(mods), at = world.now}
    if key == "g" and copyMods(mods).cmd and copyMods(mods).shift then world.go = true; world.readyAt = world.now + (options.delay or 0.75)
    elseif key == "a" and copyMods(mods).cmd then world.text = ""
    elseif key == "return" then
      if world.go and world.now >= world.readyAt and world.text == world.savedPath then
        world.selectionAt = world.now + 0.2
      else world.stray = world.stray + 1 end
    end
  end
  local function keyStroke(mods, key)
    -- Mirrors hs.eventtap.keyStroke: both keyDown and keyUp carry `mods`,
    -- leaving synthetic modifier flags set in macOS's combined event state.
    world.syntheticMods = copyMods(mods)
    dispatchKey(mods, key)
  end
  _G.hs = {
    application = {frontmostApplication = function()
      return options.switchAt and world.now >= options.switchAt and other or app
    end},
    axuielement = {applicationElement = function() return ax end},
    osascript = {applescript = function()
      assert(options.finder and options.noPicker, "only query Finder for a direct save")
      return true, options.folder
    end},
    fs = {
      attributes = function(path, key)
        assert(key == "mode")
        return path == options.folder and options.mode or nil
      end,
      symlinkAttributes = function(path)
        return options.collision and not path:match("%-2%.png$") and {} or nil
      end,
    },
    pasteboard = {readImage = function()
      if options.noImage then return nil end
      return {saveToFile = function(_, filename)
        world.savedPath = filename
        return not options.saveFails
      end}
    end},
    alert = {show = function(message) world.alerts[#world.alerts + 1] = message end},
    timer = {
      absoluteTime = function() return world.now * 1e9 end,
      usleep = function(delay) world.now = world.now + delay / 1e6 end,
      doEvery = function(interval, callback)
        local timer = {enabled = true, callback = callback, stop = function(self) self.enabled = false end}
        world.timers[#world.timers + 1] = timer
        return timer
      end,
    },
    eventtap = {
      checkKeyboardModifiers = function()
        local flags = {}
        if world.now < (options.releaseAt or 0) then flags.ctrl = true; flags.alt = true; flags.cmd = true end
        for k, v in pairs(world.syntheticMods) do if v then flags[k] = true end end
        return flags
      end,
      keyStroke = keyStroke,
      keyStrokes = function(text)
        world.syntheticMods = {}
        world.typed = world.typed + 1
        if world.go and world.now >= world.readyAt then world.text = text else world.stray = world.stray + 1 end
      end,
      event = {newKeyEvent = function(mods, key, down)
        local eventFlags = copyMods(mods)
        return {
          setFlags = function(self, flags) eventFlags = flags or {}; return self end,
          post = function()
            world.syntheticMods = eventFlags
            if down then dispatchKey(mods, key) end
          end,
        }
      end},
    },
  }
  function world:advance(seconds)
    local untilTime = self.now + seconds
    while self.now < untilTime do
      self.now = self.now + 0.05
      if self.selectionAt and self.now >= self.selectionAt then self.selected = true; self.go = false; self.selectionAt = nil end
      if self.closeAt and self.now >= self.closeAt then self.submitted = true; self.closeAt = nil end
      for _, timer in ipairs(self.timers) do if timer.enabled then timer.callback() end end
    end
  end
  return assert(loadfile(source))(), world
end

local function test(name, options, verify)
  local ok, err = pcall(function()
    local spoonObject, world = fixture(options)
    spoonObject:pasteImageToPicker()
    world:advance(5)
    verify(world, spoonObject)
  end)
  print((ok and "PASS " or "FAIL ") .. name .. (ok and "" or ": " .. tostring(err)))
  if not ok then failures = failures + 1 end
end

test("waits for a slow picker and submits the image once", {delay = 0.75}, function(w, spoon)
  assert(w.selected and w.submitted and w.presses == 1, "image was not submitted exactly once")
  assert(spoon.lastResult.state == "submitted", "must verify that the picker closed")
  assert(w.stray == 0, "typed before the field was ready")
  local returns = 0; for _, event in ipairs(w.keys) do if event.key == "return" then returns = returns + 1 end end
  assert(returns == 1, "must use the button, not a second Return that could reach the webpage")
end)
test("waits for shortcut modifiers to be released", {releaseAt = 0.5}, function(w)
  assert(w.selected and w.keys[1].at >= 0.5)
end)
test("attaches on the first attempt when modifier flags stay set", {
  releaseAt = math.huge,
}, function(w, spoon)
  assert(w.submitted and w.presses == 1 and w.stray == 0, spoon.lastResult.state)
end)
test("reuses an already open path field", {alreadyOpen = true}, function(w)
  assert(w.selected)
  for _, event in ipairs(w.keys) do assert(event.key ~= "g", "reopened an existing path sheet") end
end)
test("stops if the user changes apps", {switchAt = 0.2}, function(w)
  assert(w.typed == 0 and not w.selected)
  assert(#w.alerts == 1)
end)
test("does not type into an ordinary app window", {noPicker = true}, function(w)
  assert(#w.keys == 0 and w.typed == 0 and #w.alerts == 1)
end)
test("empty clipboard does not operate the picker", {noImage = true}, function(w)
  assert(#w.keys == 0 and #w.alerts == 1)
end)
test("failed image save does not operate the picker", {saveFails = true}, function(w)
  assert(#w.keys == 0 and #w.alerts == 1)
end)
test("does not press a disabled Open button", {disabled = true}, function(w, spoon)
  assert(w.presses == 0 and spoon.lastResult.state == "timeout")
end)
test("presses only once while the picker closes slowly", {closeDelay = 1}, function(w, spoon)
  assert(w.presses == 1 and w.submitted and spoon.lastResult.state == "submitted")
end)
test("reports a failed button action without retrying", {pressFails = true}, function(w, spoon)
  assert(w.presses == 1 and not w.submitted and spoon.lastResult.state == "error")
end)
test("does not report success if the picker stays open", {stuck = true}, function(w, spoon)
  assert(w.presses == 1 and not w.submitted and spoon.lastResult.state == "timeout")
end)
test("changing apps after path confirmation prevents submission", {switchAt = 1.15}, function(w, spoon)
  assert(w.presses == 0 and spoon.lastResult.state == "cancelled")
end)
test("saves a PNG directly into the current Finder folder", {
  finder = true, noPicker = true, folder = "/my folder/", mode = "directory", collision = true,
}, function(w, spoon)
  assert(w.savedPath:match("^/my folder/clipboard%-%d+%-%d+%-2%.png$"))
  assert(spoon.lastResult.state == "saved" and #w.keys == 0 and #w.timers == 0)
end)
test("Finder virtual view does not redirect the save", {finder = true, noPicker = true}, function(w)
  assert(not w.savedPath and #w.alerts == 1)
end)
test("reports a failed Finder write", {
  finder = true, noPicker = true, folder = "/read-only/", mode = "directory", saveFails = true,
}, function(w, spoon)
  assert(w.savedPath and #w.alerts == 1 and spoon.lastResult.state == "error")
end)
test("Finder open panel still submits the image", {finder = true}, function(w)
  assert(w.submitted and w.savedPath:match("^/tmp/"))
end)
test("clears synthetic modifier flags after opening Go to Folder", {}, function(w, spoon)
  assert(w.submitted and spoon.lastResult.state == "submitted")
  assert(next(w.syntheticMods) == nil, "synthetic modifier flags remained stuck")
end)
test("raises AX timeout before pressing a slow Open button", {pressDuration = 0.1}, function(w, spoon)
  assert(w.presses == 1 and w.submitted and spoon.lastResult.state == "submitted")
end)
os.exit(failures == 0 and 0 or 1)
