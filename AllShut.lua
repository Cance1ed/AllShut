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
    -- Only intercept say/yell bubbles while in a main city (where ad bubbles
    -- spam happens and the cost matters); outside cities the bubble scanner
    -- stays idle. Can be switched off to suppress bubbles everywhere.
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
    -- Some client builds bundle /emote and text emotes into the SAY message
    -- group. Keep them out of the ad tab while leaving normal tabs untouched.
    "CHAT_MSG_EMOTE",
    "CHAT_MSG_TEXT_EMOTE",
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
local filtersRegistered = false
local optionsFrame = nil
local refreshingOptions = false
local lastFilterError = nil

local sessionStats = { moved = 0, deduped = 0, normalDeduped = 0, simplified = 0 }
local seen = {}        -- ad tab: [senderKey] = { { key = canonicalKey, t = time() }, ... }
local seenCount = 0
local normalSeen = {}  -- ordinary chat: same shape, short 60s window
local normalSeenCount = 0
local normalDispatch = { sig = nil, tick = -10, hide = false, replacement = nil }

-------------------------------------------------------------------------------
-- Small utilities
-------------------------------------------------------------------------------

local function TrimTabName(raw)
    if type(raw) ~= "string" or (issecretvalue and issecretvalue(raw)) then
        return ""
    end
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

local function GetWindowInfo(id)
    local getter = _G.GetChatWindowInfo or _G.FCF_GetChatWindowInfo
    if type(getter) ~= "function" then return nil end
    local ok, name, size, r, g, b, alpha, shown, locked, docked =
        pcall(getter, id)
    if not ok then return nil end
    return {
        name = name, size = size, r = r, g = g, b = b, alpha = alpha,
        shown = shown, locked = locked, docked = docked,
    }
end

local function IsWindowActive(id)
    if id == 1 then return true end
    if type(_G.FCF_IsChatWindowIndexActive) == "function" then
        local ok, active = pcall(FCF_IsChatWindowIndexActive, id)
        if ok then return active and true or false end
    end
    local info = GetWindowInfo(id)
    if not info then return false end
    if info.docked and info.docked ~= 0 then return true end
    if info.shown and info.shown ~= 0 then return true end
    return false
end

local function NormalizeWindowName(name)
    if type(name) ~= "string" then return "" end
    if issecretvalue and issecretvalue(name) then return "" end
    return strtrim(name)
end

local function FindAdWindow()
    local maxWins = GetMaxWindows()
    local target = GetTabName()
    -- Prefer an exact match for the configured name, then adopt a window left
    -- over from an earlier name (old default or the pre-1.0 "附魔·大水").
    for pass = 1, 2 do
        for id = 3, maxWins do
            if IsWindowActive(id) then
                local info = GetWindowInfo(id)
                local nm = info and NormalizeWindowName(info.name) or ""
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

-- Validate a user-entered tab name. Returns the cleaned name, or nil + an
-- explanation suitable for printing.
local function ValidateTabName(raw, ignoreID)
    local name = TrimTabName(raw)
    if name == "" then
        return nil, "标签名不能为空。"
    end
    if name:find("[%c|]") then
        return nil, "标签名不能包含控制字符或 | 符号。"
    end
    if #name > MAX_TAB_NAME_BYTES then
        return nil, "标签名太长（最多约 8 个汉字或 24 个英文字符）。"
    end
    local maxWins = GetMaxWindows()
    for id = 1, maxWins do
        if id ~= ignoreID and IsWindowActive(id) then
            local info = GetWindowInfo(id)
            local nm = info and NormalizeWindowName(info.name) or ""
            if nm ~= "" and nm == name then
                return nil, "已经有名为「" .. name .. "」的聊天标签了，请换一个。"
            end
        end
    end
    return name
end

-- Store a (validated) tab name and rename the existing ad tab in place so its
-- message groups, channels and history stay intact. The optional edit box is
-- reset to the accepted / previous value.
local function ApplyTabName(raw, editBox)
    local db = GetDB()
    local frame, id = adFrame, adFrameID
    if not (frame and id and IsWindowActive(id)) then
        frame, id = FindAdWindow()
    end
    local valid, err = ValidateTabName(raw, id)
    if not valid then
        if editBox then editBox:SetText(db.tabName) end
        Print("标签名未修改：" .. tostring(err))
        return false
    end
    local old = db.tabName
    db.tabName = valid
    if frame and id then
        RenameAdWindow(frame, id, valid)
        adFrame, adFrameID = frame, id
    end
    if editBox then editBox:SetText(valid) end
    if valid ~= old then
        Print("标签页已改名为「" .. valid .. "」。")
    end
    return true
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
        local g = res[i]
        if type(g) == "string" and not (issecretvalue and issecretvalue(g)) then
            groups[g] = true
        end
    end
    return groups
end

