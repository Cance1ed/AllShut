-- AllShut_Core.lua
-- Pure Lua logic for the AllShut ad classifier and message clean-up.
-- No WoW API calls live here: the addon and the standalone test harness both
-- load this file.
--
-- Encoding note: WoW runs Lua 5.1 over UTF-8 bytes. Lua character classes and
-- quantifiers work on single bytes, so every multi-byte operation here is done
-- on whole UTF-8 characters; patterns only put ASCII bytes in [classes].

local Core = {}
AllShutCore = Core

local strfind, strlower = string.find, string.lower
local strsub, strgsub, strmatch = string.sub, string.gsub, string.match
local strbyte = string.byte
local tinsert, tremove, tconcat = table.insert, table.remove, table.concat
local mathfloor, mathmin = math.floor, math.min

-------------------------------------------------------------------------------
-- Small helpers
-------------------------------------------------------------------------------

local function asciiLower(s)
    return (strgsub(s or "", "[A-Z]", function(c) return strlower(c) end))
end

-- Split a UTF-8 string into whole code points so slices never cut a Chinese
-- character in half.
local function utf8chars(s)
    local chars, i, n = {}, 1, #s
    while i <= n do
        local b = strbyte(s, i) or 0
        local len = 1
        if b >= 240 then len = 4
        elseif b >= 224 then len = 3
        elseif b >= 192 then len = 2 end
        local last = i + len - 1
        if last > n then last = n end
        chars[#chars + 1] = strsub(s, i, last)
        i = last + 1
    end
    return chars
end
Core.Utf8Chars = utf8chars

local function hasAny(s, list)
    for i = 1, #list do
        if strfind(s, list[i], 1, true) then return true end
    end
    return false
end

local function hasAnyPattern(s, list)
    for i = 1, #list do
        if strfind(s, list[i]) then return true end
    end
    return false
end

local function countTerms(s, list, cap)
    local seen, n = {}, 0
    for i = 1, #list do
        local kw = list[i]
        if not seen[kw] and strfind(s, kw, 1, true) then
            seen[kw] = true
            n = n + 1
            if cap and n >= cap then return n end
        end
    end
    return n
end

local function trimAscii(s)
    if not s then return "" end
    s = strgsub(s, "^[ \t\r\n]+", "")
    s = strgsub(s, "[ \t\r\n]+$", "")
    return s
end
Core.Trim = trimAscii

-------------------------------------------------------------------------------
-- Markup / icon handling
-------------------------------------------------------------------------------

local RAID_ICON_WORDS = {
    "圆形", "大饼", "三角", "菱形", "紫菱", "方块", "月亮", "骷髅",
    "十字", "红叉", "星星", "星",
}

local DECOR_SYMBOLS = {
    "●", "■", "◆", "◇", "★", "☆", "▲", "▼", "►", "▶", "※",
    "✿", "❀", "✦", "✧", "•", "·", "◎", "○", "□", "△", "▽",
}

-- Every known icon / decorative bullet becomes a comma so the text after it
-- stays separated: "|T...|t良心附魔|T...|t附魔武器" -> "良心附魔，附魔武器".
local function IconsToSeparators(s)
    s = strgsub(s, "|T.-|t", "，")
    s = strgsub(s, "|A.-|a", "，")
    s = strgsub(s, "|K.-|k", "，")
    s = strgsub(s, "|f.-|f", "，")
    for i = 1, #RAID_ICON_WORDS do
        s = strgsub(s, "{" .. RAID_ICON_WORDS[i] .. "}", "，")
    end
    for i = 1, #DECOR_SYMBOLS do
        s = strgsub(s, DECOR_SYMBOLS[i], "，")
    end
    return s
end

-- Strip colour/link wrappers but keep visible text. Icons become separators.
local function StripMarkup(msg)
    local s = msg or ""
    s = strgsub(s, "|c%x%x%x%x%x%x%x%x", "")   -- |cAARRGGBB
    s = strgsub(s, "|cn[^:]-:", "")             -- |cnNAME:
    s = strgsub(s, "|r", "")
    s = strgsub(s, "|H.-|h(.-)|h", "%1")        -- links -> visible label
    s = IconsToSeparators(s)
    return s
end
Core.StripMarkup = StripMarkup

-- Lower-cased visible text used for keyword matching only.
local function MatchText(msg)
    local s = StripMarkup(msg)
    s = strgsub(s, "[\r\n\t]", " ")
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
    "精神", "力量", "敏捷", "属性",
}

-- Shorthand units that can follow a number: 65法伤, 100治疗, 16法强, 10耐,
-- 4属, 8移速, 65伤, 100疗, 10军 ...  Distinct hits add confidence.
local ENCHANT_NUMERIC_UNITS = {
    "法强", "法伤", "法术强度", "治疗强度", "治疗", "疗", "耐", "智", "敏",
    "力", "精", "属", "防", "移速", "攻速", "法速", "全抗", "火抗", "冰抗",
    "自然抗", "奥抗", "暗抗", "军", "伤",
}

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

