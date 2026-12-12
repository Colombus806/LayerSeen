-- LayerSeen
-- Remembers which layers you stood on in each zone and, after every layer
-- move, tells you whether the layer is new or one you already saw recently.
-- It reads creature GUIDs from the game itself; it does not read, call or
-- change any other add-on.

local ADDON_NAME = ...

local TOC = select(4, GetBuildInfo()) or 0
local FOREVER = TOC >= 16000 and TOC < 20000

local DEFAULT_WINDOW = 15 * 60 -- a layer left less than this long ago counts as "already seen"
local KEEP_FOR = 3 * 3600      -- history older than this is dropped at login
local QUIET_AFTER_MOVE = 3     -- seconds after a move during which every read is ignored
local STALE_FOR = 15           -- seconds after a move during which creatures seen before it are ignored
local VOTES = 5                -- reads kept for the vote, one per creature
local NEED = 2                 -- creatures that must agree to read a layer after a move
local NEED_TO_CHANGE = 3       -- creatures that must agree to change the layer without a move
local SINGLE_AFTER = 8         -- seconds after which one lone creature is trusted
local ALERT_FOR = 60           -- seconds after a layer move during which the arrival is announced
local MAX_ROWS = 10
local WIDTH = 290

local FR = GetLocale() == "frFR"
local T = FR and {
  reading = "Lecture du layer...",
  new = "NOUVEAU",
  seen = "DÉJÀ VU il y a %s",
  same = "même layer qu'avant le swap",
  back = "vu il y a %s",
  layer = "Layer %s",
  zoneLine = "%s : %d layer(s) vu(s) en %d min",
  here = "ici",
  newAlert = "Nouveau layer (%d vu(s) dans cette zone en %d min)",
  seenAlert = "Layer DÉJÀ VU il y a %s",
  sameAlert = "Toujours le même layer qu'avant le swap",
  unsure = " (lu sur un seul PNJ)",
  refresh = "le jeu a fait un world refresh : les anciens numéros peuvent ne plus valoir (/lseen reset pour repartir de zéro).",
  window = "un layer compte comme « déjà vu » pendant %d min.",
  cleared = "historique effacé.",
  none = "aucun layer vu dans cette zone depuis %d min.",
  listHead = "%s, %d dernières min :",
  under1 = "moins d'1 min",
  help = "/lseen : afficher/cacher  |  /lseen list  |  /lseen 20 (fenêtre en min)  |  /lseen reset",
} or {
  reading = "Reading the layer...",
  new = "NEW",
  seen = "ALREADY SEEN %s ago",
  same = "same layer as before the swap",
  back = "seen %s ago",
  layer = "Layer %s",
  zoneLine = "%s: %d layer(s) seen in %d min",
  here = "here",
  newAlert = "New layer (%d seen in this zone in %d min)",
  seenAlert = "Layer ALREADY SEEN %s ago",
  sameAlert = "Still the same layer as before the swap",
  unsure = " (read on one creature only)",
  refresh = "the game refreshed the world: older numbers may no longer hold (/lseen reset to start over).",
  window = "a layer counts as already seen for %d min.",
  cleared = "history cleared.",
  none = "no layer seen in this zone in the last %d min.",
  listHead = "%s, last %d min:",
  under1 = "under 1 min",
  help = "/lseen: show/hide  |  /lseen list  |  /lseen 20 (window in min)  |  /lseen reset",
}

local GREEN, RED, ORANGE, GREY = "|cff40ff60", "|cffff4040", "|cffff9900", "|cffaaaaaa"

local db
local frame, head, sub, list

local current, currentZone, currentSure -- layer we are on, its zone, read on 2+ creatures
local arrival                           -- { kind = "new" | "seen" | "same" | "back", ago = seconds }
local beforeMove, beforeZone            -- layer we were on when the last move happened
local moveAt = -1000                    -- GetTime() of the last move
local alertUntil                        -- announce the next arrival until this GetTime()
local refreshAnnounced                  -- the game warned that the world is about to refresh
local votes, voted, recent, stale = {}, {}, {}, {}
local firstVoteAt