local function GetWindowChannels(id)
    local channels = {}
    if type(_G.GetChatWindowChannels) ~= "function" then return channels end
    local res = { pcall(GetChatWindowChannels, id) }
    if not res[1] then return channels end
    for i = 2, #res, 2 do
        local name = res[i]
        if type(name) == "string" and not (issecretvalue and issecretvalue(name)) then
            channels[#channels + 1] = name
        end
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
    local lname = string.lower(name)
    local list = frame and frame.channelList
    if type(list) == "table" then
        for _, value in pairs(list) do
            if type(value) == "string"
                and not (issecretvalue and issecretvalue(value)) then
                local lv = string.lower(value)
                if lv == lname or lv:match("^%d+%.%s*(.+)$") == lname then
                    return true
                end
            end
        end
    end
    return false
end

-- Keep only SAY / YELL message groups (channel chat lines come from the
-- window's channel list, not the CHANNEL group; that group is channel notices).
local function ConfigureGroups(frame, id)
    local allowed = { SAY = true, YELL = true }
    local groups = GetWindowGroups(id)
    for g in pairs(groups) do
        if not allowed[g] then RemoveWindowGroup(frame, id, g) end
    end
    for g in pairs(allowed) do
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
        if type(name) == "string" and name ~= ""
            and not (issecretvalue and issecretvalue(name))
            and not FrameHasChannel(frame, name) then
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
    local info = GetWindowInfo(id)
    if not info then return end
    if info.docked and info.docked ~= 0 then return end

    -- A floating window was created: dock it after the last existing tab.
    local maxDock = 1
    local maxWins = GetMaxWindows()
    for i = 1, maxWins do
        if i ~= id and IsWindowActive(i) then
            local wi = GetWindowInfo(i)
            if wi and wi.docked and wi.docked > maxDock then
                maxDock = wi.docked
            end
        end
    end
    if type(_G.SetChatWindowDocked) == "function" then
        pcall(SetChatWindowDocked, id, maxDock + 1)
        if type(_G.SetChatWindowShown) == "function" then
            pcall(SetChatWindowShown, id, false)
        end
    end
end

local function ConfigureAdWindow(frame, id)
    if not frame or not id then return end
    EnsureDocked(frame, id)
    ConfigureGroups(frame, id)
    SyncAdWindowChannels()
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
                local info = GetWindowInfo(i)
                local nm = info and NormalizeWindowName(info.name) or ""
                local cf = _G["ChatFrame" .. i]
                if cf then
                    if nm == tabName then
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

-------------------------------------------------------------------------------
-- Deduplication state
-------------------------------------------------------------------------------

local PREFIX_WINDOW = 120       -- seconds; catches cross-channel truncated copies
local MAX_RECORDS_PER_SENDER = 10
local MAX_SENDERS = 400

local function ClearDedupe()
    seen = {}
    seenCount = 0
end

local function IsPrefixDuplicate(a, b)
    -- "披风" vs "披风5敏" style truncation/extension of the same copy-paste ad.
    if not a or not b or a == b then return false end
    local la, lb = #a, #b
    if la < 16 or lb < 16 then return false end
    local shorter, longer = a, b
    if la > lb then shorter, longer = b, a end
    if #longer - #shorter > 12 then return false end
    return string.sub(longer, 1, #shorter) == shorter
end

local function PruneSenderRecords(records, now, ttl)
    local keep = {}
    local maxAge = ttl
    if PREFIX_WINDOW > maxAge then maxAge = PREFIX_WINDOW end
    for i = 1, #records do
        local rec = records[i]
        if now - rec.t <= maxAge then
            keep[#keep + 1] = rec
        else
            seenCount = seenCount - 1
        end
    end
    if #keep > MAX_RECORDS_PER_SENDER then
        local drop = #keep - MAX_RECORDS_PER_SENDER
        for _ = 1, drop do
            table.remove(keep, 1)
            seenCount = seenCount - 1
        end
    end
    return keep
end

local function IsDuplicateAd(senderKey, key, now, ttl)
    if key == "" then return false end
    local records = seen[senderKey]
    if not records then return false end
    local prefixWindow = ttl < PREFIX_WINDOW and ttl or PREFIX_WINDOW
    for i = 1, #records do
        local rec = records[i]
        local age = now - rec.t
        if rec.key == key and age < ttl then return true end
        if age < prefixWindow and IsPrefixDuplicate(rec.key, key) then
            return true
        end
    end
    return false
end

local function RememberAd(senderKey, key, now, ttl)
    if key == "" then return end
    if seenCount > MAX_SENDERS * MAX_RECORDS_PER_SENDER then
        -- Hard cap against pathological memory use; next ads simply reappear.
        seen = {}
        seenCount = 0
    end
    local records = seen[senderKey]
    if not records then
        records = {}
        seen[senderKey] = records
    end
    records = PruneSenderRecords(records, now, ttl)
    seen[senderKey] = records
    records[#records + 1] = { key = key, t = now }
    seenCount = seenCount + 1
end

-------------------------------------------------------------------------------
-- Ordinary chat: short-window duplicate shouts + repeated-text clean-up
-------------------------------------------------------------------------------

local NORMAL_DEDUPE_TTL = 60          -- seconds; repeated ordinary shouts reappear after this
local NORMAL_MIN_KEY_BYTES = 15       -- ignore short chatter ("1111", "4=1", "来T", "谢谢")
local NORMAL_MAX_RECORDS = 8
local NORMAL_MAX_SENDERS = 400
local NORMAL_DISPATCH_WINDOW = 0.05   -- all chat frames of one event share one decision

local function ClearNormalDedupe()
    normalSeen = {}
    normalSeenCount = 0
    normalDispatch.sig = nil
    normalDispatch.tick = -10
end

local function ClearAllDedupe()
    ClearDedupe()
    ClearNormalDedupe()
end

local function IsDuplicateNormal(senderKey, key, now)
    if #key < NORMAL_MIN_KEY_BYTES then return false end
    local records = normalSeen[senderKey]
    if not records then return false end
    for i = 1, #records do
        local rec = records[i]
        if rec.key == key and now - rec.t < NORMAL_DEDUPE_TTL then
            return true
        end
    end
    return false
end

local function RememberNormal(senderKey, key, now)
    if #key < NORMAL_MIN_KEY_BYTES then return end
    if normalSeenCount > NORMAL_MAX_SENDERS * NORMAL_MAX_RECORDS then
        normalSeen = {}
        normalSeenCount = 0
    end
    local records = normalSeen[senderKey]
    if not records then
        records = {}
        normalSeen[senderKey] = records
    end
    local keep = {}
    for i = 1, #records do
        local rec = records[i]
        if now - rec.t < NORMAL_DEDUPE_TTL then
            keep[#keep + 1] = rec
        else
            normalSeenCount = normalSeenCount - 1
        end
    end
    if #keep >= NORMAL_MAX_RECORDS then
        table.remove(keep, 1)
        normalSeenCount = normalSeenCount - 1
    end
    keep[#keep + 1] = { key = key, t = now }
    normalSeen[senderKey] = keep
    normalSeenCount = normalSeenCount + 1
end

local function BuildNormalDecision(senderArg, msg)
    local db = GetDB()
    local sender = type(senderArg) == "string" and strtrim(senderArg):lower() or ""

    local display, simplified = msg, false
    local key
    if db.normalClean then
        local cleaned, cleanKey, didSimplify = Core.CleanChatMessage(msg)
        key = cleanKey
        if didSimplify and type(cleaned) == "string" and cleaned ~= "" then
            display = cleaned
            simplified = true
        end
    else
        key = Core.MakeKey(msg)
    end

    local now = time()
    local hide = false
    if db.normalDedupe then
        if IsDuplicateNormal(sender, key, now) then
            hide = true
            sessionStats.normalDeduped = sessionStats.normalDeduped + 1
        else
            RememberNormal(sender, key, now)
        end
    end

    if not hide then
        if simplified then sessionStats.simplified = sessionStats.simplified + 1 end
        if display ~= msg then return false, display end
    end
    return hide, nil
end

-- Filters run once per chat frame for the same incoming event. Cache the first
-- normal-frame decision for a few milliseconds so 综合 and Party show the same
-- cleaned text and suppress the same duplicates together.
local function DecideNormal(senderArg, event, msg, lineID)
    local tick = (type(_G.GetTime) == "function") and GetTime() or 0
    local linePart = ""
    if type(lineID) == "number" or (type(lineID) == "string"
        and not (issecretvalue and issecretvalue(lineID))) then
        linePart = tostring(lineID)
    end
    -- The optional lineID separates two different events carrying identical
    -- text when they arrive within the same 50ms window.
    local sig = event .. "\0" .. linePart .. "\0" .. tostring(senderArg) .. "\0" .. msg
    if normalDispatch.sig == sig then
        local age = tick - normalDispatch.tick
        if age >= 0 and age < NORMAL_DISPATCH_WINDOW then
            return normalDispatch.hide, normalDispatch.replacement
        end
    end
    local hide, replacement = BuildNormalDecision(senderArg, msg)
    normalDispatch.sig = sig
    normalDispatch.tick = tick
    normalDispatch.hide = hide
    normalDispatch.replacement = replacement
    return hide, replacement
end

-------------------------------------------------------------------------------
-- Say / yell chat bubbles (open world only)
-------------------------------------------------------------------------------
-- The engine draws say/yell bubbles itself and does not consult chat-frame
-- filters, so a hidden advertisement still pops up over the player's head.
-- C_ChatBubbles.GetAllChatBubbles() exposes the outer bubble frames in the
-- open world; remove them:
--
--   * hide the outer frame (fires OnHide for skin add-ons that release their
--     custom bubble there);
--   * hide the balloon child frame(s) and blank alpha on the whole bubble
--     subtree (the engine re-shows its bubble frame while the message is
--     active, so hiding the outer alone was not enough in the live client);
--   * hide any skin overlay anchored to / carrying .outer = the bubble;
--   * hook the outer's OnShow so a re-shown ad bubble is suppressed again
--     within a frame, and a pooled frame recycled for an ordinary line gets
--     its visibility back;
--   * rescan twice a second as a lightweight fallback (late bubbles, bubbles
--     that existed before /reload), remembering hidden frames even after they
--     drop out of GetAllChatBubbles.
--
-- Performance notes (the earlier 10 Hz full scan measurably lowered FPS):
--   * the frame/FontString structure of a bubble frame is cached per frame
--     (the engine pool reuses the same outer + child pairing);
--   * Classify() results are cached per frame + text + option signature, so
--     an unchanged bubble is never re-classified on later sweeps;
--   * the UIParent overlay scan is cached per bubble and only performed on
--     first suppression and for a short window around it, with cached overlay
--     frames hidden cheaply on later passes;
--   * pcall uses shared helper functions instead of allocating a closure per
--     UIParent child.

local BUBBLE_GUARD_WINDOW = 0.05
local bubbleGuard = { sig = nil, tick = -10 }

-- outer frame -> { key, msg, frames } for bubbles currently suppressed.
-- Weak keys: the engine's frame pool is never kept alive by this table.
local hiddenBubbles = setmetatable({}, { __mode = "k" })
local bubbleHooksInstalled = setmetatable({}, { __mode = "k" })
local bubbleCheckQueued = setmetatable({}, { __mode = "k" })
-- Caches (weak keys, one small entry per pooled bubble frame).
local bubbleInfoCache = setmetatable({}, { __mode = "k" })
local bubbleClassCache = setmetatable({}, { __mode = "k" })
local bubbleKeyCache = setmetatable({}, { __mode = "k" })
local bubbleOverlayCache = setmetatable({}, { __mode = "k" })

local function NowSeconds()
    return (type(_G.GetTime) == "function") and GetTime() or 0
end

local function GetFrameOuter(frame)
    return frame.outer
end

local function GetChildrenList(parent)
    return { parent:GetChildren() }
end

local function GetRegionsList(frame)
    return { frame:GetRegions() }
end

local function GetStringField(frame)
    return frame.String
end

local function UIParentChildren()
    return { UIParent:GetChildren() }
end

local function BubbleTextKey(text)
    if type(text) ~= "string" then return nil end
    if issecretvalue and issecretvalue(text) then return nil end
    local ok, plain = pcall(Core.StripMarkup, text)
    if not ok or type(plain) ~= "string" then return nil end
    plain = strtrim(plain)
    plain = plain:gsub("%s+", " ")
    return plain
end

local function IsFontString(region)
    if region == nil or type(region.GetText) ~= "function" then return false end
    if type(region.GetObjectType) == "function" then
        local ok, objType = pcall(region.GetObjectType, region)
        if ok and objType ~= nil then return objType == "FontString" end
    end
    return true
end

local function IsBubbleForbidden(frame)
    if not frame then return true end
    if type(frame.IsForbidden) == "function" then
        local ok, value = pcall(frame.IsForbidden, frame)
        if not ok then return true end
        return value and true or false
    end
    return false
end

-- Gather the bubble frame and all descendants (bounded depth/count). Live
-- 12.x puts the balloon + FontString on the first child; skin layouts or a
-- future bubble template may nest deeper, so do not assume a single child.
local function CollectBubbleFrames(bubble)
    local frames, seen = { bubble }, { [bubble] = true }
    local function addChildren(parent, depth)
        if depth > 3 or #frames >= 24 or type(parent.GetChildren) ~= "function" then
            return
        end
        local ok, kids = pcall(GetChildrenList, parent)
        if not ok or type(kids) ~= "table" then return end
        for i = 1, #kids do
            local child = kids[i]
            if child and not seen[child] and #frames < 24 then
                seen[child] = true
                frames[#frames + 1] = child
                addChildren(child, depth + 1)
            end
        end
    end
    addChildren(bubble, 1)
    return frames
end

-- FontStrings from one frame half: the template's `String` parentKey first
-- (same lookup EllesmereUI uses), then every FontString returned by
-- GetRegions(). Every access is guarded because forbidden frames raise on
-- any index in instances / raids.
local function CollectFontStringsFromFrame(frame, found, seen)
    if not frame then return end
    local okString, str = pcall(GetStringField, frame)
    if okString and str and not seen[str] and IsFontString(str) then
        seen[str] = true
        found[#found + 1] = str
    end
    if type(frame.GetRegions) == "function" then
        local okRegions, regions = pcall(GetRegionsList, frame)
        if okRegions and type(regions) == "table" then
            for i = 1, #regions do
                local region = regions[i]
                if region and not seen[region] and IsFontString(region) then
                    seen[region] = true
                    found[#found + 1] = region
                end
            end
        end
    end
end

-- Resolve and cache a bubble's frame tree + FontStrings. The outer/child
-- pairing of a pooled engine frame is fixed for its lifetime; only cache once
-- a text region was actually found so a frame observed mid-construction is
-- retried on the next pass.
local function GetBubbleInfo(bubble)
    local info = bubbleInfoCache[bubble]
    if info then return info end
    local frames = CollectBubbleFrames(bubble)
    local texts, seen = {}, {}
    for i = 1, #frames do
        CollectFontStringsFromFrame(frames[i], texts, seen)
    end
    info = { frames = frames, texts = texts, fontCount = #texts }
    if info.fontCount > 0 then
        bubbleInfoCache[bubble] = info
    end
    return info
end

-- Skin add-ons (e.g. EllesmereUI Chat Bubbles) draw their own bubble frame on
-- UIParent, anchored to the Blizzard bubble's child and carrying .outer = bubble.
-- If our outer:Hide() lands before the skin finishes claiming, the add-on may
-- still draw its overlay on the already-hidden engine bubble; hiding the outer
-- again then does not fire OnHide. Find and hide those overlays directly too.
-- GetFrameOuter is a shared helper so pcall does not allocate a fresh closure
-- for every UIParent child on every scan.
local function IsOverlayOfBubble(frame, bubble, frameSet)
    if not frame or frameSet[frame] then return false end
    local okOuter, outerRef = pcall(GetFrameOuter, frame)
    if okOuter and outerRef == bubble then return true end
    if type(frame.GetPoint) == "function" then
        local okPoint, _, relativeTo = pcall(frame.GetPoint, frame, 1)
        if okPoint and relativeTo and frameSet[relativeTo] then
            return true
        end
    end
    return false
end

-- One-off full UIParent scan; used only when there is no cached overlay list.
local function EachBubbleOverlay(bubble, frames, action)
    if type(UIParent) ~= "table" or type(UIParent.GetChildren) ~= "function" then
        return
    end
    local okKids, kids = pcall(UIParentChildren)
    if not okKids or type(kids) ~= "table" then return end
    local frameSet = { [bubble] = true }
    if frames then
        for i = 1, #frames do frameSet[frames[i]] = true end
    end
    for i = 1, #kids do
        local frame = kids[i]
        if frame and not IsBubbleForbidden(frame)
            and IsOverlayOfBubble(frame, bubble, frameSet) then
            action(frame)
        end
    end
end

local OVERLAY_SCAN_WINDOW = 2.5   -- keep rescanning for late overlays this long
local OVERLAY_RESCAN_INTERVAL = 0.4
local MAX_CACHED_OVERLAYS = 12

local function HideOverlayFrame(frame)
    if not frame then return end
    local okShown, shown = pcall(frame.IsShown, frame)
    if okShown and shown then pcall(frame.Hide, frame) end
end

-- Hide skin overlays for a bubble. The first call scans UIParent and caches
-- matching overlay frames; further calls within a short window rescan at most
-- every 0.4s (the skin may claim a frame a little late), and after that only
-- cheaply hide the cached frames if they became visible again.
local function HideBubbleOverlays(bubble, frames)
    local now = NowSeconds()
    local cache = bubbleOverlayCache[bubble]
    local doScan = false
    if not cache then
        cache = { list = {}, count = 0, seen = {}, first = now, lastScan = -1 }
        bubbleOverlayCache[bubble] = cache
        doScan = true
    elseif now - cache.first <= OVERLAY_SCAN_WINDOW
        and (now - cache.lastScan) >= OVERLAY_RESCAN_INTERVAL then
        doScan = true
    end
    if doScan then
        cache.lastScan = now
        if type(UIParent) == "table" and type(UIParent.GetChildren) == "function" then
            local okKids, kids = pcall(UIParentChildren)
            if okKids and type(kids) == "table" then
                local frameSet = { [bubble] = true }
                if frames then
                    for i = 1, #frames do frameSet[frames[i]] = true end
                end
                local list = cache.list
                for i = 1, #kids do
                    local frame = kids[i]
                    if frame and not frameSet[frame]
                        and IsOverlayOfBubble(frame, bubble, frameSet) then
                        if not cache.seen[frame] then
                            cache.seen[frame] = true
                            if cache.count < MAX_CACHED_OVERLAYS then
                                cache.count = cache.count + 1
                                list[cache.count] = frame
                            end
                        end
                        HideOverlayFrame(frame)
                    end
                end
            end
        end
    end
    local list, count = cache.list, cache.count
    for i = 1, count do
        HideOverlayFrame(list[i])
    end
end

local function HasShownBubbleOverlay(bubble, frames)
    local cache = bubbleOverlayCache[bubble]
    if cache then
        local list, count = cache.list, cache.count
        for i = 1, count do
            local frame = list[i]
            if frame and not IsBubbleForbidden(frame) then
                local okShown, shown = pcall(frame.IsShown, frame)
                if okShown and shown then return true end
            end
        end
        return false
    end
    local found = false
    EachBubbleOverlay(bubble, frames, function(frame)
        local okShown, shown = pcall(frame.IsShown, frame)
        if okShown and shown then found = true end
    end)
    return found
end

local BubbleShownKey

-- Returns matched, frames. A bubble whose FontString lost colour / hyperlink
-- markup still matches by its visible text key (cached per bubble + text).
local function BubbleHasMatchingText(bubble, msg, key)
    local info = GetBubbleInfo(bubble)
    local texts, frames = info.texts, info.frames
    for i = 1, #texts do
        local okText, shown = pcall(texts[i].GetText, texts[i])
        if okText and type(shown) == "string"
            and not (issecretvalue and issecretvalue(shown)) then
            if shown == msg then return true, frames end
            if key then
                local shownKey = BubbleShownKey(bubble, shown)
                if shownKey ~= nil and shownKey == key then
                    return true, frames
                end
            end
        end
    end
    return false, frames
end

local function BubbleVisibleText(bubble, info)
    info = info or GetBubbleInfo(bubble)
    local texts, frames = info.texts, info.frames
    for i = 1, #texts do
        local okText, shown = pcall(texts[i].GetText, texts[i])
        if okText and type(shown) == "string" and shown ~= ""
            and not (issecretvalue and issecretvalue(shown)) then
            return shown, frames, #texts
        end
    end
    return nil, frames, #texts
end

BubbleShownKey = function(bubble, shown)
    local entry = bubbleKeyCache[bubble]
    if entry and entry.text == shown then return entry.key end
    local key = BubbleTextKey(shown)
    bubbleKeyCache[bubble] = { text = shown, key = key }
    return key
end

local function BubbleClassifySig(db)
    return (db.enchant and "1" or "0") .. (db.water and "1" or "0")
        .. (db.lock and "1" or "0") .. (db.buffRequest and "1" or "0")
        .. "\1" .. (db.extraKeywords or "")
end

-- Cached Classify(): unchanged bubble text with the same option switches is
-- never reclassified on later sweeps / OnShow checks.
local function BubbleClassifyCached(bubble, shown)
    if type(shown) ~= "string" or shown == "" then return false, nil end
    local db = GetDB()
    local sig = BubbleClassifySig(db)
    local entry = bubbleClassCache[bubble]
    if entry and entry.text == shown and entry.sig == sig then
        return entry.ad, entry.info
    end
    local ok, info = pcall(Core.Classify, shown, {
        enchant = db.enchant,
        water = db.water,
        lock = db.lock,
        buffRequest = db.buffRequest,
        extraList = extraList,
    })
    if not ok then info = nil end
    local ad = info and info.ad and true or false
    bubbleClassCache[bubble] = { text = shown, sig = sig, ad = ad, info = info }
    return ad, info
end

-- Main cities / hubs where say/yell bubble spam is intercepted when
-- cityOnlyBubbles is enabled (default). Names cover zhCN + enUS clients; the
-- lookup also accepts a zone name containing one of these capital names
-- (e.g. a localized zone suffix).
local MAIN_CITY_ZONES = {
    ["暴风城"] = true, ["铁炉堡"] = true, ["达纳苏斯"] = true, ["埃索达"] = true,
    ["奥格瑞玛"] = true, ["幽暗城"] = true, ["雷霆崖"] = true, ["银月城"] = true,
    ["沙塔斯城"] = true, ["沙塔斯"] = true, ["达拉然"] = true,
    ["伯拉勒斯"] = true, ["达萨罗"] = true, ["祖达萨"] = true,
    ["奥利波斯"] = true, ["瓦德拉肯"] = true, ["多恩诺嘉尔"] = true,
    ["stormwind city"] = true, ["stormwind"] = true, ["ironforge"] = true,
    ["darnassus"] = true, ["the exodar"] = true, ["exodar"] = true,
    ["orgrimmar"] = true, ["undercity"] = true, ["thunder bluff"] = true,
    ["silvermoon city"] = true, ["silvermoon"] = true,
    ["shattrath city"] = true, ["shattrath"] = true, ["dalaran"] = true,
    ["boralus"] = true, ["dazar'alor"] = true, ["zuldazar"] = true,
    ["oribos"] = true, ["valdrakken"] = true, ["dornogal"] = true,
}
local MAIN_CITY_NAMES = {}
for name in pairs(MAIN_CITY_ZONES) do MAIN_CITY_NAMES[#MAIN_CITY_NAMES + 1] = name end

local function IsInMainCity()
    if type(_G.GetZoneText) ~= "function" then return true end
    local ok, zone = pcall(GetZoneText)
    if not ok or type(zone) ~= "string" then return false end
    if issecretvalue and issecretvalue(zone) then return false end
    local name = strtrim(zone):gsub("%s+", " "):lower()
    if name == "" then return false end
    if MAIN_CITY_ZONES[name] then return true end
    -- Fallback for zone names with suffixes, e.g. "达拉然（晶歌森林）".
    for i = 1, #MAIN_CITY_NAMES do
        local city = MAIN_CITY_NAMES[i]
        if #city >= 4 and name:find(city, 1, true) then return true end
    end
    return false
end

local function BubbleHidingActive()
    local db = GetDB()
    if not (db.enabled and db.hideBubbles and db.includeSay and filtersRegistered) then
        return false
    end
    if db.cityOnlyBubbles and not IsInMainCity() then
        return false
    end
    return true
end

local function SetFrameAlpha(frame, alpha)
    if frame and type(frame.SetAlpha) == "function" then
        pcall(frame.SetAlpha, frame, alpha)
    end
end

local function GetFrameAlpha(frame)
    if frame and type(frame.GetAlpha) == "function" then
        local ok, alpha = pcall(frame.GetAlpha, frame)
        if ok and type(alpha) == "number" then return alpha end
    end
    return nil
end

local EnsureBubbleHooks, CheckBubbleFrame, QueueBubbleCheck, RestoreBubbleVisibility

-- Make a bubble invisible with several independent mechanisms: outer Hide
-- (skin add-ons release on OnHide), hiding + alpha 0 on every frame of the
-- subtree (the balloon child is what the engine actually draws), and hiding
-- any UIParent skin overlay attached to the bubble.
local function BlankBubble(bubble, frames, diagEntry)
    local okHide, hideErr = pcall(bubble.Hide, bubble)
    if diagEntry then
        diagEntry.hideOk = okHide and true or false
        if not okHide then diagEntry.hideErr = tostring(hideErr) end
    end
    for i = 1, #frames do
        local frame = frames[i]
        if frame then
            if i > 1 then pcall(frame.Hide, frame) end
            SetFrameAlpha(frame, 0)
        end
    end
    HideBubbleOverlays(bubble, frames)
    if diagEntry then
        diagEntry.alphaOuter = GetFrameAlpha(bubble)
        diagEntry.alphaChild = frames[2] and GetFrameAlpha(frames[2]) or nil
    end
    if type(EnsureBubbleHooks) == "function" then EnsureBubbleHooks(bubble) end
end

-- Give a recycled bubble frame its visibility back. Called only once the text
-- is no longer the suppressed line (or when the feature is switched off), so
-- it never resurrects the old advertisement.
RestoreBubbleVisibility = function(bubble, frames, state, allowShow)
    hiddenBubbles[bubble] = nil
    bubbleOverlayCache[bubble] = nil
    if not bubble or IsBubbleForbidden(bubble) then return end
    local list = frames or (state and state.frames) or CollectBubbleFrames(bubble)
    local hasOverlay = HasShownBubbleOverlay(bubble, list)
    SetFrameAlpha(bubble, 1)
    if allowShow and type(bubble.IsShown) == "function" then
        local okShown, shown = pcall(bubble.IsShown, bubble)
        if okShown and not shown then pcall(bubble.Show, bubble) end
    end
    -- If a skin add-on still owns this bubble it keeps the balloon blanked
    -- itself; restoring the child there would double-draw the engine balloon
    -- under the skin.
    if hasOverlay then return end
    local function restoreChild(frame)
        if not frame or frame == bubble then return end
        SetFrameAlpha(frame, 1)
        -- Always restore the balloon child's own shown flag, even when the
        -- outer stays hidden: the engine reuses the outer + child pair for
        -- later messages and only calls outer:Show(), so a child left hidden
        -- by an earlier suppression would make that later normal bubble
        -- invisible. Showing a child of the hidden outer renders nothing.
        if type(frame.IsShown) == "function" then
            local okShown, shown = pcall(frame.IsShown, frame)
            if okShown and not shown then pcall(frame.Show, frame) end
        end
    end
    for i = 1, #list do restoreChild(list[i]) end
    if state and state.frames and state.frames ~= list then
        for i = 1, #state.frames do restoreChild(state.frames[i]) end
    end
end

QueueBubbleCheck = function(outer)
    if not outer or bubbleCheckQueued[outer] then return end
    if not (C_Timer and C_Timer.After) then return end
    bubbleCheckQueued[outer] = true
    -- C_Timer.After(0) runs at the start of the next frame, after the engine
    -- has filled in the new line's text on a recycled bubble.
    C_Timer.After(0, function()
        bubbleCheckQueued[outer] = nil
        if not BubbleHidingActive() then return end
        CheckBubbleFrame(outer)
    end)
end

EnsureBubbleHooks = function(outer)
    if not outer or bubbleHooksInstalled[outer] then return end
    bubbleHooksInstalled[outer] = true
    if type(outer.HookScript) ~= "function" then return end
    pcall(outer.HookScript, outer, "OnShow", function(self)
        if not BubbleHidingActive() then return end
        -- Engine re-show: allow a bounded overlay rescan (at most twice a
        -- second) in case the skin redrew its overlay for this bubble.
        local cache = bubbleOverlayCache[self]
        if cache then
            local now = NowSeconds()
            if (now - cache.lastScan) >= 0.5 then
                cache.first = now
            end
        end
        QueueBubbleCheck(self)
    end)
    pcall(outer.HookScript, outer, "OnHide", function(self)
        local state = hiddenBubbles[self]
        if state and not IsBubbleForbidden(self) then
            HideBubbleOverlays(self, state.frames)
        end
    end)
end

-- Decide what to do with one bubble frame right now: keep suppressing it if
-- its text is an ad or still the remembered hidden line; restore it if the
-- pooled frame was recycled for a different (ordinary) line; hide it if a new
-- ad landed in a frame we had not seen before.
CheckBubbleFrame = function(outer)
    if not outer then return end
    if IsBubbleForbidden(outer) then
        hiddenBubbles[outer] = nil
        return
    end
    if not BubbleHidingActive() then return end
    local state = hiddenBubbles[outer]
    local shown, frames = BubbleVisibleText(outer)
    if not shown then
        if state then
            RestoreBubbleVisibility(outer, frames, state, false)
        end
        return
    end
    EnsureBubbleHooks(outer)
    -- Fast path: still the remembered suppressed line. Skip Classify entirely.
    if state then
        local same = (state.msg == shown)
        if not same and state.key then
            local key = BubbleShownKey(outer, shown)
            same = (key ~= nil and key == state.key)
        end
        if same then
            state.frames = frames
            BlankBubble(outer, frames)
            return
        end
    end
    local isAd = BubbleClassifyCached(outer, shown)
    if isAd then
        local key = BubbleShownKey(outer, shown)
        if not state then
            state = {}
            hiddenBubbles[outer] = state
        end
        state.key = key or state.key
        state.msg = shown
        state.frames = frames
        BlankBubble(outer, frames)
    elseif state then
        -- Recycled for a normal line: give the frame back its visibility.
        RestoreBubbleVisibility(outer, frames, state, true)
    end
end

local function MarkBubbleHidden(bubble, frames, msg, key)
    local state = hiddenBubbles[bubble]
    if not state then
        state = {}
        hiddenBubbles[bubble] = state
    end
    state.key = key or BubbleTextKey(msg)
    state.msg = msg
    state.frames = frames
    EnsureBubbleHooks(bubble)
    BlankBubble(bubble, frames)
end

-- Fetch active bubbles. Normally GetAllChatBubbles(false) lists every open
-- world bubble; if that call is empty or fails, fall back to
-- GetAllChatBubbles(true) and skip forbidden frames ourselves. This keeps
-- working even if a client build treats the boolean argument differently.
-- Returns list, ok, countFalse, countTrue.
local function FetchChatBubbles()
    if not (_G.C_ChatBubbles and type(C_ChatBubbles.GetAllChatBubbles) == "function") then
        return nil, false, -1, -1
    end
    local okFalse, listFalse = pcall(C_ChatBubbles.GetAllChatBubbles, false)
    local countFalse = (okFalse and type(listFalse) == "table") and #listFalse or -1
    if countFalse > 0 then
        return listFalse, true, countFalse, countFalse
    end
    local okTrue, listTrue = pcall(C_ChatBubbles.GetAllChatBubbles, true)
    local countTrue = (okTrue and type(listTrue) == "table") and #listTrue or -1
    if countTrue > 0 then
        return listTrue, true, countFalse, countTrue
    end
    if okFalse and type(listFalse) == "table" then
        return listFalse, true, countFalse, countTrue
    end
    return nil, false, countFalse, countTrue
end

-- tracked (optional) remembers hidden bubble frames for the duration of this
-- hidden message's retry passes. GetAllChatBubbles may stop listing a bubble
-- once it was hidden, while the engine or a skin add-on can still touch it a
-- frame later; remembered entries are re-checked and re-blanked.
local function HideMatchingBubble(msg, tracked)
    local key = BubbleTextKey(msg)
    local hiddenAny = false

    local bubbles = FetchChatBubbles()
    if type(bubbles) == "table" then
        for i = 1, #bubbles do
            local bubble = bubbles[i]
            if bubble and not IsBubbleForbidden(bubble) then
                EnsureBubbleHooks(bubble)
                local matched, frames = BubbleHasMatchingText(bubble, msg, key)
                if matched then
                    MarkBubbleHidden(bubble, frames, msg, key)
                    if tracked then
                        local found = false
                        for j = 1, #tracked do
                            if tracked[j].bubble == bubble then
                                tracked[j].frames = frames
                                found = true
                                break
                            end
                        end
                        if not found then
                            tracked[#tracked + 1] = { bubble = bubble, frames = frames }
                        end
                    end
                    hiddenAny = true
                end
            end
        end
    end

    if tracked then
        local i = 1
        while i <= #tracked do
            local entry = tracked[i]
            local bubble = entry.bubble
            if bubble and not IsBubbleForbidden(bubble) then
                local matched, frames = BubbleHasMatchingText(bubble, msg, key)
                if matched then
                    entry.frames = frames
                    MarkBubbleHidden(bubble, frames, msg, key)
                    hiddenAny = true
                    i = i + 1
                else
                    -- Frame was recycled for a different line: let the normal
                    -- check restore it (or hide it if the new line is an ad).
                    if hiddenBubbles[bubble] then CheckBubbleFrame(bubble) end
                    table.remove(tracked, i)
                end
            else
                table.remove(tracked, i)
            end
        end
    end
    return hiddenAny
end

-- Periodic fallback sweep (twice a second, open world only): suppresses any
-- visible bubble whose text itself classifies as an ad / lockpicking / buff
-- request, even if event-time interception missed it (late spawn, frame
-- re-shown by the engine, a bubble that survived /reload). Frame structure and
-- classification results are cached per bubble, so unchanged bubbles cost a
-- GetText + table lookup. Also re-blanks remembered bubbles that dropped out
-- of GetAllChatBubbles, and restores pooled frames recycled for ordinary
-- lines. Respects per-category switches and the /say switch.
local function SweepAdBubbles()
    local db = GetDB()
    local diag = { at = time(), sweep = db.diagSweep or 0, bubbles = {} }
    local ok, err = pcall(function()
        diag.api = _G.C_ChatBubbles ~= nil
            and type(C_ChatBubbles.GetAllChatBubbles) == "function"
        local bubbles, okList, countFalse, countTrue = FetchChatBubbles()
        diag.okList = okList and true or false
        diag.countFalse = countFalse
        diag.countTrue = countTrue
        if not okList or type(bubbles) ~= "table" then
            diag.listError = "GetAllChatBubbles failed"
            return
        end
        local count = #bubbles
        diag.count = count
        local listed = {}
        for i = 1, count do
            local bubble = bubbles[i]
            if bubble then
                local forbidden = IsBubbleForbidden(bubble)
                local entry = { i = i, forbidden = forbidden }
                if #diag.bubbles < 8 then diag.bubbles[#diag.bubbles + 1] = entry end
                if not forbidden then
                    listed[bubble] = true
                    EnsureBubbleHooks(bubble)
                    local shown, frames, textCount = BubbleVisibleText(bubble)
                    entry.frames = #frames
                    entry.fonts = textCount
                    entry.text = shown and string.sub(shown, 1, 140) or "<nil>"
                    local okShown, isShown = pcall(bubble.IsShown, bubble)
                    entry.outerShown = okShown and isShown and true or false
                    if shown then
                        local isAd, info = BubbleClassifyCached(bubble, shown)
                        entry.ad = isAd
                        entry.enc = info and info.enchant or false
                        entry.wat = info and info.water or false
                        entry.lock = info and info.lock or false
                        entry.buff = info and info.buff or false
                        local state = hiddenBubbles[bubble]
                        if isAd then
                            if not state then
                                state = {}
                                hiddenBubbles[bubble] = state
                            end
                            if state.msg ~= shown or not state.key then
                                state.key = BubbleShownKey(bubble, shown)
                                state.msg = shown
                            end
                            state.frames = frames
                            BlankBubble(bubble, frames, entry)
                            entry.hid = true
                            diag.hid = (diag.hid or 0) + 1
                        elseif state then
                            local same = (state.msg == shown)
                            if not same and state.key then
                                local key = BubbleShownKey(bubble, shown)
                                same = (key ~= nil and key == state.key)
                            end
                            if same then
                                state.frames = frames
                                BlankBubble(bubble, frames, entry)
                                entry.hid = true
                                diag.hid = (diag.hid or 0) + 1
                            else
                                entry.restored = true
                                RestoreBubbleVisibility(bubble, frames, state, true)
                            end
                        end
                    end
                end
            end
        end
        -- Remembered bubbles that dropped out of GetAllChatBubbles (hidden
        -- frames are not listed): keep re-blanking while they still carry the
        -- suppressed text, restore once recycled for a different line.
        local remembered = {}
        for outer in pairs(hiddenBubbles) do remembered[#remembered + 1] = outer end
        for i = 1, #remembered do
            local outer = remembered[i]
            local state = hiddenBubbles[outer]
            if state and not listed[outer] then
                diag.tracked = (diag.tracked or 0) + 1
                if IsBubbleForbidden(outer) then
                    hiddenBubbles[outer] = nil
                else
                    local shown, frames = BubbleVisibleText(outer)
                    if shown then
                        local same = (state.msg == shown)
                        if not same and state.key then
                            local key = BubbleShownKey(outer, shown)
                            same = (key ~= nil and key == state.key)
                        end
                        if same then
                            state.frames = frames
                            BlankBubble(outer, frames)
                        else
                            RestoreBubbleVisibility(outer, frames, state, true)
                        end
                    else
                        RestoreBubbleVisibility(outer, frames, state, false)
                    end
                end
            end
        end
    end)
    diag.ok = ok
    if not ok then diag.err = tostring(err) end
    -- Only keep diagnostics from sweeps that actually saw bubbles / tracked
    -- frames (or hit an API/script error); empty sweeps should not overwrite a
    -- useful snapshot.
    if not ok or not diag.okList or (diag.count and diag.count > 0)
        or (diag.tracked and diag.tracked > 0) then
        db.diagBubble = diag
    else
        db.diagEmptySweeps = (db.diagEmptySweeps or 0) + 1
    end
end

-- Switch-off path: undo our alpha blanking on any frame we still remember.
local function RestoreAllHiddenBubbles()
    local list = {}
    for outer in pairs(hiddenBubbles) do list[#list + 1] = outer end
    for i = 1, #list do
        local outer = list[i]
        local state = hiddenBubbles[outer]
        if not IsBubbleForbidden(outer) then
            RestoreBubbleVisibility(outer, CollectBubbleFrames(outer), state, false)
        else
            hiddenBubbles[outer] = nil
        end
    end
end

-- Twice a second is plenty for the fallback sweep: fresh hidden messages are
-- handled immediately by the event-time retries, and re-shown / recycled
-- frames by the OnShow hook. This keeps idle overhead near zero.
local BUBBLE_SWEEP_INTERVAL = 0.5
local bubbleSweepFrame = CreateFrame("Frame", "AllShutBubbleSweepFrame")
local bubbleSweepElapsed = 0
bubbleSweepFrame:SetScript("OnUpdate", function(_, elapsed)
    bubbleSweepElapsed = bubbleSweepElapsed + (elapsed or 0)
    if bubbleSweepElapsed < BUBBLE_SWEEP_INTERVAL then return end
    bubbleSweepElapsed = 0
    local db = GetDB()
    db.diagSweep = (db.diagSweep or 0) + 1
    local inCity = IsInMainCity()
    local active = db.enabled and db.hideBubbles and db.includeSay and filtersRegistered
        and (not db.cityOnlyBubbles or inCity)
    local target = active and GetAdWindow() or nil
    db.diagState = (db.enabled and "E" or "-") .. (db.hideBubbles and "H" or "-")
        .. (db.includeSay and "S" or "-") .. (filtersRegistered and "F" or "-")
        .. (target and "W" or "-") .. (db.cityOnlyBubbles and "O" or "-")
        .. (inCity and "C" or "-")
    if active and target then
        SweepAdBubbles()
    else
        -- Also the leave-city / switch-off path: restore blanked frames
        -- immediately and stop the bubble scanner while outside cities.
        RestoreAllHiddenBubbles()
    end
end)

-- Called from the filter when a SAY / YELL line is hidden (ad moved to the ad
-- tab, or duplicate ordinary shout suppressed). Guarded so the several chat
-- frames processing one event schedule only one bubble scan.
local function MaybeHideBubble(event, msg, senderArg, lineID)
    if event ~= "CHAT_MSG_SAY" and event ~= "CHAT_MSG_YELL" then return end
    local db = GetDB()
    if not (db.enabled and db.hideBubbles and db.includeSay and filtersRegistered) then
        return
    end
    if not (_G.C_ChatBubbles and type(C_ChatBubbles.GetAllChatBubbles) == "function"
        and C_Timer and C_Timer.After) then
        return
    end
    local tick = NowSeconds()
    local sig = event .. "\0" .. tostring(lineID or "") .. "\0"
        .. tostring(senderArg) .. "\0" .. msg
    if bubbleGuard.sig == sig then
        local age = tick - bubbleGuard.tick
        if age >= 0 and age < BUBBLE_GUARD_WINDOW then return end
    end
    bubbleGuard.sig, bubbleGuard.tick = sig, tick

    -- Default mode only intercepts bubbles in main cities; outside cities
    -- skip scheduling the retry timers entirely (no bubble work at all).
    if db.cityOnlyBubbles and not IsInMainCity() then return end

    -- The engine builds bubbles a frame or more after the chat event, and may
    -- re-show its frame while the message is active. Scan repeatedly for ~2s;
    -- each pass is cheap (cached structure/classification/overlays) and
    -- idempotent, and tracking persists via hiddenBubbles afterwards.
    local tracked = {}
    local delays = { 0, 0.08, 0.2, 0.45, 0.9, 1.6 }
    for i = 1, #delays do
        C_Timer.After(delays[i], function()
            if BubbleHidingActive() then
                HideMatchingBubble(msg, tracked)
            end
        end)
    end
end

-------------------------------------------------------------------------------
-- Message filter
-------------------------------------------------------------------------------

local function CurrentClassifyOpts()
    local db = GetDB()
    return {
        enchant = db.enchant,
        water = db.water,
        lock = db.lock,
        buffRequest = db.buffRequest,
        extraList = extraList,
    }
end

local function CountMoved(simplified)
    sessionStats.moved = sessionStats.moved + 1
    if simplified then
        sessionStats.simplified = sessionStats.simplified + 1
    end
end

local function FrameHasBaseChannel(frame, base)
    local list = frame and frame.channelList
    if type(list) ~= "table" then return false end
    local lbase = string.lower(base)
    for _, value in pairs(list) do
        if type(value) == "string"
            and not (issecretvalue and issecretvalue(value)) then
            local lv = string.lower(value)
            if lv == lbase then return true end
            local stripped = lv:match("^%d+%.%s*(.+)$")
            if stripped == lbase then return true end
        end
    end
    return false
end

-- At login the target tab can briefly exist before its channel list has been
-- synced. CHAT_MSG_CHANNEL filter callbacks still fire for it, so make sure
-- the line would really land in the tab before consuming dedupe state.
-- Filter varargs mirror the event: 1 sender, 2 language, 3 channelName,
-- 4 playerName2, 5 flags, 6 zoneChannelID, 7 channelIndex, 8 baseName.
local function TargetCanShowChannel(target, ...)
    local base = select(8, ...)
    if type(base) ~= "string" or base == ""
        or (issecretvalue and issecretvalue(base)) then
        return true -- unknown argument layout: fail safe, let Blizzard route it
    end
    if FrameHasBaseChannel(target, base) then return true end
    local zoneID = select(6, ...)
    if type(zoneID) == "number" and zoneID > 0 then
        local zones = target.zoneChannelList
        if type(zones) == "table" then
            for _, z in pairs(zones) do
                if z == zoneID then return true end
            end
        end
    end
    return false
end

local function FilterMessage(self, event, msg, ...)
    if type(msg) ~= "string" or msg == "" then return false end
    -- Restricted content can hide the sender from addons; leave those lines
    -- completely untouched (fail open) instead of moving half-secret data.
    local senderArg = select(1, ...)
    if issecretvalue and issecretvalue(senderArg) then return false end
    local db = GetDB()
    local target, targetID = GetAdWindow()
    local selfID = (self and self.GetID) and self:GetID() or nil
    local isTarget = target ~= nil
        and ((self == target) or (selfID ~= nil and selfID == targetID))

    -- Emotes bundled with the SAY group are never ads; only the ad tab needs
    -- them hidden (other windows keep their normal emotes).
    if event == "CHAT_MSG_EMOTE" or event == "CHAT_MSG_TEXT_EMOTE" then
        return isTarget and true or false
    end

    if event == "CHAT_MSG_CHANNEL" then
        -- A frame that is not subscribed to this channel will drop the line
        -- anyway (and the ad tab must not consume dedupe state before its
        -- channel sync finishes). Skip classification for those frames.
        local checkFrame = isTarget and target or self
        if checkFrame and not TargetCanShowChannel(checkFrame, ...) then
            return false
        end
    end

    local sayAsAd = db.includeSay or event ~= "CHAT_MSG_SAY"
    if isTarget and not sayAsAd then
        -- "/say" recognition is off: the ad tab never shows SAY lines.
        return true
    end
    local adRoutingActive = target ~= nil and sayAsAd

    local info
    if adRoutingActive then
        info = Core.Classify(msg, CurrentClassifyOpts())
    end

    if isTarget then
        -- Only ads belong in the dedicated tab.
        if not info or not info.ad then return true end
        MaybeHideBubble(event, msg, senderArg, select(10, ...))

        local display, key
        if db.simplify then
            display, key = Core.CleanMessage(msg)
        else
            display = msg
            key = Core.MakeKey(msg)
        end
        if type(display) ~= "string" or display == "" then display = msg end

        local sender = senderArg
        if type(sender) ~= "string" then sender = "" end
        sender = strtrim(sender):lower()
        local now = time()

        if db.dedupe then
            local ttl = db.dedupeMinutes * 60
            if IsDuplicateAd(sender, key, now, ttl) then
                sessionStats.deduped = sessionStats.deduped + 1
                return true
            end
            RememberAd(sender, key, now, ttl)
        end

        CountMoved(display ~= msg)
        if display ~= msg then
            return false, display
        end
        return false
    end

    -- Every other chat window (综合, Party, any user-created tabs, ...):
    -- hide ads that are being routed to the ad tab...
    if adRoutingActive and info and info.ad then
        MaybeHideBubble(event, msg, senderArg, select(10, ...))
        return true
    end

    -- ...and tidy the ordinary chat that stays here: collapse repeated text
    -- inside a message and drop the same sender's repeated shout for 60s.
    -- (When includeSay is off, SAY ads are treated as ordinary SAY chat too.)
    if not (db.normalClean or db.normalDedupe) then return false end
    -- Unified chat event layout: arg11 (10th vararg after msg) is the lineID.
    local hide, replacement = DecideNormal(senderArg, event, msg, select(10, ...))
    if hide then
        MaybeHideBubble(event, msg, senderArg, select(10, ...))
        return true
    end
    if type(replacement) == "string" and replacement ~= msg then
        return false, replacement
    end
    return false
end

-- Filter callbacks can run in restricted content where messages are secret
-- values. Never touch those, and never let an unexpected error break chat.
local function SafeFilter(self, event, msg, ...)
    if type(msg) ~= "string" then return false end
    if issecretvalue and issecretvalue(msg) then return false end
    local ok, hide, replacement = pcall(FilterMessage, self, event, msg, ...)
    if not ok then
        lastFilterError = tostring(hide)
        return false
    end
    if hide then return true end
    if type(replacement) == "string" then
        return false, replacement, ...
    end
    return false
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
        return true
    else
        SetFilters(false)
        local frame, id = adFrame, adFrameID
        if not (frame and id and IsWindowActive(id)) then
            frame, id = FindAdWindow()
        end
        if frame then StripAdWindow(frame, id) end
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

local function ClearDedupeWithMessage()
    ClearAllDedupe()
    Print("已清空重复判定记录（广告与普通聊天），之后同样的喊话会重新显示一次。")
end

local function RebuildAdWindow()
    local db = GetDB()
    adFrame, adFrameID, adCacheDirty = nil, nil, true
    if not db.enabled then
        Print("过滤当前处于停用状态，请先 /allshut on 再重建标签页。")
        return
    end
    local frame, id = EnsureAdWindow(true, true)
    if frame then
        adFrame, adFrameID = frame, id
        ConfigureAdWindow(frame, id)
        SetFilters(true)
        SyncAdWindowChannels()
        Print("标签页「" .. GetTabName() .. "」已就绪（窗口 #" .. tostring(id) .. "）。")
    else
        Print("未能创建「" .. GetTabName() .. "」标签页，请确认还有空闲的聊天窗口位置。")
    end
end

local function PrintStatus()
    local db = GetDB()
    local frame, id = FindAdWindow()
    Print("状态：" .. (db.enabled and "已启用" or "已停用")
        .. " | 过滤器：" .. (filtersRegistered and "已挂载" or "未挂载")
        .. " | 标签页：" .. (frame and ("已就绪 #" .. tostring(id) .. "「" .. GetTabName() .. "」")
            or ("未找到「" .. GetTabName() .. "」")))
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

local function RefreshOptions()
    if not optionsFrame then return end
    refreshingOptions = true
    local db = GetDB()

    if optionsFrame.checks then
        for key, cb in pairs(optionsFrame.checks) do
            local dbKey = (key == "say") and "includeSay" or key
            cb:SetChecked(db[dbKey] and true or false)
        end
    end
    if optionsFrame.dedupeBox then
        optionsFrame.dedupeBox:SetText(tostring(db.dedupeMinutes))
    end
    if optionsFrame.keywordBox then
        optionsFrame.keywordBox:SetText(db.extraKeywords or "")
    end
    if optionsFrame.tabNameBox then
        optionsFrame.tabNameBox:SetText(GetTabName())
    end

    local frame, id = FindAdWindow()
    local windowText
    if not db.enabled then
        windowText = "|cffb8b8b8过滤已停用：原聊天恢复正常，标签页已清空。|r"
    elseif frame then
        windowText = "|cff8fe08f标签页「" .. GetTabName() .. "」已就绪|r（窗口 #"
            .. tostring(id) .. "）。点击聊天栏上的这个标签即可查看最近的附魔/大水广告。"
    else
        windowText = "|cffff8a5b尚未找到「" .. GetTabName() .. "」标签页|r，请点下方「重建标签页」，并确认有空闲聊天窗口。"
    end
    if optionsFrame.windowStatus then
        optionsFrame.windowStatus:SetText(windowText)
    end
    if optionsFrame.stats then
        optionsFrame.stats:SetText("本次运行：归入 |cffffd100" .. sessionStats.moved
            .. "|r 条 · 广告去重 |cffffd100" .. sessionStats.deduped
            .. "|r 条 · 普通去重 |cffffd100" .. sessionStats.normalDeduped
            .. "|r 条 · 精简 |cffffd100" .. sessionStats.simplified .. "|r 条")
    end
    if optionsFrame.bubbleZoneStatus then
        local inCity = IsInMainCity()
        local zoneText
        if not db.hideBubbles then
            zoneText = "|cffb8b8b8气泡拦截已关闭：喊话气泡保持原样。|r"
        elseif db.cityOnlyBubbles then
            if inCity then
                zoneText = "|cff8fe08f当前在主城：气泡拦截生效中。|r"
            else
                zoneText = "|cffff8a5b当前不在主城：仅主城屏蔽已开启，气泡暂不处理（聊天栏过滤仍正常）。|r"
            end
        else
            zoneText = "|cff8fe08f仅主城屏蔽已关闭：所有野外地图都会拦截广告气泡。|r"
        end
        optionsFrame.bubbleZoneStatus:SetText(zoneText)
    end
    refreshingOptions = false
end

local function SaveDedupeMinutes(editBox)
    local db = GetDB()
    local value = ClampNumber(editBox:GetText(), 1, 60, db.dedupeMinutes)
    db.dedupeMinutes = value
    if not refreshingOptions then editBox:SetText(tostring(value)) end
    RefreshOptions()
end

local function SaveKeywords(editBox)
    local db = GetDB()
    local text = strtrim(editBox:GetText() or "")
    db.extraKeywords = text
    extraList = Core.ParseKeywords(text)
    if not refreshingOptions then editBox:SetText(text) end
    RefreshOptions()
end

local function SaveTabName(editBox)
    if refreshingOptions then return end
    ApplyTabName(editBox:GetText(), editBox)
    RefreshOptions()
end

local function CreateOptionsPanel()
    local f = CreateFrame("Frame", "AllShutOptionsFrame", UIParent, "BackdropTemplate")
    f:SetSize(590, 560)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 30)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    f:SetClampedToScreen(true)
    -- Standard Blizzard dialog material: same background, border and header
    -- assets used by WoW's built-in dialogs (and by most add-ons).
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    f:SetBackdropColor(0, 0, 0, 1)
    f:SetBackdropBorderColor(1, 1, 1, 1)
    f:Hide()

    -- Add once to UISpecialFrames so Escape closes the panel.
    local found = false
    if type(UISpecialFrames) == "table" then
        for i = 1, #UISpecialFrames do
            if UISpecialFrames[i] == "AllShutOptionsFrame" then found = true; break end
        end
        if not found then table.insert(UISpecialFrames, "AllShutOptionsFrame") end
    end

    local header = f:CreateTexture(nil, "ARTWORK")
    header:SetTexture("Interface\\DialogFrame\\UI-DialogBox-Header")
    header:SetSize(300, 64)
    header:SetPoint("TOP", f, "TOP", 0, 14)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOP", f, "TOP", 0, -2)
    title:SetText("AllShut 聊天过滤器")
    title:SetShadowOffset(1, -1)

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, -6)
    close:SetScript("OnClick", function() f:Hide() end)

    local subtitle = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", f, "TOPLEFT", 28, -62)
    subtitle:SetWidth(534)
    subtitle:SetJustifyH("LEFT")
    subtitle:SetText("把附魔、大水/开门、开锁和求BUFF的喊话搬到独立标签（名称可自定义），自动去重、精简并拦截主城喊话气泡；"
        .. "普通聊天里的重复内容、重复喊话也会在原聊天栏内精简。")
    subtitle:SetTextColor(0.86, 0.86, 0.86)

    -- Category tabs: options are split across four pages instead of one long
    -- column. All controls are created up front so RefreshOptions and tests can
    -- reach them via f.checks / f.tabNameBox / f.keywordBox / f.dedupeBox.
    local tabDefs = {
        { key = "general", label = "常规" },
        { key = "detect", label = "识别范围" },
        { key = "clean", label = "去重与精简" },
        { key = "bubbles", label = "气泡拦截" },
    }
    local PAGE_TOP, PAGE_HEIGHT = -138, 230
    f.checks = {}
    f.pages = {}
    f.tabs = {}
    for i = 1, #tabDefs do
        local def = tabDefs[i]
        local page = CreateFrame("Frame", nil, f)
        page:SetSize(560, PAGE_HEIGHT)
        page:SetPoint("TOPLEFT", f, "TOPLEFT", 15, PAGE_TOP)
        page:Hide()
        f.pages[def.key] = page
        local btn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        btn:SetSize(124, 26)
        btn:SetPoint("TOPLEFT", f, "TOPLEFT", 28 + (i - 1) * 132, -100)
        btn:SetText(def.label)
        btn:SetScript("OnClick", function() f.ShowPage(def.key) end)
        f.tabs[def.key] = btn
    end

    function f.ShowPage(key)
        if not f.pages[key] then key = "general" end
        f.activeTab = key
        for k, page in pairs(f.pages) do
            if k == key then page:Show() else page:Hide() end
        end
        for k, btn in pairs(f.tabs) do
            local active = (k == key)
            if type(btn.SetAlpha) == "function" then btn:SetAlpha(active and 1 or 0.7) end
            if type(btn.SetButtonState) == "function" then
                pcall(btn.SetButtonState, btn, active and "PUSHED" or "NORMAL")
            end
        end
    end

    local function AddCheck(page, yPos, key, label)
        local cb = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
        cb:SetSize(26, 26)
        cb:SetPoint("TOPLEFT", page, "TOPLEFT", 14, yPos)
        if cb.Text then
            cb.Text:SetFontObject(GameFontHighlight)
            cb.Text:SetText(label)
            local w = cb.Text:GetStringWidth()
            cb:SetHitRectInsets(0, -w - 10, 0, 0)
        end
        cb:SetScript("OnClick", function(self)
            local db = GetDB()
            local checked = self:GetChecked() and true or false
            local dbKey = (key == "say") and "includeSay" or key
            if key == "enabled" then
                if db.enabled ~= checked then
                    db.enabled = checked
                    ApplyState(true)
                end
            else
                db[dbKey] = checked
                if key == "dedupe" and not checked then ClearDedupe() end
                if key == "normalDedupe" and not checked then ClearNormalDedupe() end
            end
            RefreshOptions()
        end)
        f.checks[key] = cb
        return yPos - 30
    end

    -- 1) 常规：总开关、独立标签名、自定义关键词
    local page = f.pages.general
    local y = -4
    y = AddCheck(page, y, "enabled", "启用过滤（关闭后原聊天恢复原样，独立标签暂停收消息）")
    y = y - 6

    local tabLabel = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    tabLabel:SetPoint("TOPLEFT", page, "TOPLEFT", 16, y - 4)
    tabLabel:SetText("独立标签名称：")
    local tabBox = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
    tabBox:SetSize(170, 28)
    tabBox:SetPoint("TOPLEFT", page, "TOPLEFT", 122, y)
    tabBox:SetAutoFocus(false)
    tabBox:SetMaxLetters(56)
    tabBox:SetTextInsets(8, 8, 0, 0)
    tabBox:SetFontObject(ChatFontNormal)
    tabBox:SetScript("OnEnterPressed", function(self) SaveTabName(self); self:ClearFocus() end)
    tabBox:SetScript("OnEditFocusLost", function(self) SaveTabName(self) end)
    tabBox:SetScript("OnEscapePressed", function(self)
        self:SetText(GetTabName())
        self:ClearFocus()
    end)
    f.tabNameBox = tabBox
    local tabHint = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    tabHint:SetPoint("LEFT", tabBox, "RIGHT", 10, 0)
    tabHint:SetWidth(250)
    tabHint:SetJustifyH("LEFT")
    tabHint:SetText("例如「广告」「过滤」，最多约 8 个汉字；回车或点别处保存")
    tabHint:SetTextColor(0.7, 0.7, 0.7)
    y = y - 36

    local kwLabel = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    kwLabel:SetPoint("TOPLEFT", page, "TOPLEFT", 16, y)
    kwLabel:SetText("自定义关键词（可选，逗号分隔；消息里出现任意一个词也会被搬进标签）：")
    y = y - 24
    local kwBox = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
    kwBox:SetSize(528, 28)
    kwBox:SetPoint("TOPLEFT", page, "TOPLEFT", 16, y)
    kwBox:SetAutoFocus(false)
    kwBox:SetMaxLetters(200)
    kwBox:SetTextInsets(8, 8, 0, 0)
    kwBox:SetFontObject(ChatFontNormal)
    kwBox:SetScript("OnEnterPressed", function(self) SaveKeywords(self); self:ClearFocus() end)
    kwBox:SetScript("OnEditFocusLost", function(self) SaveKeywords(self) end)
    kwBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    f.keywordBox = kwBox
    y = y - 32
    local kwHint = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    kwHint:SetPoint("TOPLEFT", page, "TOPLEFT", 16, y)
    kwHint:SetWidth(530)
    kwHint:SetJustifyH("LEFT")
    kwHint:SetText("例如想顺便收走裁缝/炼金广告，可填“裁缝, 炼金”。更改后按回车或点一下别处保存。")
    kwHint:SetTextColor(0.7, 0.7, 0.7)

    -- 2) 识别范围：五类广告识别开关
    page = f.pages.detect
    y = -4
    y = AddCheck(page, y, "enchant", "识别附魔广告（含 FM、十字军、法伤/治疗等简写）")
    y = AddCheck(page, y, "water", "识别大水 / 开门 / 拉人 / 面包 / 吃喝 / 卖水广告")
    y = AddCheck(page, y, "lock", "识别开锁广告（如“免费开锁，人在铁桥”“开锁1G”“代开箱”）")
    y = AddCheck(page, y, "buffRequest", "识别求BUFF喊话（如“求大佬buff”“给个耐力/王者/力量祝福”）")
    y = AddCheck(page, y, "say", "识别「说」频道（/say）里的广告（如“说：大水开门1G，要的M”也会搬走）")
    local detectHint = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detectHint:SetPoint("TOPLEFT", page, "TOPLEFT", 16, y - 6)
    detectHint:SetText("提示：可用 /allshut check 一段文字 测试某句话会被如何判定。")
    detectHint:SetTextColor(0.7, 0.7, 0.7)

    -- 3) 去重与精简：广告去重时间、广告精简、普通聊天精简/去重
    page = f.pages.clean
    y = -4
    y = AddCheck(page, y, "dedupe", "去除重复喊话（同一人反复刷同一段广告，只保留第一条）")
    local ttlY = y + 4
    local ttlLabel = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ttlLabel:SetPoint("TOPLEFT", page, "TOPLEFT", 42, ttlY)
    ttlLabel:SetText("重复判定时间：")
    local ttlBox = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
    ttlBox:SetSize(52, 26)
    ttlBox:SetPoint("LEFT", ttlLabel, "RIGHT", 4, 0)
    ttlBox:SetAutoFocus(false)
    ttlBox:SetMaxLetters(2)
    ttlBox:SetNumeric(true)
    ttlBox:SetTextInsets(8, 4, 0, 0)
    ttlBox:SetFontObject(ChatFontNormal)
    ttlBox:SetScript("OnEnterPressed", function(self) SaveDedupeMinutes(self); self:ClearFocus() end)
    ttlBox:SetScript("OnEditFocusLost", function(self) SaveDedupeMinutes(self) end)
    ttlBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    f.dedupeBox = ttlBox
    local ttlHint = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ttlHint:SetPoint("LEFT", ttlBox, "RIGHT", 8, 0)
    ttlHint:SetText("分钟（1-60）；期间同一人的重复广告只显示一条。")
    ttlHint:SetTextColor(0.7, 0.7, 0.7)
    y = ttlY - 34
    y = AddCheck(page, y, "simplify", "精简重复文字（广告标签页：如“良心附魔，良心附魔，价格美丽”→一条）")
    y = AddCheck(page, y, "normalClean", "普通聊天也精简重复文字（原聊天栏内合并“黑上……黑上……”这类重复）")
    y = AddCheck(page, y, "normalDedupe", "普通聊天去除重复喊话（同一人 60 秒内重复同一句只留第一条，短语不误伤）")

    -- 4) 气泡拦截：总开关 + 只在主城屏蔽 + 当前区域状态/说明
    page = f.pages.bubbles
    y = -4
    y = AddCheck(page, y, "hideBubbles", "拦截喊话气泡（被过滤/去重的喊/说不再在角色头顶弹出气泡）")
    y = AddCheck(page, y, "cityOnlyBubbles", "只在主城屏蔽气泡（默认开启：只在主城拦截，野外/副本不处理以省性能）")
    local zoneStatus = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    zoneStatus:SetPoint("TOPLEFT", page, "TOPLEFT", 16, y - 4)
    zoneStatus:SetWidth(528)
    zoneStatus:SetJustifyH("LEFT")
    f.bubbleZoneStatus = zoneStatus
    y = y - 26
    local bubbleHint = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bubbleHint:SetPoint("TOPLEFT", page, "TOPLEFT", 16, y)
    bubbleHint:SetWidth(528)
    bubbleHint:SetJustifyH("LEFT")
    bubbleHint:SetText("主城包括：暴风城、铁炉堡、达纳苏斯、埃索达、奥格瑞玛、幽暗城、雷霆崖、银月城、沙塔斯、达拉然、伯拉勒斯、祖达萨、奥利波斯、瓦德拉肯、多恩诺嘉尔等。\n只在主城运行时才扫描/拦截气泡；关闭本项后所有野外地图都会拦截。副本/团本内的 forbidden 气泡始终安全跳过。")
    bubbleHint:SetTextColor(0.7, 0.7, 0.7)

    f:ShowPage("general")

    -- Status block (always visible on every page)
    local status = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    status:SetPoint("TOPLEFT", f, "TOPLEFT", 30, -384)
    status:SetWidth(530)
    status:SetJustifyH("LEFT")
    status:SetTextColor(0.86, 0.86, 0.86)
    f.windowStatus = status

    local stats = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    stats:SetPoint("TOPLEFT", f, "TOPLEFT", 30, -426)
    stats:SetWidth(530)
    stats:SetJustifyH("LEFT")
    f.stats = stats

    local help = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    help:SetPoint("TOPLEFT", f, "TOPLEFT", 30, -448)
    help:SetWidth(530)
    help:SetJustifyH("LEFT")
    help:SetText("命令：/allshut 打开面板 · /allshut on|off 开关 · /allshut clear 清空去重 · /allshut rebuild 重建标签 · /allshut rename 新名 · /allshut bubbles 气泡诊断")
    help:SetTextColor(0.62, 0.62, 0.62)

    -- Bottom buttons
    local function AddButton(text, width, x, onClick)
        local btn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        btn:SetSize(width, 26)
        btn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", x, 20)
        btn:SetText(text)
        btn:SetScript("OnClick", onClick)
        return btn
    end
    AddButton("重建标签页", 110, 28, function()
        RebuildAdWindow()
        RefreshOptions()
    end)
    AddButton("清空去重记录", 120, 146, function()
        ClearDedupeWithMessage()
        RefreshOptions()
    end)
    AddButton("关闭", 90, 472, function() f:Hide() end)

    f:SetScript("OnShow", function()
        RefreshOptions()
        if f.stats then
            local elapsed = 0
            f:SetScript("OnUpdate", function(self, dt)
                elapsed = elapsed + dt
                if elapsed >= 0.5 then
                    elapsed = 0
                    if optionsFrame and optionsFrame:IsShown() then
                        if optionsFrame.stats then
                            optionsFrame.stats:SetText("本次运行：归入 |cffffd100" .. sessionStats.moved
                                .. "|r 条 · 广告去重 |cffffd100" .. sessionStats.deduped
                                .. "|r 条 · 普通去重 |cffffd100" .. sessionStats.normalDeduped
                                .. "|r 条 · 精简 |cffffd100" .. sessionStats.simplified .. "|r 条")
                        end
                    end
                end
            end)
        end
    end)
    f:SetScript("OnHide", function(self)
        self:SetScript("OnUpdate", nil)
    end)

    optionsFrame = f
    return f
end

local function ShowOptions()
    if not optionsFrame then
        local ok, err = pcall(CreateOptionsPanel)
        if not ok then
            Print("打开设置面板失败：" .. tostring(err))
            return
        end
    end
    if optionsFrame then
        optionsFrame:Show()
        RefreshOptions()
    end
end

-------------------------------------------------------------------------------
-- Slash commands
-------------------------------------------------------------------------------

local function PrintBubbleDiag()
    local db = GetDB()
    Print("气泡扫描：每 0.5 秒一次（缓存帧结构/分类结果/皮肤覆盖层），已运行 "
        .. tostring(db.diagSweep or 0) .. " 轮"
        .. "（状态 " .. tostring(db.diagState or "未开始") .. "，空扫描 " .. tostring(db.diagEmptySweeps or 0) .. " 次）")
    local d = db.diagBubble
    if type(d) ~= "table" then
        Print("尚未记录到任何气泡（最近扫描时场上没有可见气泡）。")
        return
    end
    Print("最近一次看到气泡的扫描：api=" .. tostring(d.api) .. " 成功=" .. tostring(d.ok)
        .. " 列表(false)=" .. tostring(d.countFalse) .. " 列表(true)=" .. tostring(d.countTrue)
        .. " 采用=" .. tostring(d.count) .. " 隐藏=" .. tostring(d.hid or 0)
        .. " 跟踪=" .. tostring(d.tracked or 0)
        .. (d.err and (" 错误=" .. tostring(d.err)) or ""))
    if type(d.bubbles) == "table" then
        for i = 1, #d.bubbles do
            local b = d.bubbles[i]
            if b.forbidden then
                Print("  #" .. i .. " forbidden（副本/受限气泡，无法读取）")
            else
                Print("  #" .. i .. " 文字=" .. tostring(b.text) .. " | 广告=" .. tostring(b.ad)
                    .. " 附魔=" .. tostring(b.enc) .. " 大水=" .. tostring(b.wat)
                    .. " 开锁=" .. tostring(b.lock) .. " 求BUFF=" .. tostring(b.buff)
                    .. " 子帧=" .. tostring(b.frames) .. " 文本区=" .. tostring(b.fonts)
                    .. " 外层显示=" .. tostring(b.outerShown)
                    .. (b.hid and " 已隐藏" or "")
                    .. (b.restored and " 已恢复为普通气泡" or "")
                    .. (b.hid and (" hideOk=" .. tostring(b.hideOk)
                        .. " alpha外=" .. tostring(b.alphaOuter)
                        .. " alpha子=" .. tostring(b.alphaChild)) or "")
                    .. (b.hideErr and (" hide错误=" .. tostring(b.hideErr)) or ""))
            end
        end
    end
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
        if optionsFrame and optionsFrame:IsShown() then RefreshOptions() end
    elseif cmd == "off" then
        SetEnabled(false)
        if optionsFrame and optionsFrame:IsShown() then RefreshOptions() end
    elseif cmd == "status" then
        PrintStatus()
    elseif cmd == "bubbles" or cmd == "bubble" then
        PrintBubbleDiag()
    elseif cmd == "clear" then
        ClearDedupeWithMessage()
        if optionsFrame and optionsFrame:IsShown() then RefreshOptions() end
    elseif cmd == "rebuild" then
        RebuildAdWindow()
        if optionsFrame and optionsFrame:IsShown() then RefreshOptions() end
    elseif cmd == "rename" then
        if rest == "" then
            Print("用法：/allshut rename 新的标签名（当前：「" .. GetTabName() .. "」）")
        else
            local ok = ApplyTabName(rest, optionsFrame and optionsFrame.tabNameBox or nil)
            if ok and optionsFrame and optionsFrame:IsShown() then RefreshOptions() end
        end
    elseif cmd == "check" then
        if rest == "" then
            Print("用法：/allshut check 一段聊天内容")
            return
        end
        local info = Core.Classify(rest, CurrentClassifyOpts())
        local cats = {}
        if info.custom then cats[#cats + 1] = "自定义" end
        if info.enchant then cats[#cats + 1] = "附魔" end
        if info.water then cats[#cats + 1] = "大水" end
        if info.lock then cats[#cats + 1] = "开锁" end
        if info.buff then cats[#cats + 1] = "求BUFF" end
        local verdict = info.ad and ("是广告 [" .. table.concat(cats, "+") .. "]") or "不是广告"
        Print("判定：" .. verdict .. "（附魔分 " .. info.escore .. "，大水 " .. info.wscore .. "）")
        if info.ad then
            local display = Core.Normalize(rest)
            Print("精简后：" .. display)
        end
    else
        Print("未知命令。用法：/allshut [on|off|status|clear|rebuild|rename 新名|check 文本|bubbles]")
    end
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
    end)
end

eventFrame:SetScript("OnEvent", function(self, event, arg1)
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
            ScheduleSync(1.0)
            ScheduleSync(3.0)
            if filtersRegistered then QueueWindowRebind() end
        end
    elseif event == "CHAT_MSG_CHANNEL_NOTICE" then
        if filtersRegistered then QueueChannelSync() end
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        if filtersRegistered then ScheduleSync(1.0) end
    elseif event == "UPDATE_CHAT_WINDOWS" then
        adCacheDirty = true
        if filtersRegistered then QueueWindowRebind() end
    end
end)