local WATER_PRICE_PATTERNS = {
    "水%s*[%d%.]+%s*[gG金]",              -- 水1G, 水 1.5G, 水1金
    "水%s*/%s*[%d%.]+%s*[gG金]",           -- 水/1G
    "水%s*一%s*组%s*[%d%.]+%s*[gG金]",      -- 水一组1G
    "水%s*%d*%s*组%s*[%d%.]+%s*[gG金]",    -- 水2组1G
    "%d+%.?%d*%s*[gG金]%s*水",             -- 1G水, 1G 水, 1金水
    "%d+%.?%d*%s*[gG金]%s*的%s*水",         -- 1G的水
    "%d+%.?%d*%s*[gG金]%s*一%s*组%s*水",    -- 1G一组水
    "%d+%.?%d*%s*[gG金]%s*%d*%s*组%s*水",  -- 1G2组水
}

local CHAT_LIKE_PATTERNS = {
    "哪个好", "还是", "请问", "问下", "求问", "怎么", "为什么", "值不值",
    "亏不亏", "有必要", "求解", "大佬们", "求推荐", "选哪个", "多少",
    "啥价", "什么价", "几g", "吗？", "吗%?", "吗$", "划算", "好用吗",
    "有人", "谁能", "帮我", "帮忙", "找个", "求个", "求人", "谁会", "谁卖",
    "哪儿有", "哪里有", "什么", "^%s*求", "在哪", "哪学", "哪里学",
    "多少级", "几级", "怎么学", "怎么练",
}

-- "收材料 / 收装备 / 高价收" posts are buyers, not service ads (unless the
-- line also carries explicit shop cues such as 在线营业 or 大水).
local BUYING_PATTERNS = {
    "^%s*收", "收购", "高价收", "诚收", "逃税收", "无限收", "收个", "收把",
    "收件", "收材料", "收各种", "收附魔", "收配方", "收图纸", "收卷轴",
}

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