local function say(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff66ccffLayerSeen|r: " .. msg)
end

local function age(sec)
  if sec < 60 then return T.under1 end
  local m = math.floor(sec / 60)
  if m < 60 then return m .. " min" end
  return string.format("%d h %02d", math.floor(m / 60), m % 60)
end

local function window()
  return (db and db.window) or DEFAULT_WINDOW
end

local function zoneName()
  local z = GetRealZoneText and GetRealZoneText()
  if not z or z == "" then z = GetZoneText and GetZoneText() end
  return (z and z ~= "") and z or "?"
end

-- Layer numbers are per realm, so the history is kept per realm and zone.
local function zoneHistory(zone, create)
  local k = (GetRealmName() or "?") .. " - " .. zone
  local z = db.zones[k]
  if not z and create then
    z = {}
    db.zones[k] = z
  end
  return z
end

local function secret(v)
  if type(issecretvalue) ~= "function" then return false end
  local ok, s = pcall(issecretvalue, v)
  return ok and s == true
end

-- Creature GUID: Creature-0-SERVER-INSTANCE-ZONEUID-NPCID-SPAWNUID.
-- On Forever the SERVER part changes from one layer to another.
local function layerKey(guid)
  if type(guid) ~= "string" or secret(guid) then return nil end
  local kind, _, server, _, zoneUID = strsplit("-", guid)
  if (kind ~= "Creature" and kind ~= "Vehicle") or not server or not zoneUID then return nil end
  if FOREVER then return server end
  return server .. "-" .. zoneUID
end

local function recentLayers(zone)
  local out, now = {}, time()
  local z = zone and db and zoneHistory(zone)
  if not z then return out end
  for key, e in pairs(z) do
    local here = key == current and zone == currentZone
    if here or now - e.last <= window() then
      out[#out + 1] = { key = key, last = e.last, here = here }
    end
  end
  table.sort(out, function(a, b)
    if a.here ~= b.here then return a.here end
    return a.last > b.last
  end)
  return out
end

local function refresh()
  if not frame or not frame:IsShown() then return end
  if not current then
    head:SetText(GREY .. T.reading .. "|r")
  else
    local state
    if arrival and arrival.kind == "seen" then
      state = RED .. string.format(T.seen, age(arrival.ago)) .. "|r"
    elseif arrival and arrival.kind == "same" then
      state = ORANGE .. T.same .. "|r"
    elseif arrival and arrival.kind == "back" then
      state = GREY .. string.format(T.back, age(arrival.ago)) .. "|r"
    else
      state = GREEN .. T.new .. "|r"
    end
    head:SetText(string.format(T.layer, current) .. "  -  " .. state .. (currentSure and "" or (GREY .. " ?|r")))
  end
  local zone = currentZone or zoneName()
  local rows, now = recentLayers(zone), time()
  sub:SetText(string.format(T.zoneLine, zone, #rows, math.floor(window() / 60)))
  local lines = {}
  for i = 1, math.min(#rows, MAX_ROWS) do
    local r = rows[i]
    if r.here then
      lines[i] = GREEN .. r.key .. "  <  " .. T.here .. "|r"
    else
      lines[i] = r.key .. "  " .. GREY .. age(now - r.last) .. "|r"
    end
  end
  list:SetText(table.concat(lines, "\n"))
  local listH = #lines > 0 and list:GetStringHeight() or 0
  frame:SetHeight(math.floor(16 + head:GetStringHeight() + 4 + sub:GetStringHeight() + 6 + listH + 0.5))
end

local function touch()
  if not current then return end
  local z = zoneHistory(currentZone, true)
  local e = z[current]
  if not e then
    e = { first = time(), visits = 1 }
    z[current] = e
  end
  e.last = time()
end

local function announce(kind, ago, count)
  local text, color, r, g, b
  if kind == "seen" then
    text, color, r, g, b = string.format(T.seenAlert, age(ago)), RED, 1, 0.25, 0.25
  elseif kind == "same" then
    text, color, r, g, b = T.sameAlert, ORANGE, 1, 0.6, 0.1
  else
    text, color, r, g, b = string.format(T.newAlert, count, math.floor(window() / 60)), GREEN, 0.25, 1, 0.4
  end
  if not currentSure then text = text .. T.unsure end
  if RaidNotice_AddMessage and RaidWarningFrame then
    pcall(RaidNotice_AddMessage, RaidWarningFrame, text, { r = r, g = g, b = b })
  end
  say(color .. text .. "|r")
  if kind ~= "new" and PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then
    pcall(PlaySound, SOUNDKIT.RAID_WARNING)
  end
end

local function arrive(key, sure)
  local now = time()
  local zone = zoneName()
  local z = zoneHistory(zone, true)
  local e = z[key]
  local kind, ago
  -- "seen" and "same" only make sense right after a layer move; after a
  -- reload or a walk into another zone a known layer is just "back"
  local afterSwap = alertUntil and GetTime() <= alertUntil
  if afterSwap and beforeMove == key and beforeZone == zone then
    kind = "same"
  elseif e and now - e.last <= window() then
    kind, ago = afterSwap and "seen" or "back", now - e.last
  else
    kind = "new"
  end
  if not e then
    e = { first = now, visits = 0 }
    z[key] = e
  end
  e.visits = (e.visits or 0) + 1
  e.last = now
  current, currentZone, currentSure = key, zone, sure
  arrival = { kind = kind, ago = ago }
  if afterSwap then
    alertUntil = nil
    announce(kind, ago, #recentLayers(zone))
  end
  refresh()
end

local function tally(key)
  local n = 0
  for _, v in ipairs(votes) do
    if v == key then n = n + 1 end
  end
  return n
end

local function decide(now)
  local last = votes[#votes]
  if not last then return end
  if last == current then
    touch()
    return
  end
  local n = tally(last)
  if current == nil then
    if n >= NEED then
      arrive(last, true)
    elseif n == #votes and firstVoteAt and now - firstVoteAt >= SINGLE_AFTER then
      arrive(last, false)
    end
  elseif n >= NEED_TO_CHANGE then
    if current then touch() end
    arrive(last, true)
  end
end

local function observe(unit)
  local okE, exists = pcall(UnitExists, unit)
  if not okE or not exists or secret(exists) then return end
  local okG, guid = pcall(UnitGUID, unit)
  if not okG then return end
  local key = layerKey(guid)
  if not key then return end
  -- pets and summons follow their owner, they say nothing about our layer
  local okP, pc = pcall(UnitPlayerControlled, unit)
  if okP and not secret(pc) and pc then return end

  local now = GetTime()
  recent[guid] = now
  local since = now - moveAt
  if since < QUIET_AFTER_MOVE then return end
  if since < STALE_FOR and stale[guid] then return end
  if voted[guid] then
    if key == current then touch() end
    return
  end
  voted[guid] = true
  votes[#votes + 1] = key
  if #votes > VOTES then table.remove(votes, 1) end
  firstVoteAt = firstVoteAt or now
  decide(now)
end

local SCAN_UNITS = { "target", "mouseover", "focus", "softenemy", "softfriend", "softinteract" }

local function scan()
  if C_NamePlate and C_NamePlate.GetNamePlates then
    local ok, plates = pcall(C_NamePlate.GetNamePlates)
    if ok and type(plates) == "table" then
      for _, plate in ipairs(plates) do
        local unit = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
        if unit then observe(unit) end
      end
    end
  end
  for _, unit in ipairs(SCAN_UNITS) do observe(unit) end
end

local function moved(kind)
  local now = GetTime()
  if current then
    touch()
    beforeMove, beforeZone = current, currentZone
  elseif now - moveAt > 30 then
    beforeMove, beforeZone = nil, nil
  end
  current, currentZone, currentSure, arrival = nil, nil, nil, nil
  -- creatures read just before the move may still be around for a few seconds
  if now - moveAt > STALE_FOR then wipe(stale) end
  for guid, at in pairs(recent) do
    if now - at <= 120 then stale[guid] = true end
  end
  wipe(recent)
  wipe(votes)
  wipe(voted)
  firstVoteAt = nil
  moveAt = now
  if kind == "swap" then alertUntil = now + ALERT_FOR end
  refresh()
end

local function tick()
  scan()
  if current then touch() else decide(GetTime()) end
  refresh()
end

local function buildFrame()
  frame = CreateFrame("Frame", "LayerSeenFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  frame:SetSize(WIDTH, 60)
  frame:SetFrameStrata("MEDIUM")
  if frame.SetBackdrop then
    frame:SetBackdrop({
      bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 12,
      insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    frame:SetBackdropColor(0, 0, 0, 0.75)
    frame:SetBackdropBorderColor(0.5, 0.5, 0.5, 0.9)
  end
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relPoint, x, y = self:GetPoint()
    db.point = { point, relPoint, x, y }
  end)
  local p = db.point
  if type(p) == "table" and p[1] then
    frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
  else
    frame:SetPoint("TOP", UIParent, "TOP", 0, -140)
  end

  head = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  head:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -8)
  head:SetWidth(WIDTH - 20)
  head:SetJustifyH("LEFT")

  sub = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  sub:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -4)
  sub:SetWidth(WIDTH - 20)
  sub:SetJustifyH("LEFT")

  list = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  list:SetPoint("TOPLEFT", sub, "BOTTOMLEFT", 0, -6)
  list:SetWidth(WIDTH - 20)
  list:SetJustifyH("LEFT")

  frame:SetScript("OnShow", refresh)
end

local function init()
  LayerSeenDB = LayerSeenDB or {}
  db = LayerSeenDB
  if type(db.zones) ~= "table" then db.zones = {} end
  db.window = tonumber(db.window) or DEFAULT_WINDOW
  local now = time()
  for zk, z in pairs(db.zones) do
    if type(z) == "table" then
      for key, e in pairs(z) do
        if type(e) ~= "table" or type(e.last) ~= "number" or now - e.last > KEEP_FOR then z[key] = nil end
      end
      if next(z) == nil then db.zones[zk] = nil end
    else
      db.zones[zk] = nil
    end
  end
  buildFrame()
  if db.hidden then frame:Hide() end
  C_Timer.NewTicker(1, tick)
end

local function printList()
  local zone = currentZone or zoneName()
  local rows, now = recentLayers(zone), time()
  if #rows == 0 then
    say(string.format(T.none, math.floor(window() / 60)))
    return
  end
  say(string.format(T.listHead, zone, math.floor(window() / 60)))
  for _, r in ipairs(rows) do
    say("  " .. (r.here and (GREEN .. r.key .. "  <  " .. T.here .. "|r") or (r.key .. "  " .. age(now - r.last))))
  end
end

SLASH_LAYERSEEN1 = "/lseen"
SLASH_LAYERSEEN2 = "/layerseen"
SlashCmdList.LAYERSEEN = function(msg)
  if not db then return end
  msg = strlower(strtrim(msg or ""))
  if msg == "" then
    db.hidden = frame:IsShown() or nil
    if db.hidden then frame:Hide() else frame:Show() end
  elseif msg == "list" then
    printList()
  elseif msg == "reset" then
    wipe(db.zones)
    touch()
    if arrival then arrival = { kind = "new" } end
    say(T.cleared)
    refresh()
  elseif tonumber(msg) then
    db.window = math.max(1, math.floor(tonumber(msg))) * 60
    say(string.format(T.window, math.floor(db.window / 60)))
    refresh()
  else
    say(T.help)
  end
end

local events = CreateFrame("Frame")
for _, ev in ipairs({ "ADDON_LOADED", "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA",
                      "SHARD_TRANSFER_IMMINENT", "SHARD_TRANSFER", "SHARD_TRANSFER_CANCELLED",
                      "NAME_PLATE_UNIT_ADDED", "PLAYER_TARGET_CHANGED", "UPDATE_MOUSEOVER_UNIT",
                      "PLAYER_FOCUS_CHANGED", "PLAYER_SOFT_ENEMY_CHANGED", "PLAYER_SOFT_FRIEND_CHANGED",
                      "PLAYER_SOFT_INTERACT_CHANGED" }) do
  pcall(events.RegisterEvent, events, ev) -- some events do not exist in every client
end

events:SetScript("OnEvent", function(_, ev, a1)
  if ev == "ADDON_LOADED" then
    if a1 == ADDON_NAME then init() end
    return
  end
  if not db then return end
  if ev == "SHARD_TRANSFER" then
    if refreshAnnounced then say(T.refresh) end
    refreshAnnounced = nil
    moved("swap")
  elseif ev == "PLAYER_ENTERING_WORLD" or ev == "ZONE_CHANGED_NEW_AREA" then
    moved("world")
  elseif ev == "SHARD_TRANSFER_IMMINENT" then
    refreshAnnounced = true
  elseif ev == "SHARD_TRANSFER_CANCELLED" then
    refreshAnnounced = nil
  elseif ev == "NAME_PLATE_UNIT_ADDED" then
    if a1 then observe(a1) end
  elseif ev == "PLAYER_TARGET_CHANGED" then
    observe("target")
  elseif ev == "UPDATE_MOUSEOVER_UNIT" then
    observe("mouseover")
  elseif ev == "PLAYER_FOCUS_CHANGED" then
    observe("focus")
  elseif ev == "PLAYER_SOFT_ENEMY_CHANGED" then
    observe("softenemy")
  elseif ev == "PLAYER_SOFT_FRIEND_CHANGED" then
    observe("softfriend")
  elseif ev == "PLAYER_SOFT_INTERACT_CHANGED" then
    observe("softinteract")
  end
end)
