-- AllShut.lua
-- AllShut 聊天过滤器 for 魔兽世界：无限 (_forever_, Interface 16001+).
-- (Formerly AdTidy.)
--
-- Moves enchanter / mage-water / lockpicking / buff-request advertisements
-- out of the normal chat windows into a dedicated docked chat tab whose name
-- can be customized in the options panel, removes repeat shouts (and their
-- open-world chat bubbles) and collapses repeated phrases in messages.

local addonName, ns = ...
local Core = AllShutCore
if not Core then return end

-- Default tab name (four Chinese characters fit the docked tab's 90px width
-- without the EllesmereUIChat/Blizzard ellipsis). Players can rename it in
-- the options panel; the name is stored in AllShutDB.tabName.
local DEFAULT_WINDOW_NAME = "附魔大水"
-- Names used by earlier builds / the previous default. A window carrying one
-- of these names is adopted and renamed to the configured tab name.
local LEGACY_WINDOW_NAMES = {
    ["附魔·大水"] = true,
    ["附魔大水"] = true,
}
-- About eight Chinese characters / 24 ASCII bytes.
local MAX_TAB_NAME_BYTES = 24

local DEFAULTS = {
    enabled = true,
    enchant = true,
    water = true,
    lock = true,
    buffRequest = true,
    includeSay = true,
    hideBubbles = true,
    -- Ad bubbles are a main city problem; elsewhere bubbles are left alone
    -- unless this is switched off.
    cityOnlyBubbles = true,
    dedupe = true,
    dedupeMinutes = 10,
    simplify = true,
    -- Ordinary chat (not moved to the ad tab): collapse repeated text inside
    -- a message and drop the same person's repeated shout for 60 seconds.
    normalClean = true,
    normalDedupe = true,
    extraKeywords = "",
    tabName = DEFAULT_WINDOW_NAME,
    announced = false,
}

local FILTER_EVENTS = {
    "CHAT_MSG_CHANNEL",
    "CHAT_MSG_YELL",
    "CHAT_MSG_SAY",
    -- Never ads, but they can reach the ad tab: some client builds bundle
    -- emotes into the SAY message group, and community chat that was added to a
    -- chat window is one of the channels the tab subscribes to. They are kept
    -- out of the tab; normal windows stay untouched.
    "CHAT_MSG_EMOTE",
    "CHAT_MSG_TEXT_EMOTE",
    "CHAT_MSG_COMMUNITIES_CHANNEL",
}

local issecretvalue = _G.issecretvalue
local strtrim = _G.strtrim or function(s)
    return (s:gsub("^[ \t\r\n]+", ""):gsub("[ \t\r\n]+$", ""))
end

-------------------------------------------------------------------------------
-- Runtime state
-------------------------------------------------------------------------------

local dbReady = false
local extraList = {}
local adFrame, adFrameID = nil, nil
local adCacheDirty = true
local chatLocked = false          -- chat text is kept from add-ons right now
local mutedTab = nil              -- the tab while it does not listen because of that
local filtersRegistered = false
local optionsFrame = nil
local RefreshStats                -- defined with the options panel
local lastFilterError = nil

local sessionStats = { moved = 0, deduped = 0, normalDeduped = 0, simplified = 0 }

-------------------------------------------------------------------------------
-- Small utilities
-------------------------------------------------------------------------------

-- Restricted content hands out "secret" strings that raise when compared.
local function IsPlainString(value)
    return type(value) == "string" and not (issecretvalue and issecretvalue(value))
end

local function TrimTabName(raw)
    if not IsPlainString(raw) then return "" end
    local name = strtrim(raw)
    name = name:gsub("%s+", " ")
    return name
end

-- Current configured tab name; falls back to the default before the DB is
-- initialized or if the stored value is unusable.
local function GetTabName()
    if dbReady and type(_G.AllShutDB) == "table" then
        local name = _G.AllShutDB.tabName
        if type(name) == "string" and name ~= "" then return name end
    end
    return DEFAULT_WINDOW_NAME
end

local function Print(msg)
    local prefix = "|cffe6b422[" .. GetTabName() .. "]|r "
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage(prefix .. tostring(msg))
    elseif print then
        print(prefix .. tostring(msg))
    end
end

local function ClampNumber(v, lo, hi, fallback)
    v = tonumber(v)
    if not v or v ~= v then return fallback end
    v = math.floor(v + 0.5)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function InitDB()
    if type(_G.AllShutDB) ~= "table" then
        _G.AllShutDB = {}
    end
    local db = _G.AllShutDB
    -- Best-effort migration from the addon's pre-rename SavedVariables
    -- (AdTidyDB), in case that table is present (an old AdTidy install still
    -- loaded next to this one, or a manually converted saved file). The
    -- client only reads files named after the addon, so AllShutDB has its own
    -- AllShut.lua; after copying, drop the legacy global so only AllShutDB
    -- is saved by this addon.
    if type(_G.AdTidyDB) == "table" then
        for k, v in pairs(_G.AdTidyDB) do
            if db[k] == nil then db[k] = v end
        end
        _G.AdTidyDB = nil
    end
    for k, v in pairs(DEFAULTS) do
        if db[k] == nil then db[k] = v end
    end
    db.enabled = db.enabled and true or false
    db.enchant = db.enchant and true or false
    db.water = db.water and true or false
    db.lock = db.lock and true or false
    db.buffRequest = db.buffRequest and true or false
    db.includeSay = db.includeSay and true or false
    db.hideBubbles = db.hideBubbles and true or false
    db.cityOnlyBubbles = db.cityOnlyBubbles and true or false
    db.dedupe = db.dedupe and true or false
    db.simplify = db.simplify and true or false
    db.normalClean = db.normalClean and true or false
    db.normalDedupe = db.normalDedupe and true or false
    db.announced = db.announced and true or false
    db.dedupeMinutes = ClampNumber(db.dedupeMinutes, 1, 60, DEFAULTS.dedupeMinutes)
    if type(db.extraKeywords) ~= "string" then db.extraKeywords = "" end
    local tabName = TrimTabName(db.tabName)
    if tabName == "" or tabName:find("[%c|]") then tabName = DEFAULT_WINDOW_NAME end
    db.tabName = tabName
    -- Bubble diagnostics that versions up to 1.7.0 kept in the saved file.
    db.diagBubble, db.diagSweep, db.diagState, db.diagEmptySweeps = nil, nil, nil, nil
    extraList = Core.ParseKeywords(db.extraKeywords)
    dbReady = true
    return db
end

local function GetDB()
    if not dbReady then InitDB() end
    return _G.AllShutDB
end

local function GetMaxWindows()
    local maxWins = 10
    if _G.Constants and Constants.ChatFrameConstants
        and Constants.ChatFrameConstants.MaxChatWindows then
        maxWins = tonumber(Constants.ChatFrameConstants.MaxChatWindows) or 10
    end
    return maxWins
end

-- Returns name, shown, docked (nothing when the window cannot be read).
local function GetWindowInfo(id)
    local getter = _G.GetChatWindowInfo or _G.FCF_GetChatWindowInfo
    if type(getter) ~= "function" then return nil end
    local ok, name, _, _, _, _, _, shown, _, docked = pcall(getter, id)
    if not ok then return nil end
    return name, shown, docked
end

local function IsWindowActive(id)
    if id == 1 then return true end
    if type(_G.FCF_IsChatWindowIndexActive) == "function" then
        local ok, active = pcall(FCF_IsChatWindowIndexActive, id)
        if ok then return active and true or false end
    end
    local _, shown, docked = GetWindowInfo(id)
    if docked and docked ~= 0 then return true end
    if shown and shown ~= 0 then return true end
    return false
end

local function GetWindowName(id)
    local name = GetWindowInfo(id)
    return IsPlainString(name) and strtrim(name) or ""
end

local function FindAdWindow()
    local maxWins = GetMaxWindows()
    local target = GetTabName()
    -- Prefer an exact match for the configured name, then adopt a window left
    -- over from an earlier name (old default or the pre-1.0 "附魔·大水").
    for pass = 1, 2 do
        for id = 3, maxWins do
            if IsWindowActive(id) then
                local nm = GetWindowName(id)
                local hit
                if pass == 1 then
                    hit = (nm == target)
                else
                    hit = (nm ~= target and LEGACY_WINDOW_NAMES[nm])
                end
                if hit then
                    local cf = _G["ChatFrame" .. id]
                    if cf then return cf, id, nm end
                end
            end
        end
    end
    return nil
end

local function RenameAdWindow(frame, id, name)
    name = name or GetTabName()
    if type(_G.FCF_SetWindowName) == "function" then
        pcall(FCF_SetWindowName, frame, name)
    end
    if type(_G.SetChatWindowName) == "function" then
        pcall(SetChatWindowName, id, name)
    end
end

