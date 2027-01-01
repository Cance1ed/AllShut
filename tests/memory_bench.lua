-- Memory benchmark: how much Lua memory AllShut allocates per chat event.
-- Needs a real Lua 5.1 garbage collector, so it runs through
-- tests/memory_bench.js (wasmoon-lua5.1) instead of the fengari test runner.
--
-- The simulated client follows Blizzard_ChatFrameBase 1.60.1: every one of the
-- ten chat frames is registered for CHAT_MSG_CHANNEL, SAY / YELL only reach
-- frames that carry the message group, and arg11 is the line ID.

local ROOT = BENCH_ROOT
local MOCK = BENCH_MOCK
local CORPUS = BENCH_CORPUS
local UIPARENT_CHILDREN = BENCH_UIPARENT_CHILDREN or 1500
local FPS = 60

dofile(MOCK)
local W = AllShutMock
W.Install()

-------------------------------------------------------------------------------
-- Allocation-free client pieces (the mock's own garbage must not be counted)
-------------------------------------------------------------------------------

local clock = 100000
time = function() return math.floor(clock) end
GetTime = function() return clock end

local timerDue, timerFn, timerCount = {}, {}, 0
C_Timer = {
    After = function(delay, fn)
        timerCount = timerCount + 1
        timerDue[timerCount] = clock + (delay or 0)
        timerFn[timerCount] = fn
    end,
}

local function RunTimers()
    local i = 1
    while i <= timerCount do
        if timerDue[i] <= clock then
            local fn = timerFn[i]
            timerDue[i], timerFn[i] = timerDue[timerCount], timerFn[timerCount]
            timerDue[timerCount], timerFn[timerCount] = nil, nil
            timerCount = timerCount - 1
            fn()
        else
            i = i + 1
        end
    end
end

local frames = {}
local realCreateFrame = CreateFrame
CreateFrame = function(...)
    local f = realCreateFrame(...)
    frames[#frames + 1] = f
    return f
end

local function RunFrame()
    clock = clock + 1 / FPS
    RunTimers()
    for i = 1, #frames do
        local f = frames[i]
        local fn = f._scripts.OnUpdate
        if fn and f._shown ~= false then fn(f, 1 / FPS) end
    end
end

local function RunSeconds(s)
    for _ = 1, math.floor(s * FPS + 0.5) do RunFrame() end
end

-------------------------------------------------------------------------------
-- UIParent children and a pooled bubble set with an EllesmereUI-style skin
-------------------------------------------------------------------------------

local children = {}
local function AnchorStub() return "CENTER", UIParent, "CENTER", 0, 0 end
local function No() return false end
for i = 1, UIPARENT_CHILDREN do
    children[i] = { GetPoint = AnchorStub, IsForbidden = No, IsShown = No }
end
UIParent.GetChildren = function() return unpack(children) end
UIParent.GetNumChildren = function() return #children end

local POOL, BUBBLE_LIFE = 8, 6
local pool, poolNext = {}, 0
local function NewPooledBubble()
    local font = { text = "" }
    function font:GetObjectType() return "FontString" end
    function font:GetText() return self.text end
    local child = { String = font, shown = true, alpha = 1 }
    function child:GetRegions() return font end
    function child:GetChildren() end
    function child:IsForbidden() return false end
    function child:IsShown() return self.shown end
    function child:Show() self.shown = true end
    function child:Hide() self.shown = false end
    function child:SetAlpha(a) self.alpha = a end
    function child:GetAlpha() return self.alpha end
    local outer = { shown = false, alpha = 1, onShow = {}, onHide = {}, expires = 0 }
    function outer:GetChildren() return child end
    function outer:GetNumChildren() return 1 end
    function outer:GetRegions() end
    function outer:IsForbidden() return false end
    function outer:IsShown() return self.shown end
    function outer:SetAlpha(a) self.alpha = a end
    function outer:GetAlpha() return self.alpha end
    function outer:HookScript(kind, fn)
        local list = kind == "OnShow" and self.onShow or self.onHide
        list[#list + 1] = fn
    end
    function outer:Show()
        if self.shown then return end
        self.shown = true
        for i = 1, #self.onShow do self.onShow[i](self) end
    end
    function outer:Hide()
        if not self.shown then return end
        self.shown = false
        for i = 1, #self.onHide do self.onHide[i](self) end
    end
    local overlay = { outer = outer, shown = false }
    function overlay:IsForbidden() return false end
    function overlay:IsShown() return self.shown end
    function overlay:Show() self.shown = true end
    function overlay:Hide() self.shown = false end
    function overlay:GetPoint() return "CENTER", child, "CENTER", 0, 0 end
    children[#children + 1] = overlay
    outer:HookScript("OnShow", function() overlay:Show() end)
    outer:HookScript("OnHide", function() overlay:Hide() end)
    return { outer = outer, child = child, font = font, overlay = overlay }
end
for i = 1, POOL do pool[i] = NewPooledBubble() end

C_ChatBubbles = {
    GetAllChatBubbles = function()
        local list = {}
        for i = 1, POOL do
            if pool[i].outer.expires > clock then list[#list + 1] = pool[i].outer end
        end
        return list
    end,
}

local function SpawnBubble(text)
    poolNext = poolNext % POOL + 1
    local b = pool[poolNext]
    b.outer:Hide()
    b.font.text = text
    b.outer.expires = clock + BUBBLE_LIFE
    b.outer:Show()
end

local leaked = 0
local function CountVisibleBubbles()
    local n = 0
    for i = 1, POOL do
        local b = pool[i]
        if b.outer.expires > clock and (b.overlay.shown or (b.outer.shown and b.child.shown)) then
            n = n + 1
        end
    end
    return n
end

-------------------------------------------------------------------------------
-- Chat frames and delivery
-------------------------------------------------------------------------------

collectgarbage("collect") collectgarbage("collect")
local beforeLoad = collectgarbage("count")
W.LoadAddon(ROOT)
RunSeconds(5)
collectgarbage("collect") collectgarbage("collect")
local loadedKB = collectgarbage("count") - beforeLoad

local chatFrames = {}
for id = 1, 10 do
    local win = W.windows[id]
    if win then
        chatFrames[id] = win.frame
    else
        chatFrames[id] = { channelList = {}, zoneChannelList = {}, GetID = function() return id end }
    end
end
local sayFrames = { chatFrames[1], chatFrames[4], chatFrames[5] }

local lineID = 0
local shownCount, adCount = 0, 0
local function Deliver(event, msg, sender, channel, channelLabel)
    lineID = lineID + 1
    local isChannel = event == "CHAT_MSG_CHANNEL"
    local list = isChannel and chatFrames or sayFrames
    local filters = W.filters[event]
    for i = 1, #list do
        local frame = list[i]
        local hidden = false
        for j = 1, #filters do
            hidden = filters[j](frame, event, msg, sender, "", channelLabel or "", "", "",
                0, 5, channel or "", 0, lineID, "Player-1-0001", 0)
            if hidden then break end
        end
        if not hidden then
            if frame == chatFrames[5] then adCount = adCount + 1
            elseif frame == chatFrames[1] then shownCount = shownCount + 1 end
        end
    end
end

-------------------------------------------------------------------------------
-- Messages: the players' real lines from tests/corpus.lua, made unique
-------------------------------------------------------------------------------

local corpus = dofile(CORPUS)
local ads, ordinary = {}, {}
local opts = { enchant = true, water = true, lock = true, buffRequest = true }
for i = 1, #corpus do
    local body = corpus[i].body
    local bucket = AllShutCore.Classify(body, opts).ad and ads or ordinary
    bucket[#bucket + 1] = { body = body, who = corpus[i].who }
end

local function Build(bucket, count, tag)
    local out = {}
    for i = 1, count do
        local src = bucket[(i - 1) % #bucket + 1]
        out[i] = { body = src.body .. tag .. i, who = src.who .. tag .. (i % 97) }
    end
    return out
end

local function Measure(fn)
    collectgarbage("collect") collectgarbage("collect")
    local retained0 = collectgarbage("count")
    collectgarbage("stop")
    local a = collectgarbage("count")
    fn()
    local b = collectgarbage("count")
    collectgarbage("restart")
    collectgarbage("collect") collectgarbage("collect")
    return b - a, collectgarbage("count") - retained0
end

local results = {}
local function Report(key, value) results[#results + 1] = string.format("%s=%.3f", key, value) end

Report("loaded_kb", loadedKB)
Report("corpus_ads", #ads)
Report("corpus_ordinary", #ordinary)

do -- ordinary channel chat
    local N = 400
    local list = Build(ordinary, N, "甲")
    local total = Measure(function()
        for i = 1, N do Deliver("CHAT_MSG_CHANNEL", list[i].body, list[i].who, "综合", "1. 综合") end
    end)
    Report("ordinary_channel_kb_per_msg", total / N)
end

do -- channel ads
    local N = 400
    local list = Build(ads, N, "乙")
    local total = Measure(function()
        for i = 1, N do Deliver("CHAT_MSG_CHANNEL", list[i].body, list[i].who, "综合", "1. 综合") end
    end)
    Report("ad_channel_kb_per_msg", total / N)
end

do -- yelled ads with bubbles, one every three seconds
    local N = 60
    local list = Build(ads, N, "丙")
    RunSeconds(10)
    local total = Measure(function()
        for i = 1, N do
            Deliver("CHAT_MSG_YELL", list[i].body, list[i].who)
            SpawnBubble(list[i].body)
            RunSeconds(3)
            leaked = leaked + CountVisibleBubbles()
        end
    end)
    Report("ad_yell_kb_per_msg", total / N)
    Report("ad_bubbles_left_visible", leaked)
end

do -- standing in a city with no chat at all
    RunSeconds(15)
    local total = Measure(function() RunSeconds(60) end)
    Report("idle_city_kb_per_min", total)
end

do -- fourteen busy minutes: 3 channel lines a second, a third of them ads,
   -- plus one yelled ad every four seconds
    local SECONDS = 14 * 60
    local perSecond = 3
    local nAds = SECONDS + math.floor(SECONDS / 4) + 2
    local adList = Build(ads, nAds, "丁")
    local ordList = Build(ordinary, SECONDS * (perSecond - 1) + 2, "戊")
    local a, o = 0, 0
    local total, retained = Measure(function()
        for s = 1, SECONDS do
            a = a + 1
            Deliver("CHAT_MSG_CHANNEL", adList[a].body, adList[a].who, "综合", "1. 综合")
            for _ = 1, perSecond - 1 do
                o = o + 1
                Deliver("CHAT_MSG_CHANNEL", ordList[o].body, ordList[o].who, "综合", "1. 综合")
            end
            if s % 4 == 0 then
                a = a + 1
                Deliver("CHAT_MSG_YELL", adList[a].body, adList[a].who)
                SpawnBubble(adList[a].body)
            end
            RunSeconds(1)
        end
    end)
    Report("busy14_total_mb", total / 1024)
    Report("busy14_mb_per_min", total / 1024 / 14)
    Report("busy14_retained_kb", retained)
end

Report("lines_shown_in_general", shownCount)
Report("lines_in_ad_tab", adCount)
BENCH_RESULT = table.concat(results, "\n")
