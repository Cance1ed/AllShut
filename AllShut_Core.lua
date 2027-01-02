-- AllShut_Core.lua
-- Pure Lua logic for the AllShut ad classifier and message clean-up.
-- No WoW API calls live here: the addon and the standalone test harness both
-- load this file.
--
-- Encoding note: WoW runs Lua 5.1 over UTF-8 bytes. Lua character classes and
-- quantifiers work on single bytes, so every multi-byte operation here is done
-- on whole UTF-8 characters; patterns only put ASCII bytes in [classes].
--
-- Memory note: this code runs for every chat line. Characters are handled as
-- numbers in arrays that are reused for the whole session, and lookup tables
-- are built once, so a line costs one or two strings instead of hundreds of
-- short-lived objects. tests/memory_bench.js measures it.

local Core = {}
AllShutCore = Core

local strfind, strsub, strgsub = string.find, string.sub, string.gsub
local strbyte, strchar, strgmatch = string.byte, string.char, string.gmatch
local tconcat = table.concat
local mathfloor, mathmin = math.floor, math.min

-------------------------------------------------------------------------------
-- Small helpers
-------------------------------------------------------------------------------

local LOWER = {}
for b = 65, 90 do LOWER[strchar(b)] = strchar(b + 32) end

local function asciiLower(s)
    if not strfind(s, "[A-Z]") then return s end
    return (strgsub(s, "[A-Z]", LOWER))
end

local function trimAscii(s)
    s = strgsub(s, "^[ \t\r\n]+", "")
    s = strgsub(s, "[ \t\r\n]+$", "")
    return s
end

local function hasAny(s, list)
    for i = 1, #list do
        if strfind(s, list[i], 1, true) then return true end
    end
    return false
end

local function hasAnyPattern(s, list, init)
    for i = 1, #list do
        if strfind(s, list[i], init) then return true end
    end
    return false
end

local function countTerms(s, list, cap)
    local n = 0
    for i = 1, #list do
        if strfind(s, list[i], 1, true) then
            n = n + 1
            if n >= cap then return n end
        end
    end
    return n
end

-- "^term" patterns: with a start position they only match exactly there.
local function Anchored(list)
    local out = {}
    for i = 1, #list do out[i] = "^" .. list[i] end
    return out
end

-------------------------------------------------------------------------------
-- Markup / icon handling
-------------------------------------------------------------------------------

-- Every known icon / decorative bullet becomes a comma so the text after it
-- stays separated: "|T...|t良心附魔|T...|t附魔武器" -> "良心附魔，附魔武器".
-- Chat events carry an icon as a tag such as {rt2} or {圆形}, bubbles as |T...|t.
local RAID_ICONS, DECOR_SYMBOLS = {}, {}
for _, word in ipairs({
    "圆形", "大饼", "三角", "菱形", "紫菱", "方块", "月亮", "骷髅",
    "十字", "红叉", "星星", "星", "星形", "X", "x",
    "金币", "橙色", "紫色", "绿色", "银色", "蓝色", "红色", "白色",
}) do RAID_ICONS[word] = "，" end
for i = 1, 8 do RAID_ICONS["rt" .. i], RAID_ICONS["RT" .. i] = "，", "，" end
for _, symbol in ipairs({
    "●", "■", "◆", "◇", "★", "☆", "▲", "▼", "►", "▶", "※",
    "✿", "❀", "✦", "✧", "•", "◎", "○", "□", "△", "▽",
}) do DECOR_SYMBOLS[symbol] = "，" end

-- Strip colour/link wrappers but keep visible text. Icons become separators.
local function StripMarkup(msg)
    local s = msg or ""
    if strfind(s, "|", 1, true) then
        s = strgsub(s, "|c%x%x%x%x%x%x%x%x", "")   -- |cAARRGGBB
        s = strgsub(s, "|cn[^:]-:", "")             -- |cnNAME:
        s = strgsub(s, "|r", "")
        s = strgsub(s, "|H.-|h(.-)|h", "%1")        -- links -> visible label
        s = strgsub(s, "|T.-|t", "，")
        s = strgsub(s, "|A.-|a", "，")
        s = strgsub(s, "|K.-|k", "，")
        s = strgsub(s, "|f.-|f", "，")
    end
    if strfind(s, "{", 1, true) then
        s = strgsub(s, "{([^{}]*)}", RAID_ICONS)
    end
    -- All listed symbols are three-byte characters that start with 0xE2.
    if strfind(s, "\226", 1, true) then
        s = strgsub(s, "\226[\128-\191][\128-\191]", DECOR_SYMBOLS)
    end
    if strfind(s, "·", 1, true) then s = strgsub(s, "·", "，") end
    return s
end
Core.StripMarkup = StripMarkup

-- Lower-cased visible text used for keyword matching only.
local function MatchText(msg)
    local s = StripMarkup(msg)
    if strfind(s, "[\r\n\t]") then s = strgsub(s, "[\r\n\t]", " ") end
    return asciiLower(s)
end

-------------------------------------------------------------------------------
-- Keyword tables
-------------------------------------------------------------------------------

local ENCHANT_EXPLICIT = { "附魔", "附魔师", "分解师" }

local ENCHANT_SLOT_TERMS = {
    "护腕", "手腕", "手套", "披风", "胸甲", "盾牌", "鞋子", "靴子",
    "护腿", "头盔", "项链", "戒指", "副手", "护肩", "腰带", "头腿",
}

local BRACKET_SLOT_WORDS = {
    ["武器"] = true, ["盾"] = true, ["颈"] = true, ["手"] = true,
    ["脚"] = true, ["背"] = true, ["腕"] = true, ["胸"] = true,
    ["头"] = true, ["腿"] = true, ["肩"] = true, ["腰"] = true,
    ["戒指"] = true, ["披风"] = true, ["护腕"] = true, ["手套"] = true,
    ["靴"] = true, ["鞋"] = true, ["副手"] = true, ["项链"] = true,
}

local ENCHANT_EFFECT_TERMS = {
    "法强", "法伤", "治疗", "回复", "恢复", "移速", "加速", "攻速", "法速",
    "全抗", "火抗", "冰抗", "自然抗", "奥抗", "暗抗", "潜行", "闪避", "躲闪",
    "精准", "吸血", "骑乘", "坐骑", "剥皮", "采矿", "采药", "钓鱼",
    "锻造", "裁缝", "制皮", "工程", "炼金", "急救", "耐力", "智力",
    "精神", "力量", "敏捷", "属性", "灼热", "烈焰",
}

local SPELL_POWER_TERMS = { "法强", "法伤", "法术强度" }
local HEALING_TERMS = { "治疗强度", "治疗效果" }
local SIGNATURE_TERMS = { "法强", "法伤", "十字军", "启示", "洞察" }

-- Shorthand units that can follow a number: 65法伤, 100治疗, 16法强, 10耐,
-- 4属, 8移速, 65伤, 100疗, 10军 ...  Distinct hits add confidence.
local ENCHANT_NUMERIC_PATTERNS = {
    "法强", "法伤", "法术强度", "治疗强度", "治疗", "疗", "耐", "智", "敏",
    "力", "精", "属", "防", "移速", "攻速", "法速", "全抗", "火抗", "冰抗",
    "自然抗", "奥抗", "暗抗", "军", "伤",
}
for i = 1, #ENCHANT_NUMERIC_PATTERNS do
    ENCHANT_NUMERIC_PATTERNS[i] = "%d+%s*" .. ENCHANT_NUMERIC_PATTERNS[i]