-- Returns the cleaned name, or nil and what is wrong with it.
local function ValidateTabName(raw, ignoreID)
    local name = TrimTabName(raw)
    if name == "" then
        return nil, "标签名不能为空，请输入一个名字。"
    end
    if name:find("[%c|]") then
        return nil, "标签名不能包含控制字符或 | 符号。"
    end
    if #name > MAX_TAB_NAME_BYTES then
        return nil, "标签名太长（最多 8 个汉字或 24 个英文字符）。"
    end
    local maxWins = GetMaxWindows()
    for id = 1, maxWins do
        if id ~= ignoreID and IsWindowActive(id) then
            if GetWindowName(id) == name then
                return nil, "已经有名为「" .. name .. "」的聊天标签了，请换一个。"
            end
        end
    end
    return name
end

-- Stores a new tab name and renames the existing tab in place, so its message
-- groups, channels and history stay. Returns whether the name is in use now
-- and what to tell the player (nothing when it was already the name).
local function ApplyTabName(raw)
    local db = GetDB()
    local frame, id = adFrame, adFrameID
    if not (frame and id and IsWindowActive(id)) then
        frame, id = FindAdWindow()
    end
    local name, problem = ValidateTabName(raw, id)
    if not name then return false, problem end
    local old = db.tabName
    db.tabName = name
    if frame and id then
        RenameAdWindow(frame, id, name)
        adFrame, adFrameID = frame, id
    end
    return true, name ~= old and ("标签页已改名为「" .. name .. "」。") or nil
end

-------------------------------------------------------------------------------
-- Window management
-------------------------------------------------------------------------------

local function GetWindowGroups(id)
    local groups = {}
    if type(_G.GetChatWindowMessages) ~= "function" then return groups end
    local res = { pcall(GetChatWindowMessages, id) }
    if not res[1] then return groups end
    for i = 2, #res do
        if IsPlainString(res[i]) then groups[res[i]] = true end
    end
    return groups
end

