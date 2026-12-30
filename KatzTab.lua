-- KatzTab: Blizzard Classic style tab targeting for the 1.12.1 client.
--
-- The 1.12 client only considers enemies in a narrow cone in front of your
-- CHARACTER, and walks a list it saved on the first press. This replaces
-- TargetNearestEnemy(), which the normal Tab / Shift-Tab bindings call, so
-- there is nothing to rebind.
--
-- Written for Lua 5.0 (no #, no %, no string.match).

local VERSION = "1.8"

local DEFAULTS = {
  enabled = true,
  range   = 40,    -- yards
  height  = 10,    -- max yards above or below you, 0 = no limit
  lock    = false, -- true: while fighting, only cycle enemies that are in combat
  marks   = true,  -- marked enemies first, in the order below
  order   = "87",  -- raid mark numbers, first to last (8 skull, 7 X, ... 1 star)
  closest = false, -- only cycle the closest 3
  los     = true,  -- need line of sight
  reset   = 3,     -- seconds without a press before the cycle starts over
}

local REAR_RANGE = 10    -- attackers behind you count within this range
local CLOSEST_COUNT = 3
local MELEE = 3          -- line of sight is unreliable this close
local COARSE_HEIGHT = 6  -- the only height step UnitXP lets us detect

local MARKS = { "star", "circle", "diamond", "triangle", "moon", "square", "X", "skull" }
local PLACES = { "1st", "2nd", "3rd", "4th", "5th", "6th", "7th", "8th" }

local db = DEFAULTS
local seen = {}          -- guid -> last time we knew the unit existed
local seenCount = 0
local hist = {}          -- guids picked in this cycle, in order
local lastPress = 0
local lastSweep = 0
local plateReach = 0      -- farthest a nameplate has been seen, in yards
local debugOn = false
local inWorld = false    -- never ask the client about units while this is false

local nativeTarget = TargetNearestEnemy
local hasSuperWoW, hasUnitXP, hasLoS

local function say(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffKatzTab|r: " .. msg)
end

-- Call that returns nil instead of raising an error.
local function try(fn, a, b, c, d)
  if not fn then return nil end
  local ok, r1, r2, r3 = pcall(fn, a, b, c, d)
  if ok then return r1, r2, r3 end
end

local function guidOf(unit)
  local exists, guid = UnitExists(unit)
  if exists and type(guid) == "string" then return guid end
end

---------------------------------------------------------------------------
-- Which units are around
---------------------------------------------------------------------------

local function prune()
  local now = GetTime()
  seenCount = 0
  for guid, t in pairs(seen) do
    if UnitExists(guid) then
      seen[guid] = now
      seenCount = seenCount + 1
    elseif now - t > 120 then
      seen[guid] = nil
    else
      seenCount = seenCount + 1
    end
  end
end

-- Runs inside event handlers, so it must not call any unit function: during a
-- logout the client has already freed its units and would crash.
local function remember(guid)
  if type(guid) ~= "string" or string.sub(guid, 1, 2) ~= "0x" then return end
  local now = GetTime()
  if not seen[guid] then
    if seenCount >= 600 then
      seenCount = 0
      for g, t in pairs(seen) do
        if now - t > 60 then seen[g] = nil else seenCount = seenCount + 1 end
      end
      if seenCount >= 600 then seen = {}; seenCount = 0 end
    end
    seenCount = seenCount + 1
  end
  seen[guid] = now
end

-- Nameplates that are showing: guid -> how far from the screen centre (0..1+).
-- A visible plate proves that the unit is on the screen.
local function readPlates()
  local plates = {}
  local cx, cy = WorldFrame:GetCenter()
  if not cx then return plates end
  local ws = WorldFrame:GetEffectiveScale()
  cx, cy = cx * ws, cy * ws
  local children = { WorldFrame:GetChildren() }
  for i = 1, table.getn(children) do
    local f = children[i]
    if f:IsVisible() then
      local id = try(f.GetName, f, 1)
      if type(id) == "string" and string.sub(id, 1, 2) == "0x" then
        local guid = guidOf(id)
        local x, y = f:GetCenter()
        if guid and x then
          local s = f:GetEffectiveScale()
          local dx = math.abs(x * s - cx) / cx
          local dy = math.abs(y * s - cy) / cy
          plates[guid] = dx + dy * 0.25
          remember(guid)
        end
      end
    end
  end
  return plates
end

---------------------------------------------------------------------------
-- Geometry
---------------------------------------------------------------------------

local function positions(guid)
  -- SuperWoW may replace ClassicAPI's UnitPosition with one that refuses
  -- enemies. ClassicAPI keeps its own copy here.
  local fn = (C_PlayerInfo and C_PlayerInfo.UnitPosition) or UnitPosition
  local px, py, pz = try(fn, "player")
  local x, y, z = try(fn, guid) -- nil for enemies without ClassicAPI
  if px and pz and x and z then
    return x - px, y - py, z - pz
  end
end

local function distanceTo(guid, dx, dy, dz)
  local d = hasUnitXP and try(UnitXP, "distanceBetween", "player", guid)
  if d then return d end
  if dx then return math.sqrt(dx * dx + dy * dy + dz * dz) end
  -- SuperWoW alone: only rough steps
  if try(CheckInteractDistance, guid, 3) then return 8 end
  if try(CheckInteractDistance, guid, 4) then return 25 end
end

-- "ok", "off" (certainly too high or low) or "maybe" (6+ yards, amount unknown)
local function heightCheck(guid, dz)
  if db.height <= 0 then return "ok" end
  if dz then
    if math.abs(dz) > db.height then return "off" end
    return "ok"
  end
  if not hasUnitXP then return "ok" end
  -- UnitXP's melee meter ignores height only while the difference is under
  -- 6 yards. Past that it returns the straight distance, which gives it away.
  local straight = try(UnitXP, "distanceBetween", "player", guid, "Gaussian")
  local melee = try(UnitXP, "distanceBetween", "player", guid, "meleeAutoAttack")
  local ranged = try(UnitXP, "distanceBetween", "player", guid, "ranged")
  if straight and melee and ranged
    and straight - ranged > 0.01               -- meters are supported
    and math.abs(straight - melee) < 0.001 then
    return "maybe"
  end
  return "ok"
end

local function inSight(guid)
  if not db.los then return true end
  local r
  if hasUnitXP then
    r = try(UnitXP, "inSight", "player", guid)
  elseif hasLoS then
    r = try(UnitInLineOfSight, guid)
  end
  return r ~= false
end

-- Is it in front of the character, and how far off centre (0 ahead, 1 at 90
-- degrees, nil when unknown)? Used for units that have no nameplate showing.
local function inFront(guid, dx, dy)
  local facing = try(GetPlayerFacing)
  if dx and facing then
    local a = math.atan2(dy, dx) - facing
    while a > math.pi do a = a - 2 * math.pi end
    while a < -math.pi do a = a + 2 * math.pi end
    a = math.abs(a) / (math.pi / 2)
    return a <= 1, a
  end
  if hasUnitXP then
    return try(UnitXP, "behind", guid, "player") ~= true, nil
  end
  return false, nil
end

---------------------------------------------------------------------------
-- Candidates
---------------------------------------------------------------------------

-- Tiers: 1 on the screen, 2 in front of you without a nameplate, 3 attacker
-- close behind you, 4 possibly too high or low.
local function judge(guid, plates)
  if not UnitCanAttack("player", guid) then return nil, "not attackable" end
  if UnitIsDead(guid) then return nil, "dead" end
  local fighting = UnitAffectingCombat(guid)
  local kind = UnitCreatureType(guid)
  if not fighting and (kind == "Critter" or kind == "Non-combat Pet") then
    return nil, "critter"
  end

  local dx, dy, dz = positions(guid)
  local dist = distanceTo(guid, dx, dy, dz)
  if not dist then
    if not plates[guid] then return nil, "distance unknown" end
    dist = 35
  end
  if dist > db.range then return nil, "too far", dist end

  local tier, off
  if plates[guid] then
    tier, off = 1, plates[guid]
    if dist > plateReach then plateReach = dist end
  else
    local front, angle = inFront(guid, dx, dy)
    if front then
      tier, off = 2, angle or 0.5
    elseif fighting and dist <= REAR_RANGE then
      tier, off = 3, 1
    else
      return nil, "behind you", dist
    end
  end

  local h = heightCheck(guid, dz)
  if h == "off" then return nil, "too high or low", dist end
  if h == "maybe" then
    if IsInInstance() and not fighting then
      return nil, "too high or low", dist
    end
    tier = 4
  end

  if dist > MELEE and not inSight(guid) then
    return nil, "no line of sight", dist
  end

  local mark = 0
  if db.marks then
    local icon = GetRaidTargetIndex(guid)
    local place = icon and string.find(db.order, icon, 1, true)
    if place then mark = 9 - place end -- higher goes first
  end

  local score = off + dist / db.range
  if UnitPlayerControlled(guid) and not UnitIsPlayer(guid) then
    score = score + 0.5 -- pets and totems after real enemies
  end
  return {
    guid = guid, tier = tier, score = score, dist = dist, mark = mark,
    fighting = fighting or UnitIsPlayer(guid),
  }
end

local function better(a, b)
  if a.mark ~= b.mark then return a.mark > b.mark end
  if a.tier ~= b.tier then return a.tier < b.tier end
  if db.closest and a.dist ~= b.dist then return a.dist < b.dist end
  if a.score ~= b.score then return a.score < b.score end
  return a.guid < b.guid
end

local function collect()
  local plates = readPlates()
  if db.marks then
    for i = 1, string.len(db.order) do -- SuperWoW units for the raid marks
      remember(guidOf("mark" .. string.sub(db.order, i, i)))
    end
  end
  prune()
  local list, done = {}, {}
  for id in pairs(seen) do
    local guid = guidOf(id)
    if guid and not done[guid] then
      done[guid] = true
      local c, why, dist = judge(guid, plates)
      if c then
        table.insert(list, c)
      end
      if debugOn and why ~= "not attackable" then
        say(string.format("  %s  %s yd  %s", UnitName(guid) or "?",
          (c and string.format("%.0f", c.dist)) or (dist and string.format("%.0f", dist)) or "?",
          (c and string.format("|cff00ff00ok|r tier %d score %.2f", c.tier, c.score))
            or ("|cffff6666" .. why .. "|r")))
      end
    end
  end
  return list
end

-- Narrow the candidates to the ones this press may pick from, best first.
local function choosePool(list, current)
  local function finish(p)
    table.sort(p, better)
    if db.closest then
      while table.getn(p) > CLOSEST_COUNT do table.remove(p) end
    end
    return p
  end

  local pool = list

  -- Classic's combat lock: in a fight, only cycle enemies in combat.
  -- Dropped when your target is not in combat, or when you have no target and
  -- nothing in combat qualifies.
  if db.lock and UnitAffectingCombat("player")
    and (not current or UnitAffectingCombat(current)) then
    local f = {}
    for i = 1, table.getn(list) do
      if list[i].fighting then table.insert(f, list[i]) end
    end
    if current or table.getn(f) > 0 then pool = f end
  end

  -- Use the first tiers that offer something other than the current target.
  for maxTier = 1, 4 do
    local p, other = {}, false
    for i = 1, table.getn(pool) do
      if pool[i].tier <= maxTier then
        table.insert(p, pool[i])
        if pool[i].guid ~= current then other = true end
      elseif pool[i].tier == 2
        and (pool[i].mark > 0 or pool[i].dist > plateReach) then
        -- In front of you is enough for a marked enemy, or for one too far
        -- away to have a nameplate. Closer than that, no nameplate means it
        -- is off the screen, so it waits until nothing else is left.
        table.insert(p, pool[i])
      end
    end
    -- A target you already have beats jumping to a doubtful height.
    if maxTier == 3 and current and not other then
      return finish(p)
    end
    if other or maxTier == 4 then
      return finish(p)
    end
  end
end

---------------------------------------------------------------------------
-- The cycle
---------------------------------------------------------------------------

local function indexOf(t, v)
  for i = 1, table.getn(t) do
    if t[i] == v then return i end
  end
end

local function pick(pool, current, reverse, failed)
  local usable = {}
  for i = 1, table.getn(pool) do
    local g = pool[i].guid
    if g ~= current and not failed[g] then usable[g] = true end
  end

  -- Along the units already visited (after a Shift-Tab, or going back)
  local pos = indexOf(hist, current)
  if pos then
    local step = reverse and -1 or 1
    local i = pos + step
    while hist[i] do
      if usable[hist[i]] then return hist[i] end
      i = i + step
    end
  end

  -- A unit not visited yet: the best one, or the last one for Shift-Tab
  local n = table.getn(pool)
  for pass = 1, 2 do
    for i = 1, n do
      local g = pool[reverse and (n + 1 - i) or i].guid
      if usable[g] and not indexOf(hist, g) then return g end
    end
    -- Everybody had a turn. Shift-Tab goes round to the other end;
    -- Tab starts the cycle over from the best one.
    if reverse then
      for i = table.getn(hist), 1, -1 do
        if usable[hist[i]] then return hist[i] end
      end
    end
    hist = {}
  end
end

-- Out of combat, idle mobs send no events, so without nameplates we may not
-- know about them. Step through UnitXP's own cycle once to learn who is here.
-- Never done in combat: switching targets would cancel a queued Heroic Strike.
local function sweep()
  -- UnitXP searches within its own farRange (26 to 60). Borrow the setting.
  local oldRange = try(UnitXP, "target", "farRange")
  if oldRange then try(UnitXP, "target", "farRange", math.max(db.range, 26)) end
  local first
  for i = 1, 25 do
    if not try(UnitXP, "target", "nextEnemyInCycle") then break end
    local guid = guidOf("target")
    if not guid or guid == first then break end
    if not first then first = guid end
    remember(guid)
  end
  if oldRange then try(UnitXP, "target", "farRange", oldRange) end
end

local function restoreTarget(before)
  if guidOf("target") == before then return end
  if before then TargetUnit(before) else ClearTarget() end
end

local function hasOther(pool, current)
  for i = 1, table.getn(pool) do
    if pool[i].guid ~= current then return true end
  end
end

local function targetEnemy(reverse)
  if not inWorld then return end
  if not db.enabled or not hasSuperWoW then
    return nativeTarget(reverse)
  end

  local now = GetTime()
  if now - lastPress > db.reset then hist = {} end
  lastPress = now

  local current = guidOf("target")
  if current and (UnitIsDead(current) or not UnitCanAttack("player", current)) then
    current = nil
  end
  if current and not indexOf(hist, current) then table.insert(hist, current) end

  remember(current)
  if debugOn then say(reverse and "Shift-Tab" or "Tab") end
  local list = collect()
  local pool = choosePool(list, current)

  -- The sweep really switches targets, so do it rarely while you have one.
  if hasUnitXP and not UnitAffectingCombat("player")
    and not hasOther(pool, current)
    and now - lastSweep > (current and 5 or 1) then
    lastSweep = now
    local before = guidOf("target")
    sweep()
    restoreTarget(before)
    list = collect()
    pool = choosePool(list, current)
  end

  -- The client refuses some units. Move on to the next one instead of
  -- leaving a press that does nothing.
  local failed = {}
  for i = 1, table.getn(pool) do
    local guid = pick(pool, current, reverse, failed)
    if not guid then break end
    TargetUnit(guid)
    if guidOf("target") == guid then
      if not indexOf(hist, guid) then
        if reverse then table.insert(hist, 1, guid) else table.insert(hist, guid) end
      end
      if debugOn then say("-> " .. (UnitName(guid) or "?")) end
      return
    end
    failed[guid] = true
  end

  -- Nothing known and no live enemy targeted, for example just after a /reload with
  -- nameplates off. Ask UnitXP, and keep its answer only if it fits the rules.
  if not current and hasUnitXP then
    local before = guidOf("target")
    try(UnitXP, "target", "nearestEnemy")
    local guid = guidOf("target")
    if guid and guid ~= before then
      remember(guid)
      if judge(guid, {}) then
        table.insert(hist, guid)
        if debugOn then say("-> " .. (UnitName(guid) or "?") .. " (UnitXP)") end
        return
      end
    end
    restoreTarget(before)
  end
  if debugOn then say("-> nothing else to target") end
end

TargetNearestEnemy = targetEnemy

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local frame = CreateFrame("Frame")
frame:RegisterEvent("VARIABLES_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_LEAVING_WORLD")
frame:RegisterEvent("UNIT_CASTEVENT")
-- SuperWoW sends these with a GUID for every unit in view. Newer nampower
-- versions send the GUID in a separate event.
local unitEvents = { "UNIT_MODEL_CHANGED", "UNIT_FLAGS", "UNIT_HEALTH", "UNIT_AURA", "UNIT_COMBAT" }
for i = 1, table.getn(unitEvents) do
  frame:RegisterEvent(unitEvents[i])
  frame:RegisterEvent(unitEvents[i] .. "_GUID")
end

local function detect()
  hasSuperWoW = (SUPERWOW_VERSION or SUPERWOW_STRING or SetAutoloot) and true or false
  hasUnitXP = pcall(UnitXP, "nop", "nop") and true or false
  hasLoS = type(UnitInLineOfSight) == "function"
end

frame:SetScript("OnEvent", function()
  if event == "PLAYER_LOGOUT" then
    -- The units are gone already. Any unit call from here on crashes the
    -- client (error 132), so stop listening and do nothing else.
    inWorld = false
    this:UnregisterAllEvents()
    this:SetScript("OnEvent", nil)
  elseif event == "PLAYER_LEAVING_WORLD" then
    inWorld = false
    seen, seenCount, hist = {}, 0, {}
  elseif event == "PLAYER_ENTERING_WORLD" then
    inWorld = true
  elseif event == "VARIABLES_LOADED" then
    if type(KatzTabDB) ~= "table" then KatzTabDB = {} end
    for k, v in pairs(DEFAULTS) do
      if type(KatzTabDB[k]) ~= type(v) then KatzTabDB[k] = v end
    end
    db = KatzTabDB
    -- Apply changed defaults once over older saved settings.
    local rev = db.rev or 0
    if rev < 3 then -- 1.3
      db.range = DEFAULTS.range
      db.lock = DEFAULTS.lock
    end
    if rev < 4 then -- 1.5
      db.reset = DEFAULTS.reset
    end
    db.rev = 4
    detect()
  elseif event == "PLAYER_LOGIN" then
    detect()
    if not hasSuperWoW then
      say("|cffff6666SuperWoW is not loaded, so Tab works the old way.|r")
    elseif not hasUnitXP and not hasLoS then
      say("|cffffcc00No UnitXP_SP3 or ClassicAPI found: no line of sight or height check, and only rough distances.|r")
    end
  elseif inWorld then
    remember(arg1)
    if event == "UNIT_CASTEVENT" then remember(arg2) end
  end
end)

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------

local LIMITS = { range = { 5, 60 }, height = { 0, 60 }, reset = { 1, 30 } }

local window, refreshing
local widgets = {}

local function yesno(v)
  return v and "|cff00ff00yes|r" or "|cffff6666no|r"
end

local function sliderText(key)
  local v = db[key]
  if key == "range" then return "Range: " .. v .. " yards" end
  if key == "reset" then return "Start the cycle over after: " .. v .. " sec" end
  if v <= 0 then return "Height limit: off" end
  if not hasLoS then
    if not hasUnitXP then return "Height limit: not available" end
    return "Height limit: on (" .. COARSE_HEIGHT .. " yards)"
  end
  return "Height limit: " .. v .. " yards"
end

local function orderText()
  if db.order == "" then return "none" end
  local text = ""
  for i = 1, string.len(db.order) do
    text = text .. (i > 1 and ", " or "") .. MARKS[tonumber(string.sub(db.order, i, i))]
  end
  return text
end

-- Turns "skull x square" into "876". Returns nil and the word it can't use.
local function parseOrder(text)
  local order = ""
  for word in string.gfind(text, "[^%s,]+") do
    local icon
    if word == "cross" then word = "x" end
    for i = 1, 8 do
      if string.lower(MARKS[i]) == word then icon = i end
    end
    if not icon or string.find(order, icon, 1, true) then return nil, word end
    order = order .. icon
  end
  return order
end

local function refresh()
  if not window then return end
  -- SetValue runs OnValueChanged, which must not write back while we load
  refreshing = true
  for key in pairs(LIMITS) do
    widgets[key]:SetValue(db[key])
    getglobal(widgets[key]:GetName() .. "Text"):SetText(sliderText(key))
  end
  widgets.enabled:SetChecked(db.enabled)
  widgets.lock:SetChecked(db.lock)
  widgets.los:SetChecked(db.los)
  widgets.marks:SetChecked(db.marks)
  for icon = 1, 8 do
    local b = widgets["mark" .. icon]
    local place = string.find(db.order, icon, 1, true)
    b.place:SetText(place and PLACES[place] or "-")
    b:SetAlpha((place and db.marks) and 1 or 0.35)
  end
  widgets.closest:SetChecked(db.closest)
  widgets.debug:SetChecked(debugOn)
  refreshing = nil

  local bound = GetBindingAction("TAB") == "TARGETNEARESTENEMY"
    and GetBindingAction("SHIFT-TAB") == "TARGETPREVIOUSENEMY"
  widgets.status:SetText("SuperWoW " .. yesno(hasSuperWoW)
    .. "   UnitXP_SP3 " .. yesno(hasUnitXP)
    .. "   ClassicAPI " .. yesno(hasLoS)
    .. "\nTab and Shift-Tab: " .. (bound and "|cff00ff00ready|r"
      or "|cffff6666not both on targeting|r"))
  if bound then widgets.bind:Disable() else widgets.bind:Enable() end
end

local function bindTab()
  SetBinding("TAB", "TARGETNEARESTENEMY")
  SetBinding("SHIFT-TAB", "TARGETPREVIOUSENEMY")
  SaveBindings((GetCurrentBindingSet and GetCurrentBindingSet()) or 1)
end

local function addTooltip(widget, title, text)
  widget:SetScript("OnEnter", function()
    GameTooltip:SetOwner(this, "ANCHOR_RIGHT")
    GameTooltip:SetText(title, 1, 1, 1)
    GameTooltip:AddLine(text, nil, nil, nil, 1)
    GameTooltip:Show()
  end)
  widget:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local function addSlider(key, y, title, tip)
  local low, high = LIMITS[key][1], LIMITS[key][2]
  local name = "KatzTabSlider_" .. key
  local s = CreateFrame("Slider", name, window, "OptionsSliderTemplate")
  s:SetWidth(260)
  s:SetHeight(17)
  s:SetPoint("TOP", window, "TOP", 0, y)
  s:SetMinMaxValues(low, high)
  s:SetValueStep(1)
  getglobal(name .. "Low"):SetText(key == "height" and "Off" or low)
  getglobal(name .. "High"):SetText(high)
  s:SetScript("OnValueChanged", function()
    if refreshing then return end
    db[key] = math.floor(this:GetValue() + 0.5)
    getglobal(name .. "Text"):SetText(sliderText(key))
  end)
  addTooltip(s, title, tip)
  widgets[key] = s
end

local function addCheck(key, y, title, tip)
  local name = "KatzTabCheck_" .. key
  local c = CreateFrame("CheckButton", name, window, "UICheckButtonTemplate")
  c:SetWidth(26)
  c:SetHeight(26)
  c:SetPoint("TOPLEFT", window, "TOPLEFT", 26, y)
  getglobal(name .. "Text"):SetText(title)
  c:SetScript("OnClick", function()
    local on = this:GetChecked() and true or false
    if key == "debug" then debugOn = on else db[key] = on end
    refresh()
  end)
  addTooltip(c, title, tip)
  widgets[key] = c
end

-- Click a mark to put it last in the order, click it again to take it out.
local function addMark(icon, x, y)
  local b = CreateFrame("Button", "KatzTabMark" .. icon, window)
  b:SetWidth(24)
  b:SetHeight(24)
  b:SetPoint("TOPLEFT", window, "TOPLEFT", x, y)
  local t = b:CreateTexture(nil, "ARTWORK")
  t:SetAllPoints(b)
  t:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcons")
  local row = icon > 4 and 1 or 0
  local col = icon - 1 - row * 4
  t:SetTexCoord(col * 0.25, (col + 1) * 0.25, row * 0.25, (row + 1) * 0.25)
  b.place = b:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  b.place:SetPoint("TOP", b, "BOTTOM", 0, -2)
  b:SetScript("OnClick", function()
    local place = string.find(db.order, icon, 1, true)
    if place then
      db.order = string.sub(db.order, 1, place - 1) .. string.sub(db.order, place + 1)
    else
      db.order = db.order .. icon
    end
    refresh()
  end)
  addTooltip(b, "Target order: " .. MARKS[icon],
    "Click to add this mark at the end of the order. Click again to take it out. Marks with no number are treated like unmarked enemies.")
  widgets["mark" .. icon] = b
end

local function addButton(key, text, point, x, onClick)
  local b = CreateFrame("Button", "KatzTabButton_" .. key, window, "UIPanelButtonTemplate")
  b:SetWidth(120)
  b:SetHeight(22)
  b:SetPoint(point, window, point, x, 20)
  b:SetText(text)
  b:SetScript("OnClick", onClick)
  widgets[key] = b
end

local function createWindow()
  window = CreateFrame("Frame", "KatzTabWindow", UIParent)
  window:Hide()
  window:SetWidth(330)
  window:SetHeight(506)
  window:SetFrameStrata("DIALOG")
  if db.x and db.y then
    window:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", db.x, db.y)
  else
    window:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
  end
  window:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 },
  })
  window:EnableMouse(true)
  window:SetMovable(true)
  window:SetClampedToScreen(true)
  window:RegisterForDrag("LeftButton")
  window:SetScript("OnDragStart", function() this:StartMoving() end)
  window:SetScript("OnDragStop", function()
    this:StopMovingOrSizing()
    db.x, db.y = this:GetLeft(), this:GetTop()
  end)
  window:SetScript("OnShow", refresh)
  table.insert(UISpecialFrames, "KatzTabWindow") -- Escape closes it

  local title = window:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
  title:SetPoint("TOP", window, "TOP", 0, -20)
  title:SetText("KatzTab " .. VERSION)

  local close = CreateFrame("Button", "KatzTabClose", window, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", window, "TOPRIGHT", -6, -6)

  addCheck("enabled", -44, "Use KatzTab",
    "Off goes back to the client's own tab targeting.")
  addSlider("range", -98, "Range",
    "How far away an enemy can be. Charge reaches 25 yards.")
  addSlider("height", -148, "Height limit",
    "Skips enemies this far above or below you. The exact number needs ClassicAPI. With only UnitXP_SP3 the limit is always 6 yards.")
  addSlider("reset", -198, "Start over",
    "After this long without pressing Tab, the next press starts from the best target again.")
  addCheck("marks", -232, "Marked enemies first",
    "A new cycle starts with marked enemies in the order below, then everyone else. They must be in range and in front of you like any other enemy.")
  for icon = 8, 1, -1 do addMark(icon, 37 + (8 - icon) * 33, -260) end
  addCheck("closest", -302, "Only cycle the closest 3 enemies",
    "Tab goes through 3 enemies at most, nearest first. With marked enemies first turned on, they take the first of the 3 places.")
  addCheck("lock", -328, "In a fight, only enemies in combat",
    "While you fight, Tab prefers enemies that are in combat. It can still pick others if your target is not in combat, or if you have no target and nobody in combat can be picked. Does nothing out of combat.")
  addCheck("los", -354, "Need line of sight",
    "Skips enemies behind walls. Needs UnitXP_SP3 or ClassicAPI.")
  addCheck("debug", -380, "Explain each press in chat",
    "Lists every enemy and why it was used or skipped. Turns off when you log out.")

  widgets.status = window:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  widgets.status:SetPoint("TOP", window, "TOP", 0, -418)
  widgets.status:SetWidth(290)

  addButton("bind", "Fix Tab key", "BOTTOMLEFT", 28, function()
    bindTab()
    refresh()
  end)
  addButton("defaults", "Defaults", "BOTTOMRIGHT", -28, function()
    for k, v in pairs(DEFAULTS) do db[k] = v end
    refresh()
  end)
end

local function toggleWindow()
  if not window then createWindow() end
  if window:IsShown() then window:Hide() else window:Show() end
end

---------------------------------------------------------------------------
-- /ktab
---------------------------------------------------------------------------

local function status()
  say("version " .. VERSION .. ", " .. (db.enabled and "on" or "off"))
  say("  SuperWoW " .. yesno(hasSuperWoW) .. "  UnitXP_SP3 " .. yesno(hasUnitXP)
    .. "  ClassicAPI " .. yesno(hasLoS))
  say("  range " .. db.range .. "  height " .. (db.height > 0 and db.height or "off")
    .. "  combat lock " .. (db.lock and "on" or "off")
    .. "  line of sight " .. (db.los and "on" or "off")
    .. "  reset " .. db.reset .. "s"
    .. "  marked first " .. (db.marks and "on" or "off")
    .. "  closest 3 " .. (db.closest and "on" or "off"))
  say("  mark order: " .. orderText())
  local action = GetBindingAction("TAB")
  say("  Tab runs: " .. ((action and action ~= "") and action or "nothing"))
  say("  /ktab range 40 | height 10 | reset 3 | marks | order skull x square | closest | lock | los | bind | debug | on | off")
end

SLASH_KATZTAB1 = "/ktab"
SLASH_KATZTAB2 = "/katztab"
SlashCmdList["KATZTAB"] = function(msg)
  local _, _, cmd, rest = string.find(string.lower(msg or ""), "^%s*(%S*)%s*(.-)%s*$")
  if cmd == "" then
    toggleWindow()
    return
  elseif LIMITS[cmd] then
    if cmd == "height" and rest == "off" then rest = "0" end
    local low, high = LIMITS[cmd][1], LIMITS[cmd][2]
    local n = tonumber(rest)
    if not n or n < low or n > high then
      say("give a number from " .. low .. " to " .. high)
      return
    end
    db[cmd] = math.floor(n + 0.5)
    say(sliderText(cmd))
  elseif cmd == "lock" then
    db.lock = not db.lock
    say("combat lock " .. (db.lock and "on" or "off"))
  elseif cmd == "marks" then
    db.marks = not db.marks
    say("marked enemies first " .. (db.marks and "on" or "off"))
  elseif cmd == "order" then
    if rest ~= "" then
      local order, bad = parseOrder(rest)
      if not order then
        say("can't use \"" .. bad .. "\". Name each mark once: skull, x, square, moon, triangle, diamond, circle, star")
        return
      end
      db.order = order
    end
    say("mark order: " .. orderText() .. (db.marks and "" or " (marked enemies first is off)"))
  elseif cmd == "closest" then
    db.closest = not db.closest
    say("only the closest " .. CLOSEST_COUNT .. " enemies " .. (db.closest and "on" or "off"))
  elseif cmd == "los" then
    db.los = not db.los
    say("line of sight check " .. (db.los and "on" or "off"))
  elseif cmd == "on" or cmd == "off" then
    db.enabled = (cmd == "on")
    say(cmd)
  elseif cmd == "debug" then
    debugOn = not debugOn
    say("debug " .. (debugOn and "on: each press lists every enemy and why it was or wasn't used" or "off"))
  elseif cmd == "bind" then
    bindTab()
    say("Tab and Shift-Tab are bound to the normal enemy targeting keys")
  else
    status()
  end
  refresh()
end
