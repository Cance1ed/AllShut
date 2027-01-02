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
        { "CHAT_MSG_CHANNEL", "深穴1-8装备50/100起（烂的装备团长50回收），来附魔合剂药剂拉满的ZQS，ND=2", "路人 丙" },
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
        and not W.bubbles[1].child:IsShown()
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

    -- An icon is a tag in the chat event and a picture in the bubble.
    W.bubbleDisplayText = function(text)
        return (text:gsub("{[^{}]+}", "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t"))
    end
    -- Screenshot: two enchanters who also buy chests. Nothing of theirs was moved.
    W.bubbles = {}
    adN = #AdLines()
    gN = #W.LinesOf(1)
    W.Deliver("CHAT_MSG_YELL", "~纯手工~附魔~可定制搭配，声望附魔齐全。法师传送上门附魔~送吃喝送门~祝各位游戏愉快，天天见紫{圆形}不附魔也送吃喝~新手答疑~《喵喵附魔》另高价收箱子~今日十字军15G!!!", "收箱子的附魔师", nil)
    W.Deliver("CHAT_MSG_YELL", "真人附魔/代工 十字军17G/复灼热4G/启示恢复洞察胸10智10耐-腕65法伤100G 手10敏15力5药矿10剥皮 1速-鞋7耐7敏8移速，25敏44G15敏4属性44G/16法伤9智9力9防等-盾9耐-披风5敏5抗70护甲-副手项链回收各种箱", "回收箱子的附魔师", nil)
    eq(#AdLines(), adN + 2, "both enchanters who also buy chests are moved to the ad tab")
    eq(#W.LinesOf(1), gN, "and are gone from 综合")
    W.Advance(0)
    check(not W.bubbles[1].outer:IsShown() and not W.bubbles[2].outer:IsShown(),
        "both of their bubbles are hidden")

    -- The bubble of a repeated ordinary yell goes as well, whatever the tag.
    for i, tag in ipairs({ "{圆形}", "{rt6}", "{RT6}", "{星形}", "{金币}" }) do
        W.bubbles = {}
        local shout = tag .. "今晚八点铁炉堡合影留念第" .. i .. "期" .. tag
        W.Deliver("CHAT_MSG_YELL", shout, "图标气泡", nil)
        W.Advance(5)
        check(W.bubbles[1].outer:IsShown(), "the first yell with " .. tag .. " keeps its bubble")
        W.Deliver("CHAT_MSG_YELL", shout, "图标气泡", nil)
        W.Advance(0)
        check(not W.bubbles[2].outer:IsShown(), "the bubble of the repeated yell with " .. tag .. " is hidden")
    end
    W.bubbleDisplayText = nil

    -- The engine may build a brand-new bubble a while after the chat event.
    local adText = "出售大水，开门都是1G 桥头"
    local normalText = "感谢你的BUFF了，好人诸事顺遂 一生平安。"
    W.bubbles = {}
    W.Deliver("CHAT_MSG_YELL", adText, "迟到气泡", nil)
    local late = table.remove(W.bubbles)
    for _ = 1, 5 do W.Advance(0.1) end
    check(late.outer:IsShown(), "sanity: the late bubble has not been seen yet")
    W.bubbles[1] = late
    W.Advance(0.2)
    check(not late.outer:IsShown() and late.outer:GetAlpha() == 0 and not late.child:IsShown()
        and not late.overlay:IsShown(), "bubble built half a second after the event is still hidden")

    -- The engine shows the same ad again: the OnShow hook catches it.
    W.Advance(5)
    late.overlay:Show()
    late.outer:Show()
    W.Advance(0)
    check(not late.outer:IsShown() and not late.child:IsShown() and not late.overlay:IsShown(),
        "ad bubble shown again by the engine is hidden again")

    -- Pooled frame recycled for an ordinary line must become visible again.
    W.Advance(5)
    late.font._text = normalText
    late.outer:Show()
    W.Advance(0)
    check(late.outer:IsShown() and late.outer:GetAlpha() == 1 and late.child:IsShown(),
        "recycled frame showing a normal line gets its visibility restored")

    -- Ad bubbles that are already up when the player arrives (login, /reload).
    W.bubbles = {}
    local strayAd = W.AddBubble(adText)
    local strayBuff = W.AddBubble("大哥们给个状态谢谢了大哥们给个状态谢谢了大哥们给个状态谢谢了")
    local strayNormal = W.AddBubble(normalText)
    local strayForbidden = W.AddBubble("求个状态 谢谢", true)
    W.FireEvent("PLAYER_ENTERING_WORLD")
    W.Advance(0)
    check(not strayAd.outer:IsShown() and not strayAd.overlay:IsShown(),
        "ad bubble that was already up is hidden")
    check(not strayBuff.outer:IsShown() and not strayBuff.overlay:IsShown(),
        "给个状态 bubble that was already up is hidden")
    check(strayNormal.outer._hideCount == 0 and strayNormal.overlay._hideCount == 0,
        "ordinary bubble that was already up is left alone")
    check(strayForbidden.outer._hideCount == 0, "forbidden bubble is skipped")
    W.FlushTimers()

    -- A skin's frame that existed before its bubble was first listed.
    local early = W.AddBubble(adText)
    W.bubbles = {}
    W.AddBubble(adText)
    W.FireEvent("ZONE_CHANGED_NEW_AREA")
    W.Advance(0)
    check(early.outer:IsShown(), "sanity: an unlisted bubble is not touched")
    W.bubbles[2] = early
    W.Advance(0)
    check(not early.outer:IsShown() and not early.overlay:IsShown(),
        "skin overlay found for a bubble that is listed later")

    -- Nothing runs while there is nothing to hide, and a bubble that has not
    -- changed is not judged twice.
    local realClassify, realGetChildren = AllShutCore.Classify, UIParent.GetChildren
    local listed, judged, walked = 0, 0, 0
    C_ChatBubbles.GetAllChatBubbles = function(...) listed = listed + 1; return realGetAll(...) end
    AllShutCore.Classify = function(...) judged = judged + 1; return realClassify(...) end
    UIParent.GetChildren = function(...) walked = walked + 1; return realGetChildren(...) end
    W.Advance(5)
    listed, judged, walked = 0, 0, 0
    for _ = 1, 50 do W.Advance(0.2) end
    eq(listed + judged + walked, 0, "nothing is scanned while nothing is being hidden")
    W.Deliver("CHAT_MSG_CHANNEL", adText, "频道广告商", "喊")
    for _ = 1, 10 do W.Advance(0.2) end
    eq(judged, 1, "a line is analysed once, not once per chat window")
    eq(listed, 0, "channel ads have no bubble and do not start a scan")
    W.Deliver("CHAT_MSG_YELL", adText, "喊话广告商", nil)
    for _ = 1, 50 do W.Advance(0.2) end
    eq(judged, 3, "one analysis for the line and one for its bubble")
    eq(walked, 1, "UIParent is walked once for the new bubble's skin")
    check(listed >= 3 and listed <= 8, "a hidden line causes a handful of checks", listed)
    C_ChatBubbles.GetAllChatBubbles = realGetAll
    AllShutCore.Classify, UIParent.GetChildren = realClassify, realGetChildren

    -- With /say recognition off, only bubbles of hidden /yell lines go.
    AllShutDB.includeSay = false
    W.bubbles = {}
    W.Deliver("CHAT_MSG_YELL", adText, "只喊不说", nil)
    W.Advance(0)
    check(not W.bubbles[1].outer:IsShown(), "yell ad bubble is hidden while /say recognition is off")
    W.Advance(30)
    W.bubbles = {}
    W.Deliver("CHAT_MSG_SAY", adText, "只说不喊", nil)
    W.Deliver("CHAT_MSG_YELL", "卖水拉，快来买啊，开门1金。", "只喊不说二号", nil)
    W.Advance(0)
    check(W.bubbles[1].outer:IsShown() and W.bubbles[1].outer._hideCount == 0,
        "/say ad that stays in chat keeps its bubble")
    check(not W.bubbles[2].outer:IsShown(), "yell ad next to it is still hidden")
    AllShutDB.includeSay = true

    -- Only-in-main-city bubble suppression (default on).
    check(AllShutDB.cityOnlyBubbles == true, "cityOnlyBubbles defaults to true")
    local function EnterZone(name)
        W.zone = name
        W.FireEvent("ZONE_CHANGED_NEW_AREA")
        W.Advance(0)
    end
    W.Advance(30)
    EnterZone("艾尔文森林")
    W.bubbles = {}
    local adsBefore = #AdLines()
    W.Deliver("CHAT_MSG_YELL", adText, "野外广告商", nil)
    local wild = W.bubbles[1]
    for _ = 1, 10 do W.Advance(0.2) end
    eq(#AdLines(), adsBefore + 1, "wilderness ad still moves to the ad tab")
    check(wild.outer:IsShown() and wild.outer._hideCount == 0 and wild.outer:GetAlpha() == 1
        and wild.overlay:IsShown(), "outside main city the ad bubble is left completely alone")

    EnterZone("铁炉堡")
    check(not wild.outer:IsShown() and wild.outer:GetAlpha() == 0,
        "entering a main city hides the ad bubble that is up")
    EnterZone("荆棘谷")
    check(wild.outer:GetAlpha() == 1 and wild.child:IsShown(),
        "leaving the main city gives the frame back to the engine")
    check(wild.outer._showCount == 0, "giving a frame back does not bring the old bubble back")
    wild.font._text = "野外普通聊天"
    wild.outer:Show()
    W.Advance(0)
    check(wild.outer:IsShown() and wild.child:IsShown() and wild.outer:GetAlpha() == 1,
        "frame recycled after leaving the city shows normal bubbles")

    wild.font._text = adText
    AllShutDB.cityOnlyBubbles = false
    EnterZone("荒芜之地")
    check(not wild.outer:IsShown() and wild.outer:GetAlpha() == 0,
        "cityOnlyBubbles=false hides bubbles outside cities too")
    AllShutDB.cityOnlyBubbles = true
    EnterZone("荆棘谷")
    check(wild.outer:GetAlpha() == 1, "restored again outside the city")
    EnterZone("Ironforge")
    check(wild.outer:GetAlpha() == 0, "English main-city zone name also counts as a city")
    EnterZone("铁炉堡")
    W.FlushTimers()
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
    local ON, OFF, PROBLEM = "common-icon-checkmark", "common-icon-yellowx", "services-icon-warning"
    local PAGES = {
        detect = { "enchant", "water", "lock", "buffRequest", "includeSay" },
        clean = { "dedupe", "simplify", "normalDedupe", "normalClean" },
        bubbles = { "hideBubbles", "cityOnlyBubbles" },
        tab = {},
    }

    eq(_G.AllShutOptionsFrame, nil, "the panel is not built before it is opened")
    RunSlash("")
    local f = _G.AllShutOptionsFrame
    check(f ~= nil and f:IsShown(), "/allshut opens the panel")
    eq(f._template, "DefaultPanelTemplate", "the panel uses the game's own opaque frame")
    check(#UISpecialFrames == 1 and UISpecialFrames[1] == "AllShutOptionsFrame", "Escape closes the panel")
    eq(f:GetScript("OnUpdate"), nil, "the open panel does not poll every frame")

    local function StatusIs(status, icon, text, label)
        check(status.icon._atlas == icon and status:GetText():find(text, 1, true) ~= nil, label,
            tostring(status.icon._atlas) .. " " .. status:GetText())
    end
    local function NoteIs(note, colour, text, label)
        local c = note._color
        local is = c[1] == 1 and "red" or c[2] > c[1] and "green" or "grey"
        check(is == colour and note:GetText():find(text, 1, true) ~= nil, label, is .. " " .. note:GetText())
    end
    local function Click(button) button:GetScript("OnClick")(button) end

    -- The main switch is always visible; every other control is on its page.
    eq(f.checks.enabled:GetParent(), f, "the main switch stays visible on every page")
    local toggles = 1
    for page, keys in pairs(PAGES) do
        for i = 1, #keys do
            toggles = toggles + 1
            local toggle = f.checks[keys[i]]
            check(toggle:GetParent() == f.pages[page], keys[i] .. " is on the " .. page .. " page")
            eq(toggle:GetChecked(), AllShutDB[keys[i]], keys[i] .. " shows the saved setting")
        end
    end
    eq(Count(f.checks), toggles, "every toggle is accounted for")
    check(f.keywordBox:GetParent() == f.pages.detect and f.dedupeSlider:GetParent() == f.pages.clean
        and f.tabNameBox:GetParent() == f.pages.tab, "keywords, repeat time and tab name are on their pages")

    local function ShownPages()
        local shown = {}
        for name, page in pairs(f.pages) do if page:IsShown() then shown[#shown + 1] = name end end
        return table.concat(shown, ",")
    end
    eq(Count(f.pages), 4, "there are four pages")
    eq(ShownPages(), "detect", "the recognition page comes first")
    for _, key in ipairs({ "clean", "bubbles", "tab", "detect" }) do
        Click(f.nav[key])
        eq(ShownPages(), key, "its button shows only the " .. key .. " page")
    end

    StatusIs(f.status, ON, "「附魔大水」", "the status line names the tab ads go to")
    StatusIs(f.tabStatus, ON, "「附魔大水」已就绪", "the tab page reports the tab as ready")
    StatusIs(f.bubbleStatus, ON, "铁炉堡是主城", "the bubble page reports the main city")
    eq(f.dedupeSlider:GetLabel(), "10 分钟", "the slider shows the saved time")
    eq(f.tabNameBox:GetText(), "附魔大水", "the name box shows the tab name")

    -- State changes reach the open panel without touching text being typed.
    f.keywordBox:SetFocus()
    f.keywordBox:SetText("还没打完")
    W.zone = "西部荒野"
    W.FireEvent("ZONE_CHANGED_NEW_AREA")
    StatusIs(f.bubbleStatus, OFF, "西部荒野不是主城", "the bubble page follows the zone")
    eq(f.keywordBox:GetText(), "还没打完", "a status update leaves the text being typed alone")
    f.keywordBox:GetScript("OnEscapePressed")(f.keywordBox)
    check(f.keywordBox:GetText() == "" and AllShutDB.extraKeywords == "" and not f.keywordBox:HasFocus(),
        "Escape drops the unsaved keywords")
    W.zone = "铁炉堡"
    W.FireEvent("ZONE_CHANGED_NEW_AREA")

    local moved, deduped = tonumber(f.moved:GetText()), tonumber(f.deduped:GetText())
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "计数附魔师", nil)
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "计数附魔师", nil)
    check(tonumber(f.moved:GetText()) == moved + 1 and tonumber(f.deduped:GetText()) == deduped + 1,
        "the counters follow the chat while the panel is open")
    W.ClearLines()

    -- Turn off /say recognition.
    ClickCheck("includeSay")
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
    check(f.keywordNote:GetText():find("例如", 1, true) ~= nil, "without keywords an example is shown")
    f.keywordBox:SetFocus()
    f.keywordBox:SetText(" 裁缝, 炼金，裁缝 ")
    f.keywordBox:GetScript("OnEnterPressed")(f.keywordBox)
    eq(AllShutDB.extraKeywords, "裁缝, 炼金，裁缝", "Enter saves the keywords")
    eq(f.keywordNote:GetText(), "正在识别 2 个词：裁缝、炼金", "the words in use are listed below the box")
    W.Deliver("CHAT_MSG_CHANNEL", "裁缝代工 月布包 1G 要的M", "裁缝师", "交易")
    eq(#AdLines(), 3, "custom keyword catches tailor ad")
    W.Deliver("CHAT_MSG_CHANNEL", "工程学代做 1G", "工程师", "交易")
    eq(#AdLines(), 3, "unrelated profession ad not caught")
    eq(#W.LinesOf(1), 4, "unrelated profession ad stays in 综合")

    -- Repeat time.
    f.dedupeSlider:SetValue(1)
    eq(AllShutDB.dedupeMinutes, 1, "moving the slider saves the time")
    eq(f.dedupeSlider:GetLabel(), "1 分钟", "and shows it")
    f.dedupeSlider:SetValue(999)
    eq(AllShutDB.dedupeMinutes, 60, "the slider ends at 60 minutes")
    f.dedupeSlider:SetValue(10)

    -- Custom tab name.
    local function TypeName(text)
        f.tabNameBox:SetFocus()
        f.tabNameBox:SetText(text)
        f.tabNameBox:GetScript("OnEnterPressed")(f.tabNameBox)
    end
    local function Rejected(text, reason, label)
        local printed = #W.printed
        TypeName(text)
        check(AllShutDB.tabName == "附魔大水" and W.windows[5].name == "附魔大水", label .. " is rejected")
        eq(f.tabNameBox:GetText(), text, label .. " stays in the box to be corrected")
        NoteIs(f.tabNameNote, "red", reason, label .. " is explained below the box")
        eq(#W.printed, printed, label .. " adds nothing to chat")
    end
    Rejected("   ", "不能为空", "an empty name")
    Rejected("Party", "已经有名为「Party」", "the name of another tab")
    Rejected("这是一个特别特别特别长的标签名字", "标签名太长", "an over-long name")
    Rejected("|cffff0000坏", "| 符号", "a name with a colour code")
    f.tabNameBox:SetFocus()
    f.tabNameBox:GetScript("OnEscapePressed")(f.tabNameBox)
    eq(f.tabNameBox:GetText(), "附魔大水", "Escape puts the name in use back")
    NoteIs(f.tabNameNote, "grey", "最多 8 个汉字", "and removes the error")

    TypeName("  广告  ")
    eq(AllShutDB.tabName, "广告", "custom tab name saved and trimmed")
    eq(W.windows[5].name, "广告", "existing chat window renamed in place")
    eq(W.windows[6], nil, "renaming does not create another chat window")
    eq(f.tabNameBox:GetText(), "广告", "tab name box shows accepted name")
    NoteIs(f.tabNameNote, "green", "已改名为「广告」", "the rename is confirmed below the box")
    StatusIs(f.status, ON, "「广告」", "the status line uses the new name")
    local linesBeforeRename = #AdLines()
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "改名后测试", nil)
    eq(#AdLines(), linesBeforeRename + 1, "ads still route after renaming the tab")
    eq(#W.LinesOf(1), 4, "ads still hidden from 综合 after rename")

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
    StatusIs(f.status, OFF, "已停用", "the status line shows that the filter is off")
    StatusIs(f.bubbleStatus, OFF, "没有开启", "the bubble page shows that nothing is hidden")
    check(not f.rebuildButton:IsEnabled() and f.checks.enchant:IsEnabled(),
        "only the rebuild button is locked; settings can still be prepared")

    -- Re-enable.
    ClickCheck("enabled")
    check(AllShutDB.enabled == true, "enabled checkbox writes true")
    check(f.rebuildButton:IsEnabled(), "the rebuild button works again")
    eq(#(W.filters["CHAT_MSG_YELL"] or {}), 1, "YELL filter restored")
    eq(Count(win.groups), 2, "ad window groups restored")
    eq(Count(win.channels), 6, "ad window channels restored")
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "重新启用测试", nil)
    eq(#AdLines(), 5, "ads moved again after re-enabling")
    eq(#W.LinesOf(1), 5, "re-enabled filter hides ads from original")

    -- Say still off after re-enable; turn it back on.
    W.Deliver("CHAT_MSG_SAY", "只附魔65法伤，价格美丽，要的m", "说频道二号", nil)
    eq(#AdLines(), 5, "/say still not moved while say checkbox is off")
    ClickCheck("includeSay")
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
    eq(f.dedupeSlider._enabled, false, "the slider is locked while it has no effect")
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "不去重测试", nil)
    local afterFirst = #AdLines()
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "不去重测试", nil)
    eq(#AdLines(), afterFirst + 1, "dedupe=false shows repeated shouts again")
    ClickCheck("dedupe")
    eq(f.dedupeSlider._enabled, true, "the slider is unlocked again")

    -- The button forgets what has been shown, and says so next to it.
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "清空测试", nil)
    local beforeClear, printedBeforeClear = #AdLines(), #W.printed
    Click(f.clearButton)
    NoteIs(f.clearNote, "green", "已清空去重记录", "clearing is confirmed next to the button")
    eq(#W.printed, printedBeforeClear, "clearing from the panel adds nothing to chat")
    W.Deliver("CHAT_MSG_YELL", "只附魔65法伤，价格美丽，要的m", "清空测试", nil)
    eq(#AdLines(), beforeClear + 1, "the same shout shows once more after clearing")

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
    check(not f.checks.cityOnlyBubbles:IsEnabled(), "the main city option is locked while it has no effect")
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
    check(f.checks.cityOnlyBubbles:IsEnabled(), "the main city option is unlocked again")
    W.bubbles = {}
    W.Deliver("CHAT_MSG_SAY", "求点BUFF 谢谢 好人一生平安", "开启气泡测试", nil)
    W.Advance(0)
    check(#W.bubbles == 1 and W.bubbles[1].outer._hideCount >= 1
        and W.bubbles[1].overlay._hideCount >= 1,
        "hideBubbles=true hides the say bubble and overlay")

    -- Switching a category off counts for bubbles at once, even for words that
    -- were hidden a moment ago.
    W.bubbles = {}
    W.Deliver("CHAT_MSG_YELL", "FM 十字军 16G 要的M", "气泡附魔师", nil)
    W.Advance(0)
    check(not W.bubbles[1].outer:IsShown(), "the bubble of an enchanting ad is hidden")
    ClickCheck("enchant")
    local gBeforeSwitch = #W.LinesOf(1)
    W.Deliver("CHAT_MSG_YELL", "FM 十字军 16G 要的M", "另一个附魔师", nil)
    W.Advance(0.2)
    eq(#W.LinesOf(1), gBeforeSwitch + 1, "the same words show in 综合 once 附魔 is off")
    check(W.bubbles[2].outer:IsShown() and W.bubbles[2].child:IsShown(), "and keep their bubble")
    ClickCheck("enchant")

    -- Main-city-only bubble option toggle updates DB and zone status text.
    ClickCheck("cityOnlyBubbles")
    check(AllShutDB.cityOnlyBubbles == false, "cityOnlyBubbles checkbox writes false")
    StatusIs(f.bubbleStatus, ON, "所有区域", "bubble status reflects cityOnlyBubbles=false")
    ClickCheck("cityOnlyBubbles")
    check(AllShutDB.cityOnlyBubbles == true, "cityOnlyBubbles checkbox writes true")
    StatusIs(f.bubbleStatus, ON, "铁炉堡是主城", "bubble status reflects cityOnlyBubbles=true in city")

    -- Slash commands show up in an open panel.
    RunSlash("off")
    check(not f.checks.enabled:GetChecked(), "/allshut off unticks the main switch")
    StatusIs(f.status, OFF, "已停用", "/allshut off updates the status line")
    RunSlash("on")
    check(f.checks.enabled:GetChecked(), "/allshut on ticks it again")

    -- Closing the panel saves what was typed and gives the keyboard back.
    f.keywordBox:SetFocus()
    f.keywordBox:SetText("珠宝")
    f:Hide()
    check(not f:IsShown() and not f.keywordBox:HasFocus(), "closing the panel releases the keyboard")
    eq(AllShutDB.extraKeywords, "珠宝", "and saves the text")
    RunSlash("")
    eq(f.keywordNote:GetText(), "正在识别 1 个词：珠宝", "the panel opens again with the saved words")
    NoteIs(f.clearNote, "grey", "清空后", "old results are gone when the panel opens again")
    f.keywordBox:SetFocus()
    f.keywordBox:SetText("")
    f.keywordBox:GetScript("OnEnterPressed")(f.keywordBox)

    -- The player closed the tab: say so, and bring it back from the panel.
    TypeName("附魔大水")
    W.windows[5].active = false
    W.FireEvent("UPDATE_CHAT_WINDOWS")
    W.FlushTimers()
    StatusIs(f.status, PROBLEM, "「独立标签」页重建", "a missing tab is reported on top")
    StatusIs(f.tabStatus, PROBLEM, "找不到「附魔大水」", "and on the tab page")
    local open = _G.FCF_OpenNewWindow
    _G.FCF_OpenNewWindow = function() end
    Click(f.rebuildButton)
    NoteIs(f.rebuildNote, "red", "聊天窗口已满", "a failed rebuild says what to do")
    _G.FCF_OpenNewWindow = open
    Click(f.rebuildButton)
    W.FlushTimers()
    NoteIs(f.rebuildNote, "green", "「附魔大水」已就绪", "the button brings the tab back")
    StatusIs(f.status, ON, "「附魔大水」", "and the status line is fine again")
    check(W.windows[5].active and W.windows[5].name == "附魔大水" and W.windows[6] == nil,
        "exactly one tab was created")
    f:Hide()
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
    check(HasPrinted("判定：不是广告（"), "/allshut check rejects normal chat")
    RunSlash("check MC金团 来附魔药水齐的奶 M我")
    check(HasPrinted("判定：不是广告，是组队或招人消息"), "/allshut check explains why a recruiting line stays")
    RunSlash("clear")
    check(HasPrinted("已清空去重记录"), "/allshut clear works")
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
    check(HasPrinted("气泡拦截：生效中"), "/allshut bubbles reports whether bubbles are being hidden")
    check(HasPrinted("个气泡框"), "/allshut bubbles reports the known bubble frames")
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

print("-- only ads reach the tab: community chat, and chat that add-ons may not read")
do
    local f = _G.AllShutOptionsFrame
    local RESTRICTION, STATE = Enum.AddOnRestrictionType, Enum.AddOnRestrictionState
    local COMMUNITY = "Community:123:1"
    local ad = "只附魔65法伤，价格美丽，要的M"

    -- Ordinary lines on every path that leads to the tab, starting with the two
    -- that a player found there. Returns how many 综合 should show.
    local function Chatter()
        W.ClearLines()
        W.Deliver("CHAT_MSG_CHANNEL", "有免费开箱子的吗", "路人 甲", "喊")
        W.Deliver("CHAT_MSG_CHANNEL", "|cffffff00|Hquest:80411:60|h[重铸秩序]|h|r", "路人 乙", "喊")
        W.Deliver("CHAT_MSG_COMMUNITIES_CHANNEL", "今晚八点集合", "群组成员", COMMUNITY)
        W.Deliver("CHAT_MSG_SAY", "跟上", "队友", nil)
        W.Deliver("CHAT_MSG_YELL", "拉怪了", "队友", nil)
        W.Deliver("CHAT_MSG_EMOTE", "跳起舞来。", "队友", nil)
        return 6
    end
    local function OnlyAdsMove(label)
        W.Advance(61)   -- past the 60 seconds in which a repeated line is dropped
        local lines = Chatter()
        eq(#AdLines(), 0, label .. ": ordinary lines stay out of the tab")
        eq(#W.LinesOf(1), lines, label .. ": and stay in 综合")
        W.ClearLines()
        W.Deliver("CHAT_MSG_CHANNEL", ad, label, "喊")
        check(#AdLines() == 1 and #W.LinesOf(1) == 0, label .. ": an ad moves to the tab")
    end
    local function TabIsSilent(label)
        local lines = Chatter()
        eq(#AdLines(), 0, label .. ": nothing enters the tab")
        eq(#W.LinesOf(1), lines, label .. ": 综合 shows every line")
        W.ClearLines()
        W.Deliver("CHAT_MSG_CHANNEL", ad, label, "喊")
        W.Deliver("CHAT_MSG_YELL", ad, label, nil)
        check(#AdLines() == 0 and #W.LinesOf(1) == 2, label .. ": ads stay in 综合 instead of getting lost")
    end
    local function Events(id)
        local names = {}
        for event in pairs(W.windows[id].frame.registered) do names[#names + 1] = event end
        table.sort(names)
        return table.concat(names, " ")
    end

    -- A community whose chat was added to 综合; the tab subscribes to it as well.
    W.joinedChannels[#W.joinedChannels + 1] = { id = 7, name = COMMUNITY, zone = 0 }
    W.windows[1].channels[COMMUNITY] = 0
    W.FireEvent("CHAT_MSG_CHANNEL_NOTICE", "YOU_CHANGED")
    W.FlushTimers()
    OnlyAdsMove("open world")

    -- Walking into an instance: filters are skipped from now on.
    local tabEvents, otherEvents = Events(5), Events(1) .. Events(4)
    RunSlash("")
    W.LockChat(true)
    TabIsSilent("instance")
    eq(Events(1) .. Events(4), otherEvents, "the other windows are left alone")
    check(f.status.icon._atlas == "common-icon-yellowx" and f.status:GetText():find("已暂停", 1, true) ~= nil,
        "the open panel says that moving ads is paused", f.status:GetText())
    check(f.tabStatus:GetText():find("离开后自动恢复", 1, true) ~= nil, "and when it goes on", f.tabStatus:GetText())
    RunSlash("status")
    check(HasPrinted("已暂停搬移"), "/allshut status says so too")

    W.FireEvent("UPDATE_CHAT_WINDOWS")
    TabIsSilent("windows set up again")
    W.FlushTimers()
    TabIsSilent("and checked by the add-on")

    W.LockChat(false)
    eq(Events(5), tabEvents, "outside, the tab listens to exactly what it did before")
    check(f.status:GetText():find("运行中", 1, true) ~= nil, "the panel shows that it is running again")
    f:Hide()
    OnlyAdsMove("back in the open world")

    -- Combat alone does not hide chat.
    W.FireEvent("ADDON_RESTRICTION_STATE_CHANGED", RESTRICTION.Combat, STATE.Activating)
    OnlyAdsMove("combat")

    -- Should a line be readable while the tab is not listening, it must not vanish.
    W.FireEvent("ADDON_RESTRICTION_STATE_CHANGED", RESTRICTION.Chat, STATE.Active)
    W.ClearLines()
    W.Deliver("CHAT_MSG_CHANNEL", ad, "读得到的附魔师", "喊")
    check(#AdLines() == 0 and #W.LinesOf(1) == 1, "an ad stays in 综合 while the tab cannot show it")
    W.FireEvent("ADDON_RESTRICTION_STATE_CHANGED", RESTRICTION.Chat, STATE.Inactive)

    -- The switch and the tab itself still work inside.
    W.LockChat(true)
    RunSlash("off")
    eq(Events(5), "CHAT_MSG_CHANNEL CHAT_MSG_COMMUNITIES_CHANNEL",
        "switching off leaves the frame as the client made it")
    RunSlash("on")
    TabIsSilent("switched on inside")
    W.windows[5].active = false
    W.FireEvent("UPDATE_CHAT_WINDOWS")
    W.FlushTimers()
    eq(Events(5), tabEvents, "a closed tab gives its events back, so the frame can be used again")
    RunSlash("rebuild")
    W.FlushTimers()
    TabIsSilent("rebuilt inside")
    W.LockChat(false)
    OnlyAdsMove("after all that")

    -- /reload inside an instance: the saved tab is there, the state only has to be asked for.
    W.events, W.filters, W.timers, W.frames, W.windows = {}, {}, {}, {}, {}
    W.Install()
    W.AddWindow(5, "附魔大水", 3, { SAY = true, YELL = true }, {})
    W.joinedChannels[#W.joinedChannels + 1] = { id = 7, name = COMMUNITY, zone = 0 }
    W.windows[1].channels[COMMUNITY] = 0
    W.chatLocked = true
    W.LoadAddon(root)
    W.FireEvent("PLAYER_ENTERING_WORLD", false, true)
    TabIsSilent("reloaded inside")
    W.FlushTimers()
    TabIsSilent("and settled")
    W.LockChat(false)
    OnlyAdsMove("left after a reload")
end

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