end

-- Water / portal / food service words. A bare word scores too little by
-- itself; with a price, "免费", or a second service word it becomes an ad.
local WATER_TERMS = {
    "开门", "拉人", "传送门", "传送", "造水", "造食", "面包", "吃喝",
    "法师水", "魔法泉水", "魔法甜面包", "晨光麦酒",
}

local WATER_STRONG_PATTERNS = {
    "大水",
    "卖水",          -- 卖水拉，快来买啊，开门1金 / 卖水啦
    "水%s*门",
    "水%s*/%s*门",
    "水%s*／%s*门",
}

-- "G" stands for the currency and is expanded to "g" and "金" below.
local WATER_PRICE_PATTERNS = {
    "水%s*[%d%.]+%s*G",              -- 水1G, 水 1.5G, 水1金
    "水%s*/%s*[%d%.]+%s*G",           -- 水/1G
    "水%s*一%s*组%s*[%d%.]+%s*G",      -- 水一组1G
    "水%s*%d*%s*组%s*[%d%.]+%s*G",    -- 水2组1G
    "%d%.?%s*G%s*水",                 -- 1G水, 1G 水, 1金水
    "%d%.?%s*G%s*的%s*水",             -- 1G的水
    "%d%.?%s*G%s*一%s*组%s*水",        -- 1G一组水
    "%d%.?%s*G%s*%d*%s*组%s*水",      -- 1G2组水
}
for i = 1, #WATER_PRICE_PATTERNS do
    local pattern = WATER_PRICE_PATTERNS[i]
    WATER_PRICE_PATTERNS[i] = strgsub(pattern, "G", "g")
    WATER_PRICE_PATTERNS[#WATER_PRICE_PATTERNS + 1] = strgsub(pattern, "G", "金")
end

local CHAT_LIKE_PATTERNS = {
    "哪个好", "还是", "请问", "问下", "求问", "怎么", "为什么", "值不值",
    "亏不亏", "有必要", "求解", "大佬们", "求推荐", "选哪个", "多少",
    "啥价", "什么价", "几g", "吗？", "吗%?", "吗$", "划算", "好用吗",
    "有人", "谁能", "帮我", "帮忙", "找个", "求个", "求人", "谁会", "谁卖",
    "哪儿有", "哪里有", "什么", "^%s*求", "在哪", "哪学", "哪里学",
    "多少级", "几级", "怎么学", "怎么练", "呢？", "呢%?", "呢$",
}

-- "收材料 / 收装备 / 高价收" posts are buyers, not service ads (unless the
-- line also carries explicit shop cues such as 在线营业 or 大水, or offers
-- something besides, see OfferBesidePurchase).
local BUYING_PATTERNS = {
    "^%s*收", "收购", "高价收", "诚收", "逃税收", "无限收", "收个", "收把",
    "收件", "收材料", "收各种", "收附魔", "收配方", "收图纸", "收卷轴",
}
-- Goods that explain why a buyer talks about enchants.
local ENCHANT_GOODS = {
    "附魔", "fm", "材料", "公式", "图纸", "配方", "卷轴", "尘", "精华", "碎片",
    "棱光", "魔光", "水晶", "宝珠", "头腿", "法强", "法伤", "治疗", "十字军",
    "启示", "洞察",
}
-- Only somebody who sells enchants writes these: shop words, an enchant linked
-- from the profession window, or an enchant with its price ("十字军15G").
local ENCHANTER_TERMS = {
    "真人附魔", "活人附魔", "免费附魔", "手工", "代工", "全图纸", "图纸全", "图纸齐",
    "附魔: 附魔", "要的m", "要的密", "要的来",
}
local ENCHANT_PRICES = {}
for _, word in ipairs({
    "附魔", "fm", "十字军", "灼热", "启示", "洞察", "法强", "法伤", "治疗",
}) do
    ENCHANT_PRICES[#ENCHANT_PRICES + 1] = word .. "[%s%]=:]*%d[%d%.]*%s*g"
    ENCHANT_PRICES[#ENCHANT_PRICES + 1] = word .. "[%s%]=:]*%d[%d%.]*%s*金"
end

-- Broad shop-like clues used for extra scoring on messages that avoid the
-- literal word "附魔". ("在线", "人在", "免费" are handled separately below
-- because bare substrings like "有人在…" or "在线等，附魔多少钱" are not ads.)
local BUSINESS_CUES = {
    "要的m", "要的 m", "要的密", "价格", "优惠", "便宜", "美丽",
    "良心", "真人", "专业", "代工", "接单", "欢迎咨询", "欢迎",
    "扰频", "免费", "老板", "滴滴", "密我", "私聊", "私我", "秒做",
    "秒附", "秒开", "在线营业", "在线接单", "在线秒", "在线代工",
    "在线附魔", "在线等老板",
}

-- Stronger shop cues used to let an obvious advertisement through the
-- question/chat gate ("十字军15G 价格美丽 要的M 哪个好" is still an ad).
local SHOP_CUES = {
    "要的m", "要的 m", "要的密", "价格美丽", "价格优惠", "价格便宜",
    "价格低", "便宜", "优惠", "美丽", "良心", "真人", "专业", "代工",
    "接单", "欢迎咨询", "扰频", "滴滴", "密我", "私聊", "私我",
    "秒做", "秒附", "秒开", "在线营业", "在线接单", "在线秒", "在线代工",
    "在线附魔", "在线等老板",
}

-- More signs that 附魔 or FM is on offer, next to the cues above and a price.
local OFFER_TERMS = {
    "出售", "低价", "现货", "上门", "活人", "服务", "承接", "全图纸", "图纸全",
    "毕业附魔", "来图来料", "随叫随到", "要的来", "要的组", "要的加", "找我", "mm",
}

-- Lockpicking / chest-opening services.
local LOCK_STRONG_TERMS = {
    "开锁", "开锁匠", "代开箱", "解锁箱子",
}
-- "开箱" alone is too generic (events, loot chatter); it only counts together
-- with a price, "免费" or a shop-style presence cue ("开箱1G", "免费开箱").
local LOCK_WEAK_TERMS = {
    "开箱", "开箱子",
}

-- Buff requests ("求大佬bufffffff", "路过的大佬给个buff", "求耐力 王者 力量").
local BUFF_FULL_TERMS = {
    "力量祝福", "王者祝福", "智慧祝福", "拯救祝福", "庇护祝福", "保护祝福",
    "自由祝福", "牺牲祝福", "野性印记", "野性赐福", "真言术：韧", "真言术:韧",
    "大地之力", "法力之泉", "治疗之泉", "风之优雅", "石肤术", "爪子", "风怒",
    "祝福", "增益", "状态",
}
local BUFF_SHORT_TERMS = {
    "耐力", "精神", "智力", "力量", "敏捷", "王者", "韧性", "韧",
}
local BUFF_FULL_ANCHORED = Anchored(BUFF_FULL_TERMS)
local BUFF_SHORT_ANCHORED = Anchored(BUFF_SHORT_TERMS)
local BUFF_REQUEST_CUES = {
    "求", "求个", "求一个", "要个", "要一个", "要buff", "要个buff",
    "给个", "给点", "给一下", "给一个", "给我个", "给我来", "来个", "来点",
    "来一个", "来一套", "加个", "加点", "加一下", "加一个", "上个", "上一下",
    "帮我", "帮忙", "蹭", "白嫖", "谁给", "哪位", "路过的大佬", "义父",
    "给我加", "帮我加", "给我上", "大哥给", "补个", "pls", "plz", "please",
}
local BUFF_DIRECT_PREFIXES = {
    "求", "求个", "求一个", "要个", "要一个", "给个", "给点", "给一下",
    "给一个", "给我个", "给我来", "来个", "来点", "来一个", "加个", "加点",
    "加一下", "加一个", "上个", "上一下", "蹭", "蹭个", "白嫖", "补个",
}
-- "求个耐力装备" is looking for gear, not asking for a buff.
local GEAR_WORDS = {
    "装备", "护腕", "腰带", "靴", "鞋", "戒指", "饰品", "武器", "披风",
    "胸甲", "头盔", "裤子", "护腿", "手套", "项链", "盾牌", "盾", "魔杖",
    "法杖", "单手", "双手", "装绑",
}

local GROUP_LITERAL_CUES = {
    "任务队", "开组", "缺人", "来老板", "来打工", "来消费", "来一老板",
    "缺坦", "缺奶", "缺输出", "缺dps", "缺治疗",
}

-- "来治疗", "缺个奶", "补一个坦" ... and "来T", "缺N", "来个D", where the
-- letter must not be the start of a longer word.
local GROUP_CALL_PREFIXES = {
    "来", "来个", "来一个", "来1个", "缺", "缺个", "缺一个",
    "补", "补个", "补一个", "补1个",
}
local GROUP_ROLES_ANCHORED = Anchored({
    "治疗", "奶", "坦", "输出", "法师", "牧师", "术士", "猎人", "盗贼",
    "战士", "骑士", "小德", "德鲁伊", "萨满", "术法", "法爷",
    "[tnd]$", "[tnd][^a-z0-9]",
})

-- Raid recruiting. Leaders ask for enchants, flasks or a mage with water
-- ("来附魔合剂药剂拉满的ZQS，ND=2"), so the line holds the same words as an ad.
-- These words settle it on their own:
local RECRUIT_TERMS = {
    "招收", "招募", "招人", "招新", "特招", "急招", "收人", "欢迎加入",
    "求组", "求团", "找团", "找队",
}
-- ... and so does calling for a class or role, in Chinese or in shorthand.
local CALL_VERBS = { "来", "补", "缺", "差", "招" }
local CALL_COUNTERS = Anchored({
    "一个", "两个", "俩", "几个", "个", "名", "位",
})
local CALL_ROLES_ANCHORED = Anchored({
    "治疗", "奶", "坦", "输出", "近战", "远程", "法师", "法爷", "牧师", "暗牧",
    "神牧", "术士", "猎人", "盗贼", "战士", "防战", "狂暴", "骑士", "圣骑",
    "防骑", "惩戒", "小德", "德鲁伊", "熊", "鸟德", "猫德", "萨满", "增强", "元素",
})
local MAGE_GOODS_ANCHORED = Anchored({ "法师水", "法师门", "法师面包" })
local SENTENCE_ENDS = { "，", "。", "；", "！", "？", ",", ";", "!", "?" }
local PHRASE_ENDS = { " ", "~", "～", "】", "》" }   -- shouts use these as well
local ROLE_SHORTHAND = {}
for word in strgmatch("dps mt ot zs fz kbz qs fq cjq nq zqs sm ns yss dz lr fs ss "
    .. "ms am xd xt yd", "%a+") do
    ROLE_SHORTHAND[word] = true
end

-- Raid talk. An ad can hold one of these as well ("海山门口大水1G"), so it
-- takes two. Places and demands on the players count once each.
local RAID_PLACES = {
    "深穴", "海山", "海加尔", "奥妮", "黑龙", "黑上", "黑下", "黑石塔", "黑翼",
    "祖格", "安其拉", "纳克", "熔火", "斯坦索姆", "通灵", "厄运", "神庙", "深渊",
    "bwl", "taq", "naxx", "stsm",
}
local RAID_PLACES_SHORT = { "%f[a-z]mc%f[^a-z]", "%f[a-z]zu?g%f[^a-z]" }
local RAID_DEMANDS = {
    "附魔合剂", "合剂附魔", "附魔药", "附魔齐", "附魔拉满", "附魔毕业",
    "fm药", "fm合剂", "fm齐",
}
local RAID_TERMS = {
    "g团", "金团", "roll团", "r团", "aa团", "固定团", "团长", "开团", "组团",
    "开组", "任务队", "来老板", "来打工", "尾王", "地板", "散件", "起拍", "开荒",
    "速推", "全通", "速刷", "速通", "新cd", "装等", "听指挥",
}
-- Goods for sale mean an ad after all ("MC开荒必备，头腿毕业附魔，低价出售").
local SALE_TERMS = {
    "出售", "低价", "代工", "现货", "必备", "价格", "优惠", "便宜", "良心",
    "真人", "活人", "专业", "接单", "图纸", "上门",
}

-------------------------------------------------------------------------------
-- Classification
-------------------------------------------------------------------------------

local function IsAlnumByte(b)
    return b ~= nil and ((b >= 97 and b <= 122) or (b >= 48 and b <= 57))
end

local function HasFM(s)
    -- Standalone "FM" (not inside an English word). Chinese neighbours are fine.
    local a, b = strfind(s, "fm", 1, true)
    while a do
        if not (a > 1 and IsAlnumByte(strbyte(s, a - 1)))
            and not IsAlnumByte(strbyte(s, b + 1)) then
            return true
        end
        a, b = strfind(s, "fm", b + 1, true)
    end
    return false
end

local function HasPrice(s)
    -- Accept both "1G"/"1g" and Chinese "1金"/"1.5金" price units.
    return strfind(s, "%d%.?%s*g") ~= nil or strfind(s, "%d%.?%s*金") ~= nil
end

-- Ad shorthand "要的M" / "MM" / "M我" at the end of a line. Checks that the
-- trailing M-run is not the tail of an English word (e.g. "room", "fm").
local function HasTrailingM(s)
    local a = strfind(s, "m+%s*$")
    if not a then return false end
    if a == 1 then return true end
    local prev = strbyte(s, a - 1)
    return prev < 97 or prev > 122
end

-- "人在桥头" / "人在铁炉堡" is a shop cue; "有人在铁炉堡开门吗？" and
-- "附魔的人在哪" are not.
local function HasRenZai(s)
    local a = strfind(s, "人在", 1, true)
    while a do
        if not strfind(s, "^哪", a + 6)
            and (a <= 3 or not (strfind(s, "^有", a - 3) or strfind(s, "^没", a - 3))) then
            return true
        end
        a = strfind(s, "人在", a + 1, true)
    end
    return false
end

-- "十字军16G 在线" / "在线接单" is a shop cue; "在线等，附魔多少钱" is not.
-- "现在在线" without a price/contact is usually chat, but at the end of an ad
-- it almost always means "in business".
local function HasOnlineCue(s)
    return strfind(s, "在线$") ~= nil
        or strfind(s, "接单中$") ~= nil
        or strfind(s, "秒做中$") ~= nil
        or strfind(s, "^在线%s*附魔") ~= nil
        or strfind(s, "附魔师在线", 1, true) ~= nil
        or strfind(s, "在线营业", 1, true) ~= nil
end

-- Does one of the prefixes occur with one of the anchored patterns directly
-- behind it (or behind white space when skipSpace is set)?
local function PrefixThenTerm(s, prefixes, anchored, skipSpace)
    for i = 1, #prefixes do
        local from, to = strfind(s, prefixes[i], 1, true)
        while from do
            local pos = to + 1
            if skipSpace then pos = strfind(s, "%S", pos) end
            if pos and hasAnyPattern(s, anchored, pos) then return true end
            from, to = strfind(s, prefixes[i], from + 1, true)
        end
    end
    return false
end

local function IsGroupLike(s)
    -- 4=1, 3=2, ...
    return strfind(s, "%d%s*=%s*%d") ~= nil
        or hasAny(s, GROUP_LITERAL_CUES)
        or PrefixThenTerm(s, GROUP_CALL_PREFIXES, GROUP_ROLES_ANCHORED, false)
end

local function HasContactCue(s)
    return HasTrailingM(s) or strfind(s, "m我", 1, true) ~= nil
        or HasRenZai(s) or HasOnlineCue(s)
end

-- Is this line asking for class buffs?
local function IsBuffRequest(s)
    if not hasAny(s, BUFF_REQUEST_CUES) then return false end
    if strfind(s, "buff", 1, true) then return true end

    -- "耐力 王者 力量 求一套" / "求耐力 王者 力量" style.
    local hits = countTerms(s, BUFF_FULL_TERMS, 2) + countTerms(s, BUFF_SHORT_TERMS, 2)
    if hits == 0 then return false end
    if hits >= 2 then return true end

    -- Full buff names: "给个力量祝福", "来个爪子", "求个增益".
    if PrefixThenTerm(s, BUFF_DIRECT_PREFIXES, BUFF_FULL_ANCHORED, true) then
        return true
    end
    -- Bare attributes: "求个耐力", "给个王者", "上个力量". Skip when the line
    -- talks about gear ("求个耐力装备").
    return not hasAny(s, GEAR_WORDS)
        and PrefixThenTerm(s, BUFF_DIRECT_PREFIXES, BUFF_SHORT_ANCHORED, true)
end

local slotSeen, slotRound = {}, 0

local function CountBracketSlots(s)
    if not strfind(s, "【", 1, true) then return 0 end
    slotRound = slotRound + 1
    local n = 0
    for inside in strgmatch(s, "【([^】]+)】") do
        local word = trimAscii(inside)
        if BRACKET_SLOT_WORDS[word] and slotSeen[word] ~= slotRound then
            slotSeen[word] = slotRound
            n = n + 1
        end
    end
    return n
end

local function CountNumericUnits(s, cap)
    if not strfind(s, "%d") then return 0 end
    local n = 0
    for i = 1, #ENCHANT_NUMERIC_PATTERNS do
        if strfind(s, ENCHANT_NUMERIC_PATTERNS[i]) then
            n = n + 1
            if n >= cap then return n end
        end
    end
    return n
end

-- Players still missing: "4=1", "ND=2", "来T N D =3", "4等1". "FM=5G" and
-- "1G=6组" are prices.
local OPEN_SLOTS = "[a-z%d]%s*=%s*[1-3]?%d%f[^%d]"
local OPEN_SLOTS_SPOKEN = { "%d等%d", "%d缺%d", "%d差%d" }

local function HasOpenSlots(s)
    if hasAnyPattern(s, OPEN_SLOTS_SPOKEN) then return true end
    local from, to = strfind(s, OPEN_SLOTS)
    while from do
        local price = strfind(s, "^g", from) or strfind(s, "^%.%d", to + 1)
            or (strfind(s, "^%s*g", to + 1) and not strfind(s, "^%s*g团", to + 1))
            or (strfind(s, "^%s*金", to + 1) and not strfind(s, "^%s*金团", to + 1))
        if not price then return true end
        from, to = strfind(s, OPEN_SLOTS, to + 1)
    end
    return false
end

-- The last byte of the class or role that starts at pos, or nil.
local function ReadRole(s, pos)
    local _, stop = strfind(s, "^[a-z]+", pos)
    if stop then
        -- "T", "N", "TND", but not the T of "T0.5" and not "dd" / "d我", which
        -- is how shops spell 滴滴.
        if strfind(s, "^[tnd]+%f[^a-z%d]", pos) and not strfind(s, "^dd", pos)
            and not strfind(s, "^我", stop + 1) then
            return stop
        end
        return ROLE_SHORTHAND[strsub(s, pos, stop)] and stop
    end
    if hasAnyPattern(s, MAGE_GOODS_ANCHORED, pos) then return nil end
    for i = 1, #CALL_ROLES_ANCHORED do
        _, stop = strfind(s, CALL_ROLES_ANCHORED[i], pos)
        if stop then return stop end
    end
end

-- Is a class or role next? After a space it has to stand alone or in a list
-- ("来 T奶DPS"): in "快来 FS开门1G" it is the seller. (Chinese characters start
-- with the bytes 228-233.)
local function RoleFollows(s, pos)
    local word = strfind(s, "%S", pos)
    local stop = word and ReadRole(s, word)
    return stop and (word == pos or ReadRole(s, stop + 1)
        or not strfind(s, "^[a-z\228-\233]", stop + 1))
end

-- Where the first of the separators after pos is, but not behind `last`.
local function FirstOf(s, separators, pos, last)
    for i = 1, #separators do
        last = mathmin(last, strfind(s, separators[i], pos, true) or last)
    end
    return last
end

-- A short description that ends in a class or role: "附魔药剂拉满的ZQS",
-- "会开锁的DZ", "附魔齐全DPS".
local function DescribesRole(s, pos)
    local last = FirstOf(s, SENTENCE_ENDS, pos, pos + 48)
    local at = strfind(s, "的", pos, true)
    while at and at < last do
        if RoleFollows(s, at + 3) then return true end
        at = strfind(s, "的", at + 3, true)
    end

    -- Without 的 it has to be one word. "来铁桥找FS" is about the seller again.
    last = mathmin(last, strfind(s, "%s", pos) or last, strfind(s, "找", pos, true) or last)
    local head, tail = strfind(s, "[a-z]+", pos)
    while head and head < last do
        if ReadRole(s, head) then return true end
        head, tail = strfind(s, "[a-z]+", tail + 1)
    end
    return false
end

-- "来T", "补1个奶", "来 N DPS", "来附魔药剂拉满的ZQS".
local function CallsForRole(s)
    for i = 1, #CALL_VERBS do
        local from, to = strfind(s, CALL_VERBS[i], 1, true)
        while from do
            local _, stop = strfind(s, "^%s*%d%d?", to + 1)
            local pos = (stop or to) + 1
            for k = 1, #CALL_COUNTERS do
                _, stop = strfind(s, CALL_COUNTERS[k], pos)
                if stop then
                    pos = stop + 1
                    break
                end
            end
            -- "需要的来 FS 开门1G": 来 ends that sentence, so only "...的来T" counts.
            if from > 3 and strfind(s, "^的", from - 3) then
                if ReadRole(s, pos) then return true end
            elseif RoleFollows(s, pos) or DescribesRole(s, pos) then
                return true
            end
            from, to = strfind(s, CALL_VERBS[i], to + 1, true)
        end
    end
    return false
end

local function IsRaidTalk(s)
    if CountNumericUnits(s, 2) >= 2 or hasAny(s, SALE_TERMS) then return false end
    local hits = countTerms(s, RAID_TERMS, 2)
    if hasAny(s, RAID_PLACES) or hasAnyPattern(s, RAID_PLACES_SHORT) then hits = hits + 1 end
    if hasAny(s, RAID_DEMANDS) then hits = hits + 1 end
    if strfind(s, "装备%d") then hits = hits + 1 end
    return hits >= 2
end

-- Is this line looking for players?
local function IsRecruiting(s)
    return HasOpenSlots(s) or hasAny(s, RECRUIT_TERMS) or CallsForRole(s) or IsRaidTalk(s)
end

-- Three or more enchants, or one of the shop signs above.
local function SellsEnchants(s)
    return CountNumericUnits(s, 3) >= 3 or countTerms(s, ENCHANT_EFFECT_TERMS, 3) >= 3
        or hasAny(s, ENCHANTER_TERMS) or hasAnyPattern(s, ENCHANT_PRICES)
end

-- Shops buy things on the side: "...65法伤100G，另高价收箱子". Returns what a line
-- with a purchase in it says besides, to be judged as a line of its own.
local function OfferBesidePurchase(s)
    local from = #s
    for i = 1, #BUYING_PATTERNS do
        from = mathmin(from, strfind(s, BUYING_PATTERNS[i]) or from)
    end
    local verb = strfind(s, "收", from, true)
    local start = verb + (strfind(s, "^购", verb + 3) and 6 or 3)
    local stop = FirstOf(s, SENTENCE_ENDS, start, FirstOf(s, PHRASE_ENDS, start, #s + 1))
    local before, goods = strsub(s, 1, verb - 1), strsub(s, start, stop - 1)

    -- Enchants named in front belong to the purchase when it is about materials
    -- or recipes, or when the goods come first ("附魔材料 大棱光5G 高价收").
    if goods == "" or hasAny(goods, ENCHANT_GOODS) then
        return SellsEnchants(before) and before or ""
    end
    -- Behind it only a clear offer counts, and not even that when the purchase is
    -- about gear: "收双手剑，十字军的加50G".
    local after = strsub(s, stop)
    if SellsEnchants(after) and not strfind(goods, "[", 1, true)
        and not hasAny(goods, GEAR_WORDS) then
        return before .. after
    end
    return before
end

local function EnchantScore(s, explicitEnchant, explicitBusiness, business, cued)
    local score = 0
    if explicitBusiness then score = score + 5 end
    if strfind(s, "十字军", 1, true) then score = score + 4 end

    local qishi = strfind(s, "启示", 1, true) ~= nil
    local dongcha = strfind(s, "洞察", 1, true) ~= nil
    if qishi and dongcha then
        score = score + 3
    elseif qishi or dongcha then
        score = score + 2
    end

    if hasAny(s, SPELL_POWER_TERMS) then score = score + 2 end
    if hasAny(s, HEALING_TERMS) then score = score + 2 end
    if strfind(s, "%d+%s*治疗") or strfind(s, "%d+%s*疗") then score = score + 1 end

    score = score + countTerms(s, ENCHANT_EFFECT_TERMS, 4)
    score = score + mathmin(countTerms(s, ENCHANT_SLOT_TERMS, 3) + CountBracketSlots(s), 3)
    local nums = CountNumericUnits(s, 3)
    score = score + nums

    -- Shorthand ads without "附魔": "65法伤，价格美丽，要的M",
    -- "十字军16G 价格优惠 要的M". A shop cue plus concrete enchant
    -- shorthand is enough to separate these from ordinary trade chatter.
    if business and (nums > 0 or hasAny(s, SIGNATURE_TERMS)) then score = score + 5 end

    -- People also say 附魔 and FM in plain chat ("附魔来个链接"). The word only
    -- counts next to a price, a contact, a shop phrase or an enchant's number.
    if explicitEnchant then
        local offered = cued or nums > 0 or hasAny(s, OFFER_TERMS)
        score = score + (offered and 7 or 1)
    end
    return score
end

local function WaterScore(s, strongWater, bareWaterPrice, cued)
    if strongWater then return 6 end
    local score = bareWaterPrice and 4 or 0
    local openTask = strfind(s, "开门任务", 1, true)
        or strfind(s, "开门事件", 1, true)
        or strfind(s, "安其拉开门", 1, true)
    local terms = countTerms(s, WATER_TERMS, 3)
    if openTask then terms = terms - 1 end   -- its 开门 is not a portal service
    if terms <= 0 then return score end
    if cued then
        -- One service word + price/free/shop-style contact is already enough
        -- (4); a second service word adds extra.
        return score + 4 + mathmin(terms - 1, 1)
    end
    return score + (terms >= 2 and 4 or 1)
end

local MAX_KEYWORDS = 30

--- Parse the user's custom keyword text into a lower-case, de-duplicated list.
-- Separators: comma (ASCII or Chinese), 、, semicolon, or newline.
function Core.ParseKeywords(text)
    local out, seen = {}, {}
    if type(text) ~= "string" then return out end
    text = strgsub(text, "，", ",")
    text = strgsub(text, "、", ",")
    text = strgsub(text, "；", ",")
    for word in strgmatch(text, "[^,;\r\n]+") do
        word = asciiLower(trimAscii(word))
        if word ~= "" and not seen[word] then
            seen[word] = true
            out[#out + 1] = word
            if #out >= MAX_KEYWORDS then break end
        end
    end
    return out
end

-- Steps 2 to 7 of Core.Classify: fills in the categories that the text belongs to.
local function Judge(s, opts, info)
    -- 2. Explicit service markers.
    local explicitEnchant = hasAny(s, ENCHANT_EXPLICIT) or HasFM(s)
    local strongWater = hasAnyPattern(s, WATER_STRONG_PATTERNS)
    local bareWaterPrice = not strongWater and hasAnyPattern(s, WATER_PRICE_PATTERNS)
    local explicitBusiness = strfind(s, "在线营业", 1, true) ~= nil
    local contact = HasContactCue(s)
    local business = contact or hasAny(s, BUSINESS_CUES)
    local cued = business or HasPrice(s) or strfind(s, "免费", 1, true) ~= nil

    -- Lockpicking services and buff requests.
    local lockHit = opts.lock ~= false
        and (hasAny(s, LOCK_STRONG_TERMS) or (cued and hasAny(s, LOCK_WEAK_TERMS)))
    local buffHit = opts.buffRequest ~= false and IsBuffRequest(s)

    -- 3. Dungeon / group calls ("神庙任务队来治疗 3=2") mention 治疗 but are
    --    not service ads. Keep them unless a clear service marker is present.
    if not (explicitEnchant or strongWater or bareWaterPrice or explicitBusiness)
        and IsGroupLike(s) then
        info.recruit = true
        return
    end

    local ordinary = not explicitBusiness and not buffHit
    if ordinary and not strongWater and hasAnyPattern(s, BUYING_PATTERNS) then
        -- 4. Buyers stay in normal chat, unless they also run a shop.
        local offer = OfferBesidePurchase(s)
        if offer ~= "" then Judge(offer, opts, info) end
    else
        -- 5. Questions and price checks ("十字军和法伤哪个好", "附魔多少钱")
        --    stay in normal chat unless the line also reads like a shop post.
        --    Explicit buff requests ("求个buff") bypass this gate; lockpicking
        --    questions ("开锁怎么练") do not.
        if ordinary and hasAnyPattern(s, CHAT_LIKE_PATTERNS) and not contact
            and not hasAny(s, SHOP_CUES) then
            return
        end

        -- 6. Category scores.
        if opts.enchant ~= false then
            info.escore = EnchantScore(s, explicitEnchant, explicitBusiness, business, cued)
            info.enchant = info.escore >= 6
        end
        if opts.water ~= false then
            info.wscore = WaterScore(s, strongWater, bareWaterPrice, cued)
            info.water = info.wscore >= 4
        end
        info.lock = lockHit
        info.buff = buffHit
    end

    -- 7. In a line that looks for players, 附魔, 大水 or 开锁 is what they should
    --    bring along, not a service.
    if (info.enchant or info.water or info.lock) and not (buffHit or explicitBusiness)
        and IsRecruiting(s) then
        info.enchant, info.water, info.lock, info.recruit = false, false, false, true
    end
end

local NO_OPTIONS = {}

--- Classify a raw chat message.
-- @param msg   message text (without sender/channel prefix)
-- @param opts  { enchant=bool, water=bool, lock=bool, buffRequest=bool,
--                extraList={...}, extraKeywords="a,b" }
-- @param info  optional result table to fill again instead of a new one
-- @return { ad=bool, enchant=bool, water=bool, lock=bool, buff=bool,
--           custom=bool, recruit=bool, escore=number, wscore=number }
function Core.Classify(msg, opts, info)
    opts = opts or NO_OPTIONS
    info = info or {}
    info.ad, info.enchant, info.water, info.lock = false, false, false, false
    info.buff, info.custom, info.recruit, info.escore, info.wscore = false, false, false, 0, 0
    if type(msg) ~= "string" or msg == "" then return info end

    local s = MatchText(msg)
    if s == "" then return info end

    -- 1. Custom keywords always win, also over the checks that keep group calls,
    --    questions and buyers in normal chat.
    local extras = opts.extraList
    if not extras and opts.extraKeywords then
        extras = Core.ParseKeywords(opts.extraKeywords)
    end
    info.custom = extras ~= nil and hasAny(s, extras)

    Judge(s, opts, info)
    info.ad = info.custom or info.enchant or info.water or info.lock or info.buff
    return info
end

-------------------------------------------------------------------------------
-- Message clean-up (collapse repeated phrases / icons)
-------------------------------------------------------------------------------

-- The bytes of one UTF-8 character packed into a number.
local function Pack(ch)
    local packed = 0
    for i = 1, #ch do packed = packed * 256 + strbyte(ch, i) end
    return packed
end

local COMMA, SPACE, PIPE = Pack("，"), Pack(" "), Pack("|")

-- Separator characters and the canonical one each of them is shown as.
local SEPARATOR, SEPARATOR_TEXT = {}, {}
for from, to in pairs({
    [","] = "，", ["，"] = "，",
    [";"] = "；", ["；"] = "；",
    ["/"] = "/", ["／"] = "/",
    ["|"] = "|", ["｜"] = "|",
    ["~"] = "~", ["～"] = "~",
    ["!"] = "！", ["！"] = "！",
    ["?"] = "？", ["？"] = "？",
    ["、"] = "、", ["。"] = "。",
    [" "] = " ", ["　"] = " ", ["\t"] = " ", ["\r"] = " ", ["\n"] = " ",
    ["·"] = "，",
}) do
    SEPARATOR[Pack(from)] = Pack(to)
    SEPARATOR_TEXT[Pack(to)] = to
end
SEPARATOR_TEXT[PIPE] = "||"   -- how chat text spells a visible "|"
for symbol in pairs(DECOR_SYMBOLS) do SEPARATOR[Pack(symbol)] = COMMA end

-- Trailing punctuation kept for normal-chat cleaning (ads drop it).
local TAIL_KEEP = {
    [Pack("！")] = true, [Pack("？")] = true, [Pack("。")] = true, [Pack("~")] = true,
}

-- ASCII decoration symbols whose 3+ runs are safe to collapse in normal chat
-- ("+++++" -> "+", "=====" -> "="). Periods are intentionally excluded so
-- ordinary ellipses "..." are preserved.
local RUN_SYMBOL = {}
for symbol in strgmatch("+*=#_-^<>%&@$", ".") do RUN_SYMBOL[Pack(symbol)] = true end

-- Characters that do not count when two messages are compared.
local KEY_SKIP = {}
for b = 0, 127 do
    if strfind(strchar(b), "[%s%p]") then KEY_SKIP[b] = true end
end
for _, ch in ipairs({
    "，", "。", "、", "；", "：", "！", "？", "（", "）", "【", "】", "《", "》",
    "“", "”", "‘", "’", "·", "～", "—", "…", "￥", "％", "＋", "＝", "「", "」",
    "『", "』", "〈", "〉", "　", "•", "●", "■", "◆", "★", "☆",
}) do KEY_SKIP[Pack(ch)] = true end

-- The message being cleaned, one entry per visible character:
--   code[i]           the packed character (separators in canonical form), or a
--                     negative number for a clickable link kept in one piece
--   head[i], tail[i]  its byte range in `source`; head 0 means the canonical
--                     separator has to be printed instead
local source, size = "", 0
local code, head, tail = {}, {}, {}

-- Clickable links in ordinary chat: a chat hyperlink such as
-- |cffffff00|Hquest:123:60|h[晋升印章]|h|r (or an item link starting with
-- |cnIQ2:) is one entry, so repeated links collapse like any other repeated
-- text while the surviving copy keeps its colour and stays clickable. Links
-- with the same |H...|h body count as equal even if the colour differs.
local LINK_PATTERNS = {
    "^|c%x%x%x%x%x%x%x%x()|H.-|h.-|h",
    "^|cn[^:|]-:()|H.-|h.-|h",
    "^()|H.-|h.-|h",
}
local linkCount = 0
local linkBody, linkHead, linkTail = {}, {}, {}

-- Returns the last byte of the link starting at i and its number, or nil.
local function ReadLink(msg, i)
    local stop, bodyStart, _
    for p = 1, #LINK_PATTERNS do
        _, stop, bodyStart = strfind(msg, LINK_PATTERNS[p], i)
        if stop then break end
    end
    if not stop then return nil end
    local body = strsub(msg, bodyStart, stop)
    if strfind(msg, "^|r", stop + 1) then stop = stop + 2 end
    for k = 1, linkCount do
        if linkBody[k] == body then return stop, k end
    end
    linkCount = linkCount + 1
    linkBody[linkCount], linkHead[linkCount], linkTail[linkCount] = body, i, stop
    return stop, linkCount
end

local ICON_CLOSE = {
    [strbyte("T")] = "|t", [strbyte("A")] = "|a",
    [strbyte("K")] = "|k", [strbyte("f")] = "|f",
}
local BYTE_C, BYTE_H, BYTE_R = strbyte("c"), strbyte("H"), strbyte("r")
local BYTE_PIPE, BYTE_BRACE = strbyte("|"), strbyte("{")
local labelClose = 0   -- position of the |h that ends the link label being read

-- Markup starting with the "|" at i: returns its last byte and the separator
-- it stands for (nil for colours and link wrappers, which just disappear).
local function ReadMarkup(msg, i)
    if i == labelClose then return i + 1 end
    local kind = strbyte(msg, i + 1)
    local stop, _
    if kind == BYTE_PIPE then
        return i + 1, PIPE
    elseif kind == BYTE_R then
        return i + 1
    elseif kind == BYTE_C then
        _, stop = strfind(msg, "^|c%x%x%x%x%x%x%x%x", i)
        if not stop then _, stop = strfind(msg, "^|cn[^:]-:", i) end
        if stop then return stop end
    elseif kind == BYTE_H then
        _, stop = strfind(msg, "^|H.-|h", i)
        local close = stop and strfind(msg, "|h", stop + 1, true)
        if close then
            labelClose = close
            return stop
        end
    elseif ICON_CLOSE[kind] then
        _, stop = strfind(msg, ICON_CLOSE[kind], i + 2, true)
        if stop then return stop, COMMA end
    end
    return i, PIPE
end

local function Load(msg, keepLinks)
    source, size, linkCount, labelClose = msg, 0, 0, 0
    local i, bytes = 1, #msg
    while i <= bytes do
        local c = strbyte(msg, i)
        local from, to, last = i, i, i
        if c == BYTE_PIPE then
            local stop, link
            if keepLinks then stop, link = ReadLink(msg, i) end
            if link then
                last, c, from, to = stop, -link, linkHead[link], linkTail[link]
            else
                last, c = ReadMarkup(msg, i)
                from = 0
            end
        elseif c == BYTE_BRACE then
            local _, stop, word = strfind(msg, "^{([^{}]*)}", i)
            if word and RAID_ICONS[word] then last, c, from = stop, COMMA, 0 end
        elseif c >= 192 then
            last = mathmin(i + (c >= 240 and 3 or c >= 224 and 2 or 1), bytes)
            to = last
            for k = i + 1, last do c = c * 256 + strbyte(msg, k) end
        end
        if c then
            local separator = SEPARATOR[c]
            if separator and separator ~= c then c, from = separator, 0 end
            size = size + 1
            code[size], head[size], tail[size] = c, from, to
        end
        i = last + 1
    end
end

-- Tidy the separators between the pieces of text.
--   ads:    any run of separators shrinks to its first punctuation mark.
--   chat:   identical punctuation shrinks ("~~~~" -> "~"), distinct
--           punctuation is preserved ("？！").
-- Spaces next to punctuation, leading separators and (except for ！？。~ in
-- chat) trailing separators are dropped.
-- Returns true when an identical punctuation repeat was shortened.
local function MergeSeparators(chatMode)
    local out, run, repeated = 0, 0, false
    for i = 1, size do
        local c = code[i]
        local keep = true
        if not SEPARATOR_TEXT[c] then
            run = 0
        elseif out == 0 then
            keep = false
        elseif run == 0 then
            run = 1
        elseif c == SPACE then
            keep = false
        elseif code[out] == SPACE then
            out = out - 1
        elseif code[out] == c then
            keep, repeated = false, true
        elseif chatMode then
            run = run + 1
        else
            keep = false
        end
        if keep then
            out = out + 1
            code[out], head[out], tail[out] = c, head[i], tail[i]
        end
    end
    if run > 0 then
        local stop = out
        out = out - run
        for i = out + 1, chatMode and stop or 0 do
            if TAIL_KEEP[code[i]] then
                out = out + 1
                code[out], head[out], tail[out] = code[i], head[i], tail[i]
            end
        end
    end
    size = out
    return repeated
end

local function Remove(at, count)
    for i = at, size - count do
        local k = i + count
        code[i], head[i], tail[i] = code[k], head[k], tail[k]
    end
    size = size - count
end

local function SameBlock(a, b, len)
    for k = 0, len - 1 do
        if code[a + k] ~= code[b + k] then return false end
    end
    return true
end

-- Normal chat only collapses a repeated block that has a Chinese character or
-- a link in it, or at least 8 ASCII characters, so "ok ok" / "no no" is safe.
local function WorthCollapsing(at, len)
    local ascii = 0
    for i = at, at + len - 1 do
        local c = code[i]
        if not SEPARATOR_TEXT[c] then
            if c < 0 or c > 255 then return true end
            ascii = ascii + 1
        end
    end
    return ascii >= 8
end

-- Collapse back-to-back copies of a block of two or more characters between
-- two positions ("良心附魔良心附魔" -> one). With `runs`, runs of a single
-- character shrink as well:
--   ads:   3+ identical characters -> one ("++++" -> "+"), ASCII letters keep
--          two so "bufffffff" becomes "buff" instead of "buf".
--   chat:  only 3+ decoration symbols and repeated links, so casual "哈哈哈" /
--          "111" stay.
-- "MM" / "好好" are left untouched. Returns how many entries were removed.
local function CollapseRange(from, to, chatMode, runs)
    local before, i = to, from
    while i <= to do
        local c = code[i]
        if runs then
            local run = 1
            while i + run <= to and code[i + run] == c do run = run + 1 end
            local keep = run
            if c < 0 then
                keep = 1
            elseif run >= 3 and (not chatMode or RUN_SYMBOL[c]) then
                local letter = (c >= 65 and c <= 90) or (c >= 97 and c <= 122)
                keep = (letter and not chatMode) and 2 or 1
            end
            if keep < run then
                Remove(i + 1, run - keep)
                to = to - (run - keep)
            end
        end

        local match
        for len = 2, mathfloor((to - i + 1) / 2) do
            if code[i + len] == c and SameBlock(i, i + len, len)
                and (not chatMode or WorthCollapsing(i, len)) then
                match = len
                break
            end
        end
        if match then
            local extra = 1
            while i + (extra + 2) * match - 1 <= to
                and SameBlock(i, i + (extra + 1) * match, match) do
                extra = extra + 1
            end
            Remove(i + match, extra * match)
            to = to - extra * match
        else
            i = i + 1
        end
    end
    return before - to
end

-- Pieces of text between separators: first / last entry, and the last
-- separator that follows.
local segHead, segTail, segStop = {}, {}, {}

local function SameSegments(a, b, count)
    for k = 0, count - 1 do
        local first, other = segHead[a + k], segHead[b + k]
        local len = segTail[a + k] - first
        if segTail[b + k] - other ~= len or not SameBlock(first, other, len + 1) then
            return false
        end
    end
    return true
end

-- Byte weight of a block of segments. A link counts as 8 bytes so a single
-- clickable link repeated across separators ("[任务]，[任务]") is collapsed
-- while a single Chinese character ("好，好") is not.
local function SegmentWeight(first, count)
    local bytes = 0
    for s = first, first + count - 1 do
        for i = segHead[s], segTail[s] do
            bytes = bytes + (code[i] < 0 and 8 or tail[i] - head[i] + 1)
        end
    end
    return bytes
end

-- Remove adjacent repeated blocks of whole segments, whatever separates them:
-- "良心附魔，良心附魔，价格美丽" -> "良心附魔，价格美丽"
-- "A，B，A，B，C" -> "A，B，C"
-- In normal chat a repeated block must weigh at least 4 bytes, so casual
-- "A B A B" / "no no" / "OK OK" stay intact.
local function CollapseSegments(chatMode)
    local count, i = 0, 1
    while i <= size do
        count = count + 1
        segHead[count] = i
        while i < size and not SEPARATOR_TEXT[code[i + 1]] do i = i + 1 end
        segTail[count] = i
        while i < size and SEPARATOR_TEXT[code[i + 1]] do i = i + 1 end
        segStop[count] = i
        i = i + 1
    end
    local total, closing = count, segTail[count] + 1

    i = 1
    while i <= count do
        local match
        for len = 1, mathfloor((count - i + 1) / 2) do
            if SameSegments(i, i + len, len)
                and (not chatMode or SegmentWeight(i, len) >= 4) then
                match = len
                break
            end
        end
        if match then
            local copy = i + match
            while copy + match - 1 <= count and SameSegments(i, copy, match) do
                for s = copy, count - match do
                    local k = s + match
                    segHead[s], segTail[s], segStop[s] = segHead[k], segTail[k], segStop[k]
                end
                count = count - match
            end
        else
            i = i + 1
        end
    end
    if count == total then return false end

    local out = 0
    for s = 1, count do
        for k = segHead[s], s < count and segStop[s] or segTail[s] do
            out = out + 1
            code[out], head[out], tail[out] = code[k], head[k], tail[k]
        end
    end
    for k = closing, size do
        out = out + 1
        code[out], head[out], tail[out] = code[k], head[k], tail[k]
    end
    size = out
    return true
end

-- Clean a message into the arrays above. Returns whether it has any text at
-- all, and whether something repetitive was collapsed.
local function Clean(msg, chatMode)
    Load(msg, chatMode)
    local changed = MergeSeparators(chatMode)
    if size == 0 then return false, false end

    -- Whole-line repeats including separators first. This catches two copies
    -- pasted together without punctuation at the junction, e.g.
    -- "65法伤，价格美丽65法伤，价格美丽".
    if CollapseRange(1, size, chatMode, false) > 0 then
        changed = true
        MergeSeparators(chatMode)
    end

    for _ = 1, 5 do
        local again = CollapseSegments(chatMode)
        local i = 1
        while i <= size do
            local stop = i
            if not SEPARATOR_TEXT[code[i]] then
                while stop < size and not SEPARATOR_TEXT[code[stop + 1]] do stop = stop + 1 end
                local removed = CollapseRange(i, stop, chatMode, true)
                if removed > 0 then
                    again = true
                    stop = stop - removed
                end
            end
            i = stop + 1
        end
        if not again then break end
        changed = true
    end
    return true, changed
end

local piece = {}

-- Join the entries again. Neighbouring bytes are copied in one go, so an
-- unchanged message comes back as the very same string.
local function BuildText(skip)
    local n, i = 0, 1
    while i <= size do
        local c, from, to = code[i], head[i], tail[i]
        i = i + 1
        if not (skip and skip[c]) then
            n = n + 1
            if from == 0 then
                piece[n] = SEPARATOR_TEXT[c]
            else
                while i <= size and head[i] == to + 1 and not (skip and skip[code[i]]) do
                    to = tail[i]
                    i = i + 1
                end
                piece[n] = strsub(source, from, to)
            end
        end
    end
    return tconcat(piece, "", 1, n)
end

local function DropSkipped(ch)
    if KEY_SKIP[Pack(ch)] then return "" end
end

-- Canonical comparison key of the message in the arrays: ignores spacing,
-- icons, punctuation, ASCII case and repeated blocks, so icon variants of the
-- same ad share one key. A line made only of icons is compared by its source.
local function BuildKey(hasText)
    if hasText then return asciiLower(BuildText(KEY_SKIP)) end
    return asciiLower((strgsub(source, "[^\128-\191][\128-\191]*", DropSkipped)))
end

--- Produce the cleaned display text for the advertisement tab.
-- "良心附魔，良心附魔，价格美丽，价格美丽" -> "良心附魔，价格美丽"
-- "|T...|t良心附魔|T...|t附魔武器-十字军16G,..." -> "良心附魔，附魔武器-十字军16G，..."
-- "65法伤65法伤，要的MM" -> "65法伤，要的MM"
function Core.Normalize(msg)
    if type(msg) ~= "string" then return msg end
    return Clean(msg, false) and BuildText() or trimAscii(msg)
end

--- Gentle cleaner for ordinary chat: collapses repeated blocks and identical
-- punctuation runs, preserves distinct punctuation ("？！") and a trailing
-- "！/？/。/~", and never flattens casual "哈哈哈" / "111".
function Core.NormalizeChat(msg)
    if type(msg) ~= "string" then return msg end
    return Clean(msg, true) and BuildText() or trimAscii(msg)
end

function Core.MakeKey(msg)
    if type(msg) ~= "string" then return "" end
    return BuildKey(Clean(msg, false))
end

--- Ad-tab cleaner: display text and dedupe key in one call.
-- @return display, key, changed
function Core.CleanMessage(msg)
    if type(msg) ~= "string" then return msg, "", false end
    local hasText = Clean(msg, false)
    local display = hasText and BuildText() or trimAscii(msg)
    return display, BuildKey(hasText), display ~= msg
end

--- Normal-chat cleaner used by the filter.
-- @return display (original text when nothing was repetitive), key, simplified
function Core.CleanChatMessage(msg)
    if type(msg) ~= "string" then return msg, "", false end
    -- The dedupe key always comes from the ad-mode normalizer so it is
    -- identical to Core.MakeKey(msg) and does not depend on clean options.
    local key = Core.MakeKey(msg)
    local hasText, simplified = Clean(msg, true)
    if hasText and simplified then return BuildText(), key, true end
    -- Formatting-only differences (e.g. ASCII comma, spaces around punctuation)
    -- do not justify rewriting an ordinary message: keep the original intact.
    return msg, key, false
end

return Core
