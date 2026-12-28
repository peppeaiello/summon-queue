-- Summon Queue: a group member who types the keyword (default "123") in party
-- or raid chat joins a queue. One button, one key, or one macro (/click
-- SummonQueueNextButton) targets the first one in the queue who still needs
-- it and casts Ritual of Summoning on them. The game lets no AddOn cast a
-- spell on its own, so every summon still needs your key press.
--
-- Secure rules: the button's attributes change only out of combat. A queue
-- change in combat updates the text at once and the button when combat ends.

local addonName = ...

local KEYWORD_DEFAULT = "123"
local RITUAL_SPELL_ID = 698
local RITUAL_FALLBACK = "Ritual of Summoning"
local SHARD_ITEM_ID = 6265
local NEAR_DISTANCE_INDEX = 4 -- CheckInteractDistance: about 28 yards
local MAX_ROWS = 8
local ROW_HEIGHT = 16
local WIDTH = 220
local REFRESH_SECONDS = 2
local BUTTON_NAME = "SummonQueueNextButton"

BINDING_HEADER_SUMMONQUEUE = "Summon Queue"
_G["BINDING_NAME_CLICK " .. BUTTON_NAME .. ":LeftButton"] = "Summon the next player in the queue"

local queue = {}        -- {sender = "First-Last", name = "First Last", guid = "Player-..." or nil}
local db
local frame, button, title, shardText, rows = nil, nil, nil, nil, {}
local secureDirty = false
local currentEntry = nil -- the entry the button aims at
local aimName = nil      -- who the secure button really aims at (set only out of combat)
local rosterChanged = false -- the group changed in combat: the button's unit may be stale
local CreateExtras -- minimap button and options (defined further down)
local userHidden = false -- you hid the window: it stays hidden until someone new joins
local optionRefreshers = {} -- one per copy of the options

-- Open option panels read the saved values again.
local function RefreshOptions()
    for _, refresh in ipairs(optionRefreshers) do
        refresh()
    end
end

-- Helpers --------------------------------------------------------------------

local function IsSecret(value)
    return type(issecretvalue) == "function" and issecretvalue(value) == true
end

local function Print(text)
    DEFAULT_CHAT_FRAME:AddMessage("|cff9482c9Summon Queue:|r " .. text)
end

local function Squash(text)
    return (text:gsub("[%s%-]", ""):lower())
end

local function RitualName()
    local name
    if C_Spell and type(C_Spell.GetSpellName) == "function" then
        name = C_Spell.GetSpellName(RITUAL_SPELL_ID)
    elseif type(GetSpellInfo) == "function" then
        name = GetSpellInfo(RITUAL_SPELL_ID)
    end
    if type(name) ~= "string" or name == "" then
        return RITUAL_FALLBACK
    end
    return name
end

-- Only a warlock who knows the ritual can use the queue: on every other
-- character the keyword gets no answer.
local OFF_TEXT = "Summon Queue is OFF. Type /sq on to turn it on."
local NOT_WARLOCK_TEXT = "Summon Queue works only on a warlock."
local NO_RITUAL_TEXT = "This warlock has not learned Ritual of Summoning yet."

local function IsWarlock()
    local _, class = UnitClass("player")
    return class == "WARLOCK"
end

local ritualKnown = false -- once known, it stays known

local function CanSummon()
    if not ritualKnown and IsWarlock() then
        if C_SpellBook and type(C_SpellBook.IsSpellKnown) == "function" then
            ritualKnown = C_SpellBook.IsSpellKnown(RITUAL_SPELL_ID) == true
        elseif type(IsPlayerSpell) == "function" then
            ritualKnown = IsPlayerSpell(RITUAL_SPELL_ID) == true
        else
            ritualKnown = true
        end
    end
    return ritualKnown
end

-- Why the queue does not work now, or nil when it does.
local function OffReason()
    if not IsWarlock() then
        return NOT_WARLOCK_TEXT
    elseif not CanSummon() then
        return NO_RITUAL_TEXT
    elseif not db.enabled then
        return OFF_TEXT
    end
    return nil
end

local function ShardCount()
    local count
    if C_Item and type(C_Item.GetItemCount) == "function" then
        count = C_Item.GetItemCount(SHARD_ITEM_ID)
    elseif type(GetItemCount) == "function" then
        count = GetItemCount(SHARD_ITEM_ID)
    end
    if IsSecret(count) or type(count) ~= "number" then
        return nil
    end
    return count
end

