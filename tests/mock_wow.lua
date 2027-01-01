-- A small offline mock of the WoW client pieces AllShut.lua uses.
-- It is intentionally self-contained so the addon flow can be exercised
-- without launching the game. API shapes mirror what the live 12.x/_forever_
-- client exposes (GetChatWindowInfo, AddChatWindowMessages/Channel,
-- ChatFrameUtil filters, FCF_OpenNewWindow, ...).

local unpack = table.unpack or unpack

local M = {
    now = 1000,       -- simulated epoch seconds (time())
    getTime = 1000,   -- simulated monotonic client time (GetTime())
    timers = {},
    frames = {},      -- every frame made by CreateFrame, for OnUpdate
    events = {},
    filters = {},
    windows = {},
    joinedChannels = {},
    printed = {},
    options = {},
    bubbles = {},
    uiparentChildren = {},
    bubblesForbidden = false,
    bubbleDisplayText = nil,
    zone = "铁炉堡",   -- GetZoneText(); capital city by default for bubble tests
    chatLocked = false, -- chat text is kept from addons (boss fights, instances)
}

local function noop() end

-------------------------------------------------------------------------------
-- Widgets
-------------------------------------------------------------------------------

local Widget = {}
Widget.__index = Widget

local function IsShownGeneric(self) return self._shown ~= false end
local function ShowGeneric(self)
    local was = self._shown
    self._shown = true
    if not was and self._scripts.OnShow then self._scripts.OnShow(self) end
end
local function HideGeneric(self)
    local was = self._shown
    self._shown = false
    if was and self._scripts.OnHide then self._scripts.OnHide(self) end
end

function Widget:SetScript(kind, fn) self._scripts[kind] = fn end
function Widget:GetScript(kind) return self._scripts[kind] end
function Widget:HookScript(kind, fn)
    local old = self._scripts[kind]
    self._scripts[kind] = function(...)
        if old then old(...) end
        fn(...)
    end
end
function Widget:GetName() return self._name end
function Widget:GetParent() return self._parent end
function Widget:SetPoint(...) self._points = { ... } end
function Widget:SetSize(w, h) self._w, self._h = w, h end
function Widget:GetWidth() return self._w or 0 end
function Widget:GetHeight() return self._h or 0 end
function Widget:SetWidth(w) self._w = w end
function Widget:SetHeight(h) self._h = h end
function Widget:SetAlpha(a) self._alpha = a end
function Widget:GetAlpha() return self._alpha or 1 end
function Widget:SetShown(shown) if shown then self:Show() else self:Hide() end end
function Widget:SetAtlas(atlas) self._atlas = atlas end

local function NewWidget(kind, name, parent, template)
    local w = setmetatable({
        _kind = kind, _name = name, _parent = parent, _template = template,
        _scripts = {}, _shown = true,
    }, Widget)
    if kind == "Button" or kind == "CheckButton" then
        w._enabled, w._checked = true, false
        function w:SetEnabled(v) self._enabled = v and true or false end
        function w:IsEnabled() return self._enabled end
        function w:SetText(t) self._text = t end
        function w:GetText() return self._text end
        function w:SetChecked(v) self._checked = v and true or false end
        function w:GetChecked() return self._checked end
    elseif kind == "EditBox" then
        w._text = ""
        function w:SetText(t) self._text = t or "" end
        function w:GetText() return self._text end
        function w:HasFocus() return self._focus == true end
        function w:ClearFocus()
            local had = self._focus
            self._focus = false
            if had and self._scripts.OnEditFocusLost then self._scripts.OnEditFocusLost(self) end
        end
        function w:SetFocus() self._focus = true end
    elseif kind == "FontString" then
        w._text = ""
        function w:SetText(t) self._text = tostring(t or "") end
        function w:GetText() return self._text end
        function w:SetTextColor(r, g, b) self._color = { r, g, b } end
    end
    -- Cosmetic methods become harmless no-ops.
    setmetatable(w, {
        __index = function(t, k)
            if Widget[k] then return Widget[k] end
            if k == "Show" then return ShowGeneric end
            if k == "Hide" then return HideGeneric end
            if k == "IsShown" then return IsShownGeneric end
            return noop
        end,
    })
    return w