local function GetWindowChannels(id)
    local channels = {}
    if type(_G.GetChatWindowChannels) ~= "function" then return channels end
    local res = { pcall(GetChatWindowChannels, id) }
    if not res[1] then return channels end
    for i = 2, #res, 2 do
        if IsPlainString(res[i]) then channels[#channels + 1] = res[i] end
    end
    return channels
end

local function AddWindowGroup(frame, id, group)
    if type(_G.AddChatWindowMessages) == "function" then
        pcall(AddChatWindowMessages, id, group)
    end
    if type(_G.ChatFrame_AddMessageGroup) == "function" then
        pcall(ChatFrame_AddMessageGroup, frame, group)
    elseif frame and type(frame.AddMessageGroup) == "function" then
        pcall(frame.AddMessageGroup, frame, group)
    end
end

local function RemoveWindowGroup(frame, id, group)
    if type(_G.RemoveChatWindowMessages) == "function" then
        pcall(RemoveChatWindowMessages, id, group)
    end
    if type(_G.ChatFrame_RemoveMessageGroup) == "function" then
        pcall(ChatFrame_RemoveMessageGroup, frame, group)
    elseif frame and type(frame.RemoveMessageGroup) == "function" then
        pcall(frame.RemoveMessageGroup, frame, group)
    end
end

local function AddWindowChannel(frame, id, name)
    if type(name) ~= "string" or name == "" then return end
    -- ChatFrameMixin:AddChannel updates both the live channelList and the
    -- saved window config (it calls AddChatWindowChannel internally). Prefer
    -- it; fall back to the legacy global or the raw C setter on old clients.
    if frame and type(frame.AddChannel) == "function" then
        pcall(frame.AddChannel, frame, name)
    elseif type(_G.ChatFrame_AddChannel) == "function" then
        pcall(ChatFrame_AddChannel, frame, name)
    elseif type(_G.AddChatWindowChannel) == "function" then
        pcall(AddChatWindowChannel, id, name)
    end
end

local function RemoveWindowChannel(frame, id, name)
    if type(name) ~= "string" or name == "" then return end
    if frame and type(frame.RemoveChannel) == "function" then
        pcall(frame.RemoveChannel, frame, name)
    elseif type(_G.ChatFrame_RemoveChannel) == "function" then
        pcall(ChatFrame_RemoveChannel, frame, name)
    elseif type(_G.RemoveChatWindowChannel) == "function" then
        pcall(RemoveChatWindowChannel, id, name)
    end
end

local function FrameHasChannel(frame, name)
    local list = frame and frame.channelList
    if type(list) ~= "table" then return false end
    for _, value in pairs(list) do
        if IsPlainString(value) and value == name then return true end
    end
    -- Custom channels may differ in case or carry their number ("5. 名字").
    name = name:lower()
    for _, value in pairs(list) do
        if IsPlainString(value) then
            value = value:lower()
            if value == name or value:match("^%d+%.%s*(.+)$") == name then return true end
        end
    end
    return false
end

-- Keep only SAY / YELL message groups (channel chat lines come from the
-- window's channel list, not the CHANNEL group; that group is channel notices).
local TAB_GROUPS = { SAY = true, YELL = true }

local function ConfigureGroups(frame, id)
    local groups = GetWindowGroups(id)
    for g in pairs(groups) do
        if not TAB_GROUPS[g] then RemoveWindowGroup(frame, id, g) end
    end
    for g in pairs(TAB_GROUPS) do
        if not groups[g] then AddWindowGroup(frame, id, g) end
    end
end

local function SyncAdWindowChannels()
    local db = GetDB()
    if not db.enabled then return end
    local frame, id = adFrame, adFrameID
    if not frame or not id or not IsWindowActive(id) then
        frame, id = FindAdWindow()
        if not frame then return end
        adFrame, adFrameID = frame, id
    end
    if type(_G.GetChannelList) ~= "function" then return end
    local list = { GetChannelList() }
    for i = 1, #list, 3 do
        local name = list[i + 1]
        if IsPlainString(name) and name ~= "" and not FrameHasChannel(frame, name) then
            AddWindowChannel(frame, id, name)
        end
    end
end

-- Remove every group and channel from the ad window. Used when the addon is
-- switched off so the tab cannot turn into a second General chat.
local function StripAdWindow(frame, id)
    if not frame or not id then return end
    local groups = GetWindowGroups(id)
    for g in pairs(groups) do RemoveWindowGroup(frame, id, g) end
    local channels = GetWindowChannels(id)
    for i = 1, #channels do RemoveWindowChannel(frame, id, channels[i]) end
end

local function EnsureDocked(frame, id)
    local name, _, docked = GetWindowInfo(id)
    if not name or (docked and docked ~= 0) then return end

    -- A floating window was created: dock it after the last existing tab.
    local maxDock = 1
    local maxWins = GetMaxWindows()
    for i = 1, maxWins do
        if i ~= id and IsWindowActive(i) then
            local _, _, index = GetWindowInfo(i)
            if type(index) == "number" and index > maxDock then maxDock = index end
        end
    end
    if type(_G.SetChatWindowDocked) == "function" then
        pcall(SetChatWindowDocked, id, maxDock + 1)
        if type(_G.SetChatWindowShown) == "function" then
            pcall(SetChatWindowShown, id, false)
        end
    end
end

local function GetAdWindow()
    local db = GetDB()
    if not db.enabled then return nil end
    if adCacheDirty then
        adFrame, adFrameID, adCacheDirty = nil, nil, false
    end
    if adFrame and adFrameID and IsWindowActive(adFrameID) then
        return adFrame, adFrameID
    end
    -- Not cached (or invalidated by UPDATE_CHAT_WINDOWS): look up by name.
    local frame, id = FindAdWindow()
    if frame then
        adFrame, adFrameID = frame, id
        return frame, id
    end
    return nil
end

-- In instances and PvP matches the client keeps chat text from add-ons and
-- skips their filters, so the tab would show every line of its channels. Until
-- that is over the tab does not listen at all and everything stays in the
-- other windows. Only the live events of the frame change, never the saved
-- window settings.
local function SetListening(frame, on)
    local method = on and frame.RegisterEvent or frame.UnregisterEvent
    pcall(method, frame, "CHAT_MSG_CHANNEL")
    pcall(method, frame, "CHAT_MSG_COMMUNITIES_CHANNEL")
    local groups = GetWindowGroups(frame:GetID())
    for g in pairs(TAB_GROUPS) do
        if groups[g] then
            for _, event in pairs(ChatTypeGroup[g]) do pcall(method, frame, event) end
        end
    end
end

-- Called whenever the restriction or the tab has changed.
local function UpdateListening()
    local tab = chatLocked and GetAdWindow() or nil
    if mutedTab and mutedTab ~= tab then SetListening(mutedTab, true) end
    if tab then SetListening(tab, false) end
    mutedTab = tab
end

local function ConfigureAdWindow(frame, id)
    if not frame or not id then return end
    EnsureDocked(frame, id)
    ConfigureGroups(frame, id)
    SyncAdWindowChannels()
    UpdateListening()
end

local function CreateAdWindow()
    local maxWins = GetMaxWindows()
    local beforeActive = {}
    for id = 1, maxWins do beforeActive[id] = IsWindowActive(id) end

    local nextIndex = nil
    if type(_G.FCF_GetNextOpenChatWindowIndex) == "function" then
        local ok, idx = pcall(FCF_GetNextOpenChatWindowIndex)
        if ok and type(idx) == "number" and idx > 0 then nextIndex = idx end
    end

    local tabName = GetTabName()
    local frame, id
    if type(_G.FCF_OpenNewWindow) == "function" then
        -- Second argument (noDefaultChannels) keeps the fresh window free of
        -- the stock SAY/YELL/GUILD/WHISPER/PARTY/CHANNEL groups; we attach
        -- only SAY + YELL + the world channels ourselves.
        local ok, ret = pcall(FCF_OpenNewWindow, tabName, true)
        if ok then
            if type(ret) == "table" and ret.GetID then
                frame = ret
            elseif type(ret) == "number" then
                id = ret
            end
        end
    end

    if not frame then
        -- Prefer a newly active window whose name matches or is still default.
        local fallback
        for i = 1, maxWins do
            if IsWindowActive(i) and not beforeActive[i] then
                local cf = _G["ChatFrame" .. i]
                if cf then
                    if GetWindowName(i) == tabName then
                        frame, id = cf, i
                        break
                    end
                    if not fallback then fallback = { cf, i } end
                end
            end
        end
        if not frame and fallback then frame, id = fallback[1], fallback[2] end
    end
    if not frame and nextIndex then
        local cf = _G["ChatFrame" .. nextIndex]
        if cf and IsWindowActive(nextIndex) then frame, id = cf, nextIndex end
    end
    if not frame and id then
        frame = _G["ChatFrame" .. id]
    end
    if not frame then return nil end

    if not id and frame.GetID then id = frame:GetID() end
    if not id then return nil end

    RenameAdWindow(frame, id, tabName)
    return frame, id
end

--- Find or create the dedicated chat window. Returns frame, id or nil.
local function EnsureAdWindow(allowCreate, quiet)
    local tabName = GetTabName()
    local frame, id, foundName = FindAdWindow()
    if frame then
        if foundName and foundName ~= tabName then
            -- Adopt a tab from an earlier default / legacy name (or a renamed
            -- setting that has not been applied yet) in place.
            RenameAdWindow(frame, id, tabName)
        end
        adFrame, adFrameID, adCacheDirty = frame, id, false
        return frame, id
    end
    if not allowCreate then return nil end

    if type(_G.FCF_OpenNewWindow) ~= "function"
        or type(_G.SetChatWindowName) ~= "function" then
        if not quiet then
            Print("当前客户端不支持创建聊天标签页，广告暂时无法被搬走。")
        end
        return nil
    end

    local ok, err = pcall(function()
        frame, id = CreateAdWindow()
    end)
    if not ok then
        if not quiet then
            Print("创建聊天标签页失败：" .. tostring(err))
        end
        return nil
    end
    if not frame or not id then
        if not quiet then
            Print("没有空闲的聊天窗口位置，无法创建「" .. tabName
                .. "」标签页。请关闭一个不用的聊天标签后再试（/allshut rebuild）。")
        end
        return nil
    end

    adFrame, adFrameID, adCacheDirty = frame, id, false
    ConfigureAdWindow(frame, id)

    -- Some client builds finish docking/naming one frame later; re-assert.
    if C_Timer and C_Timer.After then
        C_Timer.After(0.5, function()
            local db = GetDB()
            if not db.enabled then return end
            local f, wid = FindAdWindow()
            if f then
                adFrame, adFrameID = f, wid
                ConfigureAdWindow(f, wid)
            end
        end)
    end

    local db = GetDB()
    if not db.announced and not quiet then
        db.announced = true
        -- FCF_OpenNewWindow selects the new tab. Put the welcome text inside
        -- it as well so the player sees where the ads went right away.
        if frame and type(frame.AddMessage) == "function" then
            pcall(frame.AddMessage, frame,
                "|cffe6b422「" .. tabName .. "」标签已就绪。|r 以后附魔、大水/开门、开锁和求BUFF的喊话会自动搬到这里；同一人的重复喊话只保留一条，重复文字会自动精简。",
                1, 0.86, 0.55)
            pcall(frame.AddMessage, frame,
                "|cffb8b8b8想找附魔师时点「" .. tabName .. "」标签；点「综合」或「Party」返回正常聊天。输入 /allshut 可开关过滤、调整去重时间、修改标签名或添加自定义关键词。|r",
                0.72, 0.72, 0.72)
        end
        Print("已创建独立聊天标签「" .. tabName .. "」。以后附魔、大水、开锁和求BUFF的喊话都会搬进这个标签；"
            .. "想找附魔师 / 开锁师或求BUFF时点它即可。输入 /allshut 可调整设置。")
    end
    return frame, id
end

-------------------------------------------------------------------------------
-- Repeated shouts
-------------------------------------------------------------------------------
-- Lines shown recently, per sender, as one flat { text, time, text, time, ... }
-- list. Senders whose lines have all expired are dropped once a minute while
-- chat is coming in, so the tables only hold what can still be a repeat.

local NORMAL_TTL = 60             -- seconds; repeated ordinary shouts reappear after this
local NORMAL_MIN_KEY_BYTES = 15   -- ignore short chatter ("1111", "4=1", "来T", "谢谢")
local PREFIX_WINDOW = 120         -- seconds; catches cross-channel truncated copies
local MAX_LINES_PER_SENDER = 10
local MAX_SENDERS = 1000
local CLEANUP_INTERVAL = 60

local adHistory, chatHistory = {}, {}
local nextCleanup = 0

local function ClearDedupe() adHistory = {} end
local function ClearNormalDedupe() chatHistory = {} end

local function IsPrefixDuplicate(a, b)
    -- "披风" vs "披风5敏" style truncation/extension of the same copy-paste ad.
    local shorter, longer = a, b
    if #a > #b then shorter, longer = b, a end
    return #shorter >= 16 and #longer - #shorter <= 12
        and string.find(longer, shorter, 1, true) == 1
end

-- True when this sender's line was already shown within ttl seconds. If not,
-- it is remembered.
local function IsRepeat(history, sender, key, now, ttl, matchPrefix)
    local lines = history[sender]
    if not lines then
        history[sender] = { key, now }
        return false
    end
    local count = #lines
    for i = 1, count, 2 do
        local age = now - lines[i + 1]
        if age < ttl and (lines[i] == key
            or (matchPrefix and age < PREFIX_WINDOW and IsPrefixDuplicate(lines[i], key))) then
            return true
        end
    end
    local kept = 0
    for i = 1, count, 2 do
        if now - lines[i + 1] < ttl and count - i < 2 * (MAX_LINES_PER_SENDER - 1) then
            lines[kept + 1], lines[kept + 2] = lines[i], lines[i + 1]
            kept = kept + 2
        end
    end
    lines[kept + 1], lines[kept + 2] = key, now
    for i = count, kept + 3, -1 do lines[i] = nil end
    return false
end

local function DropExpired(history, now, ttl)
    local senders = 0
    for sender, lines in pairs(history) do
        if now - lines[#lines] >= ttl then
            history[sender] = nil
        else
            senders = senders + 1
        end
    end
    -- Hard cap against pathological memory use; lines simply reappear once.
    return senders > MAX_SENDERS and {} or history
end

local function CleanUpHistory(now)
    if now < nextCleanup then return end
    nextCleanup = now + CLEANUP_INTERVAL
    adHistory = DropExpired(adHistory, now, GetDB().dedupeMinutes * 60)
    chatHistory = DropExpired(chatHistory, now, NORMAL_TTL)
end

-------------------------------------------------------------------------------
-- Recognition
-------------------------------------------------------------------------------

-- Both tables are filled again for every call instead of being recreated.
local classifyOptions, verdict = {}, {}

local function ClassifyText(text)
    local db = GetDB()
    classifyOptions.enchant = db.enchant
    classifyOptions.water = db.water
    classifyOptions.lock = db.lock
    classifyOptions.buffRequest = db.buffRequest
    classifyOptions.extraList = extraList
    return Core.Classify(text, classifyOptions, verdict)
end

-------------------------------------------------------------------------------
-- Say / yell chat bubbles
-------------------------------------------------------------------------------
-- The engine draws bubbles itself and never asks the chat filters, so the
-- bubble of a hidden line has to be blanked separately. A bubble is an outer
-- frame (position) with one child (balloon + text). The frames come from a
-- small pool the engine reuses, and they are forbidden inside instances, where
-- they are left alone.
--
-- Nothing runs while there is nothing to hide: a hidden line, or a known
-- bubble being shown, wakes bubbleFrame. It looks at the bubbles during the
-- next frames and a few times within 1.5 seconds (the engine builds a bubble
-- slightly after the chat event), then goes back to sleep.

-- Main cities / hubs where bubbles are hidden while cityOnlyBubbles is on
-- (default). Names cover zhCN + enUS clients; a zone name that contains one of
-- them counts too (e.g. "达拉然（晶歌森林）").
local MAIN_CITIES = {
    "暴风城", "铁炉堡", "达纳苏斯", "埃索达", "奥格瑞玛", "幽暗城", "雷霆崖",
    "银月城", "沙塔斯", "达拉然", "伯拉勒斯", "达萨罗", "祖达萨", "奥利波斯",
    "瓦德拉肯", "多恩诺嘉尔",
    "stormwind", "ironforge", "darnassus", "exodar", "orgrimmar", "undercity",
    "thunder bluff", "silvermoon", "shattrath", "dalaran", "boralus",
    "dazar'alor", "zuldazar", "oribos", "valdrakken", "dornogal",
}

local lastZone, lastZoneIsCity = nil, false

local function IsInMainCity()
    local zone = GetZoneText()
    if not IsPlainString(zone) then return false end
    if zone ~= lastZone then
        lastZone, lastZoneIsCity = zone, false
        local name = zone:lower()
        for i = 1, #MAIN_CITIES do
            if name:find(MAIN_CITIES[i], 1, true) then
                lastZoneIsCity = true
                break
            end
        end
    end
    return lastZoneIsCity
end

local function BubbleHidingActive()
    local db = GetDB()
    return db.enabled and db.hideBubbles and filtersRegistered
        and (not db.cityOnlyBubbles or IsInMainCity())
end

local FIRST_CHECK_FRAMES = 3
local LATE_CHECKS = { 0.2, 0.6, 1.5 }   -- seconds after the hidden line
local HIDDEN_LINE_TTL = 20              -- longer than any bubble stays up

-- outer frame -> { child, font, text, key, ad, rules, blanked }
local bubbles = setmetatable({}, { __mode = "k" })
local hiddenLines = {}                  -- comparison key of a hidden line -> time
local rulesVersion = 0                  -- goes up when a bubble has to be judged again
local framesLeft, nextLateCheck, hiddenAt = 0, #LATE_CHECKS + 1, 0
local bubbleFrame = CreateFrame("Frame")
bubbleFrame:Hide()

local function WakeBubbles(frames)
    if framesLeft < frames then framesLeft = frames end
    bubbleFrame:Show()
end

local function LookForBubbles()
    nextLateCheck, hiddenAt = 1, GetTime()
    WakeBubbles(FIRST_CHECK_FRAMES)
end

-- Called once for every line that is kept out of the chat windows.
local function HideBubbleOf(event, msg)
    if event ~= "CHAT_MSG_SAY" and event ~= "CHAT_MSG_YELL" then return end
    if not BubbleHidingActive() then return end
    local now = GetTime()
    for key, time in pairs(hiddenLines) do
        if now - time > HIDDEN_LINE_TTL then hiddenLines[key] = nil end
    end
    local key = Core.MakeKey(msg)
    if key ~= "" then hiddenLines[key] = now end
    LookForBubbles()
end

local function OnBubbleShow()
    -- The text may be filled in right after this, and a skin add-on may still
    -- be about to draw its own bubble, so look on the following frames.
    if BubbleHidingActive() then WakeBubbles(2) end
end

local function ReadBubbleParts(outer)
    local child = outer:GetChildren()
    return child, child and child.String
end

-- Every bubble frame is looked up and hooked once per session. Forbidden
-- frames raise on any access, hence the pcalls here and below.
local function AdoptNewBubbles()
    local ok, list = pcall(C_ChatBubbles.GetAllChatBubbles)
    if not ok or type(list) ~= "table" then return end
    for i = 1, #list do
        local outer = list[i]
        if not bubbles[outer] and not outer:IsForbidden() then
            local read, child, font = pcall(ReadBubbleParts, outer)
            if read and font then
                bubbles[outer] = { child = child, font = font }
                pcall(outer.HookScript, outer, "OnShow", OnBubbleShow)
            end
        end
    end
end

-- Skin add-ons such as EllesmereUI draw their own bubble on UIParent, marked
-- with .outer, and release it when the outer frame hides. One that is still up
-- after that is hidden directly. UIParent has well over a thousand children,
-- so they are only walked when that number has changed.
local skinBubbles, knownChildren = {}, 0   -- outer frame -> the skin's frame

local function GetOuterField(frame) return frame.outer end

local function GetSkinBubble(outer)
    if not skinBubbles[outer] then
        local count = UIParent:GetNumChildren()
        if count ~= knownChildren then
            knownChildren = count
            local children = { UIParent:GetChildren() }
            for i = 1, #children do
                local ok, owner = pcall(GetOuterField, children[i])
                if ok and type(owner) == "table" then skinBubbles[owner] = children[i] end
            end
        end
    end
    return skinBubbles[outer]
end

local function BlankBubble(outer, bubble)
    bubble.blanked = true
    outer:Hide()
    outer:SetAlpha(0)
    bubble.child:Hide()
    local skin = GetSkinBubble(outer)
    if skin and skin:IsShown() then skin:Hide() end
end

-- Gives a blanked frame back to the engine. It is not shown here: the engine
-- does that for its next line, and the old one must not come back.
local function RestoreBubble(outer, bubble)
    if outer:IsForbidden() then return end
    bubble.blanked = false
    outer:SetAlpha(1)
    bubble.child:Show()
end

local function ShouldBlank(bubble, text)
    if bubble.text ~= text or bubble.rules ~= rulesVersion then
        bubble.text, bubble.rules = text, rulesVersion
        bubble.key = Core.MakeKey(text)
        -- A bubble does not tell /say from /yell, so while ads in /say are to
        -- be left alone only the recorded lines count.
        bubble.ad = GetDB().includeSay and ClassifyText(text).ad
    end
    if bubble.ad then return true end
    local hidden = hiddenLines[bubble.key]
    return hidden ~= nil and GetTime() - hidden <= HIDDEN_LINE_TTL
end

local function CheckBubble(outer, bubble)
    if outer:IsForbidden() then return end
    local text = bubble.font:GetText()
    if IsPlainString(text) and text ~= "" and ShouldBlank(bubble, text) then
        BlankBubble(outer, bubble)
    elseif bubble.blanked then
        RestoreBubble(outer, bubble)
    end
end

local function RestoreAllBubbles()
    for outer, bubble in pairs(bubbles) do
        if bubble.blanked then pcall(RestoreBubble, outer, bubble) end
    end
end

bubbleFrame:SetScript("OnUpdate", function(self)
    local due = framesLeft > 0
    if due then framesLeft = framesLeft - 1 end
    while LATE_CHECKS[nextLateCheck] and GetTime() - hiddenAt >= LATE_CHECKS[nextLateCheck] do
        nextLateCheck = nextLateCheck + 1
        due = true
    end
    if due and BubbleHidingActive() then
        AdoptNewBubbles()
        for outer, bubble in pairs(bubbles) do pcall(CheckBubble, outer, bubble) end
    end
    if framesLeft == 0 and not LATE_CHECKS[nextLateCheck] then self:Hide() end
end)

-- After a setting or the zone has changed: judge the bubbles on screen again,
-- or give the blanked ones back when hiding is off. Lines hidden under the old
-- settings no longer count.
local function RefreshBubbles()
    rulesVersion = rulesVersion + 1
    hiddenLines = {}
    if BubbleHidingActive() then LookForBubbles() else RestoreAllBubbles() end
end

-------------------------------------------------------------------------------
-- Message filter
-------------------------------------------------------------------------------
-- The client runs the filter once per chat frame for every line, ten times for
-- channel chat. The first call works out what happens to the line; the others
-- get the same answer from `line`, which also keeps all windows consistent.

local line = {}

local function StartLine(event, msg, sender, lineID, now)
    CleanUpHistory(now)
    line.event, line.msg, line.sender, line.id, line.time = event, msg, sender, lineID, now
    line.tab, line.tabID = GetAdWindow()
    -- While the tab does not listen, nothing may be taken out of the others.
    line.isAd = line.tab ~= nil and not chatLocked
        and (GetDB().includeSay or event ~= "CHAT_MSG_SAY") and ClassifyText(msg).ad
    line.tabDone, line.chatDone = false, false
    if line.isAd then HideBubbleOf(event, msg) end
end

local function Count(what)
    sessionStats[what] = sessionStats[what] + 1
    RefreshStats()
end

-- Both Decide functions return whether to hide the line, and otherwise the
-- text to show instead (nil keeps the original).
local function DecideAd(msg, sender, now)
    local db = GetDB()
    local text, key = msg, nil
    if db.simplify then
        text, key = Core.CleanMessage(msg)
    elseif db.dedupe then
        key = Core.MakeKey(msg)
    end
    if db.dedupe and key ~= ""
        and IsRepeat(adHistory, sender, key, now, db.dedupeMinutes * 60, true) then
        Count("deduped")
        return true
    end
    Count("moved")
    if text == msg or text == "" then return false end
    Count("simplified")
    return false, text
end

local function DecideChat(event, msg, sender, now)
    local db = GetDB()
    local text, key = msg, nil
    if db.normalClean then
        text, key = Core.CleanChatMessage(msg)
    else
        key = Core.MakeKey(msg)
    end
    if db.normalDedupe and #key >= NORMAL_MIN_KEY_BYTES
        and IsRepeat(chatHistory, sender, key, now, NORMAL_TTL) then
        Count("normalDeduped")
        HideBubbleOf(event, msg)
        return true
    end
    if text == msg or text == "" then return false end
    Count("simplified")
    return false, text
end

-- Would this frame display a line from that channel? At login the tab exists
-- shortly before its channels are synced, and a line that no window shows must
-- not count as already seen.
local function ShowsChannel(frame, channel, zoneID)
    if not IsPlainString(channel) or channel == "" then
        return true -- unknown argument layout: let the client route it
    end
    if FrameHasChannel(frame, channel) then return true end
    local zones = frame.zoneChannelList
    if type(zones) == "table" and type(zoneID) == "number" and zoneID > 0 then
        for _, zone in pairs(zones) do
            if zone == zoneID then return true end
        end
    end
    return false
end

local function IsTab(frame, tab, tabID)
    return tab ~= nil and (frame == tab or (frame.GetID ~= nil and frame:GetID() == tabID))
end

-- The arguments after msg are those of the chat event: sender, language,
-- channel label, second name, flags, zone channel ID, channel index, channel
-- name, language ID, line ID.
local function FilterMessage(frame, event, msg, sender, _, _, _, _, zoneID, _, channel, _, lineID)
    -- Emotes and community chat are never ads, and a line whose sender is kept
    -- from add-ons cannot be handled. The ad tab does not show them; the other
    -- windows do, untouched.
    if event == "CHAT_MSG_EMOTE" or event == "CHAT_MSG_TEXT_EMOTE"
        or event == "CHAT_MSG_COMMUNITIES_CHANNEL" or not IsPlainString(sender) then
        return IsTab(frame, GetAdWindow())
    end

    local now = GetTime()
    if line.msg ~= msg or line.sender ~= sender or line.event ~= event
        or line.id ~= lineID or line.time ~= now then
        StartLine(event, msg, sender, lineID, now)
    end

    if IsTab(frame, line.tab, line.tabID) then
        -- Only ads belong in the dedicated tab.
        if not line.isAd then return true end
        if not line.tabDone then
            if event == "CHAT_MSG_CHANNEL" and not ShowsChannel(frame, channel, zoneID) then
                return false
            end
            line.tabDone = true
            line.tabHide, line.tabText = DecideAd(msg, sender, now)
        end
        return line.tabHide, line.tabText
    end

    -- Every other chat window (综合, Party, any user-created tabs, ...) loses
    -- the ads. The ordinary chat that stays is tidied: repeated text inside a
    -- line is collapsed, and the same sender's repeated shout dropped for 60s.
    if line.isAd then return true end
    if not line.chatDone then
        local db = GetDB()
        if not (db.normalClean or db.normalDedupe) then return false end
        if event == "CHAT_MSG_CHANNEL" and not ShowsChannel(frame, channel, zoneID) then
            return false
        end
        line.chatDone = true
        line.chatHide, line.chatText = DecideChat(event, msg, sender, now)
    end
    return line.chatHide, line.chatText
end

-- Filter callbacks can run in restricted content where messages are secret
-- values. Never touch those, and never let an unexpected error break chat.
local function SafeFilter(frame, event, msg, ...)
    if not IsPlainString(msg) or msg == "" then return false end
    local ok, hide, text = pcall(FilterMessage, frame, event, msg, ...)
    if not ok then
        lastFilterError = tostring(hide)
        return false
    end
    if text and not hide then return false, text, ... end
    return hide
end

local function SetFilters(on)
    local add, remove
    if _G.ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter then
        add = ChatFrameUtil.AddMessageEventFilter
        remove = ChatFrameUtil.RemoveMessageEventFilter
    else
        add = _G.ChatFrame_AddMessageEventFilter
        remove = _G.ChatFrame_RemoveMessageEventFilter
    end
    if type(add) ~= "function" or type(remove) ~= "function" then
        lastFilterError = "missing ChatFrameUtil.AddMessageEventFilter"
        return false
    end
    if on == filtersRegistered then return true end
    for i = 1, #FILTER_EVENTS do
        local ev = FILTER_EVENTS[i]
        local ok, err
        if on then
            ok, err = pcall(add, ev, SafeFilter)
        else
            ok, err = pcall(remove, ev, SafeFilter)
        end
        if not ok then
            lastFilterError = tostring(err)
            return false
        end
    end
    filtersRegistered = on
    if on then lastFilterError = nil end
    return true
end

-------------------------------------------------------------------------------
-- State transitions
-------------------------------------------------------------------------------

local function ApplyState(allowCreate)
    local db = GetDB()
    adCacheDirty = true

    if db.enabled then
        local frame, id = EnsureAdWindow(allowCreate)
        if frame then
            adFrame, adFrameID = frame, id
            ConfigureAdWindow(frame, id)
        end
        if not SetFilters(true) then
            -- Without filters the ad tab would show every channel line, so
            -- keep it stripped and leave chat untouched instead.
            local frame, id = FindAdWindow()
            if frame then StripAdWindow(frame, id) end
            db.enabled = false
            Print("聊天过滤器不可用，已暂停搬移广告（原聊天保持不变）。")
            return false
        end
        SyncAdWindowChannels()
        RefreshBubbles()
        return true
    else
        SetFilters(false)
        RefreshBubbles()
        local frame, id = adFrame, adFrameID
        if not (frame and id and IsWindowActive(id)) then
            frame, id = FindAdWindow()
        end
        if frame then StripAdWindow(frame, id) end
        UpdateListening()
        return true
    end
end

local function SetEnabled(on, silent)
    local db = GetDB()
    on = on and true or false
    local was = db.enabled
    db.enabled = on
    if on then
        local ok = ApplyState(true)
        if ok and not silent then
            if was ~= on then
                Print("已启用：附魔 / 大水 / 开锁 / 求BUFF 的喊话会搬进「" .. GetTabName() .. "」标签。")
            else
                Print("过滤已经是启用状态。")
            end
        end
        return ok
    end
    ApplyState(false)
    if not silent then
        Print("已停用：原聊天恢复正常；「" .. GetTabName() .. "」标签已清空并暂停收消息。")
    end
    return true
end

-- Both return what to tell the player; RebuildAdWindow returns first whether
-- the tab is there now.
local function ClearHistory()
    ClearDedupe()
    ClearNormalDedupe()
    return "已清空去重记录，相同的喊话会重新显示一次。"
end

local function RebuildAdWindow()
    local db = GetDB()
    adFrame, adFrameID, adCacheDirty = nil, nil, true
    if not db.enabled then
        return false, "过滤当前处于停用状态，请先启用再重建标签页。"
    end
    local frame, id = EnsureAdWindow(true, true)
    if not frame then
        return false, "聊天窗口已满，请先关掉一个不用的标签再试。"
    end
    adFrame, adFrameID = frame, id
    ConfigureAdWindow(frame, id)
    SetFilters(true)
    SyncAdWindowChannels()
    return true, "标签页「" .. GetTabName() .. "」已就绪。"
end

local function PrintStatus()
    local db = GetDB()
    local frame, id = FindAdWindow()
    Print("状态：" .. (db.enabled and "已启用" or "已停用")
        .. " | 过滤器：" .. (filtersRegistered and "已挂载" or "未挂载")
        .. " | 标签页：" .. (frame and ("已就绪 #" .. tostring(id) .. "「" .. GetTabName() .. "」")
            or ("未找到「" .. GetTabName() .. "」")))
    if db.enabled and chatLocked then
        Print("已暂停搬移：副本和战场里，游戏不让插件读取聊天。广告会留在原来的聊天栏，离开后自动恢复。")
    end
    Print("标签名称：" .. GetTabName() .. "（可在 /allshut 面板自定义，或输入 /allshut rename 新名字）")
    Print("识别：附魔=" .. (db.enchant and "开" or "关")
        .. " 大水/开门=" .. (db.water and "开" or "关")
        .. " 开锁=" .. (db.lock and "开" or "关")
        .. " 求BUFF=" .. (db.buffRequest and "开" or "关")
        .. " /说=" .. (db.includeSay and "开" or "关")
        .. " 气泡=" .. (db.hideBubbles and ("开" .. (db.cityOnlyBubbles and "(仅主城)" or "(全野外)")) or "关")
        .. " | 当前区域=" .. (IsInMainCity() and "主城" or "非主城")
        .. " | 广告去重=" .. (db.dedupe and (db.dedupeMinutes .. "分钟") or "关")
        .. " | 广告精简=" .. (db.simplify and "开" or "关")
        .. " | 普通精简=" .. (db.normalClean and "开" or "关")
        .. " | 普通去重=" .. (db.normalDedupe and "开(60秒)" or "关")
        .. " | 自定义词=" .. (#extraList > 0 and table.concat(extraList, "/") or "无"))
    Print("本次运行：已归入 " .. sessionStats.moved .. " 条，广告去重 "
        .. sessionStats.deduped .. " 条，普通去重 " .. sessionStats.normalDeduped
        .. " 条，精简 " .. sessionStats.simplified .. " 条。")
    if frame and id then
        local groups = GetWindowGroups(id)
        local gnames = {}
        for g in pairs(groups) do gnames[#gnames + 1] = g end
        table.sort(gnames)
        local channels = GetWindowChannels(id)
        local cnames = {}
        for i = 1, #channels do cnames[#cnames + 1] = channels[i] end
        Print("窗口消息组：" .. (#gnames > 0 and table.concat(gnames, ",") or "无")
            .. " | 频道：" .. (#cnames > 0 and table.concat(cnames, ",") or "无"))
    end
    if lastFilterError then
        Print("|cffff6b6b上次过滤错误：|r" .. lastFilterError)
    end
end

-------------------------------------------------------------------------------
-- Options panel
-------------------------------------------------------------------------------
-- Built when it is first opened. The main switch, the current state and the
-- counters stay on top; the settings are on four pages picked on the left.

local ROW_HEIGHT, ROW_WIDTH = 44, 475
local GOLD, GREY, DIM = { 1, 0.82, 0 }, { 0.78, 0.78, 0.78 }, { 0.5, 0.5, 0.5 }
local GREEN, RED = { 0.56, 0.88, 0.56 }, { 1, 0.42, 0.42 }
local STATUS_ICONS = {
    on = "common-icon-checkmark", off = "common-icon-yellowx", problem = "services-icon-warning",
}

local TAB_NAME_NOTE = "最多 8 个汉字，按回车或点别处保存"
local CLEAR_NOTE = "清空后，隐藏过的重复内容会重新显示一次"
local REBUILD_NOTE = "标签被关掉或不见时，点这里重新创建"

local function Paint(fs, color, text)
    fs:SetTextColor(color[1], color[2], color[3])
    if text then fs:SetText(text) end
end

local function SetStatus(status, icon, text)
    status.icon:SetAtlas(STATUS_ICONS[icon])
    status.icon:SetDesaturated(icon == "off")
    status:SetText(text)
end

local function EnableToggle(toggle, enabled)
    toggle:SetEnabled(enabled)
    toggle.hover:SetShown(enabled)
    Paint(toggle.title, enabled and GOLD or DIM)
    Paint(toggle.note, enabled and GREY or DIM)
end

function RefreshStats()
    local f = optionsFrame
    if not (f and f:IsShown()) then return end
    f.moved:SetText(sessionStats.moved)
    f.deduped:SetText(sessionStats.deduped + sessionStats.normalDeduped)
    f.simplified:SetText(sessionStats.simplified)
end

-- Everything that reports a state or depends on another setting. The edit
-- boxes are left alone, so this is safe while the player is typing.
local function RefreshStatus()
    local f = optionsFrame
    if not (f and f:IsShown()) then return end
    local db, tab = GetDB(), "「" .. GetTabName() .. "」"

    if not db.enabled then
        SetStatus(f.status, "off", "已停用，聊天恢复原样，设置会保留")
        SetStatus(f.tabStatus, "off", "过滤已停用，" .. tab .. "不再收消息，启用后才能重建")
    elseif not FindAdWindow() then
        SetStatus(f.status, "problem", "标签不见了，请到「独立标签」页重建")
        SetStatus(f.tabStatus, "problem", "找不到" .. tab .. "，广告暂时留在原来的聊天栏")
    elseif chatLocked then
        SetStatus(f.status, "off", "已暂停，游戏不让插件读取这里的聊天")
        SetStatus(f.tabStatus, "off", "副本和战场里暂停收消息，离开后自动恢复")
    else
        SetStatus(f.status, "on", "运行中，广告会移到" .. tab .. "标签")
        SetStatus(f.tabStatus, "on", tab .. "已就绪，点聊天栏上的这个标签就能看到广告")
    end

    local zone = GetZoneText()
    if not IsPlainString(zone) or zone == "" then zone = "当前区域" end
    if not (db.enabled and db.hideBubbles) then
        SetStatus(f.bubbleStatus, "off", "没有开启，气泡保持原样")
    elseif not db.cityOnlyBubbles then
        SetStatus(f.bubbleStatus, "on", "所有区域都会隐藏广告气泡")
    elseif IsInMainCity() then
        SetStatus(f.bubbleStatus, "on", zone .. "是主城，正在隐藏广告气泡")
    else
        SetStatus(f.bubbleStatus, "off", zone .. "不是主城，气泡保持原样")
    end

    f.keywordNote:SetText(#extraList > 0
        and "正在识别 " .. #extraList .. " 个词：" .. table.concat(extraList, "、")
        or "例如：裁缝, 炼金")

    EnableToggle(f.checks.cityOnlyBubbles, db.hideBubbles)
    f.dedupeSlider:SetEnabled(db.dedupe)
    Paint(f.dedupeLabel, db.dedupe and GREY or DIM)
    f.rebuildButton:SetEnabled(db.enabled)
    RefreshStats()
end

local function RefreshOptions()
    local f = optionsFrame
    if not (f and f:IsShown()) then return end
    local db = GetDB()
    for key, toggle in pairs(f.checks) do toggle:SetChecked(db[key]) end
    f.dedupeSlider:SetValue(db.dedupeMinutes)
    f.keywordBox:SetText(db.extraKeywords)
    f.tabNameBox:SetText(GetTabName())
    Paint(f.tabNameNote, GREY, TAB_NAME_NOTE)
    Paint(f.clearNote, GREY, CLEAR_NOTE)
    Paint(f.rebuildNote, GREY, REBUILD_NOTE)
    RefreshStatus()
end

-- An edit box keeps the keyboard until told otherwise; letting go saves it.
local function ReleaseKeyboard()
    optionsFrame.keywordBox:ClearFocus()
    optionsFrame.tabNameBox:ClearFocus()
end

local function SaveKeywords(box)
    local db = GetDB()
    local text = strtrim(box:GetText())
    box:SetText(text)
    if text == db.extraKeywords then return end
    db.extraKeywords = text
    extraList = Core.ParseKeywords(text)
    RefreshBubbles()
    RefreshStatus()
end

-- A name that cannot be used stays in the box, with the reason below it.
local function SaveTabName(box)
    local ok, message = ApplyTabName(box:GetText())
    if ok then box:SetText(GetTabName()) end
    Paint(optionsFrame.tabNameNote, not ok and RED or message and GREEN or GREY,
        message or TAB_NAME_NOTE)
    RefreshStatus()
end

local function OnToggleClick(self)
    local db, on = GetDB(), self:GetChecked() and true or false
    PlaySound(on and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF)
    ReleaseKeyboard()
    if self.key == "enabled" then
        SetEnabled(on, true)
        self:SetChecked(db.enabled)   -- stays off when the client has no chat filters
    else
        db[self.key] = on
        if self.key == "dedupe" and not on then ClearDedupe() end
        if self.key == "normalDedupe" and not on then ClearNormalDedupe() end
        RefreshBubbles()
    end
    RefreshStatus()
end

local function ShowPage(f, key)
    for name, page in pairs(f.pages) do
        local current, button = name == key, f.nav[name]
        page:SetShown(current)
        button.band:SetShown(current)
        button:SetNormalFontObject(current and GameFontHighlight or GameFontNormal)
    end
end

local function AddText(parent, font, x, y, width, text)
    local fs = parent:CreateFontString(nil, "ARTWORK", font)
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    fs:SetWidth(width)
    fs:SetJustifyH("LEFT")
    fs:SetText(text or "")
    return fs
end

local function AddNote(parent, x, y, width, text)
    local fs = AddText(parent, "Game13FontShadow", x, y, width, text)
    fs:SetSpacing(4)
    Paint(fs, GREY)
    return fs
end

local function AddStatus(parent, x, y, width)
    local status = AddNote(parent, x + 20, y, width - 20)
    status:SetWordWrap(false)
    status.icon = parent:CreateTexture(nil, "ARTWORK")
    status.icon:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y + 2)
    status.icon:SetSize(16, 16)
    return status
end

-- A setting: check box, name and a line about what it does. The whole row can
-- be clicked. Returns where the next row starts.
local function AddToggle(f, parent, x, y, width, key, title, note)
    local toggle = CreateFrame("CheckButton", nil, parent, "MinimalCheckboxTemplate")
    toggle:SetPoint("TOPLEFT", parent, "TOPLEFT", x + 4, y - 7)
    toggle:SetHitRectInsets(-4, 34 - width, -7, -8)
    toggle:SetScript("OnClick", OnToggleClick)
    toggle.hover = toggle:CreateTexture(nil, "HIGHLIGHT")
    toggle.hover:SetPoint("TOPLEFT", toggle, "TOPLEFT", -4, 7)
    toggle.hover:SetSize(width, ROW_HEIGHT)
    toggle.hover:SetColorTexture(1, 1, 1, 0.08)
    toggle.title = AddText(toggle, "GameFontNormal", 38, 1, width - 50, title)
    toggle.note = AddNote(toggle, 38, -18, width - 50, note)
    toggle.key = key
    f.checks[key] = toggle
    return y - ROW_HEIGHT
end

local function AddEditBox(parent, x, y, width, load, save)
    local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    box:SetPoint("TOPLEFT", parent, "TOPLEFT", x + 5, y)   -- its border starts 5px further left
    box:SetSize(width - 5, 26)
    box.Left:SetSize(10, 26)
    box.Right:SetSize(10, 26)
    box.Middle:SetHeight(26)
    box:SetTextInsets(6, 6, 0, 0)
    box:SetAutoFocus(false)
    box:SetScript("OnEnterPressed", box.ClearFocus)
    box:SetScript("OnEscapePressed", function(self)
        self:SetText(load())
        self:ClearFocus()
    end)
    box:HookScript("OnEditFocusLost", save)
    return box
end

local function AddButton(parent, x, y, text, onClick)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    button:SetSize(116, 26)
    button:SetText(text)
    button:SetScript("OnClick", function()
        ReleaseKeyboard()
        onClick()
    end)
    local note = AddNote(parent, 0, 0, 335)
    note:ClearAllPoints()
    note:SetPoint("LEFT", button, "RIGHT", 10, 0)
    return button, note
end

local function AddCounter(f, x, label)
    local number = f:CreateFontString(nil, "ARTWORK", "GameFontHighlightLarge")
    number:SetPoint("TOP", f, "TOPRIGHT", x, -33)
    local caption = f:CreateFontString(nil, "ARTWORK", "Game13FontShadow")
    caption:SetPoint("TOP", f, "TOPRIGHT", x, -54)
    Paint(caption, GREY, label)
    return number
end

-- Returns the page and where its first row starts.
local function AddPage(f, key, title, note)
    local button = CreateFrame("Button", nil, f.navigation)
    button:SetPoint("TOP", f.navigation, "TOP", 0, -8 - 36 * f.pageCount)
    button:SetSize(136, 32)
    button.band = button:CreateTexture(nil, "BACKGROUND")
    button.band:SetAllPoints()
    button.band:SetAtlas("Options_List_Active")
    local hover = button:CreateTexture(nil, "HIGHLIGHT")
    hover:SetAllPoints()
    hover:SetAtlas("Options_List_Hover")
    button:SetNormalFontObject(GameFontNormal)
    button:SetHighlightFontObject(GameFontHighlight)
    button:SetText(title)
    button:SetScript("OnClick", function()
        PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
        ReleaseKeyboard()
        ShowPage(f, key)
    end)

    local page = CreateFrame("Frame", nil, f.content)
    page:SetAllPoints()
    AddText(page, "GameFontHighlightHuge", 12, -12, ROW_WIDTH - 8, title)
    AddNote(page, 12, -38, ROW_WIDTH - 8, note)
    local divider = page:CreateTexture(nil, "ARTWORK")
    divider:SetPoint("TOPLEFT", page, "TOPLEFT", 8, -60)
    divider:SetSize(ROW_WIDTH, 1)
    divider:SetAtlas("Options_HorizontalDivider")

    f.nav[key], f.pages[key], f.pageCount = button, page, f.pageCount + 1
    return page, -68
end

local function CreateOptionsPanel()
    local f = CreateFrame("Frame", "AllShutOptionsFrame", UIParent, "DefaultPanelTemplate")
    f:Hide()
    f:SetSize(664, 500)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 30)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    f:SetScript("OnMouseDown", ReleaseKeyboard)
    f:SetScript("OnShow", RefreshOptions)
    f:SetScript("OnHide", ReleaseKeyboard)
    f:SetTitle("AllShut 聊天过滤器")
    table.insert(UISpecialFrames, "AllShutOptionsFrame")   -- Escape closes it

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButtonDefaultAnchors")
    close:SetScript("OnClick", function() f:Hide() end)

    f.navigation = CreateFrame("Frame", nil, f, "InsetFrameTemplate")
    f.navigation:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -84)
    f.navigation:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
    f.navigation:SetWidth(148)
    f.content = CreateFrame("Frame", nil, f, "InsetFrameTemplate")
    f.content:SetPoint("TOPLEFT", f.navigation, "TOPRIGHT", 4, 0)
    f.content:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -9, 10)
    f.checks, f.nav, f.pages, f.pageCount = {}, {}, {}, 0

    local version = AddNote(f.navigation, 0, 0, 120, "版本 " .. C_AddOns.GetAddOnMetadata(addonName, "Version"))
    version:ClearAllPoints()
    version:SetPoint("BOTTOM", f.navigation, "BOTTOM", 0, 10)
    version:SetJustifyH("CENTER")
    Paint(version, DIM)

    AddToggle(f, f, 12, -30, 380, "enabled", "启用过滤")
    f.status = AddStatus(f, 54, -55, 330)
    AddNote(f, 418, -45, 60, "本次运行")
    f.moved = AddCounter(f, -160, "搬走")
    f.deduped = AddCounter(f, -100, "去重")
    f.simplified = AddCounter(f, -40, "精简")

    local page, y = AddPage(f, "detect", "识别范围", "勾选的喊话会移到独立标签，不再出现在其他聊天栏")
    y = AddToggle(f, page, 8, y, ROW_WIDTH, "enchant", "附魔", "附魔师揽活，包括 FM、十字军、法伤治疗等说法")
    y = AddToggle(f, page, 8, y, ROW_WIDTH, "water", "大水和开门", "法师卖水、面包，开传送门，拉人")
    y = AddToggle(f, page, 8, y, ROW_WIDTH, "lock", "开锁", "盗贼代开锁、代开箱子")
    y = AddToggle(f, page, 8, y, ROW_WIDTH, "buffRequest", "求 BUFF", "求耐力、王者、力量祝福等加成")
    y = AddToggle(f, page, 8, y, ROW_WIDTH, "includeSay", "包括「说」频道", "附近玩家用「说」发的广告也移走")
    AddText(page, "GameFontNormal", 12, y - 12, 120, "自定义关键词")
    AddNote(page, 120, y - 13, 360, "用逗号分隔，出现任意一个词就会移走")
    f.keywordBox = AddEditBox(page, 12, y - 34, ROW_WIDTH - 8,
        function() return GetDB().extraKeywords end, SaveKeywords)
    f.keywordBox:SetMaxLetters(200)
    f.keywordNote = AddNote(page, 12, y - 66, ROW_WIDTH - 8)
    f.keywordNote:SetWordWrap(false)

    page, y = AddPage(f, "clean", "去重与精简", "重复的喊话只显示一次，反复的文字合并成一句")
    AddText(page, "GameFontHighlight", 12, y - 4, ROW_WIDTH, "独立标签里的广告")
    y = AddToggle(f, page, 8, y - 24, ROW_WIDTH, "dedupe", "隐藏重复广告", "同一个人重复发的广告，只显示第一条")
    f.dedupeLabel = AddNote(page, 50, y - 7, 100, "多久内算重复")
    local right = MinimalSliderWithSteppersMixin.Label.Right
    f.dedupeSlider = CreateFrame("Frame", nil, page, "MinimalSliderWithSteppersTemplate")
    f.dedupeSlider:SetPoint("TOPLEFT", page, "TOPLEFT", 144, y)
    f.dedupeSlider:SetSize(230, 28)
    f.dedupeSlider:Init(GetDB().dedupeMinutes, 1, 60, 59, {
        [right] = CreateMinimalSliderFormatter(right, function(value)
            return ClampNumber(value, 1, 60) .. " 分钟"
        end),
    })
    f.dedupeSlider:RegisterCallback(MinimalSliderWithSteppersMixin.Event.OnValueChanged, function(_, value)
        GetDB().dedupeMinutes = ClampNumber(value, 1, 60)
    end, f)
    y = AddToggle(f, page, 8, y - 32, ROW_WIDTH, "simplify", "精简广告文字", "一条广告里反复出现的话，合并成一句")
    AddText(page, "GameFontHighlight", 12, y - 12, ROW_WIDTH, "普通聊天")
    y = AddToggle(f, page, 8, y - 32, ROW_WIDTH, "normalDedupe", "隐藏重复喊话",
        "同一个人 60 秒内说同样的话，只显示第一条；短句不受影响")
    y = AddToggle(f, page, 8, y, ROW_WIDTH, "normalClean", "精简重复文字", "一条消息里反复出现的话，合并成一句")
    f.clearButton, f.clearNote = AddButton(page, 12, y - 12, "清空去重记录", function()
        Paint(f.clearNote, GREEN, ClearHistory())
    end)

    page, y = AddPage(f, "bubbles", "喊话气泡", "角色头顶弹出的对话气泡，这里只处理被移走或去重的喊话")
    y = AddToggle(f, page, 8, y, ROW_WIDTH, "hideBubbles", "隐藏广告气泡", "被移走或去重的喊话，不再在头顶弹出气泡")
    y = AddToggle(f, page, 8, y, ROW_WIDTH, "cityOnlyBubbles", "只在主城隐藏", "野外不处理，更省性能")
    AddText(page, "GameFontHighlight", 12, y - 12, ROW_WIDTH, "当前状态")
    f.bubbleStatus = AddStatus(page, 12, y - 36, ROW_WIDTH - 8)
    AddNote(page, 12, y - 68, ROW_WIDTH - 8,
        "主城指暴风城、铁炉堡、达纳苏斯、奥格瑞玛、幽暗城、雷霆崖。\n副本里的气泡受游戏保护，插件无法隐藏。")

    page, y = AddPage(f, "tab", "独立标签", "广告都收在聊天栏的这个标签里")
    AddText(page, "GameFontNormal", 12, y - 8, ROW_WIDTH, "标签名称")
    f.tabNameBox = AddEditBox(page, 12, y - 30, 220, GetTabName, SaveTabName)
    f.tabNameBox:SetMaxBytes(MAX_TAB_NAME_BYTES + 1)
    f.tabNameNote = AddNote(page, 12, y - 62, ROW_WIDTH - 8)
    AddText(page, "GameFontHighlight", 12, y - 96, ROW_WIDTH, "标签状态")
    f.tabStatus = AddStatus(page, 12, y - 119, ROW_WIDTH - 8)
    f.rebuildButton, f.rebuildNote = AddButton(page, 12, y - 144, "重建标签", function()
        local ok, message = RebuildAdWindow()
        Paint(f.rebuildNote, ok and GREEN or RED, message)
        RefreshStatus()
    end)

    ShowPage(f, "detect")
    return f
end

local function ShowOptions()
    if not optionsFrame then
        local ok, result = pcall(CreateOptionsPanel)
        if not ok then
            Print("打开设置面板失败：" .. tostring(result))
            return
        end
        optionsFrame = result
    end
    optionsFrame:Show()
end

-------------------------------------------------------------------------------
-- Slash commands
-------------------------------------------------------------------------------

local function PrintBubbleStatus()
    local state = "未生效"
    if BubbleHidingActive() then
        AdoptNewBubbles()
        state = "生效中"
    elseif GetDB().cityOnlyBubbles and not IsInMainCity() then
        state = "未生效（当前不在主城）"
    end
    Print("气泡拦截：" .. state .. "。只在有喊话被隐藏或气泡弹出时检查，平时不扫描。")
    local known, blanked = 0, 0
    for outer, bubble in pairs(bubbles) do
        known = known + 1
        if bubble.blanked then blanked = blanked + 1 end
        if not outer:IsForbidden() and (bubble.blanked or outer:IsShown()) then
            local text = bubble.font:GetText()
            Print((bubble.blanked and "  已隐藏：" or "  显示中：") .. (IsPlainString(text) and text or "（无法读取）"))
        end
    end
    Print("已认识 " .. known .. " 个气泡框，其中 " .. blanked .. " 个处于隐藏状态。")
end

local function HandleSlash(input)
    local text = strtrim(input or "")
    local cmd, rest = text:match("^(%S*)%s*(.-)$")
    cmd = (cmd or ""):lower()
    rest = strtrim(rest or "")

    if cmd == "" or cmd == "opt" or cmd == "options" then
        ShowOptions()
    elseif cmd == "on" then
        SetEnabled(true)
    elseif cmd == "off" then
        SetEnabled(false)
    elseif cmd == "status" then
        PrintStatus()
    elseif cmd == "bubbles" or cmd == "bubble" then
        PrintBubbleStatus()
    elseif cmd == "clear" then
        Print(ClearHistory())
    elseif cmd == "rebuild" then
        local _, message = RebuildAdWindow()
        Print(message)
    elseif cmd == "rename" then
        if rest == "" then
            Print("用法：/allshut rename 新的标签名（当前：「" .. GetTabName() .. "」）")
        else
            local ok, message = ApplyTabName(rest)
            if message then Print(ok and message or "标签名未修改：" .. message) end
        end
    elseif cmd == "check" then
        if rest == "" then
            Print("用法：/allshut check 一段聊天内容")
            return
        end
        local info = ClassifyText(rest)
        local cats = {}
        if info.custom then cats[#cats + 1] = "自定义" end
        if info.enchant then cats[#cats + 1] = "附魔" end
        if info.water then cats[#cats + 1] = "大水" end
        if info.lock then cats[#cats + 1] = "开锁" end
        if info.buff then cats[#cats + 1] = "求BUFF" end
        Print("判定：" .. (info.ad and ("是广告 [" .. table.concat(cats, "+") .. "]")
            or info.recruit and "不是广告，是组队或招人消息" or "不是广告")
            .. "（附魔分 " .. info.escore .. "，大水 " .. info.wscore .. "）")
        if info.ad then Print("精简后：" .. Core.Normalize(rest)) end
    else
        Print("未知命令。用法：/allshut [on|off|status|clear|rebuild|rename 新名|check 文本|bubbles]")
    end
    RefreshOptions()   -- in case the panel is open
end

-- /allshut is the new primary command; /adtidy and /fmds stay as legacy
-- aliases so existing muscle memory keeps working after the rename.
SLASH_ALLSHUT1 = "/allshut"
SLASH_ALLSHUT2 = "/adtidy"
SLASH_ALLSHUT3 = "/fmds"
SlashCmdList["ALLSHUT"] = HandleSlash

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
eventFrame:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE")
eventFrame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
eventFrame:RegisterEvent("UPDATE_CHAT_WINDOWS")
eventFrame:RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED")

local function ScheduleSync(delay)
    if C_Timer and C_Timer.After then
        C_Timer.After(delay or 0, function()
            if filtersRegistered and GetDB().enabled then
                SyncAdWindowChannels()
            end
        end)
    end
end

local channelSyncPending = false
local function QueueChannelSync()
    if channelSyncPending then return end
    if not (C_Timer and C_Timer.After) then
        if filtersRegistered then SyncAdWindowChannels() end
        return
    end
    channelSyncPending = true
    C_Timer.After(0.25, function()
        channelSyncPending = false
        if filtersRegistered and GetDB().enabled then
            SyncAdWindowChannels()
        end
    end)
end

-- UPDATE_CHAT_WINDOWS makes every chat frame rebuild its live message groups
-- and channel list from saved window settings. Re-assert our tab's groups and
-- channels just after that pass (covers settings arriving late after login).
local function RebindAdWindow()
    local db = GetDB()
    if not db.enabled then return end
    local frame, id = FindAdWindow()
    if frame then
        adFrame, adFrameID, adCacheDirty = frame, id, false
        ConfigureAdWindow(frame, id)
    end
end

local windowRebindPending = false
local function QueueWindowRebind()
    if windowRebindPending then return end
    if not (C_Timer and C_Timer.After) then
        RebindAdWindow()
        return
    end
    windowRebindPending = true
    C_Timer.After(0.2, function()
        windowRebindPending = false
        if filtersRegistered then RebindAdWindow() end
        RefreshStatus()
    end)
end

local function SetChatLocked(locked)
    chatLocked = locked
    UpdateListening()
    RefreshStatus()
end

eventFrame:SetScript("OnEvent", function(self, event, arg1, arg2)
    if event == "ADDON_LOADED" then
        if arg1 ~= addonName then return end
        InitDB()
    elseif event == "PLAYER_LOGIN" then
        if not dbReady then InitDB() end
        ApplyState(true)
        ScheduleSync(0)
        ScheduleSync(0.5)
        ScheduleSync(2.5)
    elseif event == "PLAYER_ENTERING_WORLD" then
        if dbReady then
            SetChatLocked(C_ChatInfo.InChatMessagingLockdown())
            ScheduleSync(1.0)
            ScheduleSync(3.0)
            if filtersRegistered then
                QueueWindowRebind()
                RefreshBubbles()
            end
        end
    elseif event == "CHAT_MSG_CHANNEL_NOTICE" then
        if filtersRegistered then QueueChannelSync() end
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        if filtersRegistered then
            ScheduleSync(1.0)
            RefreshBubbles()
        end
        RefreshStatus()
    elseif event == "UPDATE_CHAT_WINDOWS" then
        adCacheDirty = true
        UpdateListening()   -- every chat frame has just registered its /say and /yell again
        if filtersRegistered then QueueWindowRebind() end
    elseif event == "ADDON_RESTRICTION_STATE_CHANGED" then
        -- Sent before a restriction starts and after it has ended.
        if arg1 == Enum.AddOnRestrictionType.Chat then
            SetChatLocked(arg2 ~= Enum.AddOnRestrictionState.Inactive)
        end
    end
end)
