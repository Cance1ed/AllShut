-- Offline integration tests for AllShut.lua using tests/mock_wow.lua.
-- Run: node tests/run_tests.js  (or any Lua interpreter with ALLSHUT_ROOT set)

local root = os.getenv("ALLSHUT_ROOT")
if not root or root == "" then root = "." end
dofile(root .. "/tests/mock_wow.lua")
local W = AllShutMock
assert(W, "mock_wow.lua should return the mock table")

local passed, failed = 0, 0
local function check(cond, label, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL: " .. label .. (detail and ("\n      " .. tostring(detail)) or ""))
    end
end
local function eq(actual, expected, label)
    check(actual == expected, label,
        "expected [" .. tostring(expected) .. "], got [" .. tostring(actual) .. "]")
end

local function Count(tbl)
    local n = 0
    for _ in pairs(tbl) do n = n + 1 end
    return n
end

local function AdLines()
    return W.LinesOf(5)
end

local function LastAd()
    local l = AdLines()
    return l[#l]
end

local function LastGeneral()
    local l = W.LinesOf(1)
    return l[#l]
end

local function LastParty()
    local l = W.LinesOf(4)
    return l[#l]
end

local function CountPlain(haystack, needle)
    local n, pos = 0, 1
    while true do
        local a, b = string.find(haystack, needle, pos, true)
        if not a then break end
        n = n + 1
        pos = b + 1
    end
    return n
end

local function HasPrinted(pattern)
    for i = 1, #W.printed do
        if tostring(W.printed[i]):find(pattern, 1, true) then return true end
    end
    return false
end

local function CountPrinted(pattern)
    local n = 0
    for i = 1, #W.printed do
        if tostring(W.printed[i]):find(pattern, 1, true) then n = n + 1 end
    end
    return n
end

local function ClickCheck(key)
    local f = _G.AllShutOptionsFrame
    assert(f and f.checks and f.checks[key], "missing checkbox " .. tostring(key))
    local cb = f.checks[key]
    cb:SetChecked(not cb:GetChecked())
    local fn = cb:GetScript("OnClick")
    assert(fn, "checkbox has no OnClick: " .. key)
    fn(cb)
end

local function RunSlash(text)
    local fn = SlashCmdList["ALLSHUT"]
    assert(fn, "slash handler missing")
    fn(text)
end

-------------------------------------------------------------------------------
W.Install()
W.LoadAddon(root)
-------------------------------------------------------------------------------

print("-- window creation and initial configuration")
do
    local win = W.windows[5]
    check(win and win.active, "new chat window created in slot 5")
    eq(win and win.name, "附魔大水", "window name")
    check(win and win.docked and win.docked > 0, "window is docked (has a tab)")
    eq(win and win.docked, 3, "window docked after existing tabs")
    eq(Count(win.groups), 2, "window has exactly two message groups")
    check(win.groups.SAY == true and win.groups.YELL == true, "window groups are SAY + YELL")
    check(not win.groups.CHANNEL, "CHANNEL notice group removed")
    eq(Count(win.channels), 6, "all joined channels subscribed on the ad tab")
    check(win.channels["喊"] ~= nil and win.channels["综合"] ~= nil and win.channels["互助切位面"] ~= nil,
        "custom + standard channels subscribed")
    eq(#(W.filters["CHAT_MSG_CHANNEL"] or {}), 1, "CHANNEL filter registered")
    eq(#(W.filters["CHAT_MSG_YELL"] or {}), 1, "YELL filter registered")
    eq(#(W.filters["CHAT_MSG_SAY"] or {}), 1, "SAY filter registered")
    eq(#(W.filters["CHAT_MSG_EMOTE"] or {}), 1, "EMOTE filter registered")
    eq(#(W.filters["CHAT_MSG_TEXT_EMOTE"] or {}), 1, "TEXT_EMOTE filter registered")
    check(CountPrinted("已创建独立聊天标签") == 1, "first-run announcement printed once")
    local added = W.windows[5] and W.windows[5].frame.added or {}
    check(#added == 2, "two welcome lines added directly into the new tab buffer")
    check(tostring(added[1] and added[1].text):find("标签已就绪", 1, true) ~= nil,
        "welcome line explains the new tab inside the newly selected tab")
    check(type(AllShutDB) == "table" and AllShutDB.enabled == true, "SavedVariables defaults initialized")
    eq(AllShutDB.tabName, "附魔大水", "default tabName stored")
    eq(AllShutDB.cityOnlyBubbles, true, "cityOnlyBubbles defaults to true")
    check(AllShutDB.announced == true, "announcement flag persisted")
end

print("-- routing, suppressing and deduplicating real ads")
do
    W.ClearLines()
    local ad = "只附魔65法伤，价格美丽，要的m"

    -- 1. First shout on custom channel 5 ("喊").
    W.Deliver("CHAT_MSG_CHANNEL", ad, "风 嗷嗷", "喊")
    eq(#AdLines(), 1, "ad moved into the dedicated tab")
    eq(LastAd() and LastAd().msg, ad, "ad text shown in dedicated tab")
    eq(#W.LinesOf(1), 0, "ad suppressed from 综合 (channel message)")
    eq(#W.LinesOf(4), 0, "ad suppressed from Party")

    -- 2. Same shout repeated on yell, trade and say (cross-channel duplicate).
    W.Deliver("CHAT_MSG_YELL", ad, "风 嗷嗷", nil)
    W.Deliver("CHAT_MSG_CHANNEL", ad, "风 嗷嗷", "交易")
    W.Deliver("CHAT_MSG_SAY", ad, "风 嗷嗷", nil)
    eq(#AdLines(), 1, "cross-channel repeats of the same shout are deduplicated")
    eq(#W.LinesOf(1), 0, "cross-channel repeats never leak to 综合")
    eq(#W.LinesOf(4), 0, "cross-channel repeats never leak to Party")
    check(W.printed ~= nil, "sanity")

    -- 3. Different enchanter posting the same text is kept (different person!).
    W.Deliver("CHAT_MSG_CHANNEL", ad, "风 嗷嗷二号", "喊")
    eq(#AdLines(), 2, "same text from different senders is not deduplicated")
    eq(LastAd().sender, "风 嗷嗷二号", "second enchanter recorded")

    -- 4. Raid-icon variants from the same person collapse to one entry.
    local icon1 = "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t良心附魔|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t附魔武器-十字军16G,灼热5G,恢复/启示/洞察|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t项链敏/力/法伤/防|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t披风 5敏/抗|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t胸甲 4属10智/耐|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t腕9力/耐/法/防|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t手套10敏/力/加速鞋子8移速/盾9耐其他MM"
    local icon2 = "{圆形}良心附魔{圆形}附魔武器-十字军16G,灼热5G,恢复/启示/洞察{圆形}项链敏/力/法伤/防{圆形}披风 5敏/抗{圆形}胸甲 4属10智/耐{圆形}腕9力/耐/法/防{圆形}手套10敏/力/加速鞋子8移速/盾9耐其他MM"
    W.Deliver("CHAT_MSG_CHANNEL", icon1, "全天附魔师 全天附魔师", "喊")
    eq(#AdLines(), 3, "icon variant ad moved")
    local line3 = LastAd()
    eq(line3.msg, "良心附魔，附魔武器-十字军16G，灼热5G，恢复/启示/洞察，项链敏/力/法伤/防，披风 5敏/抗，胸甲 4属10智/耐，腕9力/耐/法/防，手套10敏/力/加速鞋子8移速/盾9耐其他MM",
        "raid icon tags converted to clean separators")
    check(not line3.msg:find("|T", 1, true), "raw |T markup stripped from display")
    W.Deliver("CHAT_MSG_CHANNEL", icon2, "全天附魔师 全天附魔师", "交易")
    eq(#AdLines(), 3, "brace-icon variant from same enchanter deduplicated")
    W.Deliver("CHAT_MSG_YELL", icon1, "全天附魔师 全天附魔师", nil)
    eq(#AdLines(), 3, "same icon variant on yell deduplicated")

    -- 5. Truncated copy-paste variant from the same sender within 2 minutes.
    local jiaoli1 = "十字军 65法伤 烈焰 启示 回复 洞察 15 25敏/护腕9防 耐 智 力 敏 精 16法伤 24治疗/手套 采莲15力量 10敏 矿草皮 骑乘/胸 4属性 10耐 智/鞋 7敏 耐 移速/副手6+5/盾9耐 精/项链5敏防力6法11治疗/披风"
    local jiaoli2 = "十字军 65法伤 烈焰 启示 回复 洞察 15 25敏/护腕9防 耐 智 力 敏 精 16法伤 24治疗/手套 采莲15力量 10敏 矿草皮 骑乘/胸 4属性 10耐 智/鞋 7敏 耐 移速/副手6+5/盾9耐 精/项链5敏防力6法11治疗/披风5敏"
    W.Deliver("CHAT_MSG_CHANNEL", jiaoli1, "脚力王 脚力王", "综合")
    eq(#AdLines(), 4, "shorthand enchant ad without 附魔 moved")
    W.Deliver("CHAT_MSG_YELL", jiaoli2, "脚力王 脚力王", nil)
    eq(#AdLines(), 4, "truncated/expanded copy from same enchanter within 2 min deduplicated")

    -- 6. Another enchanter with near-identical copy (different person) is kept.
    local jingjing = "十字军 65法伤 烈焰 启示 回复 洞察 15 25敏/护腕9防 耐 智 力 敏 精 16法伤 24治疗/手套 采莲15力量 10敏 矿草皮 骑乘/胸 4属性 10耐 智/鞋 7敏 耐 移速/副手6+5/盾9耐 精/项链5敏防力6法11治疗/披风5敏"
    W.Deliver("CHAT_MSG_YELL", jingjing, "静静 大掌柜", nil)
    eq(#AdLines(), 5, "near-identical copy from a different enchanter kept")
    eq(#W.LinesOf(1), 0, "yell ads never leak to 综合")
    eq(#W.LinesOf(4), 0, "yell ads never leak to Party")

    -- 7. Water + enchant combined ad via /say (from the screenshot).
    local zha = "大水开门1g，65法强/灼热/启示/洞察/恢复/鞋子8移速胸甲10耐力智力/护腕16法强9敏捷9精神，免费代工月布包，人在桥头"
    W.Deliver("CHAT_MSG_SAY", zha, "炸鸡与奶茶 之王", nil)
    eq(#AdLines(), 6, "/say water+enchant ad moved")
    eq(LastAd().msg, zha, "water ad content preserved")
    eq(#W.LinesOf(1), 0, "say ad suppressed from 综合")
    eq(#W.LinesOf(4), 0, "say ad suppressed from Party")

    -- 8. Repeating the same water ad via say/channel is deduplicated.
    W.Deliver("CHAT_MSG_SAY", zha, "炸鸡与奶茶 之王", nil)
    W.Deliver("CHAT_MSG_YELL", zha, "炸鸡与奶茶 之王", nil)
    eq(#AdLines(), 6, "repeat water ad deduplicated")

    -- 9. 莫师傅 bracket style ad.
    local mo = "【莫师傅】在线营业【武器】10军/65伤/100疗/启示/洞察/烈焰/15/25敏【盾】12耐/7精【颈】6伤/11疗/5防力敏【手】20伤/15力/10力敏/1加速/5矿草/10皮【脚】8移速/7耐敏/5精。欢迎咨询，扰频抱歉！"
    W.Deliver("CHAT_MSG_CHANNEL", mo, "莫 得", "综合")
    eq(#AdLines(), 7, "bracket-style shorthand ad moved")
    eq(LastAd().msg, "【莫师傅】在线营业【武器】10军/65伤/100疗/启示/洞察/烈焰/15/25敏【盾】12耐/7精【颈】6伤/11疗/5防力敏【手】20伤/15力/10力敏/1加速/5矿草/10皮【脚】8移速/7耐敏/5精。欢迎咨询，扰频抱歉",
        "trailing punctuation trimmed, brackets and Chinese characters intact")
    W.Deliver("CHAT_MSG_CHANNEL", "出 |cnIQ2:|Hitem:18331::::::::60:1484::11:::::::|h[防护秘药]|h|r", "莫 得", "综合")
    eq(#W.LinesOf(1), 1, "item sale from the same player stays in 综合")
    eq(#AdLines(), 7, "item sale not moved into ad tab")
end

print("-- normal chat is not swallowed")
do
    W.ClearLines()
    local normal = {
        { "CHAT_MSG_YELL", "感谢你的BUFF了，好人诸事顺遂 一生平安。", "好心人" },
        { "CHAT_MSG_SAY", "新鲜的面包啦！", "面包师" },
        { "CHAT_MSG_YELL", "感谢~", "毁伤之 赤" },
        { "CHAT_MSG_CHANNEL", "神庙任务队来治疗和任意DPS，3=2", "萌萌宝宝 小萌萌来也" },
        { "CHAT_MSG_CHANNEL", "死亡矿井，来个治疗 4=1 可以拉", "剑乂归墟 神识" },
        { "CHAT_MSG_CHANNEL", "STSM正门来D 3=2+++++++++++++++++++++++", "霸道女总裁 丿林清婉" },
        { "CHAT_MSG_YELL", "1G 求一个 帐篷大佬", "采花丶贼 丶丶" },
        { "CHAT_MSG_CHANNEL", "暗矛节日 欺软怕硬队 一波流 懂的M", "牛富贵 划船不用急" },
        { "CHAT_MSG_CHANNEL", "休闲工会《烬殇墟》招人，会内气氛和谐，欢迎萌新", "牧虱 点绛唇" },
    }
    for _, case in ipairs(normal) do
        local event, text, sender = case[1], case[2], case[3]
        local channel = event == "CHAT_MSG_CHANNEL" and "综合" or nil
        W.Deliver(event, text, sender, channel)
    end
    -- Emotes belong to the SAY group on some builds; they must never show up
    -- in the ad tab while staying visible in normal windows.
    W.Deliver("CHAT_MSG_EMOTE", "跳起舞来。", "跳舞的人", nil)
    W.Deliver("CHAT_MSG_TEXT_EMOTE", "招了招手。", "招手的人", nil)
    eq(#AdLines(), 0, "no normal chat or emote entered the ad tab")
    eq(#W.LinesOf(1), #normal + 2, "all normal messages and emotes stayed visible in 综合")
    eq(#W.LinesOf(4), 4 + 2, "4 normal SAY/YELL messages + 2 emotes stayed in Party")
end

print("-- ordinary chat: repeated text collapsed in place, repeated shouts deduped")
do
    W.ClearLines()
    -- Screenshot case 1: 高杉 比睿 repeats one phrase 3 times inside a message
    -- and posts the same message again one second later.
    local heishang = "黑上，来个有钥匙的朋友，任何职业都可以~~~~黑上，来个有钥匙的朋友，任何职业都可以~~~~黑上，来个有钥匙的朋友，任何职业都可以~~~~"
    local shortHeishang = "黑上，来个有钥匙的朋友，任何职业都可以~"
    W.Deliver("CHAT_MSG_CHANNEL", heishang, "高杉 比睿", "交易")
    eq(#W.LinesOf(1), 1, "ordinary repeated phrase appears once in 综合")
    eq(LastGeneral() and LastGeneral().msg, shortHeishang, "inline repeated phrase collapsed in place")
    eq(W.windows[1].channels["交易"] ~= nil, true, "sanity: 综合 is subscribed to 交易")
    eq(#W.LinesOf(4), 0, "channel line not copied into Party")
    eq(#AdLines(), 0, "ordinary chat not moved to ad tab")

    W.Deliver("CHAT_MSG_CHANNEL", heishang, "高杉 比睿", "交易")
    W.Deliver("CHAT_MSG_CHANNEL", shortHeishang, "高杉 比睿", "交易")
    eq(#W.LinesOf(1), 1, "same person's repeated ordinary shout suppressed within 60s (raw and pre-cleaned variants)")
    eq(#AdLines(), 0, "ordinary duplicates not moved to ad tab")

    W.Deliver("CHAT_MSG_CHANNEL", heishang, "高杉 比睿二号", "交易")
    eq(#W.LinesOf(1), 2, "same ordinary text from another sender kept")
    eq(LastGeneral().msg, shortHeishang, "other sender's message also collapsed in place")

    -- Screenshot case 2: 无敌智勇双全 神王 repeats a weekly-run yell 18s later.
    local weekly = "周常速刷 来全需高装的 ..."
    W.Deliver("CHAT_MSG_YELL", weekly, "无敌智勇双全 神王", nil)
    eq(#W.LinesOf(1), 3, "weekly group yell appears in 综合")
    eq(LastGeneral().msg, weekly, "ellipsis and spaces preserved (no forced reformat)")
    eq(#W.LinesOf(4), 1, "weekly group yell appears in Party")
    eq(LastParty().msg, weekly, "Party receives identical text")

    W.Advance(18)
    W.Deliver("CHAT_MSG_YELL", weekly, "无敌智勇双全 神王", nil)
    eq(#W.LinesOf(1), 3, "repeat yell 18s later suppressed in 综合")
    eq(#W.LinesOf(4), 1, "repeat yell 18s later suppressed in Party")
    eq(#AdLines(), 0, "ordinary group yell not moved to ad tab")

    W.Deliver("CHAT_MSG_YELL", weekly, "另一个团长", nil)
    eq(#W.LinesOf(1), 4, "different sender's same yell kept")
    eq(#W.LinesOf(4), 2, "different sender's same yell also appears in Party")

    -- Screenshot case 3: normal conversation, casual short messages and emojis.
    W.Deliver("CHAT_MSG_SAY", "1111", "爱组队", nil)
    W.Deliver("CHAT_MSG_SAY", "1111", "爱组队", nil)
    W.Deliver("CHAT_MSG_SAY", "哈哈哈", "爱笑", nil)
    W.Deliver("CHAT_MSG_SAY", "哈哈哈哈", "爱笑二号", nil)
    local thanks = "各位义父，来点药水，谢谢！"
    W.Deliver("CHAT_MSG_SAY", thanks, "黄总", nil)
    W.Deliver("CHAT_MSG_SAY", "新鲜的面包啦！", "米拉·泰恩加德", nil)
    local g = W.LinesOf(1)
    eq(#g, 10, "all ordinary SAY lines recorded in 综合")
    eq(g[5].msg, "1111", "short 1111 kept as-is")
    eq(g[6].msg, "1111", "second 1111 from same person not deduped (short chatter)")
    eq(g[7].msg, "哈哈哈", "哈哈哈 kept as-is")
    eq(g[8].msg, "哈哈", "哈哈哈哈 gently collapsed to 哈哈")
    eq(g[9].msg, thanks, "normal sentence unchanged (including ！)")
    eq(g[10].msg, "新鲜的面包啦！", "bread NPC-like say not misclassified or altered")
    eq(#W.LinesOf(4), 8, "Party shows the same ordinary SAY/YELL lines (2 yells + 2x1111 + 2 laughs + thanks + bread)")
    eq(#AdLines(), 0, "none of the ordinary chat entered the ad tab")

    -- After 60s the same people's shouts are allowed to show again.
    W.Advance(43)
    W.Deliver("CHAT_MSG_CHANNEL", heishang, "高杉 比睿", "交易")
    eq(#W.LinesOf(1), 11, "ordinary shout reappears after the 60s window")
    eq(LastGeneral().msg, shortHeishang, "reappeared shout is still cleaned")
    W.Deliver("CHAT_MSG_YELL", weekly, "无敌智勇双全 神王", nil)
    eq(#W.LinesOf(1), 12, "weekly yell reappears after 60s in 综合")
    eq(#W.LinesOf(4), 9, "weekly yell reappears after 60s in Party")
end

print("-- ordinary chat: repeated clickable quest links keep working link markup")
do
    W.ClearLines()
    local quest = "|cffffff00|Hquest:1234:60|h[晋升印章]|h|r"
    local item = "|cnIQ2:|Hitem:18329::::::::60:1491::11:::::::|h[急速秘药]|h|r"
    local fire = "|cffffff00|Hquest:999:60|h[烈焰之王]|h|r"
    local raw = quest .. quest .. quest .. quest .. "来人啊！！！"

    -- 16:47:41 [5] [归义军 利爪]: [晋升印章]x4 来人啊！！！
    W.Deliver("CHAT_MSG_CHANNEL", raw, "归义军 利爪", "综合")
    eq(#W.LinesOf(1), 1, "quest-link shout appears once in 综合")
    eq(LastGeneral().msg, quest .. "来人啊！", "four quest links collapse to one clickable link plus 来人啊！")
    eq(CountPlain(LastGeneral().msg, "|Hquest:1234:60|h[晋升印章]|h"), 1, "exactly one clickable quest link markup remains")
    eq(#AdLines(), 0, "quest-link shout not moved to ad tab")

    -- 16:48:06 same enchanter/player repeats it 25s later (with two links).
    W.Advance(25)
    W.Deliver("CHAT_MSG_CHANNEL", quest .. quest .. "来人啊！！！", "归义军 利爪", "综合")
    eq(#W.LinesOf(1), 1, "same person's repeated quest-link shout suppressed within 60s")
    eq(#AdLines(), 0, "duplicate quest-link shout not moved to ad tab")

    -- Different sender with the same quest-link spam is kept and simplified.
    W.Deliver("CHAT_MSG_CHANNEL", raw, "归义军 利爪二号", "综合")
    eq(#W.LinesOf(1), 2, "same quest-link shout from another sender kept")
    eq(LastGeneral().msg, quest .. "来人啊！", "other sender's quest links also collapsed in place")
    eq(CountPlain(LastGeneral().msg, "|Hquest:1234:60|h[晋升印章]|h"), 1, "other sender keeps one clickable link")

    -- 16:47:43 [5] [天弃 爱世]: [烈焰之王] 燃烧平原 来人++++++++++++
    local fireMsg = fire .. " 燃烧平原 来人++++++++++++"
    W.Deliver("CHAT_MSG_CHANNEL", fireMsg, "天弃 爱世", "综合")
    eq(LastGeneral().msg, fire .. " 燃烧平原 来人+", "plus spam collapsed, clickable quest link preserved")
    eq(CountPlain(LastGeneral().msg, "|Hquest:999:60|h[烈焰之王]|h"), 1, "fire quest link markup intact")

    -- Punctuation-separated duplicate links and duplicate item links.
    W.Deliver("CHAT_MSG_CHANNEL", quest .. "，" .. quest .. "，来人", "分隔链接", "综合")
    eq(LastGeneral().msg, quest .. "，来人", "punctuation-separated duplicate links collapse to one clickable link")

    local tradeItem = "出 " .. item .. " " .. item .. " 1G，要的M"
    W.Deliver("CHAT_MSG_CHANNEL", tradeItem, "卖药人", "综合")
    eq(LastGeneral().msg, "出 " .. item .. " 1G，要的M", "duplicate clickable item links collapse to one")
    eq(CountPlain(LastGeneral().msg, "|Hitem:18329"), 1, "item link markup kept clickable")

    -- Single link with no repetition: byte-for-byte untouched.
    local singleItem = "出 " .. item .. " 1G"
    W.Deliver("CHAT_MSG_CHANNEL", singleItem, "卖药人二号", "综合")
    eq(LastGeneral().msg, singleItem, "single item link message left untouched")
end

print("-- lockpicking services and buff requests move to the ad tab")
do
    W.ClearLines()
    local adN = #AdLines()
    local gN = #W.LinesOf(1)
    local pN = #W.LinesOf(4)

    -- 16:52:01 [5] [艾斯 丸]: 免费开锁，人在铁桥，直接来就行
    local lockAd = "免费开锁，人在铁桥，直接来就行"
    W.Deliver("CHAT_MSG_CHANNEL", lockAd, "艾斯 丸", "喊")
    adN = adN + 1
    eq(#AdLines(), adN, "lockpicking service moved to ad tab")
    eq(LastAd().msg, lockAd, "lockpicking ad displayed in ad tab")
    eq(#W.LinesOf(1), gN, "lockpicking ad hidden from 综合")
    W.Deliver("CHAT_MSG_CHANNEL", lockAd, "艾斯 丸", "交易")
    eq(#AdLines(), adN, "repeat lockpicking ad from same person deduped across channels")
    eq(#W.LinesOf(1), gN, "repeat lockpicking ad still hidden from 综合")

    W.Deliver("CHAT_MSG_YELL", "代开箱子 1G 要的M", "开锁二号", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "second lockpicking service moved to ad tab")
    eq(#W.LinesOf(4), pN, "lockpicking yell not leaked into Party")

    -- Lockpicking questions / group calls / loot chatter stay in normal chat.
    W.Deliver("CHAT_MSG_YELL", "开锁怎么练", "提问者", nil)
    gN = gN + 1
    pN = pN + 1
    eq(#AdLines(), adN, "lockpicking question not moved")
    eq(#W.LinesOf(1), gN, "lockpicking question stays in 综合")
    eq(#W.LinesOf(4), pN, "lockpicking question yell also appears in Party")
    W.Deliver("CHAT_MSG_CHANNEL", "黑上开锁队 来T 4=1", "开锁队队长", "综合")
    gN = gN + 1
    eq(#AdLines(), adN, "group call mentioning 开锁 not moved")
    eq(#W.LinesOf(1), gN, "group call stays in 综合")
    W.Deliver("CHAT_MSG_CHANNEL", "开箱活动来啦", "活动达人", "综合")
    gN = gN + 1
    eq(#AdLines(), adN, "开箱 activity chatter not moved")
    eq(#W.LinesOf(1), gN, "开箱 activity chatter stays in 综合")

    -- 16:51:43 [吐司包 软软]说：求大佬bufffffff，大佬发财 谢谢么么哒（整段重复一遍）
    local buffMsg = "求大佬bufffffff，大佬发财 谢谢么么哒求大佬bufffffff，大佬发财 谢谢么么哒"
    local buffClean = "求大佬buff，大佬发财 谢谢么么哒"
    W.Deliver("CHAT_MSG_SAY", buffMsg, "吐司包 软软", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "buff request moved to ad tab")
    eq(LastAd().msg, buffClean, "repeated buff request collapsed; bufffffff normalized to buff")
    eq(#W.LinesOf(1), gN, "buff request hidden from 综合")
    eq(#W.LinesOf(4), pN, "buff request hidden from Party")

    -- 16:52:43 same person repeats the same buff request 60s later: still deduped by ad TTL 10min.
    W.Advance(60)
    W.Deliver("CHAT_MSG_SAY", buffMsg, "吐司包 软软", nil)
    eq(#AdLines(), adN, "same person's repeat buff request within ad TTL deduped")
    eq(#W.LinesOf(1), gN, "repeat buff request still hidden from 综合")

    -- 16:51:54 [Aul Alano]说：求buff 谢谢大佬 大佬发大财！
    W.Deliver("CHAT_MSG_SAY", "求buff 谢谢大佬 大佬发大财！", "Aul Alano", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "short buff request moved to ad tab")
    eq(LastAd().msg, "求buff 谢谢大佬 大佬发大财", "short buff request shown cleanly")
    eq(#W.LinesOf(1), gN, "short buff request hidden from 综合")
    eq(#W.LinesOf(4), pN, "short buff request hidden from Party")

    -- 16:52:01 [冰美式 嘲嘲]说：路过的大佬给个buff呗 谢谢大佬 大佬发财
    W.Deliver("CHAT_MSG_SAY", "路过的大佬给个buff呗 谢谢大佬 大佬发财", "冰美式 嘲嘲", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "给个buff request moved to ad tab")

    -- 16:52:27 [韩立 化神初期]喊道：求耐力 王者 力量 给我加的都是我大哥 谢谢
    local buffNames = "求耐力 王者 力量 给我加的都是我大哥 谢谢"
    W.Deliver("CHAT_MSG_YELL", buffNames, "韩立 化神初期", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "Chinese buff-name request moved to ad tab")
    eq(LastAd().msg, buffNames, "Chinese buff-name request shown in ad tab")
    W.Deliver("CHAT_MSG_SAY", "谁能给个力量祝福", "求祝福的人", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "给个力量祝福 request moved to ad tab")
    eq(LastAd().msg, "谁能给个力量祝福", "Chinese buff-name request with 谁能 still moved")
    W.Deliver("CHAT_MSG_SAY", "给我加个耐力呗", "求耐力的人", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "加个耐力 request moved to ad tab")

    -- Screenshot: 大哥们给个状态谢谢了 (repeated three times in one bubble)
    W.Deliver("CHAT_MSG_SAY", "大哥们给个状态谢谢了大哥们给个状态谢谢了大哥们给个状态谢谢了", "求状态的人", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "给个状态 request moved to ad tab")
    eq(LastAd().msg, "大哥们给个状态谢谢了", "repeated 给个状态 request collapsed to one copy")
    eq(#W.LinesOf(1), gN, "给个状态 request hidden from 综合")
    eq(#W.LinesOf(4), pN, "给个状态 request hidden from Party")

    -- Non-request buff chatter stays in normal chat and is not altered.
    local thanksBuff = "感谢你的BUFF了，好人诸事顺遂 一生平安。"
    W.Deliver("CHAT_MSG_YELL", thanksBuff, "感谢buff的人", nil)
    gN = gN + 1
    pN = pN + 1
    eq(#AdLines(), adN, "thanks for BUFF not moved")
    eq(#W.LinesOf(1), gN, "thanks for BUFF stays in 综合")
    eq(#W.LinesOf(4), pN, "thanks for BUFF yell also stays in Party")
    eq(LastGeneral().msg, thanksBuff, "thanks for BUFF text unchanged")
    W.Deliver("CHAT_MSG_SAY", "我的buff要没了", "抱怨的人", nil)
    gN = gN + 1
    eq(#AdLines(), adN, "buff complaint not moved")
    W.Deliver("CHAT_MSG_CHANNEL", "求个耐力装备", "求装备的人", "综合")
    gN = gN + 1
    eq(#AdLines(), adN, "求个耐力装备 not misclassified as buff request")
    eq(#W.LinesOf(1), gN, "three non-request lines stayed in 综合")
end

print("-- say / yell chat bubbles of hidden lines are intercepted (open world)")
do
    W.bubbles = {}
    W.Advance(0)
    local adN = #AdLines()
    local gN = #W.LinesOf(1)

    -- Screenshot bubble: 求点BUFF 谢谢 好人一生平安
    local buffBubble = "求点BUFF 谢谢 好人一生平安"
    W.Deliver("CHAT_MSG_SAY", buffBubble, "求BUFF气泡", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "buff request bubble line moved to ad tab")
    eq(LastAd().msg, buffBubble, "buff request content in ad tab")
    eq(#W.bubbles, 1, "engine-style bubble created for SAY")
    eq(W.bubbles[1].outer._hideCount, 0, "bubble is not hidden before the next-frame scan")
    W.Advance(0)
    check(W.bubbles[1].outer._hideCount >= 1 and not W.bubbles[1].outer:IsShown(),
        "buff request bubble outer hidden on the next frame")
    check(W.bubbles[1].overlay._hideCount >= 1 and not W.bubbles[1].overlay:IsShown(),
        "skinned overlay bubble hidden too")
    -- Simulate a skin add-on drawing its overlay after the engine bubble was
    -- already hidden, and the hidden bubble no longer being listed by
    -- GetAllChatBubbles (the failure seen in game): the tracked frame is
    -- re-checked on the next retry pass and the late overlay is hidden.
    local realGetAll = C_ChatBubbles.GetAllChatBubbles
    C_ChatBubbles.GetAllChatBubbles = function() return {} end
    W.bubbles[1].overlay:Show()
    W.Advance(0.08)
    C_ChatBubbles.GetAllChatBubbles = realGetAll
    check(not W.bubbles[1].overlay:IsShown() and W.bubbles[1].overlay._hideCount >= 2,
        "late skin overlay is hidden by tracked-frame retry even when bubble list no longer includes it")
    W.Advance(8)
    check(not W.bubbles[1].outer:IsShown() and W.bubbles[1].outer._showCount == 0,
        "no delayed Show resurrects the hidden bubble; engine reuses it via its own Show")

    -- Screenshot bubble: 出售大水，开门都是1G 桥头
    W.bubbles = {}
    local waterBubble = "出售大水，开门都是1G 桥头"
    W.Deliver("CHAT_MSG_YELL", waterBubble, "卖水气泡", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "water bubble shout moved to ad tab")
    W.Advance(0)
    check(#W.bubbles == 1 and W.bubbles[1].outer._hideCount >= 1
        and W.bubbles[1].overlay._hideCount >= 1, "water ad yell bubble and overlay hidden")

    -- Screenshot bubble: 卖水拉，快来买啊，开门1金。 repeated six times
    W.bubbles = {}
    local sellWaterUnit = "卖水拉，快来买啊，开门1金。"
    local sellWaterShout = sellWaterUnit .. sellWaterUnit .. sellWaterUnit
        .. sellWaterUnit .. sellWaterUnit .. sellWaterUnit
    W.Deliver("CHAT_MSG_YELL", sellWaterShout, "卖水拉气泡", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "卖水拉 yell moved to ad tab")
    eq(LastAd() and LastAd().msg, "卖水拉，快来买啊，开门1金",
        "卖水拉 six-fold repeat collapsed to one copy")
    W.Advance(0)
    check(#W.bubbles == 1 and W.bubbles[1].outer._hideCount >= 1
        and W.bubbles[1].outer:GetAlpha() == 0
        and W.bubbles[1].child:GetAlpha() == 0
        and W.bubbles[1].overlay._hideCount >= 1,
        "卖水拉 yell bubble is hidden and alpha-blanked")
    eq(#W.LinesOf(1), gN, "卖水拉 yell hidden from 综合")

    -- Screenshot bubble: 附魔个人自己干的!...
    W.bubbles = {}
    local enchantBubble = "附魔个人自己干的!觉得贵就谈价 补货卖水开门 65法伤 100治疗 十字军16G 要的M"
    W.Deliver("CHAT_MSG_YELL", enchantBubble, "附魔气泡", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "enchant bubble yell moved to ad tab")
    W.Advance(0)
    check(#W.bubbles == 1 and W.bubbles[1].outer._hideCount >= 1
        and W.bubbles[1].overlay._hideCount >= 1, "enchant ad yell bubble and overlay hidden")

    -- Lockpicking ad say bubble.
    W.bubbles = {}
    W.Deliver("CHAT_MSG_SAY", "免费开锁，人在铁桥，直接来就行", "开锁气泡", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "lockpicking say moved to ad tab")
    W.Advance(0)
    check(#W.bubbles == 1 and W.bubbles[1].outer._hideCount >= 1
        and W.bubbles[1].overlay._hideCount >= 1, "lockpicking ad say bubble and overlay hidden")

    -- Normal chat bubble stays visible.
    W.bubbles = {}
    local normalBubble = "感谢你的BUFF了，好人诸事顺遂 一生平安。"
    W.Deliver("CHAT_MSG_YELL", normalBubble, "正常气泡二号", nil)
    gN = gN + 1
    eq(#W.LinesOf(1), gN, "normal yell stays in 综合")
    W.Advance(0)
    eq(#W.bubbles, 1, "normal bubble created")
    check(W.bubbles[1].outer:IsShown() and W.bubbles[1].outer._hideCount == 0
        and W.bubbles[1].overlay:IsShown() and W.bubbles[1].overlay._hideCount == 0,
        "normal chat bubble and overlay are not touched")

    -- Duplicate ordinary yell: the duplicate's bubble must be hidden too.
    W.bubbles = {}
    local weekly = "周常速刷 来全需高装的 ..."
    W.Deliver("CHAT_MSG_YELL", weekly, "气泡团长", nil)
    W.Advance(0)
    local gAfterFirstWeekly = #W.LinesOf(1)
    W.Advance(5)
    W.Deliver("CHAT_MSG_YELL", weekly, "气泡团长", nil)
    eq(#W.LinesOf(1), gAfterFirstWeekly, "duplicate ordinary yell suppressed from 综合")
    W.Advance(0)
    eq(#W.bubbles, 2, "two yell bubbles were created")
    check(W.bubbles[2].outer._hideCount >= 1 and not W.bubbles[2].outer:IsShown()
        and W.bubbles[2].overlay._hideCount >= 1,
        "duplicate ordinary yell's bubble and overlay hidden")
    check(W.bubbles[1].outer._hideCount >= 1 and W.bubbles[1].overlay._hideCount >= 1,
        "matching older identical bubble hidden too, leaving no duplicate bubble")

    -- Instances: forbidden bubbles are skipped without errors.
    W.bubbles = {}
    W.bubblesForbidden = true
    W.Deliver("CHAT_MSG_SAY", "求点BUFF 谢谢 好人一生平安", "副本气泡", nil)
    adN = adN + 1
    eq(#AdLines(), adN, "buff request in instance still routed in chat")
    W.Advance(0.2)
    eq(#W.bubbles, 1, "forbidden bubble listed")
    check(W.bubbles[1].outer:IsShown() and W.bubbles[1].outer._hideCount == 0
        and W.bubbles[1].overlay:IsShown() and W.bubbles[1].overlay._hideCount == 0,
        "forbidden bubble in instance cannot be hidden and causes no error")
    W.bubblesForbidden = false

    -- Bubble FontString drops link markup: raw message still matches by visible text.
    W.bubbles = {}
    W.bubbleDisplayText = function(text) return AllShutCore.StripMarkup(text) end
    local quest = "|cffffff00|Hquest:1234:60|h[晋升印章]|h|r"
    local linkShout = quest .. quest .. "来人啊！！！"
    W.Deliver("CHAT_MSG_SAY", linkShout, "链接气泡", nil)
    W.Advance(0)
    eq(W.bubbles[1].outer._hideCount, 0, "first simplified-but-shown link bubble stays")
    W.Advance(2)
    W.Deliver("CHAT_MSG_SAY", linkShout, "链接气泡", nil)
    W.Advance(0)
    eq(#W.bubbles, 2, "second link bubble created")
    check(W.bubbles[2].outer._hideCount >= 1 and W.bubbles[2].overlay._hideCount >= 1,
        "duplicate link bubble hidden even when bubble text has no hyperlink markup")
    W.bubbleDisplayText = nil

    -- Periodic fallback sweep: a classified ad bubble that missed event-time
    -- hiding (e.g. existed across /reload or was redrawn late) is removed;
    -- an ordinary bubble stays.
    W.bubbles = {}
    local strayAd = W.AddBubble("出售大水，开门都是1G 桥头")
    local strayBuff = W.AddBubble("大哥们给个状态谢谢了大哥们给个状态谢谢了大哥们给个状态谢谢了")
    local strayNormal = W.AddBubble("感谢你的BUFF了，好人诸事顺遂 一生平安。")
    local sweepFrame = _G.AllShutBubbleSweepFrame
    check(sweepFrame ~= nil and sweepFrame:GetScript("OnUpdate") ~= nil, "bubble sweep frame exists")
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(strayAd.outer._hideCount >= 1 and strayAd.overlay._hideCount >= 1,
        "periodic sweep hides lingering ad bubble and overlay")
    check(strayBuff.outer._hideCount >= 1 and strayBuff.overlay._hideCount >= 1,
        "periodic sweep hides lingering 给个状态 buff bubble and overlay")
    check(strayNormal.outer._hideCount == 0 and strayNormal.overlay._hideCount == 0,
        "periodic sweep leaves ordinary bubble alone")

    -- Fallback when GetAllChatBubbles(false) reports nothing (some builds may
    -- treat the flag differently): retry with true and skip forbidden frames.
    W.bubbles = {}
    local fallbackAd = W.AddBubble("出售大水，开门都是1G 桥头")
    local fallbackForbidden = W.AddBubble("求个状态 谢谢", true)
    local realGetAll = C_ChatBubbles.GetAllChatBubbles
    C_ChatBubbles.GetAllChatBubbles = function(includeForbidden)
        if not includeForbidden then return {} end
        return realGetAll(true)
    end
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    C_ChatBubbles.GetAllChatBubbles = realGetAll
    check(fallbackAd.outer._hideCount >= 1 and fallbackAd.overlay._hideCount >= 1,
        "fallback GetAllChatBubbles(true) still hides ad bubble")
    check(fallbackForbidden.outer._hideCount == 0, "fallback skips forbidden bubble")
    local diag = AllShutDB.diagBubble
    check(type(diag) == "table" and diag.okList == true and diag.countFalse == 0 and diag.countTrue == 2,
        "bubble diagnostics record false/true list counts")

    -- Strong suppression: outer + balloon child are hidden, alpha-blanked
    -- (hiding outer alone was not enough in the live client), and a frame
    -- re-shown by the engine for the same ad is suppressed again by the
    -- OnShow hook within a frame.
    W.bubbles = {}
    local stubbornAd = W.AddBubble("出售大水，开门都是1G 桥头")
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(not stubbornAd.outer:IsShown() and stubbornAd.outer:GetAlpha() == 0
        and not stubbornAd.child:IsShown() and stubbornAd.child:GetAlpha() == 0,
        "ad bubble outer and balloon child hidden and alpha-blanked")
    stubbornAd.overlay:Show()
    stubbornAd.outer:Show()   -- engine re-shows the same ad bubble
    W.Advance(0)
    check(not stubbornAd.outer:IsShown() and stubbornAd.outer:GetAlpha() == 0
        and not stubbornAd.child:IsShown() and stubbornAd.child:GetAlpha() == 0,
        "engine re-show of the same ad bubble is suppressed again by the OnShow hook")
    check(not stubbornAd.overlay:IsShown(),
        "skin overlay redrawn on the re-shown bubble is hidden again")

    -- Pooled frame recycled for an ordinary line: text changes and engine
    -- Show() fires; the next-frame check restores visibility so innocent
    -- later bubbles that reuse the same frame are not left invisible.
    stubbornAd.font._text = "感谢你的BUFF了，好人诸事顺遂 一生平安。"
    stubbornAd.outer:Show()
    W.Advance(0)
    check(stubbornAd.outer:IsShown() and stubbornAd.outer:GetAlpha() == 1
        and stubbornAd.child:IsShown() and stubbornAd.child:GetAlpha() == 1,
        "recycled frame showing a normal line gets its visibility restored")

    -- Switching the bubble switch off restores alpha on frames still tracked
    -- as hidden without ever calling Show() on the suppressed ad bubble.
    W.bubbles = {}
    local trackedAd = W.AddBubble("出售大水，开门都是1G 桥头")
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(trackedAd.outer:GetAlpha() == 0 and trackedAd.child:GetAlpha() == 0,
        "tracked ad bubble is alpha-blanked")
    AllShutDB.hideBubbles = false
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(trackedAd.outer:GetAlpha() == 1 and trackedAd.child:GetAlpha() == 1,
        "turning hideBubbles off restores alpha on tracked frames")
    check(trackedAd.outer._showCount == 0,
        "restoring on switch-off does not resurrect the hidden bubble")
    AllShutDB.hideBubbles = true

    -- Performance: fallback sweep is throttled to 0.5s, and unchanged bubbles
    -- reuse cached classification + frame info + overlay list instead of
    -- re-running Classify and rescanning UIParent on every pass.
    W.bubbles = {}
    local realClassify = AllShutCore.Classify
    local classifyCalls = 0
    AllShutCore.Classify = function(...)
        classifyCalls = classifyCalls + 1
        return realClassify(...)
    end
    local perfAd = W.AddBubble("出售大水，开门都是1G 桥头")
    local sweepBefore = AllShutDB.diagSweep or 0
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.2)
    eq(AllShutDB.diagSweep or 0, sweepBefore, "sweep does not run before its 0.5s interval")
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check((AllShutDB.diagSweep or 0) == sweepBefore + 1, "sweep runs once its interval elapses")
    check(classifyCalls >= 1 and not perfAd.outer:IsShown(), "ad bubble classified and hidden on sweep")
    local callsAfterFirst = classifyCalls

    W.FlushTimers()
    local realGetChildren = UIParent.GetChildren
    local childScans = 0
    UIParent.GetChildren = function(self)
        childScans = childScans + 1
        return realGetChildren(self)
    end
    W.Advance(3.0)
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(classifyCalls == callsAfterFirst,
        "unchanged bubble text is not re-classified on later sweeps")
    check(childScans == 0,
        "steady-state sweep does not rescan UIParent for skin overlays")
    UIParent.GetChildren = realGetChildren

    -- Changing a category switch must invalidate cached classifications.
    AllShutDB.water = false
    W.Advance(0.6)
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(classifyCalls > callsAfterFirst,
        "classification cache invalidates when category switches change")
    AllShutDB.water = true
    W.Advance(0.6)
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(not perfAd.outer:IsShown() and perfAd.outer:GetAlpha() == 0,
        "ad bubble stays suppressed after option changes")
    AllShutCore.Classify = realClassify

    -- Only-in-main-city bubble suppression (default on).
    check(AllShutDB.cityOnlyBubbles == true, "cityOnlyBubbles defaults to true")
    W.FlushTimers()
    W.bubbles = {}
    W.zone = "艾尔文森林"
    local wildText = "出售大水，开门都是1G 桥头"
    adN = adN + 1
    W.Deliver("CHAT_MSG_YELL", wildText, "野外广告商", nil)
    W.Advance(2)
    eq(#AdLines(), adN, "wilderness ad still moves to the ad tab")
    check(#W.bubbles == 1 and W.bubbles[1].outer:IsShown()
        and W.bubbles[1].outer._hideCount == 0 and W.bubbles[1].outer:GetAlpha() == 1
        and W.bubbles[1].overlay:IsShown(),
        "outside main city the ad bubble is left completely alone")

    -- Entering a main city suppresses the existing bubble; leaving restores
    -- the pooled frame's alpha without resurrecting the hidden bubble.
    W.zone = "铁炉堡"
    W.Advance(0.6)
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(W.bubbles[1].outer._hideCount >= 1 and W.bubbles[1].outer:GetAlpha() == 0,
        "entering a main city suppresses the existing ad bubble")
    W.zone = "荆棘谷"
    W.Advance(0.6)
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(W.bubbles[1].outer:GetAlpha() == 1 and W.bubbles[1].child:GetAlpha() == 1
        and W.bubbles[1].child:IsShown(),
        "leaving the main city restores alpha and child visibility on tracked frames")

    -- Turning the option off suppresses bubbles everywhere again.
    AllShutDB.cityOnlyBubbles = false
    W.Advance(0.6)
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(W.bubbles[1].outer._hideCount >= 1 and W.bubbles[1].outer:GetAlpha() == 0,
        "cityOnlyBubbles=false suppresses bubbles outside cities")

    -- English client zone names count as main cities too.
    AllShutDB.cityOnlyBubbles = true
    W.zone = "Ironforge"
    W.Advance(0.6)
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(W.bubbles[1].outer:GetAlpha() == 0,
        "English main-city zone name also counts as a city")
    W.zone = "荆棘谷"
    W.Advance(0.6)
    sweepFrame:GetScript("OnUpdate")(sweepFrame, 0.5)
    check(W.bubbles[1].outer:GetAlpha() == 1, "restored again outside the city")

    -- Once a frame suppressed in the city is restored, recycling it for an
    -- ordinary wilderness line must show that line (the balloon child must
    -- not remain hidden from the earlier suppression).
    W.bubbles[1].font._text = "野外普通聊天"
    W.bubbles[1].outer:Show()
    W.Advance(0)
    check(W.bubbles[1].outer:IsShown() and W.bubbles[1].child:IsShown()
        and W.bubbles[1].outer:GetAlpha() == 1 and W.bubbles[1].child:GetAlpha() == 1,
        "pooled frame recycled after leaving the city shows normal bubbles")
    W.zone = "铁炉堡"
end

print("-- normalization count + TTL expiry")
do
    W.ClearLines()
    local repeated = "良心附魔，良心附魔，良心附魔，价格美丽，价格美丽，要的M"
    W.Deliver("CHAT_MSG_CHANNEL", repeated, "测试附魔师", "交易")
    eq(#AdLines(), 1, "ad with repeated words moved")
    eq(LastAd().msg, "良心附魔，价格美丽，要的M", "repeated phrases collapsed for display")
    eq(#W.LinesOf(1), 0, "repeated-word ad suppressed from original")

    -- Within TTL (10 minutes default): duplicate suppressed.
    W.Advance(5 * 60)
    W.Deliver("CHAT_MSG_YELL", repeated, "测试附魔师", nil)
    eq(#AdLines(), 1, "duplicate still suppressed inside 10-minute TTL")

    -- After TTL: the same ad appears once again.
    W.Advance(6 * 60)
    W.Deliver("CHAT_MSG_YELL", repeated, "测试附魔师", nil)
    eq(#AdLines(), 2, "same ad shows again after TTL expires")
end

print("-- options panel and live toggles")
do
    W.ClearLines()
    RunSlash("")
    local f = _G.AllShutOptionsFrame
    check(f ~= nil, "options frame created")
    check(f:IsShown(), "options frame shown by /allshut")
    check(f.checks and f.checks.enabled and f.checks.enchant and f.checks.water
        and f.checks.lock and f.checks.buffRequest and f.checks.say
        and f.checks.hideBubbles and f.checks.cityOnlyBubbles and f.checks.dedupe
        and f.checks.simplify and f.checks.normalClean and f.checks.normalDedupe,
        "all twelve checkboxes exist")
    check(f.checks.enabled:GetChecked() == true, "enabled checkbox reflects DB")
    check(f.checks.lock:GetChecked() == true, "lock checkbox reflects DB")
    check(f.checks.buffRequest:GetChecked() == true, "buffRequest checkbox reflects DB")
    check(f.checks.say:GetChecked() == true, "say checkbox reflects DB")
    check(f.checks.hideBubbles:GetChecked() == true, "hideBubbles checkbox reflects DB")
    check(f.checks.cityOnlyBubbles:GetChecked() == true, "cityOnlyBubbles checkbox reflects DB")
    check(f.checks.normalClean:GetChecked() == true, "normalClean checkbox reflects DB")
    check(f.checks.normalDedupe:GetChecked() == true, "normalDedupe checkbox reflects DB")

    -- Settings are organized into category tabs/pages.
    check(f.tabs and f.tabs.general and f.tabs.detect and f.tabs.clean and f.tabs.bubbles,
        "four category tabs exist")
    check(f.pages and f.pages.general and f.pages.detect and f.pages.clean and f.pages.bubbles,
        "four category pages exist")
    check(f.pages.general:IsShown() and not f.pages.detect:IsShown()
        and not f.pages.clean:IsShown() and not f.pages.bubbles:IsShown(),
        "general page is shown first")
    check(f.keywordBox:GetParent() == f.pages.general and f.tabNameBox:GetParent() == f.pages.general
        and f.checks.enabled:GetParent() == f.pages.general,
        "general page groups master switch, tab name and keywords")
    check(f.checks.enchant:GetParent() == f.pages.detect and f.checks.water:GetParent() == f.pages.detect
        and f.checks.lock:GetParent() == f.pages.detect and f.checks.buffRequest:GetParent() == f.pages.detect
        and f.checks.say:GetParent() == f.pages.detect,
        "detect page groups the five recognition toggles")
    check(f.dedupeBox:GetParent() == f.pages.clean and f.checks.dedupe:GetParent() == f.pages.clean
        and f.checks.simplify:GetParent() == f.pages.clean and f.checks.normalClean:GetParent() == f.pages.clean
        and f.checks.normalDedupe:GetParent() == f.pages.clean,
        "clean page groups dedupe/simplify toggles")
    check(f.checks.hideBubbles:GetParent() == f.pages.bubbles
        and f.checks.cityOnlyBubbles:GetParent() == f.pages.bubbles
        and f.bubbleZoneStatus and f.bubbleZoneStatus:GetParent() == f.pages.bubbles,
        "bubbles page groups bubble toggles and zone status")
    check(f.bubbleZoneStatus:GetText():find("当前在主城", 1, true) ~= nil,
        "bubble page shows current main-city status")
    f.tabs.bubbles:GetScript("OnClick")(f.tabs.bubbles)
    check(f.pages.bubbles:IsShown() and not f.pages.general:IsShown(),
        "clicking 气泡拦截 tab shows bubbles page")
    f.tabs.detect:GetScript("OnClick")(f.tabs.detect)
    check(f.pages.detect:IsShown() and not f.pages.bubbles:IsShown(),
        "clicking 识别范围 tab shows detect page")
    f.tabs.clean:GetScript("OnClick")(f.tabs.clean)
    check(f.pages.clean:IsShown() and not f.pages.detect:IsShown(),
        "clicking 去重与精简 tab shows clean page")
    f.tabs.general:GetScript("OnClick")(f.tabs.general)
    check(f.pages.general:IsShown() and not f.pages.clean:IsShown(),
        "clicking 常规 tab shows general page")
    eq(f.dedupeBox:GetText(), "10", "dedupe minutes field shows 10")
    check(f.tabNameBox ~= nil, "tab name edit box exists")
    eq(f.tabNameBox:GetText(), "附魔大水", "tab name field shows default name")
    check(f.windowStatus and f.windowStatus:GetText():find("已就绪", 1, true) ~= nil, "window status shows ready")
    check(f.windowStatus:GetText():find("「附魔大水」", 1, true) ~= nil, "window status shows the configured tab name")
    check(#UISpecialFrames == 1 and UISpecialFrames[1] == "AllShutOptionsFrame", "registered in UISpecialFrames for Escape close")

    -- Turn off /say recognition.
    ClickCheck("say")
    check(AllShutDB.includeSay == false, "say checkbox writes includeSay=false")
    W.Deliver("CHAT_MSG_SAY", "只附魔65法伤，价格美丽，要的m", "说频道附魔师", nil)
    eq(#AdLines(), 0, "with say off, /say ads are not moved to ad tab")
    eq(#W.LinesOf(1), 1, "with say off, /say ads stay in 综合")
    W.Deliver("CHAT_MSG_SAY", "普通说话", "路人", nil)
    eq(#W.LinesOf(1), 2, "with say off, normal /say appears in 综合")
    eq(#AdLines(), 0, "with say off, normal /say does not appear in ad tab")
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "吼频道附魔师", nil)
    eq(#AdLines(), 1, "yell ads still moved while say is off")

    -- Turn off enchant category; water stays on.
    ClickCheck("enchant")
    check(AllShutDB.enchant == false, "enchant checkbox writes false")
    W.Deliver("CHAT_MSG_YELL", "FM 十字军 16G 要的M", "纯附魔师", nil)
    eq(#AdLines(), 1, "enchant-only ad stays in normal chat when enchant=false")
    eq(#W.LinesOf(1), 3, "enchant-only yell visible in 综合 when enchant=false")
    W.Deliver("CHAT_MSG_YELL", "开门1G，人在桥头", "开门法师", nil)
    eq(#AdLines(), 2, "water-only ad still moved when enchant=false")
    ClickCheck("enchant")

    -- Custom keywords.
    f.keywordBox:SetText("裁缝, 炼金")
    local enter = f.keywordBox:GetScript("OnEnterPressed")
    check(enter ~= nil, "keyword box has OnEnterPressed")
    enter(f.keywordBox)
    check(AllShutDB.extraKeywords == "裁缝, 炼金", "keyword text saved")
    W.Deliver("CHAT_MSG_CHANNEL", "裁缝代工 月布包 1G 要的M", "裁缝师", "交易")
    eq(#AdLines(), 3, "custom keyword catches tailor ad")
    W.Deliver("CHAT_MSG_CHANNEL", "工程学代做 1G", "工程师", "交易")
    eq(#AdLines(), 3, "unrelated profession ad not caught")
    eq(#W.LinesOf(1), 4, "unrelated profession ad stays in 综合")

    -- Dedupe minutes validation / change.
    f.dedupeBox:SetText("1")
    enter = f.dedupeBox:GetScript("OnEnterPressed")
    enter(f.dedupeBox)
    eq(AllShutDB.dedupeMinutes, 1, "dedupe minutes set to 1")
    f.dedupeBox:SetText("999")
    f.dedupeBox:GetScript("OnEditFocusLost")(f.dedupeBox)
    eq(AllShutDB.dedupeMinutes, 60, "dedupe minutes clamped to 60")
    f.dedupeBox:SetText("abc")
    f.dedupeBox:GetScript("OnEditFocusLost")(f.dedupeBox)
    eq(AllShutDB.dedupeMinutes, 60, "invalid dedupe minutes falls back to previous value")
    f.dedupeBox:SetText("10")
    f.dedupeBox:GetScript("OnEditFocusLost")(f.dedupeBox)

    -- Custom tab name, saved from the options panel.
    f.tabNameBox:SetText("   ")
    f.tabNameBox:GetScript("OnEnterPressed")(f.tabNameBox)
    eq(AllShutDB.tabName, "附魔大水", "empty tab name rejected")
    eq(W.windows[5].name, "附魔大水", "empty tab name leaves window unchanged")
    check(HasPrinted("标签名未修改"), "rejected tab name prints a reason")
    eq(f.tabNameBox:GetText(), "附魔大水", "tab name box reverts to current name")

    f.tabNameBox:SetText("Party")
    f.tabNameBox:GetScript("OnEnterPressed")(f.tabNameBox)
    eq(AllShutDB.tabName, "附魔大水", "existing tab name collision rejected")
    check(HasPrinted("已经有名为「Party」"), "duplicate tab name explains the collision")

    f.tabNameBox:SetText("这是一个特别特别特别长的标签名字")
    f.tabNameBox:GetScript("OnEnterPressed")(f.tabNameBox)
    eq(AllShutDB.tabName, "附魔大水", "over-long tab name rejected")
    check(HasPrinted("标签名太长"), "over-long tab name explains the limit")

    f.tabNameBox:SetText("|cffff0000坏")
    f.tabNameBox:GetScript("OnEnterPressed")(f.tabNameBox)
    eq(AllShutDB.tabName, "附魔大水", "tab name with color code/pipe rejected")

    f.tabNameBox:SetText("  广告  ")
    f.tabNameBox:GetScript("OnEnterPressed")(f.tabNameBox)
    eq(AllShutDB.tabName, "广告", "custom tab name saved and trimmed")
    eq(W.windows[5].name, "广告", "existing chat window renamed in place")
    eq(W.windows[6], nil, "renaming does not create another chat window")
    eq(f.tabNameBox:GetText(), "广告", "tab name box shows accepted name")
    check(f.windowStatus:GetText():find("「广告」", 1, true) ~= nil, "window status shows custom tab name")
    check(HasPrinted("标签页已改名为「广告」"), "rename is announced")
    local linesBeforeRename = #AdLines()
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "改名后测试", nil)
    eq(#AdLines(), linesBeforeRename + 1, "ads still route after renaming the tab")
    eq(#W.LinesOf(1), 4, "ads still hidden from 综合 after rename")

    -- Escape cancels an in-progress name edit.
    f.tabNameBox:SetText("临时名字")
    f.tabNameBox:SetFocus()
    f.tabNameBox:GetScript("OnEscapePressed")(f.tabNameBox)
    eq(AllShutDB.tabName, "广告", "Escape keeps the previous custom tab name")
    eq(f.tabNameBox:GetText(), "广告", "Escape restores the tab name field")
    eq(W.windows[5].name, "广告", "Escape leaves the tab name unchanged")

    -- Disable filtering entirely.
    ClickCheck("enabled")
    check(AllShutDB.enabled == false, "enabled checkbox writes false")
    eq(#(W.filters["CHAT_MSG_CHANNEL"] or {}), 0, "CHANNEL filter removed when disabled")
    eq(#(W.filters["CHAT_MSG_YELL"] or {}), 0, "YELL filter removed when disabled")
    eq(#(W.filters["CHAT_MSG_SAY"] or {}), 0, "SAY filter removed when disabled")
    local win = W.windows[5]
    eq(Count(win.groups), 0, "ad window groups stripped when disabled")
    eq(Count(win.channels), 0, "ad window channels stripped when disabled")
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "停用后测试", nil)
    eq(#AdLines(), 4, "disabled addon no longer receives ads")
    eq(#W.LinesOf(1), 5, "disabled addon lets ads back into 综合")
    check(f.windowStatus:GetText():find("已停用", 1, true) ~= nil, "panel status shows disabled")

    -- Re-enable.
    ClickCheck("enabled")
    check(AllShutDB.enabled == true, "enabled checkbox writes true")
    eq(#(W.filters["CHAT_MSG_YELL"] or {}), 1, "YELL filter restored")
    eq(Count(win.groups), 2, "ad window groups restored")
    eq(Count(win.channels), 6, "ad window channels restored")
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "重新启用测试", nil)
    eq(#AdLines(), 5, "ads moved again after re-enabling")
    eq(#W.LinesOf(1), 5, "re-enabled filter hides ads from original")

    -- Say still off after re-enable; turn it back on.
    W.Deliver("CHAT_MSG_SAY", "只附魔65法伤，价格美丽，要的m", "说频道二号", nil)
    eq(#AdLines(), 5, "/say still not moved while say checkbox is off")
    ClickCheck("say")
    W.Deliver("CHAT_MSG_SAY", "只附魔65法伤，价格美丽，要的m", "说频道二号", nil)
    eq(#AdLines(), 6, "/say ads move again after re-enabling say")

    -- Simplify off: repeated text stays raw inside ad tab.
    ClickCheck("simplify")
    check(AllShutDB.simplify == false, "simplify checkbox writes false")
    local raw = "良心附魔，良心附魔，价格美丽，价格美丽，要的M"
    W.Deliver("CHAT_MSG_YELL", raw, "不精简测试", nil)
    eq(LastAd().msg, raw, "simplify=false keeps original text in ad tab")
    eq(#W.LinesOf(1), 6, "even unsimplified ads stay out of original windows")
    ClickCheck("simplify")

    -- Dedupe off: duplicates are shown every time.
    ClickCheck("dedupe")
    check(AllShutDB.dedupe == false, "dedupe checkbox writes false")
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "不去重测试", nil)
    local afterFirst = #AdLines()
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "不去重测试", nil)
    eq(#AdLines(), afterFirst + 1, "dedupe=false shows repeated shouts again")
    ClickCheck("dedupe")

    -- Ordinary chat clean toggle.
    local repeatMsg = "黑上，来个有钥匙的朋友，任何职业都可以~~~~黑上，来个有钥匙的朋友，任何职业都可以~~~~"
    ClickCheck("normalClean")
    check(AllShutDB.normalClean == false, "normalClean checkbox writes false")
    local beforeRaw = #W.LinesOf(1)
    W.Deliver("CHAT_MSG_CHANNEL", repeatMsg, "普通精简关闭测试", "交易")
    eq(#W.LinesOf(1), beforeRaw + 1, "normalClean=false still shows the ordinary message")
    eq(LastGeneral().msg, repeatMsg, "normalClean=false leaves repeated text untouched")
    ClickCheck("normalClean")
    check(AllShutDB.normalClean == true, "normalClean checkbox writes true")
    local beforeClean = #W.LinesOf(1)
    W.Deliver("CHAT_MSG_CHANNEL", repeatMsg, "普通精简恢复测试", "交易")
    eq(#W.LinesOf(1), beforeClean + 1, "normalClean=true shows the ordinary message")
    eq(LastGeneral().msg, "黑上，来个有钥匙的朋友，任何职业都可以~", "normalClean=true collapses repeated text in place")

    -- Ordinary chat dedupe toggle.
    local shout = "ZUG 来T 来N 来DPS 会的M 缺2人"
    ClickCheck("normalDedupe")
    check(AllShutDB.normalDedupe == false, "normalDedupe checkbox writes false")
    W.Deliver("CHAT_MSG_YELL", shout, "普通去重关闭测试", nil)
    local afterNoDedupe = #W.LinesOf(1)
    W.Deliver("CHAT_MSG_YELL", shout, "普通去重关闭测试", nil)
    eq(#W.LinesOf(1), afterNoDedupe + 1, "normalDedupe=false shows repeated ordinary shouts")
    ClickCheck("normalDedupe")
    check(AllShutDB.normalDedupe == true, "normalDedupe checkbox writes true")
    W.Deliver("CHAT_MSG_YELL", shout, "普通去重恢复测试", nil)
    local afterReDedupe = #W.LinesOf(1)
    W.Deliver("CHAT_MSG_YELL", shout, "普通去重恢复测试", nil)
    eq(#W.LinesOf(1), afterReDedupe, "normalDedupe=true suppresses the second identical shout")

    -- Lockpicking recognition toggle.
    ClickCheck("lock")
    check(AllShutDB.lock == false, "lock checkbox writes false")
    local adBeforeLock = #AdLines()
    local gBeforeLock = #W.LinesOf(1)
    W.Deliver("CHAT_MSG_CHANNEL", "免费开锁，人在铁桥，直接来就行", "关开锁测试", "喊")
    eq(#AdLines(), adBeforeLock, "lock=false keeps lockpicking ad out of the ad tab")
    eq(#W.LinesOf(1), gBeforeLock + 1, "lock=false leaves lockpicking ad in 综合")
    ClickCheck("lock")
    check(AllShutDB.lock == true, "lock checkbox writes true")
    local adBeforeLock2 = #AdLines()
    W.Deliver("CHAT_MSG_CHANNEL", "免费开锁，人在铁桥，直接来就行", "开开锁测试", "喊")
    eq(#AdLines(), adBeforeLock2 + 1, "lock=true moves lockpicking ad to the ad tab")

    -- Buff-request recognition toggle.
    ClickCheck("buffRequest")
    check(AllShutDB.buffRequest == false, "buffRequest checkbox writes false")
    local adBeforeBuff = #AdLines()
    local gBeforeBuff = #W.LinesOf(1)
    W.Deliver("CHAT_MSG_SAY", "求buff 谢谢大佬 大佬发大财！", "关BUFF测试", nil)
    eq(#AdLines(), adBeforeBuff, "buffRequest=false keeps buff request out of the ad tab")
    eq(#W.LinesOf(1), gBeforeBuff + 1, "buffRequest=false leaves buff request in 综合")
    ClickCheck("buffRequest")
    check(AllShutDB.buffRequest == true, "buffRequest checkbox writes true")
    local adBeforeBuff2 = #AdLines()
    W.Deliver("CHAT_MSG_SAY", "求buff 谢谢大佬 大佬发大财！", "开BUFF测试", nil)
    eq(#AdLines(), adBeforeBuff2 + 1, "buffRequest=true moves buff request to the ad tab")

    -- Bubble interception toggle.
    ClickCheck("hideBubbles")
    check(AllShutDB.hideBubbles == false, "hideBubbles checkbox writes false")
    W.bubbles = {}
    local adBeforeBubble = #AdLines()
    W.Deliver("CHAT_MSG_SAY", "求点BUFF 谢谢 好人一生平安", "关闭气泡测试", nil)
    W.Advance(0.2)
    eq(#AdLines(), adBeforeBubble + 1, "ad still moves to the ad tab when hideBubbles=false")
    check(#W.bubbles == 1 and W.bubbles[1].outer:IsShown() and W.bubbles[1].outer._hideCount == 0
        and W.bubbles[1].overlay:IsShown() and W.bubbles[1].overlay._hideCount == 0,
        "hideBubbles=false leaves the say bubble and overlay visible")
    ClickCheck("hideBubbles")
    check(AllShutDB.hideBubbles == true, "hideBubbles checkbox writes true")
    W.bubbles = {}
    W.Deliver("CHAT_MSG_SAY", "求点BUFF 谢谢 好人一生平安", "开启气泡测试", nil)
    W.Advance(0)
    check(#W.bubbles == 1 and W.bubbles[1].outer._hideCount >= 1
        and W.bubbles[1].overlay._hideCount >= 1,
        "hideBubbles=true hides the say bubble and overlay")

    -- Main-city-only bubble option toggle updates DB and zone status text.
    ClickCheck("cityOnlyBubbles")
    check(AllShutDB.cityOnlyBubbles == false, "cityOnlyBubbles checkbox writes false")
    check(f.bubbleZoneStatus:GetText():find("仅主城屏蔽已关闭", 1, true) ~= nil,
        "bubble status reflects cityOnlyBubbles=false")
    ClickCheck("cityOnlyBubbles")
    check(AllShutDB.cityOnlyBubbles == true, "cityOnlyBubbles checkbox writes true")
    check(f.bubbleZoneStatus:GetText():find("当前在主城", 1, true) ~= nil,
        "bubble status reflects cityOnlyBubbles=true in city")

    -- Escape/close hides the panel.
    f:Hide()
    check(not f:IsShown(), "options panel hides")
end

print("-- slash commands")
do
    W.ClearLines()
    local before = #W.printed
    check(SLASH_ALLSHUT1 == "/allshut" and SLASH_ALLSHUT2 == "/adtidy"
        and SLASH_ALLSHUT3 == "/fmds", "primary command plus legacy aliases registered")
    check(type(SlashCmdList["ALLSHUT"]) == "function", "slash handler registered under ALLSHUT")
    RunSlash("rename 广告专区")
    check(AllShutDB.tabName == "广告专区" and W.windows[5].name == "广告专区",
        "/allshut rename renames the tab in place")
    check(HasPrinted("标签页已改名为「广告专区」"), "/allshut rename announces the change")
    RunSlash("rename Party")
    eq(AllShutDB.tabName, "广告专区", "invalid /allshut rename keeps the previous name")
    eq(W.windows[5].name, "广告专区", "invalid /allshut rename leaves the window name")
    RunSlash("rename 附魔大水")
    check(AllShutDB.tabName == "附魔大水" and W.windows[5].name == "附魔大水",
        "/allshut rename restores the default name")
    RunSlash("status")
    check(HasPrinted("状态：已启用"), "/allshut status prints state")
    check(HasPrinted("气泡=开(仅主城)"), "/allshut status reports city-only bubble mode")
    check(HasPrinted("当前区域=主城"), "/allshut status reports main-city zone")
    RunSlash("check 只附魔65法伤，价格美丽，要的M")
    check(HasPrinted("判定：是广告 [附魔]"), "/allshut check classifies an ad")
    check(HasPrinted("精简后：只附魔65法伤，价格美丽，要的M"), "/allshut check prints cleaned text")
    RunSlash("check 感谢你的BUFF")
    check(HasPrinted("判定：不是广告"), "/allshut check rejects normal chat")
    RunSlash("clear")
    check(HasPrinted("已清空重复判定记录"), "/allshut clear works")
    -- After clearing, the same ad should show again.
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "风 嗷嗷", nil)
    eq(#AdLines(), 1, "after /allshut clear the same ad shows again")
    RunSlash("off")
    check(AllShutDB.enabled == false, "/allshut off disables")
    RunSlash("on")
    check(AllShutDB.enabled == true, "/allshut on enables")
    RunSlash("rebuild")
    check(HasPrinted("标签页「附魔大水」已就绪"), "/allshut rebuild succeeds")
    RunSlash("unknown-command")
    check(HasPrinted("未知命令"), "unknown slash command shows help")
    RunSlash("bubbles")
    check(HasPrinted("气泡扫描"), "/allshut bubbles prints sweep summary")
    check(HasPrinted("每 0.5 秒一次"), "/allshut bubbles explains scan cadence")
end

print("-- duplicate window creation does not happen")
do
    eq(W.windows[6], nil, "no extra chat window was allocated")
    RunSlash("rebuild")
    eq(W.windows[6], nil, "rebuild reuses the existing window")
end

print("-- legacy tab name is migrated in place")
do
    -- A v1.0.0 build created the tab as "附魔·大水"; rebuild must rename the
    -- same window instead of allocating a second tab.
    W.windows[5].name = "附魔·大水"
    RunSlash("rebuild")
    eq(W.windows[5].name, "附魔大水", "legacy tab renamed to the shorter name")
    eq(W.windows[6], nil, "no second tab created while migrating")

    -- A leftover previous-default tab is also adopted when a custom tab name
    -- is configured (covers upgrading from a database with custom tabName).
    RunSlash("rename 过滤")
    W.windows[5].name = "附魔大水"
    RunSlash("rebuild")
    eq(W.windows[5].name, "过滤", "leftover old-default tab renamed to the configured custom name")
    eq(W.windows[6], nil, "no second tab created while adopting the leftover tab")
    RunSlash("rename 附魔大水")
    eq(W.windows[5].name, "附魔大水", "tab name restored after adoption test")
end

print("-- unsynced channel does not consume dedupe state")
do
    W.ClearLines()
    local win = W.windows[5]
    -- Simulate the brief login window where the tab exists but its live
    -- channel list has not been synchronised yet (e.g. just after a
    -- UPDATE_CHAT_WINDOWS reset).
    win.channels["喊"] = nil
    win.frame.channelList = {}
    local ad = "只附魔65法伤，价格美丽，要的M"
    W.Deliver("CHAT_MSG_CHANNEL", ad, "同步测试师", "喊")
    eq(#AdLines(), 0, "unsynced tab cannot display the channel line yet")
    eq(#W.LinesOf(1), 0, "normal tab still hides the ad during the gap")

    -- SyncAdWindowChannels runs again (channel notice / timer).
    W.FireEvent("CHAT_MSG_CHANNEL_NOTICE", "YOU_CHANGED")
    W.FlushTimers()
    check(win.frame.channelList and #win.frame.channelList == 6, "channel notice triggers a full re-sync")

    W.Deliver("CHAT_MSG_CHANNEL", ad, "同步测试师", "喊")
    eq(#AdLines(), 1, "the same shout is not lost to dedupe after channels sync")
    eq(LastAd() and LastAd().sender, "同步测试师", "synced ad recorded once")
    W.Deliver("CHAT_MSG_CHANNEL", ad, "同步测试师", "喊")
    eq(#AdLines(), 1, "and it deduplicates normally afterwards")
end

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