local ONLINE_ENDINGS = {
    "在线", "接单中", "秒做中",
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

local GROUP_CALL_CHINESE_ROLES = {
    "治疗", "奶", "坦", "输出", "法师", "牧师", "术士", "猎人", "盗贼",
    "战士", "骑士", "小德", "德鲁伊", "萨满", "术法", "法爷",
}

local GROUP_CALL_PREFIXES = {
    "来", "来个", "来一个", "来1个", "缺", "缺个", "缺一个",
    "补", "补个", "补一个", "补1个",
}

-- Pre-build literal "来+role" phrases.
local GROUP_CALL_PHRASES = {}
for _, p in ipairs(GROUP_CALL_PREFIXES) do
    for _, r in ipairs(GROUP_CALL_CHINESE_ROLES) do
        GROUP_CALL_PHRASES[#GROUP_CALL_PHRASES + 1] = p .. r
    end
end

-- "来T", "缺N", "来个D" etc. need an ASCII boundary after the letter.
local GROUP_CALL_ASCII_PREFIXES = GROUP_CALL_PREFIXES
local GROUP_CALL_ASCII_ROLES = { "t", "n", "d" }

-------------------------------------------------------------------------------
-- Classification
-------------------------------------------------------------------------------

local function HasFM(s)
    -- Standalone "FM" (not inside an English word). Chinese neighbours are fine.
    local init = 1
    while true do
        local a, b = strfind(s, "fm", init, true)
        if not a then return false end
        local prev = a > 1 and strsub(s, a - 1, a - 1) or ""
        local nxt = b < #s and strsub(s, b + 1, b + 1) or ""
        local prevAlnum = prev ~= "" and strfind(prev, "[a-z0-9]") ~= nil
        local nextAlnum = nxt ~= "" and strfind(nxt, "[a-z0-9]") ~= nil
        if not prevAlnum and not nextAlnum then return true end
        init = b + 1
    end
end

local function HasPrice(s)
    -- Accept both "1G"/"1g" and Chinese "1金"/"1.5金" price units.
    return strfind(s, "%d+%.?%d*%s*[gG金]") ~= nil
end

-- Ad shorthand "要的M" / "MM" / "M我" at the end of a line. Checks that the
-- trailing M-run is not the tail of an English word (e.g. "room", "fm").
local function HasTrailingM(s)
    local a = strfind(s, "m+%s*$")
    if not a then return false end
    if a == 1 then return true end
    local prev = strsub(s, a - 1, a - 1)
    return strfind(prev, "[a-z]") == nil
end

-- Whole UTF-8 character ending just before pos (1-based).
local function PrevChar(s, pos)
    local i = pos - 1
    if i < 1 then return "" end
    local guard = 0
    while i > 1 and guard < 4 do
        local b = strbyte(s, i) or 0
        if b >= 128 and b < 192 then
            i = i - 1
            guard = guard + 1
        else
            break
        end
    end
    return strsub(s, i, pos - 1)
end

-- "人在桥头" / "人在铁炉堡" is a shop cue; "有人在铁炉堡开门吗？" is not.
local function HasRenZai(s)
    local init = 1
    while true do
        local a = strfind(s, "人在", init, true)
        if not a then return false end
        local prev = PrevChar(s, a)
        if prev ~= "有" and prev ~= "没" then return true end
        init = a + 1
    end
end

-- "十字军16G 在线" / "在线接单" is a shop cue; "在线等，附魔多少钱" is not.
local function HasOnlineCue(s)
    for i = 1, #ONLINE_ENDINGS do
        local ending = ONLINE_ENDINGS[i]
        local cost = #ending
        if #s >= cost and strsub(s, #s - cost + 1) == ending then
            -- "现在在线" / "刚在线" without a price/contact is usually chat,
            -- but at the end of an ad it almost always means "in business".
            return true
        end
    end
    return strfind(s, "^在线%s*附魔", 1) ~= nil
        or strfind(s, "附魔师在线", 1, true) ~= nil
        or strfind(s, "在线营业", 1, true) ~= nil
end

local function HasRoleCall(s)
    for i = 1, #GROUP_CALL_PHRASES do
        if strfind(s, GROUP_CALL_PHRASES[i], 1, true) then return true end
    end
    for i = 1, #GROUP_CALL_ASCII_PREFIXES do
        local prefix = GROUP_CALL_ASCII_PREFIXES[i]
        for j = 1, #GROUP_CALL_ASCII_ROLES do
            local phrase = prefix .. GROUP_CALL_ASCII_ROLES[j]
            local init = 1
            while true do
                local a, b = strfind(s, phrase, init, true)
                if not a then break end
                local nxt = b < #s and strsub(s, b + 1, b + 1) or ""
                if nxt == "" or not strfind(nxt, "[a-z0-9]") then
                    return true
                end
                init = b + 1
            end
        end
    end
    return false
end

local function IsGroupLike(s)
    -- 4=1, 3=2, ...
    if strfind(s, "%d%s*=%s*%d") then return true end
    if hasAny(s, GROUP_LITERAL_CUES) then return true end
    return HasRoleCall(s)
end

local function IsChatLike(s)
    return hasAnyPattern(s, CHAT_LIKE_PATTERNS)
end

local function IsBuyingLike(s)
    return hasAnyPattern(s, BUYING_PATTERNS)
end

local function HasBusinessCue(s)
    return hasAny(s, BUSINESS_CUES) or HasTrailingM(s)
        or strfind(s, "m我", 1, true) ~= nil or strfind(s, "mm我", 1, true) ~= nil
        or HasRenZai(s) or HasOnlineCue(s)
end

local function HasShopCue(s)
    return hasAny(s, SHOP_CUES) or HasTrailingM(s)
        or strfind(s, "m我", 1, true) ~= nil or strfind(s, "mm我", 1, true) ~= nil
        or HasRenZai(s) or HasOnlineCue(s)
end

-- Is this line asking for class buffs?
local function IsBuffRequest(s)
    local literalBuff = strfind(s, "buff", 1, true) ~= nil
    local cue = hasAny(s, BUFF_REQUEST_CUES)
    if literalBuff and cue then return true end

    local fullHits = countTerms(s, BUFF_FULL_TERMS, 2)
    local shortHits = countTerms(s, BUFF_SHORT_TERMS, 3)
    local totalHits = fullHits + shortHits
    if totalHits == 0 then return false end

    if cue then
        local gearLike = hasAny(s, GEAR_WORDS)
        for i = 1, #BUFF_DIRECT_PREFIXES do
            local prefix = BUFF_DIRECT_PREFIXES[i]
            -- Full buff names: "给个力量祝福", "来个爪子", "求个增益".
            for j = 1, #BUFF_FULL_TERMS do
                if strfind(s, prefix .. "%s*" .. BUFF_FULL_TERMS[j]) then
                    return true
                end
            end
            -- Bare attributes: "求个耐力", "给个王者", "上个力量". Skip when
            -- the line talks about gear ("求个耐力装备").
            if not gearLike then
                for j = 1, #BUFF_SHORT_TERMS do
                    if strfind(s, prefix .. "%s*" .. BUFF_SHORT_TERMS[j]) then
                        return true
                    end
                end
            end
        end
        -- "耐力 王者 力量 求一套" / "求耐力 王者 力量" style.
        if totalHits >= 2 then return true end
    end
    return false
end

local function CountBracketSlots(s)
    local n, seen = 0, {}
    for inside in string.gmatch(s, "【([^】]+)】") do
        local w = trimAscii(inside)
        if BRACKET_SLOT_WORDS[w] and not seen[w] then
            seen[w] = true
            n = n + 1
        end
    end
    return n
end

local function CountNumericUnits(s)
    local seen, n = {}, 0
    for i = 1, #ENCHANT_NUMERIC_UNITS do
        local unit = ENCHANT_NUMERIC_UNITS[i]
        if not seen[unit] and strfind(s, "%d+%s*" .. unit) then
            seen[unit] = true
            n = n + 1
        end
    end
    return n
end

--- Parse the user's custom keyword text into a lower-case, de-duplicated list.
-- Separators: comma (ASCII or Chinese), 、, semicolon, or newline.
function Core.ParseKeywords(text)
    local out, seen = {}, {}
    if type(text) ~= "string" or text == "" then return out end
    local cur = {}
    local function flush()
        if #cur == 0 then return end
        local word = asciiLower(trimAscii(tconcat(cur)))
        cur = {}
        if word ~= "" and not seen[word] then
            seen[word] = true
            out[#out + 1] = word
        end
    end
    local chars = utf8chars(text)
    for i = 1, #chars do
        local ch = chars[i]
        if ch == "," or ch == "，" or ch == "、" or ch == ";" or ch == "；"
            or ch == "\r" or ch == "\n" then
            flush()
            if #out >= 30 then break end
        else
            cur[#cur + 1] = ch
        end
    end
    if #out < 30 then flush() end
    return out
end

local function BuildExtraList(opts)
    if opts.extraList then return opts.extraList end
    if opts.extraKeywords then return Core.ParseKeywords(opts.extraKeywords) end
    return nil
end

--- Classify a raw chat message.
-- @param msg   message text (without sender/channel prefix)
-- @param opts  { enchant=bool, water=bool, lock=bool, buffRequest=bool,
--                extraList={...}, extraKeywords="a,b" }
-- @return { ad=bool, enchant=bool, water=bool, lock=bool, buff=bool,
--           custom=bool, escore=number, wscore=number }
function Core.Classify(msg, opts)
    opts = opts or {}
    local info = {
        ad = false, enchant = false, water = false, lock = false,
        buff = false, custom = false, escore = 0, wscore = 0,
    }
    if type(msg) ~= "string" or msg == "" then return info end

    local s = MatchText(msg)
    if s == "" then return info end

    -- 1. Custom keywords always win.
    local extras = BuildExtraList(opts)
    if extras and #extras > 0 then
        for i = 1, #extras do
            local kw = extras[i]
            if kw ~= "" and strfind(s, kw, 1, true) then
                info.custom = true
                break
            end
        end
    end

    -- 2. Explicit service markers.
    local explicitEnchant = hasAny(s, ENCHANT_EXPLICIT) or HasFM(s)
    local strongWater = hasAnyPattern(s, WATER_STRONG_PATTERNS)
    local bareWaterPrice = false
    if not strongWater then
        bareWaterPrice = hasAnyPattern(s, WATER_PRICE_PATTERNS)
    end
    local explicitBusiness = strfind(s, "在线营业", 1, true) ~= nil
    local explicitService = explicitEnchant or strongWater or bareWaterPrice
        or explicitBusiness
    local price = HasPrice(s)
    local free = strfind(s, "免费", 1, true) ~= nil

    -- Lockpicking services and buff requests.
    local strongLock = hasAny(s, LOCK_STRONG_TERMS)
    local weakLock = (not strongLock) and hasAny(s, LOCK_WEAK_TERMS)
        and (price or free or HasBusinessCue(s))
    local lockHit = opts.lock ~= false and (strongLock or weakLock)
    local buffHit = opts.buffRequest ~= false and IsBuffRequest(s)

    -- 3. Dungeon / group calls ("神庙任务队来治疗 3=2") mention 治疗 but are
    --    not service ads. Keep them unless a clear service marker is present.
    if IsGroupLike(s) and not explicitService then
        return info
    end

    -- 4. Questions and price checks ("十字军和法伤哪个好", "附魔多少钱")
    --    stay in normal chat unless the line also reads like a shop post.
    --    Explicit buff requests ("求个buff") bypass this gate; lockpicking
    --    questions ("开锁怎么练") do not.
    if IsChatLike(s) and not explicitBusiness and not HasShopCue(s)
        and not buffHit then
        return info
    end
    if IsBuyingLike(s) and not explicitBusiness and not strongWater
        and not buffHit then
        return info
    end

    -- 5. Enchant score.
    local escore = 0
    if opts.enchant ~= false then
        if explicitEnchant then escore = escore + 7 end
        if explicitBusiness then escore = escore + 5 end
        if strfind(s, "十字军", 1, true) then escore = escore + 4 end

        local qishi = strfind(s, "启示", 1, true) ~= nil
        local dongcha = strfind(s, "洞察", 1, true) ~= nil
        if qishi or dongcha then
            escore = escore + 2
            if qishi and dongcha then escore = escore + 1 end
        end

        if hasAny(s, { "法强", "法伤", "法术强度" }) then escore = escore + 2 end
        if hasAny(s, { "治疗强度", "治疗效果" }) then escore = escore + 2 end
        if strfind(s, "%d+%s*治疗") or strfind(s, "%d+%s*疗") then
            escore = escore + 1
        end

        escore = escore + countTerms(s, ENCHANT_EFFECT_TERMS, 4)

        local slots = countTerms(s, ENCHANT_SLOT_TERMS, 3) + CountBracketSlots(s)
        if slots > 3 then slots = 3 end
        escore = escore + slots

        local nums = CountNumericUnits(s)
        if nums > 3 then nums = 3 end
        escore = escore + nums

        -- Shorthand ads without "附魔": "65法伤，价格美丽，要的M",
        -- "十字军16G 价格优惠 要的M". A shop cue plus concrete enchant
        -- shorthand is enough to separate these from ordinary trade chatter.
        if HasBusinessCue(s)
            and (nums > 0 or hasAny(s, { "法强", "法伤", "十字军", "启示", "洞察" })) then
            escore = escore + 5
        end
    end

    -- 6. Water / portal / food score.
    local wscore = 0
    if opts.water ~= false then
        if strongWater then wscore = wscore + 6 end
        if bareWaterPrice then wscore = wscore + 4 end

        if not strongWater then
            local openTask = strfind(s, "开门任务", 1, true)
                or strfind(s, "开门事件", 1, true)
                or strfind(s, "安其拉开门", 1, true)
            local termCount = 0
            for i = 1, #WATER_TERMS do
                local kw = WATER_TERMS[i]
                if not (kw == "开门" and openTask)
                    and strfind(s, kw, 1, true) then
                    termCount = termCount + 1
                end
            end
            if termCount > 0 then
                if price or free or HasBusinessCue(s) then
                    -- One service word + price/free/shop-style contact is
                    -- already enough (4); a second service word adds extra.
                    wscore = wscore + 4 + mathmin(termCount - 1, 1)
                elseif termCount >= 2 then
                    wscore = wscore + 4
                else
                    wscore = wscore + 1
                end
            end
        end
    end

    info.escore, info.wscore = escore, wscore
    if opts.enchant ~= false and escore >= 6 then info.enchant = true end
    if opts.water ~= false and wscore >= 4 then info.water = true end
    if lockHit then info.lock = true end
    if buffHit then info.buff = true end
    info.ad = info.custom or info.enchant or info.water or info.lock or info.buff
    return info
end

-------------------------------------------------------------------------------
-- Message clean-up (collapse repeated phrases / icons)
-------------------------------------------------------------------------------

-- Single-byte and multi-byte separator characters. Tables are keyed by whole
-- UTF-8 characters, never used in Lua byte classes.
local SEP_ASCII = {
    [","] = true, [";"] = true, ["/"] = true, ["|"] = true, ["~"] = true,
    ["!"] = true, ["?"] = true, [" "] = true,
}
local SEP_UNICODE = {
    ["，"] = true, ["；"] = true, ["／"] = true, ["｜"] = true, ["～"] = true,
    ["！"] = true, ["？"] = true, ["、"] = true, ["。"] = true, ["　"] = true,
}
local SEP_OUTPUT = {
    [","] = "，", ["，"] = "，",
    [";"] = "；", ["；"] = "；",
    ["/"] = "/", ["／"] = "/",
    ["|"] = "|", ["｜"] = "|",
    ["~"] = "~", ["～"] = "~",
    ["!"] = "！", ["！"] = "！",
    ["?"] = "？", ["？"] = "？",
    ["、"] = "、", ["。"] = "。",
    [" "] = " ", ["　"] = " ",
}

local function IsSeparator(ch)
    return SEP_ASCII[ch] or SEP_UNICODE[ch]
end

-- Trailing punctuation kept for normal-chat cleaning (ads drop it).
local SEP_TAIL_KEEP = {
    ["！"] = true, ["？"] = true, ["。"] = true, ["~"] = true,
}

-- Add one canonical separator character to the pending separator run.
--   ad mode:   any separator run collapses to the first punctuation mark
--              (spaces around punctuation are dropped).
--   chat mode: identical punctuation runs collapse ("~~~~" -> "~"), distinct
--              punctuation is preserved ("？！"), spaces around punctuation
--              are dropped.
-- Returns true when an identical punctuation repeat was collapsed.
local function AddSeparator(pending, canon, chatMode)
    local last = pending[#pending]
    if not last then
        pending[1] = canon
    elseif canon == " " then
        -- Duplicate/loose spaces collapse to one; a space after punctuation
        -- is simply dropped.
        if last == " " then
            -- already a single space
        end
    elseif last == " " then
        pending[#pending] = canon
    elseif canon == last then
        return true
    elseif chatMode then
        pending[#pending + 1] = canon
    end
    return false
end

-- Tokenize a raw message into content segments, the separator strings between
-- them, the trailing punctuation tail and a "repeated punctuation" flag.
-- Icons / decorative bullets become separators; leading separators are ignored.
local function Tokenize(msg, chatMode)
    local s = StripMarkup(msg or "")
    s = strgsub(s, "[\r\n\t]", " ")

    local chars = utf8chars(s)
    local segments, seps = {}, {}
    local cur, pending = {}, {}
    local repeatedSep = false

    local function FlushPending()
        local str = tconcat(pending)
        pending = {}
        return str
    end

    for i = 1, #chars do
        local ch = chars[i]
        local canon = SEP_OUTPUT[ch]
        if canon then
            if #cur > 0 then
                segments[#segments + 1] = tconcat(cur)
                cur = {}
                pending = {}
                if AddSeparator(pending, canon, chatMode) then
                    repeatedSep = true
                end
            elseif #segments > 0 then
                if AddSeparator(pending, canon, chatMode) then
                    repeatedSep = true
                end
            end
            -- Separators before the first content character are dropped.
        else
            if #cur == 0 and #segments > 0 and #pending > 0 then
                seps[#seps + 1] = FlushPending()
            end
            cur[#cur + 1] = ch
        end
    end

    if #cur > 0 then
        segments[#segments + 1] = tconcat(cur)
    end
    if #segments == 0 then
        return segments, seps, "", false
    end

    local tail = ""
    if chatMode then
        local kept = {}
        for i = 1, #pending do
            if SEP_TAIL_KEEP[pending[i]] then
                kept[#kept + 1] = pending[i]
            end
        end
        tail = tconcat(kept)
    end
    return segments, seps, tail, repeatedSep
end

-------------------------------------------------------------------------------
-- Clickable link protection for ordinary chat
-------------------------------------------------------------------------------
-- A chat hyperlink such as |cffffff00|Hquest:123:60|h[晋升印章]|h|r (or an
-- item link |cnIQ2:|Hitem:...|h[物品]|h|r) is swapped for a private-use UTF-8
-- placeholder character before normal-chat cleaning and restored afterwards.
-- This lets repeated links collapse (and links mixed with repeated text still
-- collapse correctly) while the surviving copy stays clickable with its
-- original colour/quest/item markup intact.

local function MakeLinkPlaceholder(index)
    -- Zero-based encoding so RestoreLinks can decode with +1 (index is 1-based).
    local zero = index - 1
    return string.char(0xEE, 0x80 + mathfloor(zero / 64), 0x80 + (zero % 64))
end

local function IsLinkPlaceholder(ch)
    if type(ch) ~= "string" or #ch ~= 3 then return false end
    local b1, b2, b3 = strbyte(ch, 1), strbyte(ch, 2), strbyte(ch, 3)
    return b1 == 0xEE and b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF
end

local PLACEHOLDER_FIRST_BYTE = string.char(0xEE)

-- Replace every |H...|h label |h (with an optional directly adjacent colour
-- prefix such as |cAARRGGBB or |cnIQ2: and an optional trailing |r) by a
-- placeholder. Identical link bodies share one placeholder, even if a colour
-- wrapper differs. Returns protectedText, linksRawByIndex.
local function ProtectLinks(raw)
    local linksRaw, bodyToIndex = {}, {}
    local out = {}
    local pos, n = 1, #raw
    while pos <= n do
        local s, e = strfind(raw, "|H.-|h.-|h", pos)
        if not s then
            out[#out + 1] = strsub(raw, pos)
            break
        end
        -- Optional colour prefix immediately before the |H...|h link.
        local prefixStart = s
        local before = strsub(raw, 1, s - 1)
        local cs = strfind(before, "|c%x%x%x%x%x%x%x%x$")
            or strfind(before, "|cn[^:|]-:$")
        if cs then prefixStart = cs end
        -- Optional |r directly after the link closes.
        local endPos = e
        if strsub(raw, e + 1, e + 2) == "|r" then endPos = e + 2 end

        local body = strsub(raw, s, e)
        local idx = bodyToIndex[body]
        if not idx then
            idx = #linksRaw + 1
            bodyToIndex[body] = idx
            linksRaw[idx] = strsub(raw, prefixStart, endPos)
        end
        if prefixStart > pos then
            out[#out + 1] = strsub(raw, pos, prefixStart - 1)
        end
        out[#out + 1] = MakeLinkPlaceholder(idx)
        pos = endPos + 1
    end
    return tconcat(out), linksRaw
end

local function RestoreLinks(text, linksRaw)
    if not linksRaw or #linksRaw == 0 then return text end
    local chars = utf8chars(text)
    local out = {}
    for i = 1, #chars do
        local ch = chars[i]
        if IsLinkPlaceholder(ch) then
            local idx = (strbyte(ch, 2) - 0x80) * 64 + (strbyte(ch, 3) - 0x80) + 1
            out[#out + 1] = linksRaw[idx] or ch
        else
            out[#out + 1] = ch
        end
    end
    return tconcat(out)
end

-- Byte weight of a segment for the normal-chat "is this block worth
-- collapsing" threshold. A link placeholder counts as 8 bytes so a single
-- clickable link repeated across separators ("[任务]，[任务]") is collapsed
-- while a single Chinese character ("好，好") is not.
local function SegmentWeight(seg)
    if not strfind(seg, PLACEHOLDER_FIRST_BYTE, 1, true) then
        return #seg
    end
    local chars = utf8chars(seg)
    local total = 0
    for i = 1, #chars do
        if IsLinkPlaceholder(chars[i]) then
            total = total + 8
        else
            total = total + #chars[i]
        end
    end
    return total
end

-- Remove adjacent repeated blocks of whole segments:
-- "良心附魔，良心附魔，价格美丽" -> "良心附魔，价格美丽"
-- "A，B，A，B，C" -> "A，B，C"
-- In gentle (normal chat) mode a repeated block must weigh at least 4 bytes,
-- so casual "A B A B" / "no no" / "OK OK" stay intact while a repeated link
-- placeholder (weight 8) qualifies.
local function BlockBytes(segments, start, len)
    local total = 0
    for k = 0, len - 1 do total = total + SegmentWeight(segments[start + k]) end
    return total
end

local function CollapseSegments(segments, seps, gentle)
    local changed = false
    local i, n = 1, #segments
    while i <= n do
        local maxLen = mathfloor((n - i + 1) / 2)
        local matchLen = nil
        for len = 1, maxLen do
            local same = true
            for k = 0, len - 1 do
                if segments[i + k] ~= segments[i + len + k] then
                    same = false
                    break
                end
            end
            if same and (not gentle or BlockBytes(segments, i, len) >= 4) then
                matchLen = len
                break
            end
        end
        if matchLen then
            changed = true
            local startJ = i + matchLen
            while startJ + matchLen - 1 <= n do
                local same = true
                for k = 0, matchLen - 1 do
                    if segments[startJ + k] ~= segments[i + k] then
                        same = false
                        break
                    end
                end
                if not same then break end
                for _ = 1, matchLen do
                    tremove(segments, startJ)
                    if startJ <= #seps then tremove(seps, startJ) end
                end
                n = #segments
            end
            -- Re-check at the same position for new adjacencies.
        else
            i = i + 1
        end
    end
    return changed
end

-- ASCII decoration symbols whose 3+ runs are safe to collapse in normal chat
-- ("+++++" -> "+", "=====" -> "="). Periods are intentionally excluded so
-- ordinary ellipses "..." are preserved.
local SYMBOL_RUN_COLLAPSE = {
    ["+"] = true, ["*"] = true, ["="] = true, ["#"] = true, ["_"] = true,
    ["-"] = true, ["^"] = true, ["<"] = true, [">"] = true, ["%"] = true,
    ["&"] = true, ["@"] = true, ["$"] = true,
}

local function BlockHasNonAscii(c, start, len)
    for k = 0, len - 1 do
        if (strbyte(c[start + k], 1) or 0) >= 128 then return true end
    end
    return false
end

-- Collapse repeats inside one separator-free segment:
--   3+ identical characters in a row ("++++") -> one
--   2+ back-to-back copies of a 2+ character block ("良心附魔良心附魔",
--   "65法伤65法伤", "MLD来个布甲DPS4=1MLD来个布甲DPS4=1") -> one
-- "MM" / "好好" (2-character doubled words) are left untouched.
--
-- In gentle (normal chat) mode, 3+ identical letters / digits / Chinese
-- characters are left alone so casual "哈哈哈" / "111" are not flattened;
-- "哈哈哈哈" still collapses through the 2-character block rule to "哈哈",
-- and 3+ repeated ASCII symbols ("++++") collapse to one.
local function CollapseCharsInSegment(seg, gentle)
    local c = utf8chars(seg)
    local m, i = #c, 1
    local changed = false
    while i <= m do
        local run = 1
        while i + run <= m and c[i + run] == c[i] do run = run + 1 end
        local collapseRun = false
        if IsLinkPlaceholder(c[i]) then
            -- A link placeholder stands for a whole multi-character link, so
            -- even two adjacent copies "[任务][任务]" collapse to one.
            collapseRun = run >= 2
        elseif run >= 3 and (not gentle or SYMBOL_RUN_COLLAPSE[c[i]]) then
            collapseRun = true
        end
        if collapseRun then
            -- Advertisement/aggressive mode flattens 3+ repeated characters,
            -- but keeps two copies of an ASCII letter run so "bufffffff"
            -- becomes "buff" instead of "buf".
            local keep = 1
            if not gentle and #c[i] == 1 and strfind(c[i], "[A-Za-z]") then
                keep = 2
            end
            if run > keep then
                for _ = 1, run - keep do tremove(c, i + 1) end
                m = m - (run - keep)
                changed = true
            end
        end

        local maxL = mathfloor((m - i + 1) / 2)
        local matchL = nil
        for L = 2, maxL do
            local same = true
            for k = 0, L - 1 do
                if c[i + k] ~= c[i + L + k] then
                    same = false
                    break
                end
            end
            if same and (not gentle or L >= 8 or BlockHasNonAscii(c, i, L)) then
                matchL = L
                break
            end
        end
        if matchL then
            local copies = 1
            while i + (copies + 1) * matchL - 1 <= m do
                local same = true
                for k = 0, matchL - 1 do
                    if c[i + copies * matchL + k] ~= c[i + k] then
                        same = false
                        break
                    end
                end
                if not same then break end
                copies = copies + 1
            end
            for _ = 1, (copies - 1) * matchL do
                tremove(c, i + matchL)
            end
            m = m - (copies - 1) * matchL
            changed = true
        else
            i = i + 1
        end
    end
    return tconcat(c), changed
end

-- Flat tandem-repeat pass over the whole canonical line, including separators.
-- Needed when two copies are pasted together without punctuation at the
-- junction, e.g. "求大佬bufffffff，大佬发财 谢谢么么哒求大佬bufffffff，大佬发财 谢谢么么哒"
-- or "65法伤，价格美丽65法伤，价格美丽": the repeated unit spans commas and
-- spaces, so the segment-based pass alone cannot see the boundary.
-- Gentle (normal chat) mode only accepts a repeated block that contains a
-- non-ASCII content character (Chinese / link placeholder) or has at least 8
-- bytes of ASCII content, so "hellohello" / "ok ok" style chatter is safe.
local function FlatBlockInfo(c, start, len)
    local nonAscii, weight = false, 0
    for k = 0, len - 1 do
        local ch = c[start + k]
        if not SEP_OUTPUT[ch] then
            if IsLinkPlaceholder(ch) then
                nonAscii = true
                weight = weight + 8
            elseif #ch >= 2 then
                nonAscii = true
                weight = weight + #ch
            else
                weight = weight + 1
            end
        end
    end
    return nonAscii, weight
end

local function CollapseFlatRepeats(flat, gentle)
    local c = utf8chars(flat)
    local m, i = #c, 1
    local changed = false
    while i <= m do
        local maxL = mathfloor((m - i + 1) / 2)
        local matchL = nil
        for L = 2, maxL do
            local same = true
            for k = 0, L - 1 do
                if c[i + k] ~= c[i + L + k] then
                    same = false
                    break
                end
            end
            if same then
                if not gentle then
                    matchL = L
                    break
                end
                local nonAscii, weight = FlatBlockInfo(c, i, L)
                if nonAscii or weight >= 8 then
                    matchL = L
                    break
                end
            end
        end
        if matchL then
            local L = matchL
            local copies = 1
            while i + (copies + 1) * L - 1 <= m do
                local same = true
                for k = 0, L - 1 do
                    if c[i + copies * L + k] ~= c[i + k] then
                        same = false
                        break
                    end
                end
                if not same then break end
                copies = copies + 1
            end
            if copies > 1 then
                for _ = 1, (copies - 1) * L do tremove(c, i + L) end
                m = m - (copies - 1) * L
                changed = true
            else
                i = i + 1
            end
        else
            i = i + 1
        end
    end
    return tconcat(c), changed
end

local function CollapseAll(segments, seps, gentle)
    local removed = false
    for _ = 1, 5 do
        local changed = CollapseSegments(segments, seps, gentle)
        if changed then removed = true end
        for i = 1, #segments do
            local newSeg, ch = CollapseCharsInSegment(segments[i], gentle)
            if ch then
                segments[i] = newSeg
                changed = true
                removed = true
            end
        end
        if not changed then break end
    end
    return removed
end

local function RebuildSegments(segments, seps, tail)
    local out = {}
    for i = 1, #segments do
        out[#out + 1] = segments[i]
        if i < #segments and seps[i] then
            out[#out + 1] = seps[i]
        end
    end
    if tail and tail ~= "" then out[#out + 1] = tail end
    return tconcat(out)
end

-- Forward declaration: the key builder is defined below the cleaners.
local KeyFromNormalized

-- Shared implementation.
-- @return display, simplified, hadContent
local function NormalizeInternal(msg, chatMode)
    if type(msg) ~= "string" or msg == "" then
        return msg or "", false, false
    end
    local linksRaw
    local source = msg
    if chatMode then
        -- Normal chat keeps clickable quest/item/player links intact.
        source, linksRaw = ProtectLinks(msg)
    end
    local segments, seps, tail, repeatedSep = Tokenize(source, chatMode)
    if #segments == 0 then
        return trimAscii(msg), false, false
    end

    -- First collapse whole-line tandem repeats (including separators), which
    -- also catches two copy-pasted copies with no punctuation between them.
    local flatRemoved = false
    local flat = RebuildSegments(segments, seps, tail)
    local newFlat, flatChanged = CollapseFlatRepeats(flat, chatMode)
    if flatChanged then
        flatRemoved = true
        local repeatedSep2
        segments, seps, tail, repeatedSep2 = Tokenize(newFlat, chatMode)
        repeatedSep = repeatedSep or repeatedSep2
        if #segments == 0 then
            return trimAscii(msg), false, false
        end
    end

    local removed = CollapseAll(segments, seps, chatMode)
    local display = RebuildSegments(segments, seps, tail)
    if chatMode and linksRaw and #linksRaw > 0 then
        display = RestoreLinks(display, linksRaw)
    end
    return display, (repeatedSep or flatRemoved or removed), true
end

--- Produce the cleaned display text for the advertisement tab.
-- "良心附魔，良心附魔，价格美丽，价格美丽" -> "良心附魔，价格美丽"
-- "|T...|t良心附魔|T...|t附魔武器-十字军16G,..." -> "良心附魔，附魔武器-十字军16G，..."
-- "65法伤65法伤，要的MM" -> "65法伤，要的MM"
function Core.Normalize(msg)
    local display = NormalizeInternal(msg, false)
    return display
end

--- Gentle cleaner for ordinary chat: collapses repeated blocks and identical
-- punctuation runs, preserves distinct punctuation ("？！") and a trailing
-- "！/？/。/~", and never flattens casual "哈哈哈" / "111".
function Core.NormalizeChat(msg)
    local display = NormalizeInternal(msg, true)
    return display
end

--- Normal-chat cleaner used by the filter.
-- @return display (original text when nothing was repetitive), key, simplified
function Core.CleanChatMessage(msg)
    if type(msg) ~= "string" then return msg, "", false end
    -- The dedupe key always comes from the ad-mode normalizer so it is
    -- identical to Core.MakeKey(msg) and does not depend on clean options.
    local key = KeyFromNormalized(NormalizeInternal(msg, false))
    local display, simplified, hadContent = NormalizeInternal(msg, true)
    if hadContent and simplified then
        return display, key, true
    end
    -- Formatting-only differences (e.g. ASCII comma, spaces around punctuation)
    -- do not justify rewriting an ordinary message: keep the original intact.
    return msg, key, false
end

local KEY_STRIP_UNICODE = {
    ["，"] = true, ["。"] = true, ["、"] = true, ["；"] = true, ["："] = true,
    ["！"] = true, ["？"] = true, ["（"] = true, ["）"] = true, ["【"] = true,
    ["】"] = true, ["《"] = true, ["》"] = true, ["“"] = true, ["”"] = true,
    ["‘"] = true, ["’"] = true, ["·"] = true, ["～"] = true, ["—"] = true,
    ["…"] = true, ["￥"] = true, ["％"] = true, ["＋"] = true, ["＝"] = true,
    ["「"] = true, ["」"] = true, ["『"] = true, ["』"] = true, ["〈"] = true,
    ["〉"] = true, ["　"] = true, ["•"] = true, ["●"] = true, ["■"] = true,
    ["◆"] = true, ["★"] = true, ["☆"] = true, ["~"] = true, ["|"] = true,
}

KeyFromNormalized = function(norm)
    local chars = utf8chars(asciiLower(norm))
    local out = {}
    for i = 1, #chars do
        local ch = chars[i]
        if not KEY_STRIP_UNICODE[ch] then
            if #ch == 1 then
                if not strfind(ch, "[%s%p]") then out[#out + 1] = ch end
            else
                out[#out + 1] = ch
            end
        end
    end
    return tconcat(out)
end

--- Canonical comparison key: ignores spacing, icons, punctuation, ASCII case
-- and repeated blocks, so icon variants of the same ad share one key.
function Core.MakeKey(msg)
    if type(msg) ~= "string" then return "" end
    return KeyFromNormalized(Core.Normalize(msg))
end

--- Normalize + dedupe key in one call.
-- @return display, key, changed
function Core.CleanMessage(msg)
    if type(msg) ~= "string" then return msg, "", false end
    local display = Core.Normalize(msg)
    local key = KeyFromNormalized(display)
    return display, key, display ~= msg
end

return Core