end

-- The parts of Blizzard templates that the options panel works with.
local function AddTemplateParts(w, template)
    if template == "InputBoxTemplate" then
        w.Left, w.Right = NewWidget("Texture", nil, w), NewWidget("Texture", nil, w)
        w.Middle = NewWidget("Texture", nil, w)
    elseif template == "MinimalSliderWithSteppersTemplate" then
        local callbacks = {}
        function w:Init(value, low, high, steps, formatters)
            self._value, self._low, self._high, self._formatters = value, low, high, formatters
        end
        function w:SetValue(value)
            value = math.max(self._low, math.min(self._high, value))
            if value == self._value then return end
            self._value = value
            for owner, fn in pairs(callbacks) do fn(owner, value) end
        end
        function w:GetLabel()
            return self._formatters[MinimalSliderWithSteppersMixin.Label.Right](self._value)
        end
        function w:RegisterCallback(event, fn, owner)
            assert(event == "OnValueChanged", "unknown slider event")
            callbacks[owner] = fn
        end
        function w:SetEnabled(v) self._enabled = v end
    end
end

function M.CreateFrame(kind, name, parent, template)
    local w = NewWidget(kind, name, parent, template)
    if name then _G[name] = w end
    M.frames[#M.frames + 1] = w
    AddTemplateParts(w, template)
    function w:CreateFontString() return NewWidget("FontString", nil, self) end
    function w:CreateTexture() return NewWidget("Texture", nil, self) end
    if kind == "Frame" then
        function w:RegisterEvent(ev)
            M.events[ev] = M.events[ev] or {}
            table.insert(M.events[ev], self)
        end
        function w:UnregisterEvent(ev)
            local list = M.events[ev]
            if list then
                for i = #list, 1, -1 do if list[i] == self then table.remove(list, i) end end
            end
        end
        function w:UnregisterAllEvents() end
    end
    return w
end

-- What adding or removing a message group does to the events of a chat frame.
local function RegisterGroup(frame, group)
    for _, event in ipairs(ChatTypeGroup[group]) do frame:RegisterEvent(event) end
end

local function UnregisterGroup(frame, group)
    for _, event in ipairs(ChatTypeGroup[group]) do frame:UnregisterEvent(event) end
end

function M.FireEvent(event, ...)
    if event == "UPDATE_CHAT_WINDOWS" then
        -- Every chat frame registers its saved message groups again.
        for _, win in pairs(M.windows) do
            for group in pairs(win.groups) do RegisterGroup(win.frame, group) end
        end
    end
    local list = M.events[event] or {}
    local copy = {}
    for i = 1, #list do copy[i] = list[i] end
    for i = 1, #copy do
        local f = copy[i]
        local fn = f._scripts and f._scripts.OnEvent
        if fn then fn(f, event, ...) end
    end
end

-------------------------------------------------------------------------------
-- Timers / clock
-------------------------------------------------------------------------------

function M.C_TimerAfter(delay, fn)
    table.insert(M.timers, { due = M.now + (delay or 0), fn = fn, seq = #M.timers + 1 })
end

-- One rendered frame: OnUpdate of every shown frame.
function M.RunFrame(dt)
    for i = 1, #M.frames do
        local f = M.frames[i]
        if f._scripts.OnUpdate and f._shown then f._scripts.OnUpdate(f, dt or 0) end
    end
end

-- Moves the clock, runs the timers that are due and renders one frame.
function M.Advance(dt)
    M.now = M.now + dt
    M.getTime = M.getTime + dt
    local ran = true
    while ran do
        ran = false
        local bestIndex, bestDue
        for i = 1, #M.timers do
            local t = M.timers[i]
            if t.due <= M.now + 1e-9 and (not bestDue or t.due < bestDue or (t.due == bestDue and t.seq < M.timers[bestIndex].seq)) then
                bestDue = t.due
                bestIndex = i
            end
        end
        if bestIndex then
            local t = table.remove(M.timers, bestIndex)
            ran = true
            t.fn()
        end
    end
    M.RunFrame(dt)
end

function M.FlushTimers()
    local guard = 0
    while #M.timers > 0 and guard < 100 do
        guard = guard + 1
        local bestIndex, bestDue = 1, M.timers[1].due
        for i = 2, #M.timers do
            if M.timers[i].due < bestDue then bestIndex, bestDue = i, M.timers[i].due end
        end
        local t = table.remove(M.timers, bestIndex)
        if t.due > M.now then
            local step = t.due - M.now
            M.now = t.due
            M.getTime = M.getTime + step
        end
        t.fn()
    end
end

-------------------------------------------------------------------------------
-- Chat windows
-------------------------------------------------------------------------------

local function JoinedZone(name)
    for i = 1, #M.joinedChannels do
        if M.joinedChannels[i].name == name then return M.joinedChannels[i].zone end
    end
    return nil
end

local function UpdateFrameChannels(win)
    if not win.frame then return end
    local list = {}
    for name in pairs(win.channels) do list[#list + 1] = name end
    table.sort(list)
    win.frame.channelList = list
end

local function NewChatFrame(id)
    local cf = {
        _id = id,
        channelList = {},
        added = {},
        registered = { CHAT_MSG_CHANNEL = true, CHAT_MSG_COMMUNITIES_CHANNEL = true },
    }
    function cf:GetID() return self._id end
    function cf:RegisterEvent(event) self.registered[event] = true end
    function cf:UnregisterEvent(event) self.registered[event] = nil end
    function cf:IsEventRegistered(event) return self.registered[event] == true end
    function cf:AddMessage(text, r, g, b)
        table.insert(self.added, { text = text, r = r, g = g, b = b })
    end
    return cf
end

function M.AddWindow(id, name, docked, groups, channels)
    local win = {
        id = id, active = true, name = name, docked = docked, shown = (id == 1) and 1 or 0,
        locked = 1, groups = groups or {}, channels = channels or {},
        lines = {},
        frame = _G["ChatFrame" .. id] or NewChatFrame(id),   -- the client reuses its frames
    }
    win.frame.messageTypeList = win.groups
    for group in pairs(win.groups) do RegisterGroup(win.frame, group) end
    UpdateFrameChannels(win)
    -- Mirror ChatFrameMixin:AddChannel / RemoveChannel on the frame itself.
    function win.frame:AddChannel(name)
        local zone = JoinedZone(name)
        if zone == nil then return nil end
        if win.channels[name] == nil then
            win.channels[name] = zone
            UpdateFrameChannels(win)
        end
        return zone
    end
    function win.frame:RemoveChannel(name)
        win.channels[name] = nil
        UpdateFrameChannels(win)
    end
    function win.frame:AddMessageGroup(group)
        win.groups[group] = true
        RegisterGroup(self, group)
    end
    function win.frame:RemoveMessageGroup(group)
        win.groups[group] = nil
        UnregisterGroup(self, group)
    end
    M.windows[id] = win
    _G["ChatFrame" .. id] = win.frame
    return win
end

local function NextFreeWindowID()
    for id = 4, 10 do
        if not M.windows[id] or not M.windows[id].active then return id end
    end
    return nil
end

local function MaxDockedIndex()
    local max = 1
    for id, win in pairs(M.windows) do
        if win.active and win.docked and win.docked > max then max = win.docked end
    end
    return max
end

function M.FCF_OpenNewWindow(name, noDefaultChannels)
    local id = NextFreeWindowID()
    if not id then return nil end
    local groups = {}
    if not noDefaultChannels then groups.CHANNEL = true end
    local win = M.AddWindow(id, name or ("Window " .. id), MaxDockedIndex() + 1, groups, {})
    win.shown = 1
    win.selected = true
    M.FireEvent("UPDATE_CHAT_WINDOWS")
    return win.frame, id
end

function M.FCF_SetWindowName(frame, name)
    for _, win in pairs(M.windows) do
        if win.frame == frame then win.name = name end
    end
end

function M.SetChatWindowName(id, name)
    local win = M.windows[id]
    if win then win.name = name end
end

function M.SetChatWindowDocked(id, dockIndex)
    local win = M.windows[id]
    if not win then return end
    if dockIndex and dockIndex > 0 then
        win.docked = dockIndex
        win.active = true
    else
        win.docked = 0
    end
end

function M.SetChatWindowShown(id, shown)
    local win = M.windows[id]
    if win then win.shown = shown and 1 or 0 end
end

function M.GetChatWindowInfo(id)
    local win = M.windows[id]
    if not win or not win.active then
        return "", 0, 0, 0, 0, 0, 0, 0, 0, 0
    end
    return win.name, 14, 0, 0, 0, 0.25, win.shown or 0, win.locked or 0, win.docked or 0, 0
end

function M.FCF_IsChatWindowIndexActive(id)
    return M.windows[id] ~= nil and M.windows[id].active == true
end

function M.FCF_GetNextOpenChatWindowIndex()
    return NextFreeWindowID()
end

function M.GetChatWindowMessages(id)
    local win = M.windows[id]
    if not win then return end
    local out = {}
    for g in pairs(win.groups) do out[#out + 1] = g end
    table.sort(out)
    return unpack(out)
end

function M.AddChatWindowMessages(id, group)
    local win = M.windows[id]
    if win then win.groups[group] = true end
end

function M.RemoveChatWindowMessages(id, group)
    local win = M.windows[id]
    if win then win.groups[group] = nil end
end

function M.ChatFrame_AddMessageGroup(frame, group) frame:AddMessageGroup(group) end
function M.ChatFrame_RemoveMessageGroup(frame, group) frame:RemoveMessageGroup(group) end

function M.GetChatWindowChannels(id)
    local win = M.windows[id]
    if not win then return end
    local names = {}
    for name in pairs(win.channels) do names[#names + 1] = name end
    table.sort(names)
    local out = {}
    for i = 1, #names do
        out[#out + 1] = names[i]
        out[#out + 1] = win.channels[names[i]] or 0
    end
    return unpack(out)
end

function M.AddChatWindowChannel(id, name)
    local win = M.windows[id]
    if not win or not win.active then return nil end
    local zone = JoinedZone(name)
    if zone == nil then return nil end
    win.channels[name] = zone
    UpdateFrameChannels(win)
    return zone
end

function M.RemoveChatWindowChannel(id, name)
    local win = M.windows[id]
    if not win then return end
    win.channels[name] = nil
    UpdateFrameChannels(win)
end

function M.ChatFrame_AddChannel(frame, name)
    for _, win in pairs(M.windows) do
        if win.frame == frame then
            local zone = JoinedZone(name)
            if zone ~= nil then win.channels[name] = zone end
            UpdateFrameChannels(win)
        end
    end
end

function M.ChatFrame_RemoveChannel(frame, name)
    for _, win in pairs(M.windows) do
        if win.frame == frame then
            win.channels[name] = nil
            UpdateFrameChannels(win)
        end
    end
end

function M.GetChannelList()
    local out = {}
    for i = 1, #M.joinedChannels do
        local c = M.joinedChannels[i]
        out[#out + 1] = c.id
        out[#out + 1] = c.name
        out[#out + 1] = c.zone or 0
    end
    return unpack(out)
end

-------------------------------------------------------------------------------
-- Message filters + delivery
-------------------------------------------------------------------------------

function M.ChatFrameUtil_AddMessageEventFilter(event, fn)
    M.filters[event] = M.filters[event] or {}
    table.insert(M.filters[event], fn)
end

function M.ChatFrameUtil_RemoveMessageEventFilter(event, fn)
    local list = M.filters[event]
    if not list then return end
    for i = #list, 1, -1 do if list[i] == fn then table.remove(list, i) end end
end

--- Deliver one chat event through the filters and record what every active
-- window would actually display.
-- @return table of { window = win, msg = displayed text } for displayed frames
local function BubbleFont(text)
    local font = { _text = text }
    function font:GetObjectType() return "FontString" end
    function font:GetText() return self._text end
    return font
end

-- Add a simulated engine chat bubble (outer frame with no regions + one child
-- carrying the FontString as .String, see ChatBubbleTemplates.xml).
function M.AddBubble(text, forbidden)
    local shown = M.bubbleDisplayText and M.bubbleDisplayText(text) or text
    local font = BubbleFont(shown)
    local child = { String = font, _shown = true, _hideCount = 0, _showCount = 0, _alpha = 1 }
    function child:GetRegions() return font end
    function child:GetObjectType() return "Frame" end
    function child:IsForbidden() return false end
    function child:IsShown() return self._shown end
    function child:SetAlpha(a) self._alpha = a end
    function child:GetAlpha() return self._alpha end
    function child:Hide()
        self._shown = false
        self._hideCount = self._hideCount + 1
    end
    function child:Show()
        self._shown = true
        self._showCount = self._showCount + 1
    end
    local outer = {
        _child = child, _forbidden = forbidden and true or false,
        _shown = true, _hideCount = 0, _showCount = 0, _alpha = 1,
        _scripts = {},
    }
    function outer:GetChildren() return child end
    function outer:GetRegions() end
    function outer:GetObjectType() return "Frame" end
    function outer:IsForbidden() return self._forbidden end
    function outer:IsShown() return self._shown end
    function outer:SetAlpha(a) self._alpha = a end
    function outer:GetAlpha() return self._alpha end
    function outer:HookScript(kind, fn)
        local old = self._scripts[kind]
        self._scripts[kind] = function(...)
            if old then old(...) end
            fn(...)
        end
    end
    function outer:Hide()
        local was = self._shown
        self._shown = false
        self._hideCount = self._hideCount + 1
        if was and self._scripts.OnHide then self._scripts.OnHide(self) end
    end
    function outer:Show()
        local was = self._shown
        self._shown = true
        self._showCount = self._showCount + 1
        if not was and self._scripts.OnShow then self._scripts.OnShow(self) end
    end
    -- Simulated EllesmereUI-style skin overlay: a UIParent child anchored to
    -- the Blizzard bubble child and carrying .outer = outer. On real Ellesmere
    -- it normally hides on outer OnHide, but it can be drawn late after the
    -- outer was already hidden, so AllShut also scans and hides it directly.
    local overlay = {
        outer = outer, _shown = true, _hideCount = 0, _showCount = 0,
    }
    function overlay:IsForbidden() return false end
    function overlay:IsShown() return self._shown end
    function overlay:GetPoint() return "CENTER", child, "CENTER", 0, 0 end
    function overlay:Hide()
        self._shown = false
        self._hideCount = self._hideCount + 1
    end
    function overlay:Show()
        self._shown = true
        self._showCount = self._showCount + 1
    end
    table.insert(M.uiparentChildren, overlay)

    local bubble = {
        outer = outer, child = child, font = font, overlay = overlay,
        text = shown, forbidden = forbidden and true or false,
    }
    table.insert(M.bubbles, bubble)
    return bubble
end

-- Starts or ends the state in which chat text is secret. The client announces
-- it before it starts and after it has ended.
function M.LockChat(locked)
    local kind, state = Enum.AddOnRestrictionType.Chat, Enum.AddOnRestrictionState
    if not locked then M.chatLocked = false end
    M.FireEvent("ADDON_RESTRICTION_STATE_CHANGED", kind, locked and state.Activating or state.Inactive)
    M.chatLocked = locked
end

function M.Deliver(event, msg, sender, channelName)
    -- Separate delivers represent separate incoming chat events, one second
    -- apart on the client clock; all frame callbacks of ONE deliver share the
    -- same GetTime() tick.
    M.getTime = M.getTime + 1
    if event == "CHAT_MSG_SAY" or event == "CHAT_MSG_YELL" then
        -- The engine creates a bubble for every say/yell before addons can
        -- react; bubble add-ons hide it on the next frame via C_ChatBubbles.
        M.AddBubble(msg, M.bubblesForbidden)
    end
    local displayed = {}
    local eventType = event:gsub("^CHAT_MSG_", "")
    for id = 1, 10 do
        local win = M.windows[id]
        if win and win.active and win.frame:IsEventRegistered(event) then
            local hidden, replacement = false, nil
            -- Addon filters are skipped for secret text.
            local list = not M.chatLocked and M.filters[event] or {}
            local zoneID = (channelName and JoinedZone(channelName)) or 0
            for i = 1, #list do
                -- Match the real event argument layout after msg:
                -- sender(1), language(2), channelName(3), playerName2(4),
                -- flags(5), zoneChannelID(6), channelIndex(7), baseName(8)
                local r1, r2 = list[i](win.frame, event, msg, sender, "通用语",
                    channelName and ("5. " .. channelName) or sender, "Player-2", 0,
                    zoneID, 5, channelName or "", "", 0, 0)
                if r1 == true then hidden = true; break end
                if r1 == false and type(r2) == "string" then replacement = r2 end
            end
            if not hidden then
                -- Channel chat reaches every frame, which checks its channel list.
                local isChannel = eventType == "CHANNEL" or eventType == "COMMUNITIES_CHANNEL"
                if not isChannel or (channelName and win.channels[channelName]) then
                    local line = {
                        event = event, sender = sender, msg = replacement or msg,
                        channel = channelName,
                    }
                    table.insert(win.lines, line)
                    displayed[#displayed + 1] = { win = win, msg = line.msg }
                end
            end
        end
    end
    return displayed
end

function M.LinesOf(id)
    local win = M.windows[id]
    return win and win.lines or {}
end

function M.ClearLines()
    for _, win in pairs(M.windows) do win.lines = {} end
end

-------------------------------------------------------------------------------
-- Install globals and boot the mock client
-------------------------------------------------------------------------------

function M.Install()
    _G.CreateFrame = M.CreateFrame
    _G.AllShutCore = nil
    _G.AdTidyCore = nil
    _G.AllShutDB = nil
    _G.AdTidyDB = nil
    _G.UIParent = NewWidget("Frame", "UIParent", nil)
    M.uiparentChildren = {}
    _G.UIParent.GetChildren = function(self)
        return unpack(M.uiparentChildren)
    end
    _G.UIParent.GetNumChildren = function(self) return #M.uiparentChildren end
    _G.UISpecialFrames = {}
    _G.SlashCmdList = {}
    _G.GameFontHighlight = {}
    _G.GameFontNormal = {}
    _G.PlaySound = noop
    _G.SOUNDKIT = {}
    _G.C_AddOns = { GetAddOnMetadata = function() return "0.0.0" end }
    _G.Enum = {
        AddOnRestrictionType = { Combat = 0, Encounter = 1, ChallengeMode = 2, PvPMatch = 3, Map = 4, Chat = 5 },
        AddOnRestrictionState = { Inactive = 0, Activating = 1, Active = 2 },
    }
    M.chatLocked = false
    _G.C_ChatInfo = { InChatMessagingLockdown = function() return M.chatLocked end }
    -- The emotes are bundled with SAY here, as in some client builds.
    _G.ChatTypeGroup = {
        SAY = { "CHAT_MSG_SAY", "CHAT_MSG_EMOTE", "CHAT_MSG_TEXT_EMOTE" },
        YELL = { "CHAT_MSG_YELL" }, CHANNEL = { "CHAT_MSG_CHANNEL_NOTICE" },
        PARTY = { "CHAT_MSG_PARTY" }, RAID = { "CHAT_MSG_RAID" }, GUILD = { "CHAT_MSG_GUILD" },
        WHISPER = { "CHAT_MSG_WHISPER" }, SYSTEM = { "CHAT_MSG_SYSTEM" },
    }
    _G.MinimalSliderWithSteppersMixin = {
        Label = { Left = 1, Right = 2, Top = 3, Min = 4, Max = 5 },
        Event = { OnValueChanged = "OnValueChanged" },
    }
    _G.CreateMinimalSliderFormatter = function(label, format) return format end
    _G.Constants = { ChatFrameConstants = { MaxChatWindows = 10 } }
    _G.issecretvalue = function() return false end
    _G.strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
    _G.time = function() return M.now end
    _G.GetTime = function() return M.getTime end
    M.zone = "铁炉堡"
    _G.GetZoneText = function() return M.zone end
    _G.C_Timer = { After = M.C_TimerAfter }

    _G.FCF_OpenNewWindow = M.FCF_OpenNewWindow
    _G.FCF_SetWindowName = M.FCF_SetWindowName
    _G.FCF_IsChatWindowIndexActive = M.FCF_IsChatWindowIndexActive
    _G.FCF_GetNextOpenChatWindowIndex = M.FCF_GetNextOpenChatWindowIndex
    _G.SetChatWindowName = M.SetChatWindowName
    _G.SetChatWindowDocked = M.SetChatWindowDocked
    _G.SetChatWindowShown = M.SetChatWindowShown
    _G.GetChatWindowInfo = M.GetChatWindowInfo
    _G.GetChatWindowMessages = M.GetChatWindowMessages
    _G.AddChatWindowMessages = M.AddChatWindowMessages
    _G.RemoveChatWindowMessages = M.RemoveChatWindowMessages
    _G.GetChatWindowChannels = M.GetChatWindowChannels
    _G.AddChatWindowChannel = M.AddChatWindowChannel
    _G.RemoveChatWindowChannel = M.RemoveChatWindowChannel
    _G.ChatFrame_AddMessageGroup = M.ChatFrame_AddMessageGroup
    _G.ChatFrame_RemoveMessageGroup = M.ChatFrame_RemoveMessageGroup
    _G.ChatFrame_AddChannel = M.ChatFrame_AddChannel
    _G.ChatFrame_RemoveChannel = M.ChatFrame_RemoveChannel
    _G.GetChannelList = M.GetChannelList
    _G.ChatFrameUtil = {
        AddMessageEventFilter = M.ChatFrameUtil_AddMessageEventFilter,
        RemoveMessageEventFilter = M.ChatFrameUtil_RemoveMessageEventFilter,
    }
    _G.C_ChatBubbles = {
        GetAllChatBubbles = function(includeForbidden)
            local list = {}
            for i = 1, #M.bubbles do list[i] = M.bubbles[i].outer end
            return list
        end,
    }

    _G.DEFAULT_CHAT_FRAME = {
        messages = {},
        AddMessage = function(self, text)
            table.insert(self.messages, text)
            table.insert(M.printed, text)
        end,
    }

    M.joinedChannels = {
        { id = 1, name = "综合", zone = 1 },
        { id = 2, name = "交易", zone = 2 },
        { id = 3, name = "本地防务", zone = 22 },
        { id = 4, name = "公会招募", zone = 46 },
        { id = 5, name = "喊", zone = 0 },
        { id = 6, name = "互助切位面", zone = 0 },
    }

    for id = 1, 10 do _G["ChatFrame" .. id] = nil end
    local mainChannels = {}
    for i = 1, #M.joinedChannels do
        mainChannels[M.joinedChannels[i].name] = M.joinedChannels[i].zone
    end
    M.AddWindow(1, "综合", 1, {
        CHANNEL = true, SAY = true, YELL = true, GUILD = true, PARTY = true,
        RAID = true, WHISPER = true, SYSTEM = true,
    }, mainChannels)
    M.AddWindow(4, "Party", 2, {
        SAY = true, YELL = true, PARTY = true, RAID = true, GUILD = true,
        WHISPER = true, SYSTEM = true,
    }, {})
end

function M.LoadAddon(addonRoot)
    addonRoot = addonRoot or "."
    _G.AllShutCore = nil
    _G.AllShutDB = nil
    -- Intentionally keep _G.AdTidyDB: the legacy SavedVariables migration
    -- test seeds it before loading so InitDB can copy it into AllShutDB.
    dofile(addonRoot .. "/AllShut_Core.lua")
    local chunk = assert(loadfile(addonRoot .. "/AllShut.lua"))
    chunk("AllShut", {})
    M.FireEvent("ADDON_LOADED", "AllShut")
    M.FireEvent("PLAYER_LOGIN")
    M.FlushTimers()
end

_G.AllShutMock = M
return M