-- The group's unit tokens, without you.
local function GroupUnits()
    local units = {}
    if IsInRaid() then
        for index = 1, GetNumGroupMembers() do
            local unit = "raid" .. index
            if UnitExists(unit) and not UnitIsUnit(unit, "player") then
                units[#units + 1] = unit
            end
        end
    elseif IsInGroup() then
        for index = 1, GetNumSubgroupMembers() do
            local unit = "party" .. index
            if UnitExists(unit) then
                units[#units + 1] = unit
            end
        end
    end
    return units
end

-- "First Last" as the game shows it. On Forever UnitName's second value is
-- the character's last name.
local function DisplayName(unit)
    local name, last = UnitName(unit)
    if IsSecret(name) or IsSecret(last) or type(name) ~= "string" then
        return nil
    end
    if type(last) == "string" and last ~= "" then
        return name .. " " .. last
    end
    return name
end

-- An entry's unit right now: by GUID first (a first name can be shared),
-- then by the full name, which may carry a realm after it.
-- Returns the unit, or nil and true when some member's identity was secret
-- (then "not found" is not sure, and nobody is pruned for it).
local function FindUnit(entry)
    local wanted = Squash(entry.sender)
    -- The sender without a trailing "-Realm" part, if it has one beyond the name.
    local withoutRealm = entry.sender:match("^(.+)%-[^%-]+$")
    withoutRealm = withoutRealm and Squash(withoutRealm)
    local exact, realm, unsure = nil, nil, false
    for _, unit in ipairs(GroupUnits()) do
        local guid = UnitGUID(unit)
        if IsSecret(guid) then
            unsure = true
        elseif entry.guid and guid == entry.guid then
            return unit
        end
        local name, last = UnitName(unit)
        if IsSecret(name) or IsSecret(last) then
            unsure = true
        elseif type(name) == "string" then
            local full = Squash(name .. ((type(last) == "string" and last) or ""))
            if not exact and wanted == full then
                exact = unit
            elseif not realm and withoutRealm == full then
                realm = unit
            end
        end
    end
    local unit = exact or realm
    if unit then
        return unit
    end
    return nil, unsure
end

-- Why an entry cannot be summoned now, or nil when it can.
local function Problem(unit)
    if not unit then
        return "left the group"
    end
    if not UnitIsConnected(unit) then
        return "offline"
    end
    if UnitIsDeadOrGhost(unit) then
        return "dead"
    end
    -- CheckInteractDistance is restricted in combat: range is unknown then.
    if not InCombatLockdown() then
        local ok, near = pcall(CheckInteractDistance, unit, NEAR_DISTANCE_INDEX)
        if ok and near == true then
            return "near"
        end
    end
    return nil
end

local function IndexOf(entry)
    for index, each in ipairs(queue) do
        if each == entry then
            return index
        end
    end
end

local function Remove(entry)
    local index = IndexOf(entry)
    if index then
        table.remove(queue, index)
    end
end

-- Queue upkeep: who left the group goes; who came near you goes (they are
-- here). Offline and dead players stay, and are skipped.
local function Prune()
    if InCombatLockdown() then
        return -- range is unknown in combat; prune when it ends
    end
    for index = #queue, 1, -1 do
        local unit, unsure = FindUnit(queue[index])
        local problem = Problem(unit)
        if (problem == "left the group" and not unsure) or problem == "near" then
            table.remove(queue, index)
        end
    end
end

-- The player whose ritual is being cast now. Until the cast ends the button
-- keeps aiming at them, so a second key press cannot change your target.
local CAST_SECONDS = 10 -- never hold the aim longer than this
local castingEntry, castingSince = nil, 0

local function HeldEntry()
    if castingEntry and GetTime() - castingSince < CAST_SECONDS then
        return castingEntry
    end
    return nil
end

-- The first entry that can be summoned, and its unit.
local function NextTarget()
    for _, entry in ipairs(queue) do
        local unit = FindUnit(entry)
        if not Problem(unit) then
            return entry, unit
        end
    end
end

-- Display -----------------------------------------------------------------------

local function ApplySecure()
    if InCombatLockdown() then
        secureDirty = true
        return
    end
    secureDirty = false
    rosterChanged = false
    local held = HeldEntry()
    local entry, unit = held, held and FindUnit(held)
    if not held then
        entry, unit = NextTarget()
        currentEntry = entry
    else
        currentEntry = nil
    end
    if entry and unit then
        button:SetAttribute("type", "macro")
        button:SetAttribute("macrotext", "/target " .. unit .. "\n/cast " .. RitualName())
        aimName = entry.name
    else
        button:SetAttribute("type", nil)
        button:SetAttribute("macrotext", nil)
        aimName = nil
    end
    if not OffReason() and ((#queue > 0 and not userHidden) or db.keepShown) then
        frame:Show()
    else
        frame:Hide()
    end
end

local function Render()
    if not frame then
        return
    end
    title:SetText("Summon queue (" .. #queue .. ")")
    -- Every summon uses one Soul Shard: red when they are too few.
    local shards = ShardCount()
    if shards then
        local color = shards < math.max(#queue, 1) and "|cffff4040" or "|cffffffff"
        shardText:SetText("Shards: " .. color .. shards .. "|r")
    else
        shardText:SetText("")
    end
    for index = 1, MAX_ROWS do
        local row, entry = rows[index], queue[index]
        if entry then
            local problem = Problem(FindUnit(entry))
            local text = index .. ". " .. entry.name
            if problem then
                text = text .. "  |cff888888(" .. problem .. ")|r"
            end
            row.text:SetText(text)
            row.entry = entry
            row:Show()
        else
            row.entry = nil
            row:Hide()
        end
    end
    local shown = math.min(#queue, MAX_ROWS)
    if #queue > MAX_ROWS then
        rows[MAX_ROWS].text:SetText("... and " .. (#queue - MAX_ROWS + 1) .. " more")
        rows[MAX_ROWS].entry = nil
    end
    -- The button's own text follows the aimed entry; out of combat it is fresh.
    local label = "Queue empty"
    if InCombatLockdown() then
        -- The button cannot change in combat: say what it still does.
        if rosterChanged and aimName then
            label = "Group changed: wait for combat end"
        elseif aimName then
            label = "Combat: aims at " .. aimName
        else
            label = "In combat"
        end
    elseif HeldEntry() then
        label = "Summoning " .. HeldEntry().name
    elseif currentEntry then
        label = "Summon " .. currentEntry.name
    elseif #queue > 0 then
        label = "Nobody can be summoned now"
    end
    button.text:SetText(label)
    if not InCombatLockdown() then
        frame:SetHeight(58 + math.max(shown, 1) * ROW_HEIGHT)
    end
end

local function Update()
    Prune()
    ApplySecure()
    Render()
end

-- Frame --------------------------------------------------------------------------

local function SavePosition()
    local point, _, relativePoint, x, y = frame:GetPoint()
    db.position = {point = point, relativePoint = relativePoint, x = x, y = y}
end

local function CreateUI()
    frame = CreateFrame("Frame", "SummonQueueFrame", UIParent, "BackdropTemplate")
    frame:SetSize(WIDTH, 80)
    frame:SetFrameStrata("MEDIUM")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self)
        if not InCombatLockdown() and not db.locked then
            self.moving = true
            self:StartMoving()
        end
    end)
    frame:SetScript("OnDragStop", function(self)
        -- In combat the frame (it holds a secure button) cannot stop now:
        -- PLAYER_REGEN_ENABLED finishes the drop.
        if not InCombatLockdown() then
            self.moving = nil
            self:StopMovingOrSizing()
            SavePosition()
        end
    end)
    if frame.SetBackdrop then
        frame:SetBackdrop({bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8",
            edgeSize = 1})
        frame:SetBackdropColor(0.05, 0.03, 0.08, 0.85)
        frame:SetBackdropBorderColor(0.58, 0.51, 0.79, 1)
    end
    local position = db.position
    if type(position) == "table" and position.point then
        frame:SetPoint(position.point, UIParent, position.relativePoint, position.x, position.y)
    else
        frame:SetPoint("CENTER", UIParent, "CENTER", 300, 100)
    end

    title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", 8, -6)
    shardText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    shardText:SetPoint("TOPRIGHT", -24, -7)

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetSize(20, 20)
    close:SetPoint("TOPRIGHT", 0, 0)
    close:SetScript("OnClick", function()
        if not InCombatLockdown() then
            db.keepShown = false
            userHidden = true
            frame:Hide()
            RefreshOptions()
        end
    end)

    for index = 1, MAX_ROWS do
        local row = CreateFrame("Button", nil, frame)
        row:SetSize(WIDTH - 16, ROW_HEIGHT)
        row:SetPoint("TOPLEFT", 8, -24 - (index - 1) * ROW_HEIGHT)
        row:RegisterForClicks("RightButtonUp")
        row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.text:SetPoint("LEFT")
        row.text:SetJustifyH("LEFT")
        row.text:SetWidth(WIDTH - 16)
        row.text:SetWordWrap(false) -- a long name is cut, not spilled
        row:SetScript("OnClick", function(self)
            if self.entry then
                Remove(self.entry)
                Update()
            end
        end)
        row:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText("Right-click: remove from the queue")
            GameTooltip:Show()
        end)
        row:SetScript("OnLeave", function()
            GameTooltip:Hide()
        end)
        rows[index] = row
    end

    button = CreateFrame("Button", BUTTON_NAME, frame, "SecureActionButtonTemplate, UIPanelButtonTemplate")
    button:SetHeight(22)
    button:SetPoint("BOTTOMLEFT", 6, 6)
    button:SetPoint("BOTTOMRIGHT", -6, 6)
    button:RegisterForClicks("AnyUp", "AnyDown")
    button:SetAttribute("useOnKeyDown", false)
    button.text = button:GetFontString() or button:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if not button:GetFontString() then
        button.text:SetPoint("CENTER")
    end
    button.text:SetWidth(WIDTH - 24)
    button.text:SetWordWrap(false)
    frame:Hide()
end

-- Chat ---------------------------------------------------------------------------

local CHAT_EVENTS = {"CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_RAID_WARNING", "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER", "CHAT_MSG_WHISPER"}

-- "123, summon" -> {"123", "summon"}
local function SplitKeywords(text)
    local list = {}
    for part in text:gmatch("[^,]+") do
        local word = part:match("^%s*(.-)%s*$")
        if word ~= "" then
            list[#list + 1] = word
        end
    end
    return list
end

-- The message starts with a keyword, alone or followed by other text
-- ("123", "123 pls", "123!"), but not by more letters or digits ("1234").
local function Matches(text)
    if IsSecret(text) or type(text) ~= "string" then
        return false
    end
    local message = text:match("^%s*(.-)%s*$"):lower()
    for _, keyword in ipairs(SplitKeywords(db.keyword)) do
        if message:sub(1, #keyword) == keyword:lower() then
            local after = message:sub(#keyword + 1, #keyword + 1)
            -- Bytes from 128 up belong to an accented or non-Latin letter.
            if after == "" or (not after:match("%w") and after:byte() < 128) then
                return true
            end
        end
    end
    return false
end

local function Whisper(sender, text)
    if db.whisper then
        local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
        if send then
            pcall(send, text, "WHISPER", nil, sender)
        end
    end
end

-- Tells the group whom you summon, so that two others click the portal.
local function Announce(entry)
    if not db.announce or not IsInGroup() then
        return
    end
    if C_ChatInfo and type(C_ChatInfo.InChatMessagingLockdown) == "function"
        and C_ChatInfo.InChatMessagingLockdown() then
        return -- the game lets no addon write in chat now
    end
    local channel = "PARTY"
    if LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        channel = "INSTANCE_CHAT"
    elseif IsInRaid() then
        channel = "RAID"
    end
    local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
    if send then
        pcall(send, "Summoning " .. entry.name .. ", please click the portal.", channel)
    end
end

local function Join(sender, guid)
    if IsSecret(sender) or type(sender) ~= "string" or sender == "" then
        return
    end
    if IsSecret(guid) or type(guid) ~= "string" or guid == "" then
        guid = nil
    end
    local entry = {sender = sender, guid = guid}
    local unit = FindUnit(entry)
    if not unit then
        return -- not in your group (or it is you)
    end
    for index, each in ipairs(queue) do
        if FindUnit(each) == unit then
            Whisper(sender, "You are already in the summon queue, number " .. index .. ".")
            return
        end
    end
    if Problem(unit) == "near" then
        return -- already here
    end
    entry.name = DisplayName(unit) or sender
    queue[#queue + 1] = entry
    userHidden = false -- a new request shows the window again
    Whisper(sender, "You are in the summon queue, number " .. #queue .. ".")
    if db.sound and SOUNDKIT and SOUNDKIT.IG_PLAYER_INVITE then
        PlaySound(SOUNDKIT.IG_PLAYER_INVITE)
    end
    Update()
end

-- Events -------------------------------------------------------------------------

local events = CreateFrame("Frame")

-- A ritual started: the queued player you target leaves the queue (the
-- button targets them first). A ritual cast on someone not queued changes
-- nothing.
local RESTORE_SECONDS = 15
local lastSummoned = nil -- {entry, time, castGUID}: put back at the front if the ritual fails
local castStarted = false -- a cast start came: the channel start after it is the same ritual

local function OnRitualStarted(castGUID)
    lastSummoned = nil
    castingEntry = nil
    for _, entry in ipairs(queue) do
        local unit = FindUnit(entry)
        if unit and UnitExists("target") and UnitIsUnit(unit, "target") then
            Remove(entry)
            lastSummoned = {entry = entry, time = GetTime(), castGUID = castGUID}
            if castGUID then
                castingEntry, castingSince = entry, GetTime()
            end
            if entry == currentEntry then
                currentEntry = nil
            end
            Announce(entry)
            break
        end
    end
    Update()
end

-- The ritual failed or was interrupted soon after it started: the player
-- goes back to the front of the queue.
local function OnRitualFailed()
    local last = lastSummoned
    lastSummoned = nil
    castingEntry = nil
    castStarted = false
    if last and GetTime() - last.time <= RESTORE_SECONDS and not IndexOf(last.entry) then
        -- They may have asked again during the cast: keep one entry.
        local unit = FindUnit(last.entry)
        for index = #queue, 1, -1 do
            if unit and FindUnit(queue[index]) == unit then
                table.remove(queue, index)
            end
        end
        table.insert(queue, 1, last.entry)
    end
    Update()
end

-- A second key press during the ritual also fires UNIT_SPELLCAST_FAILED, but
-- the ritual goes on.
-- A press that fails has its own cast ID, too.
local function IsLastRitual(castGUID)
    return lastSummoned ~= nil and not IsSecret(castGUID) and not IsSecret(lastSummoned.castGUID)
        and castGUID ~= nil and castGUID == lastSummoned.castGUID
end

local function StillCasting()
    return (type(UnitCastingInfo) == "function" and type(UnitCastingInfo("player")) ~= "nil")
        or (type(UnitChannelInfo) == "function" and type(UnitChannelInfo("player")) ~= "nil")
end

local function IsRitual(spellID)
    if IsSecret(spellID) or not spellID then
        return false
    end
    if spellID == RITUAL_SPELL_ID then
        return true
    end
    local name = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID)
        or (GetSpellInfo and GetSpellInfo(spellID))
    return name ~= nil and name == RitualName()
end

events:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if ... ~= addonName then
            return
        end
        SummonQueueDB = type(SummonQueueDB) == "table" and SummonQueueDB or {}
        db = SummonQueueDB
        if db.whisper == nil then db.whisper = true end
        if db.sound == nil then db.sound = true end
        if db.enabled == nil then db.enabled = true end
        if type(db.keyword) ~= "string" or db.keyword == "" then db.keyword = KEYWORD_DEFAULT end
        if type(db.minimap) ~= "table" then db.minimap = {} end
        if type(db.minimap.angle) ~= "number" then db.minimap.angle = 225 end
        CreateUI()
        CreateExtras()
        for _, chat in ipairs(CHAT_EVENTS) do
            pcall(events.RegisterEvent, events, chat)
        end
        events:RegisterEvent("GROUP_ROSTER_UPDATE")
        events:RegisterEvent("PLAYER_REGEN_ENABLED")
        events:RegisterEvent("PLAYER_REGEN_DISABLED")
        events:RegisterEvent("BAG_UPDATE_DELAYED")
        if IsWarlock() and not CanSummon() then
            events:RegisterEvent("SPELLS_CHANGED") -- the spellbook may load later
        end
        events:RegisterUnitEvent("UNIT_SPELLCAST_START", "player")
        events:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_START", "player")
        events:RegisterUnitEvent("UNIT_SPELLCAST_STOP", "player")
        events:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "player")
        events:RegisterUnitEvent("UNIT_SPELLCAST_INTERRUPTED", "player")
        events:UnregisterEvent("ADDON_LOADED")
        Update()
    elseif event == "GROUP_ROSTER_UPDATE" then
        if not IsInGroup() then
            wipe(queue)
        end
        if InCombatLockdown() then
            rosterChanged = true
        end
        Update()
    elseif event == "PLAYER_REGEN_ENABLED" then
        if frame.moving then
            frame.moving = nil
            frame:StopMovingOrSizing()
            SavePosition()
        end
        Update()
    elseif event == "SPELLS_CHANGED" then
        if CanSummon() then
            events:UnregisterEvent("SPELLS_CHANGED")
            Update()
            RefreshOptions()
        end
    elseif event == "BAG_UPDATE_DELAYED" then
        if frame:IsShown() then
            Render() -- the Soul Shard count
        end
    elseif event == "PLAYER_REGEN_DISABLED" then
        Render()
    elseif event == "UNIT_SPELLCAST_START" then
        local _, castGUID, spellID = ...
        if IsRitual(spellID) then
            castStarted = true
            OnRitualStarted(castGUID)
        end
    elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
        local _, _, spellID = ...
        if IsRitual(spellID) then
            if castStarted then
                castStarted = false -- the ritual already counted at its cast start
                castingEntry = nil
                Update()
            else
                OnRitualStarted()
            end
        end
    elseif event == "UNIT_SPELLCAST_STOP" then
        local _, _, spellID = ...
        if castingEntry and IsRitual(spellID) then
            castingEntry = nil
            Update()
        end
    elseif event == "UNIT_SPELLCAST_INTERRUPTED" then
        local _, _, spellID = ...
        if IsRitual(spellID) then
            OnRitualFailed()
        end
    elseif event == "UNIT_SPELLCAST_FAILED" then
        local _, castGUID, spellID = ...
        if IsRitual(spellID) and IsLastRitual(castGUID) and not StillCasting() then
            OnRitualFailed()
        end
    else
        local text, sender = ...
        local guid = select(12, ...)
        if not OffReason() and Matches(text) then
            Join(sender, guid)
        end
    end
end)
events:RegisterEvent("ADDON_LOADED")

-- While the queue has names, refresh who is near, dead, or offline.
C_Timer.NewTicker(REFRESH_SECONDS, function()
    if db and #queue > 0 then
        Update()
    elseif db and secureDirty and not InCombatLockdown() then
        ApplySecure()
        Render()
    end
end)

-- Actions (used by the slash command, the minimap button, and the options) -------

local MACRO_NAME = "Summon Next"

local function MakeMacro()
    if InCombatLockdown() then
        Print("Not in combat.")
        return
    end
    local body = "#showtooltip " .. RitualName() .. "\n/click " .. BUTTON_NAME .. " LeftButton"
    local index = GetMacroIndexByName(MACRO_NAME)
    if index and index > 0 then
        EditMacro(index, MACRO_NAME, nil, body)
        Print("Macro \"" .. MACRO_NAME .. "\" updated.")
        return
    end
    local ok, result = pcall(CreateMacro, MACRO_NAME, "INV_MISC_QUESTIONMARK", body, true)
    if ok and result then
        Print("Macro \"" .. MACRO_NAME .. "\" created in your character macros: drag it to a bar.")
    else
        Print("Could not create the macro (character macros full?).")
    end
end

-- Show or hide the queue window (it holds a secure button: not in combat).
local function ToggleWindow()
    local reason = OffReason()
    if reason then
        Print(reason)
    elseif InCombatLockdown() then
        Print("Not in combat.")
    elseif frame:IsShown() then
        db.keepShown = false
        userHidden = true
        frame:Hide()
    else
        db.keepShown = true
        userHidden = false
        frame:Show()
        Update()
    end
    RefreshOptions()
end

local function AddTarget()
    local reason = OffReason()
    if reason then
        Print(reason)
    elseif UnitExists("target") and UnitIsPlayer("target") and not UnitIsUnit("target", "player") then
        local name, last = UnitName("target")
        if IsSecret(name) or IsSecret(last) or type(name) ~= "string" then
            return
        end
        local sender = name .. ((type(last) == "string" and last ~= "") and ("-" .. last) or "")
        local guid = UnitGUID("target")
        local before = #queue
        Join(sender, (not IsSecret(guid)) and guid or nil)
        if #queue == before then
            Print("Not added (not in your group, already queued, or already near you).")
        end
    else
        Print("Target a player in your group first.")
    end
end

local function ClearQueue()
    wipe(queue)
    lastSummoned = nil -- an interrupted ritual must not refill it
    Update()
    Print("Queue emptied.")
end

-- Returns true when the keyword changed.
local function SetKeyword(text)
    text = table.concat(SplitKeywords(type(text) == "string" and text or ""), ", ")
    if text == "" then
        return false
    end
    db.keyword = text
    RefreshOptions()
    Print("Players now join with: " .. text)
    return true
end

-- Options ------------------------------------------------------------------------

local OPTIONS_WIDTH = 350
local OPTIONS_HEIGHT = 328
local HINT_TEXT = "Key binding: Options > Keybindings > AddOns > Summon Queue. Commands: /sq help"
local optionsWindow = nil
local minimapButton = nil

local function SetMinimapShown(shown)
    db.minimap.hide = not shown
    if minimapButton then
        minimapButton:SetShown(shown and IsWarlock())
    end
    RefreshOptions()
end

-- The minimap icon is grey while the addon is off.
local function ShowEnabledOnMinimap()
    if minimapButton then
        minimapButton.icon:SetDesaturated(OffReason() ~= nil)
    end
end

-- The main switch. Off: the keyword is ignored, nobody is whispered, no sound
-- plays, and the queue is emptied. In combat the window hides, and the secure
-- button lets go of its target, when combat ends (Update runs then).
local function SetEnabled(on)
    if on and not CanSummon() then
        Print(OffReason())
        return
    end
    db.enabled = on
    if on then
        userHidden = false
    else
        wipe(queue)
        lastSummoned = nil
        castingEntry = nil
    end
    Update()
    RefreshOptions()
    Print(on and "ON: players can join the queue." or "OFF: the keyword is ignored and no messages are sent.")
end

-- The option controls, built inside any parent frame. Every copy reads the
-- saved values again when it is shown or when a value changes elsewhere.
local CHECKS = {
    {label = "Whisper players their place in the queue",
        get = function() return db.whisper end,
        set = function(on) db.whisper = on end},
    {label = "Play a sound when someone joins",
        get = function() return db.sound end,
        set = function(on) db.sound = on end},
    {label = "Tell the group whom you are summoning",
        get = function() return db.announce end,
        set = function(on) db.announce = on end},
    {label = "Keep the queue window shown when empty",
        get = function() return db.keepShown end,
        set = function(on) db.keepShown = on; if on then userHidden = false end; Update() end},
    {label = "Lock the queue window in place",
        get = function() return db.locked end,
        set = function(on) db.locked = on end},
    {label = "Show the minimap button",
        get = function() return not db.minimap.hide end,
        set = function(on) SetMinimapShown(on) end},
}

-- A sliding ON/OFF switch in the addon's colors, drawn with the game's own
-- round texture: a pill is two circles and a bar between them.
local CIRCLE = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local SWITCH_WIDTH, SWITCH_HEIGHT = 58, 24
local SWITCH_SECONDS = 0.12

local function CreatePill(parent, layer, inset)
    local size = SWITCH_HEIGHT - 2 * inset
    local left = parent:CreateTexture(nil, layer)
    left:SetTexture(CIRCLE)
    left:SetSize(size, size)
    left:SetPoint("LEFT", inset, 0)
    local right = parent:CreateTexture(nil, layer)
    right:SetTexture(CIRCLE)
    right:SetSize(size, size)
    right:SetPoint("RIGHT", -inset, 0)
    local middle = parent:CreateTexture(nil, layer)
    middle:SetTexture("Interface\\Buttons\\WHITE8X8")
    middle:SetSize(SWITCH_WIDTH - SWITCH_HEIGHT, size)
    middle:SetPoint("CENTER")
    return function(red, green, blue)
        left:SetVertexColor(red, green, blue)
        right:SetVertexColor(red, green, blue)
        middle:SetVertexColor(red, green, blue)
    end
end

local function CreateSwitch(parent)
    local switch = CreateFrame("Button", nil, parent)
    switch:SetSize(SWITCH_WIDTH, SWITCH_HEIGHT)
    local colorEdge = CreatePill(switch, "BACKGROUND", 0)
    local colorTrack = CreatePill(switch, "BORDER", 1.5)
    local knob = switch:CreateTexture(nil, "ARTWORK")
    knob:SetTexture(CIRCLE)
    knob:SetSize(SWITCH_HEIGHT - 7, SWITCH_HEIGHT - 7)
    switch.label = switch:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")

    -- The knob slides between 0 (off, left) and 1 (on, right).
    local place, goal = 0, 0
    local function PlaceKnob()
        local travel = SWITCH_WIDTH - SWITCH_HEIGHT
        knob:ClearAllPoints()
        knob:SetPoint("CENTER", switch, "LEFT", SWITCH_HEIGHT / 2 + place * travel, 0)
    end
    local function Slide(self, elapsed)
        local step = elapsed / SWITCH_SECONDS
        place = goal > place and math.min(goal, place + step) or math.max(goal, place - step)
        PlaceKnob()
        if place == goal then
            self:SetScript("OnUpdate", nil)
        end
    end

    function switch:SetOn(on)
        goal = on and 1 or 0
        self.label:ClearAllPoints()
        if on then
            colorEdge(0.76, 0.68, 0.98)
            colorTrack(0.42, 0.30, 0.72)
            knob:SetVertexColor(1, 1, 1)
            self.label:SetPoint("CENTER", self, "LEFT", 21, 0)
            self.label:SetText("|cffffffffON|r")
        else
            colorEdge(0.38, 0.34, 0.46)
            colorTrack(0.14, 0.12, 0.18)
            knob:SetVertexColor(0.62, 0.60, 0.68)
            self.label:SetPoint("CENTER", self, "RIGHT", -20, 0)
            self.label:SetText("|cffa09cacOFF|r")
        end
        self:SetScript("OnUpdate", place ~= goal and Slide or nil)
        PlaceKnob()
    end
    return switch
end

local function BuildOptions(parent)
    local heading = parent:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    heading:SetPoint("TOPLEFT", 16, -16)
    heading:SetText("Summon Queue")

    local power = CreateSwitch(parent)
    power:SetPoint("LEFT", heading, "RIGHT", 14, 0)
    power:SetScript("OnClick", function()
        SetEnabled(OffReason() ~= nil)
    end)
    power:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Turn Summon Queue on or off")
        GameTooltip:AddLine("Off: the keyword is ignored, no whispers, no sound, no queue.", 0.8, 0.8, 0.8, true)
        GameTooltip:Show()
    end)
    power:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    local boxes = {}
    for index, check in ipairs(CHECKS) do
        local box = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
        box:SetSize(24, 24)
        box:SetPoint("TOPLEFT", 14, -40 - (index - 1) * 28)
        local text = box:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        text:SetPoint("LEFT", box, "RIGHT", 4, 0)
        text:SetText(check.label)
        if box.Text then box.Text:SetText("") end
        if box.text then box.text:SetText("") end
        box:SetScript("OnClick", function(self)
            check.set(self:GetChecked() and true or false)
        end)
        box.check = check
        boxes[index] = box
    end

    local top = -40 - #CHECKS * 28 - 10
    local keywordLabel = parent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    keywordLabel:SetPoint("TOPLEFT", 18, top)
    keywordLabel:SetText("Keywords (comma between):")

    local keyword = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    keyword:SetSize(120, 20)
    keyword:SetPoint("LEFT", keywordLabel, "RIGHT", 12, 0)
    keyword:SetAutoFocus(false)
    keyword:SetMaxLetters(80)
    local function ResetKeyword(self)
        self:SetText(db.keyword or KEYWORD_DEFAULT)
        self:ClearFocus()
    end
    keyword:SetScript("OnEnterPressed", function(self)
        SetKeyword(self:GetText())
        ResetKeyword(self)
    end)
    keyword:SetScript("OnEscapePressed", ResetKeyword)
    keyword:SetScript("OnEditFocusLost", function(self)
        self:SetText(db.keyword or KEYWORD_DEFAULT)
    end)

    local actions = {
        {label = "Create macro", run = MakeMacro},
        {label = "Add target", run = AddTarget},
        {label = "Clear queue", run = ClearQueue},
    }
    for index, action in ipairs(actions) do
        local push = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
        push:SetSize(102, 24)
        push:SetPoint("TOPLEFT", 16 + (index - 1) * 108, top - 36)
        push:SetText(action.label)
        push:SetScript("OnClick", action.run)
    end

    local hint = parent:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    hint:SetPoint("TOPLEFT", 18, top - 72)
    hint:SetWidth(OPTIONS_WIDTH - 36)
    hint:SetJustifyH("LEFT")

    local function Refresh()
        local reason = OffReason()
        hint:SetText(reason and reason ~= OFF_TEXT and reason or HINT_TEXT)
        power:SetOn(not reason)
        for _, box in ipairs(boxes) do
            box:SetChecked(box.check.get() and true or false)
        end
        if not keyword:HasFocus() then
            keyword:SetText(db.keyword or KEYWORD_DEFAULT)
        end
    end
    parent:HookScript("OnShow", Refresh)
    optionRefreshers[#optionRefreshers + 1] = Refresh
end

local function ToggleOptions()
    if not optionsWindow then
        optionsWindow = CreateFrame("Frame", "SummonQueueOptionsFrame", UIParent, "BackdropTemplate")
        optionsWindow:SetSize(OPTIONS_WIDTH, OPTIONS_HEIGHT)
        optionsWindow:SetPoint("CENTER")
        optionsWindow:SetFrameStrata("DIALOG")
        optionsWindow:SetClampedToScreen(true)
        optionsWindow:SetMovable(true)
        optionsWindow:EnableMouse(true)
        optionsWindow:RegisterForDrag("LeftButton")
        optionsWindow:SetScript("OnDragStart", optionsWindow.StartMoving)
        optionsWindow:SetScript("OnDragStop", optionsWindow.StopMovingOrSizing)
        if optionsWindow.SetBackdrop then
            optionsWindow:SetBackdrop({bgFile = "Interface\\Buttons\\WHITE8X8",
                edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1})
            optionsWindow:SetBackdropColor(0.05, 0.03, 0.08, 0.95)
            optionsWindow:SetBackdropBorderColor(0.58, 0.51, 0.79, 1)
        end
        local close = CreateFrame("Button", nil, optionsWindow, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", 0, 0)
        optionsWindow:Hide()
        BuildOptions(optionsWindow)
        tinsert(UISpecialFrames, "SummonQueueOptionsFrame") -- Esc closes it
    end
    optionsWindow:SetShown(not optionsWindow:IsShown())
end

-- The same options in Esc > Options > AddOns, when the game offers it.
local function RegisterSettingsPanel()
    local panel = CreateFrame("Frame")
    panel.name = "Summon Queue"
    BuildOptions(panel)
    if Settings and type(Settings.RegisterCanvasLayoutCategory) == "function" then
        pcall(function()
            local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
            Settings.RegisterAddOnCategory(category)
        end)
    elseif type(InterfaceOptions_AddCategory) == "function" then
        pcall(InterfaceOptions_AddCategory, panel)
    end
end

-- Minimap button -----------------------------------------------------------------
-- A plain button on the minimap. Its name has "MinimapButton" in it, so
-- minimap button collectors (such as MinimapButtonButton) pick it up.

local function PlaceMinimapButton()
    local angle = math.rad(db.minimap.angle)
    local radius = Minimap:GetWidth() / 2 + 5
    minimapButton:ClearAllPoints()
    minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function DragMinimapButton()
    local centerX, centerY = Minimap:GetCenter()
    local cursorX, cursorY = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    if not centerX or not scale or scale == 0 then
        return
    end
    db.minimap.angle = math.deg(math.atan2(cursorY / scale - centerY, cursorX / scale - centerX))
    PlaceMinimapButton()
end

local function RitualIcon()
    local icon = C_Spell and type(C_Spell.GetSpellTexture) == "function" and C_Spell.GetSpellTexture(RITUAL_SPELL_ID)
        or (type(GetSpellTexture) == "function" and GetSpellTexture(RITUAL_SPELL_ID))
    return icon or "Interface\\Icons\\Spell_Shadow_Twilight"
end

local function CreateMinimapButton()
    minimapButton = CreateFrame("Button", "SummonQueueMinimapButton", Minimap)
    minimapButton:SetSize(31, 31)
    minimapButton:SetFrameStrata("MEDIUM")
    minimapButton:SetFrameLevel(8)
    minimapButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    minimapButton:RegisterForDrag("LeftButton")
    minimapButton:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local background = minimapButton:CreateTexture(nil, "BACKGROUND")
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    background:SetSize(20, 20)
    background:SetPoint("TOPLEFT", 7, -5)

    local icon = minimapButton:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(RitualIcon())
    icon:SetSize(17, 17)
    icon:SetPoint("TOPLEFT", 7, -6)
    icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
    minimapButton.icon = icon

    local border = minimapButton:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    minimapButton:SetScript("OnClick", function(_, mouseButton)
        if mouseButton == "RightButton" then
            ToggleWindow()
        else
            ToggleOptions()
        end
    end)
    -- Dragging moves it around the minimap, only while it sits on the
    -- minimap (a collector that took it places it itself).
    minimapButton:SetScript("OnDragStart", function(self)
        if self:GetParent() == Minimap then
            self:SetScript("OnUpdate", DragMinimapButton)
        end
    end)
    minimapButton:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    minimapButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("Summon Queue")
        if not OffReason() then
            GameTooltip:AddLine("In queue: " .. #queue, 1, 1, 1)
        else
            GameTooltip:AddLine("OFF", 1, 0.3, 0.3)
        end
        GameTooltip:AddLine("Left-click: options", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("Right-click: show or hide the queue", 0.8, 0.8, 0.8)
        if self:GetParent() == Minimap then
            GameTooltip:AddLine("Drag: move around the minimap", 0.8, 0.8, 0.8)
        end
        GameTooltip:Show()
    end)
    minimapButton:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    PlaceMinimapButton()
    minimapButton:SetShown(not db.minimap.hide and IsWarlock())
    optionRefreshers[#optionRefreshers + 1] = ShowEnabledOnMinimap
    ShowEnabledOnMinimap()
end

CreateExtras = function()
    CreateMinimapButton()
    RegisterSettingsPanel()
end

-- Slash command ------------------------------------------------------------------

local HELP = {
    "/sq - show or hide the queue window",
    "/sq on, /sq off - turn the addon on or off",
    "/sq options - open the options",
    "/sq add - add your target to the queue",
    "/sq clear - empty the queue",
    "/sq macro - create the \"Summon Next\" macro",
    "/sq whisper - turn the queue whispers on or off",
    "/sq sound - turn the join sound on or off",
    "/sq announce - tell the group whom you are summoning, on or off",
    "/sq minimap - show or hide the minimap button",
    "/sq keyword <words> - change the keywords, comma between (now: %s)",
    "Key binding: Options > Keybindings > AddOns > Summon Queue.",
}

SLASH_SUMMONQUEUE1 = "/sq"
SLASH_SUMMONQUEUE2 = "/summonqueue"
SlashCmdList.SUMMONQUEUE = function(message)
    local command, rest = (message or ""):match("^%s*(%S*)%s*(.-)%s*$")
    command = (command or ""):lower()
    if not IsWarlock() then
        Print(NOT_WARLOCK_TEXT)
    elseif command == "" then
        ToggleWindow()
    elseif command == "on" or command == "off" then
        SetEnabled(command == "on")
    elseif command == "options" or command == "config" then
        ToggleOptions()
    elseif command == "add" then
        AddTarget()
    elseif command == "clear" then
        ClearQueue()
    elseif command == "macro" then
        MakeMacro()
    elseif command == "whisper" then
        db.whisper = not db.whisper
        RefreshOptions()
        Print("Whispers " .. (db.whisper and "on." or "off."))
    elseif command == "sound" then
        db.sound = not db.sound
        RefreshOptions()
        Print("Join sound " .. (db.sound and "on." or "off."))
    elseif command == "announce" then
        db.announce = not db.announce
        RefreshOptions()
        Print("Group message " .. (db.announce and "on." or "off."))
    elseif command == "minimap" then
        SetMinimapShown(db.minimap.hide == true)
        Print("Minimap button " .. (db.minimap.hide and "hidden." or "shown."))
    elseif command == "keyword" and rest ~= "" then
        SetKeyword(rest)
    else
        for _, line in ipairs(HELP) do
            Print((line:gsub("%%s", function() return db.keyword end)))
        end
    end
end
