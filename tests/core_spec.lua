-- Standalone tests for AllShut_Core.lua (no WoW client needed).
-- Run from the project root with any Lua 5.1+ interpreter, e.g.:
--   lua tests/core_spec.lua            (set ALLSHUT_ROOT to the addon folder)
-- or through the bundled Node runner: node tests/run_tests.js

local root = os.getenv("ALLSHUT_ROOT")
if not root or root == "" then
    root = "."
end
local corePath = root .. "/AllShut_Core.lua"
local corpusPath = root .. "/tests/corpus.lua"

dofile(corePath)
local C = AllShutCore
local corpus = dofile(corpusPath)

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

local OPTS = { enchant = true, water = true }

-------------------------------------------------------------------------------
-- 1. Real chat corpus from a live session (ads vs non-ads)
-------------------------------------------------------------------------------

local AD_SENDERS = {
    ["曉夜 观明月"] = true,
    ["大聪明来了 一号"] = true,
    ["脚力王 脚力王"] = true,
    ["静静 大掌柜"] = true,
    ["全天附魔师 全天附魔师"] = true,
    ["风 嗷嗷"] = true,
    ["Super Pig"] = true,
    ["炸鸡与奶茶 之王"] = true,
    ["莫 得"] = "only-business", -- item sales from this player are not ads
}

for i, row in ipairs(corpus) do
    local want = AD_SENDERS[row.who]
    if want == "only-business" then
        want = row.body:find("在线营业", 1, true) ~= nil
    end
    want = want and true or false
    local info = C.Classify(row.body, OPTS)
    check(info.ad == want,
        string.format("corpus #%d [%s] %s", i, row.ev, row.who),
        string.format("ad=%s want=%s e=%d w=%d body=%s",
            tostring(info.ad), tostring(want), info.escore, info.wscore, row.body))
end

-- Specific category expectations from the corpus.
local function classifyBody(body)
    for _, row in ipairs(corpus) do
        if row.body == body then return C.Classify(body, OPTS) end
    end
    return C.Classify(body, OPTS)
end

check(classifyBody("大水开门1g，65法强/灼热/启示/洞察/恢复/鞋子8移速胸甲10耐力智力/护腕16法强9敏捷9精神，免费代工月布包，人在桥头").water,
    "corpus: 炸鸡与水 has water category")
check(classifyBody("大水开门1g，65法强/灼热/启示/洞察/恢复/鞋子8移速胸甲10耐力智力/护腕16法强9敏捷9精神，免费代工月布包，人在桥头").enchant,
    "corpus: 炸鸡与水 also has enchant category")
check(not classifyBody("头腿各种FM，武器65法伤盾12耐，除胸4属和十字军其他基本都会，逃税出大法师腰带无底包").water,
    "corpus: FM-only ad is not water")
check(classifyBody("十字军 65法伤 烈焰 启示 回复 洞察 15 25敏/护腕9防 耐 智 力 敏 精 16法伤 24治疗/手套 采莲15力量 10敏 矿草皮 骑乘/胸 4属性 10耐 智/鞋 7敏 耐 移速/副手6+5/盾9耐 精/项链5敏防力6法11治疗/披风").ad,
    "corpus: shorthand enchant ad without the word 附魔")
check(classifyBody("【莫师傅】在线营业【武器】10军/65伤/100疗/启示/洞察/烈焰/15/25敏【盾】12耐/7精【颈】6伤/11疗/5防力敏【手】20伤/15力/10力敏/1加速/5矿草/10皮【脚】8移速/7耐敏/5精。欢迎咨询，扰频抱歉！").ad,
    "corpus: 莫师傅 bracket ad")
check(not classifyBody("神庙任务队来治疗和任意DPS，3=2").ad, "corpus: dungeon call with 治疗 is not an ad")
check(not classifyBody("死亡矿井，来个治疗 4=1 可以拉").ad, "corpus: dungeon call 来个治疗 4=1 is not an ad")
check(not classifyBody("出 |cnIQ2:|Hitem:18331::::::::60:1484::11:::::::|h[防护秘药]|h|r").ad,
    "corpus: item link sale with 防护 is not an enchant ad")
check(classifyBody("1G 求一个 帐篷大佬").ad == false, "corpus: 1G tip request is not a water ad")
check(classifyBody("STSM正门来D 3=2+++++++++++++++++++++++").ad == false, "corpus: gate call is not an ad")

-------------------------------------------------------------------------------
-- 2. Synthetic advertisements that must be caught
-------------------------------------------------------------------------------

local AD_CASES = {
    { "只附魔65法伤，价格美丽，要的m", "enchant" },
    { "附魔 十字军 65法伤 价格优惠 要的M", "enchant" },
    { "FM 十字军 16G 灼热5G", "enchant" },
    { "良心附魔，良心附魔，十字军16G，要的M", "enchant" },
    { "代工附魔 武器十字军 护腕16法强 披风5敏 价格美丽", "enchant" },
    { "附魔师在线，十字军/灼热/启示/洞察，要的密", "enchant" },
    { "附魔MMMM", "enchant" },
    -- The word and one thing that makes it an offer.
    { "FM 15G", "enchant" },
    { "FM 要的来", "enchant" },
    { "附魔 65法伤", "enchant" },
    { "附魔 人在铁桥", "enchant" },
    { "附魔找我", "enchant" },
    { "活人附魔", "enchant" },
    { "全图纸附魔", "enchant" },
    { "头腿毕业附魔", "enchant" },
    { "附魔 低价", "enchant" },
    { "附魔 来图来料", "enchant" },
    { "FM 随叫随到", "enchant" },
    { "附魔MMMM 快来", "enchant" },
    { "附魔 十字军 灼热 烈焰", "enchant" },
    { "65法伤，价格美丽，要的M", "enchant" },
    { "65法伤/100治疗武器，十字军，8移速鞋，要的M", "enchant" },
    { "十字军16G 价格优惠 要的M", "enchant" },
    { "十字军 16G M", "enchant" },
    { "代工 十字军 16G M", "enchant" },
    { "65法伤 16G MM", "enchant" },
    { "法伤65 16G M我", "enchant" },
    { "十字军 16G 在线", "enchant" },
    { "十字军 16G 人在", "enchant" },
    { "十字军 16G 在线接单", "enchant" },
    { "附魔师在线 十字军 16G 要的M", "enchant" },
    { "7耐 要的M", "enchant" },
    { "20火抗 要的M", "enchant" },
    { "9防 要的M", "enchant" },
    { "8移速 要的M", "enchant" },
    { "附魔武器-十字军 16G 灼热5G 要的M", "enchant" },
    { "出附魔武器-十字军 16G", "enchant" },
    { "十字军 65法伤 烈焰 启示 回复 洞察 15 25敏/护腕9防 项链5敏防力6法11治疗/披风5敏", "enchant" },
    { "胸甲4属性10智10耐 护腕16法强 手套15敏 披风5全抗 鞋8移速 要的M", "enchant" },
    { "大水1G", "water" },
    { "水/门1G", "water" },
    { "（水/门1G", "water" },
    { "水门 1G", "water" },
    { "水 1G", "water" },
    { "1G水", "water" },
    { "1金水", "water" },
    { "水1金", "water" },
    { "1G一组水 要的M", "water" },
    { "1G 2组水", "water" },
    { "水一组1G", "water" },
    { "水2组 1G", "water" },
    { "开门1G", "water" },
    -- Screenshot: 卖水拉，快来买啊，开门1金。 (also repeated six times)
    { "卖水拉，快来买啊，开门1金。", "water" },
    { "卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。", "water" },
    { "卖水拉，快来买啊", "water" },
    { "卖水啦，开门1金", "water" },
    { "开门1金", "water" },
    { "开锁1金", "lock" },
    { "免费开门", "water" },
    { "开门 要的M", "water" },
    { "拉人 人在桥头 要的M", "water" },
    { "造水 要的M", "water" },
    { "卖面包 人在 要的M", "water" },
    { "法师开门1G", "water" },
    { "拉人1G", "water" },
    { "开门拉人", "water" },
    { "造水造食", "water" },
    { "面包1G", "water" },
    { "免费面包", "water" },
    { "大水开门1g，65法强/灼热/启示/洞察/恢复，人在桥头", "water" },
    -- Lockpicking services (screenshot: 免费开锁，人在铁桥，直接来就行)
    { "免费开锁，人在铁桥，直接来就行", "lock" },
    { "开锁1G 要的M", "lock" },
    { "代开锁 2G 人在铁炉堡", "lock" },
    { "代开箱子 1G 人在铁桥", "lock" },
    { "解锁箱子 5G M", "lock" },
    { "免费开箱", "lock" },
    { "开箱1G", "lock" },
    { "开箱子 人在铁桥 要的M", "lock" },
    -- Buff requests (screenshots: 求大佬bufffffff..., 求buff 谢谢大佬, 给个buff, 求耐力 王者 力量)
    { "求大佬bufffffff，大佬发财 谢谢么么哒求大佬bufffffff，大佬发财 谢谢么么哒", "buff" },
    { "求buff 谢谢大佬 大佬发大财！", "buff" },
    { "路过的大佬给个buff呗 谢谢大佬 大佬发财", "buff" },
    { "求耐力 王者 力量 给我加的都是我大哥 谢谢", "buff" },
    { "各位义父，来点buff'，来个力量祝福，谢谢！", "buff" },
    { "求个耐力", "buff" },
    { "求个耐力 谢谢大佬", "buff" },
    { "给个王者", "buff" },
    { "来个爪子", "buff" },
    { "给个力量祝福", "buff" },
    { "求个力量祝福", "buff" },
    { "谁能给个buff", "buff" },
    { "有人给个buff吗", "buff" },
    { "我要一个buff 谢谢", "buff" },
    { "帮我加个耐力呗", "buff" },
    { "求个增益", "buff" },
    { "来个风怒 谢谢", "buff" },
    { "求个状态", "buff" },
    { "给我个状态 谢谢", "buff" },
    { "给个状态", "buff" },
    { "大哥们给个状态谢谢了大哥们给个状态谢谢了大哥们给个状态谢谢了", "buff" },
    -- Ads that share words with raid recruiting. The first two are real lines.
    { "真人附魔：十字军15g 灼热5g 启示 洞察 恢复单手15敏 双手武器25敏 65法伤/55法伤/100治疗/附魔进组", "enchant" },
    { "铁桥小卖部 大水1 G/6组50Y3组开门1G送智力=", "water" },
    { "附魔来老板 人在铁炉堡", "enchant" },
    { "附魔 来老板 DPS T 都有毕业附魔", "enchant" },
    { "来附魔的M", "enchant" },
    { "附魔 十字军=15G 65法伤=18G 要的M", "enchant" },
    { "FM=5G 材料自备", "enchant" },
    { "毕业附魔 战士 盗贼 DPS T 都有 要的来", "enchant" },
    { "MC BWL开荒必备 头腿毕业附魔 低价出售", "enchant" },
    { "海山G团毕业附魔，65法伤100治疗十字军，要的M", "enchant" },
    { "附魔、合剂、药剂代工 要的M", "enchant" },
    { "海山门口 大水1G 开门1G", "water" },
    { "大水1G=6组", "water" },
    { "需要的来 法师开门1G", "water" },
    { "需要的来 FS开门1G", "water" },
    { "快来 FS开门1G", "water" },
    { "来铁桥找FS 开门1G", "water" },
    { "快来买便宜的法师水 1G", "water" },
    { "大水1G 需要的来d我", "water" },
    { "大水1G 来BF找我", "water" },
    { "附魔 要的来dd", "enchant" },
    { "打工人附魔 来老板 人在铁桥", "enchant" },
    { "来T0.5附魔 要的M", "enchant" },
    { "海山门口附魔自带材料 要的M", "enchant" },
    { "免费开锁 人在深穴门口", "lock" },
    { "来个MS给个耐力", "buff" },
    -- Shops that buy something on the side. The first two are real yells that
    -- used to stay in chat, and so did their bubbles.
    { "~纯手工~附魔~可定制搭配，声望附魔齐全。法师传送上门附魔~送吃喝送门~祝各位游戏愉快，天天见紫{圆形}不附魔也送吃喝~新手答疑~《喵喵附魔》另高价收箱子~今日十字军15G!!!", "enchant" },
    { "真人附魔/代工 十字军17G/复灼热4G/启示恢复洞察胸10智10耐-腕65法伤100G 手10敏15力5药矿10剥皮 1速-鞋7耐7敏8移速，25敏44G15敏4属性44G/16法伤9智9力9防等-盾9耐-披风5敏5抗70护甲-副手项链回收各种箱", "enchant" },
    { "附魔 人在铁桥 高价收箱子", "enchant" },
    { "附魔 人在铁桥，高价收[永恒宝箱]", "enchant" },
    { "代工附魔，全图纸，同时收购附魔材料", "enchant" },
    { "附魔十字军15G，另高价收大棱光", "enchant" },
    { "[附魔: 附魔武器 - 十字军]16G，收购附魔材料", "enchant" },
    { "附魔65法伤100G 十字军15G 高价收 箱子", "enchant" },
    { "纯手工附魔 十字军15G，高价收箱子，有多少收多少", "enchant" },
    { "高价收箱子~纯手工附魔~今日十字军15G", "enchant" },
    { "收各种箱子~附魔：十字军15G，65法伤100G，胸10智，手10敏", "enchant" },
    { "【高价收箱子】【附魔】十字军15G", "enchant" },
    { "法师开门1G 吃喝免费，高价收符文布", "water" },
    { "开锁1G，高价收箱子", "lock" },
}

for _, case in ipairs(AD_CASES) do
    local msg, cat = case[1], case[2]
    local info = C.Classify(msg, OPTS)
    check(info.ad, "ad caught: " .. msg,
        string.format("e=%d w=%d enc=%s wat=%s", info.escore, info.wscore,
            tostring(info.enchant), tostring(info.water)))
    check(info[cat], "ad category " .. cat .. ": " .. msg,
        string.format("e=%d w=%d", info.escore, info.wscore))
end

-------------------------------------------------------------------------------
-- 3. Normal chat / false-positive guards
-------------------------------------------------------------------------------

local NON_AD_CASES = {
    "感谢你的BUFF了，好人诸事顺遂 一生平安。",
    "新鲜的面包啦！",
    "感谢~",
    "神庙任务队来治疗和任意DPS，3=2",
    "神庙任务队补一个治疗，4=1++++",
    "死亡矿井，来个治疗 4=1 可以拉",
    "STSM正门来D 3=2+++++++++++++++++++++++",
    "祖尔法拉克来个T",
    "ZUG 缺N 4=1",
    "来DPS 4=1",
    "MC来法爷 2=3",
    "黑上来个贼 1=4",
    "来一个T 9=1",
    "BWL 来D 4=1 来老板",
    "1G 求一个 帐篷大佬",
    "暗矛节日 欺软怕硬队 一波流 懂的M",
    "休闲工会《烬殇墟》招人，会内气氛和谐，欢迎萌新",
    "跳火大帝 出锤子一人50G 新年快乐",
    "出 |cnIQ2:|Hitem:18331::::::::60:1484::11:::::::|h[防护秘药]|h|r",
    "收 |cnIQ2:|Hitem:18329::::::::60:1491::11:::::::|h[急速秘药]|h|r",
    "逃税收个~圣光火炬~",
    "70G 收 65法伤 装备",
    "有没有大佬知道十字军和法伤哪个好",
    "请问附魔十字军要多少G",
    "附魔怎么冲 1-300 价格",
    "十字军15G好还是20G好",
    "十字军和法伤哪个好",
    "附魔十字军多少钱？",
    "安其拉开门任务来人 4=1",
    "开门任务怎么做",
    "开门任务来T 4=1",
    "谁会做面包？",
    "谢谢你的面包",
    "谁有法师水啊",
    "有人卖水吗？",
    "卖水的在哪",
    "谁卖水",
    "卖水是什么意思",
    "ZUG 来T 来N 来DPS",
    "黑翼之巢开组 缺治疗",
    "开门任务 要的M",
    "开门事件 人在 要的M",
    "诚收各种附魔材料，卖的M",
    "高价收附魔公式 十字军 有的M",
    -- Lockpicking questions / group calls / loot chatter stay in normal chat.
    "开锁怎么练",
    "开锁技能在哪学",
    "开锁多少级能学",
    "有人开锁吗",
    "谁能帮我开锁",
    "黑上开锁队 来T 4=1",
    "开箱活动来啦",
    "开箱子出了紫装",
    -- Buff chatter that is NOT a request stays in normal chat.
    "我的buff要没了",
    "buff没了",
    "状态不好",
    "我的状态不错",
    "谢谢大佬的buff",
    "刚加的buff真不错",
    "求个耐力装备",
    "求个耐力装备 谢谢大佬",
    "求一把力量武器",
    "卖力量祝福卷轴 1G",
    "有人在铁炉堡开门吗？",
    "在线等，附魔十字军要多少G",
    "免费附魔吗？",
    "现在在线的人多吗",
    "有人会附魔吗",
    "谁能帮我附魔十字军",
    "找个法师开门",
    "求个附魔师 十字军16G",
    "附魔十字军价格多少",
    "附魔怎么卖",
    "谁会做大水",
    "大水是什么",
    "求附魔十字军 65法伤",
    "STSM正门 4=1 来D",
    "BWL 来DPS 3=2",
    "来N 4=1",
    -- A number followed by 队 / 马 / 门 is not a price (they share a byte with 金).
    "水3队",
    "去水 5马",
    "拉人 2队 集合",
    "面包给2队",
    "大家来开箱 1队 集合",
    -- Chat in which the word merely comes up. The first seven are real lines
    -- that used to be moved.
    "附魔来个链接",
    "|cffffd000|Htrade:Player-1-00000001:7411:333|h[附魔]|h|r",
    "头附魔",
    "找人附魔就行",
    "换武器+附魔十字军",
    "真勇啊 现在的新手 拿着灼热附魔就干A怪",
    "卖水的呢",
    "附魔",
    "FM",
    "刚FM完",
    "附魔太贵了",
    "附魔终于满了",
    "护腕和披风还没附魔",
    "附魔的人在哪",
    "开门的呢？",
    -- Recruiting: enchants, flasks, water and lockpicking are asked for here,
    -- not offered. The first three are real lines that used to be moved.
    "深穴1-8装备50/100起（烂的装备团长50回收），来附魔合剂药剂拉满的ZQS，ND=2",
    "公会固定团招收萨满和德鲁伊，要求听指挥，合剂附魔，活动时间周五晚8-11点",
    "10人黑上G团 来1T 4DPS 无开门费 主副手30起 JJJ来个300包的 尾王20起 其他10G 地板40已包（包括流派不包含提布）",
    "来附魔齐全的DPS 4=1",
    "来附魔/合剂齐的治疗，M我",
    "MC金团 来FM药水齐的奶 M我",
    "深穴来附魔拉满DPS",
    "海山 补个NQ，附魔药剂齐全 9=1",
    "STSM来2DPS，有FM的优先",
    "黑上 来 T N DPS 要求附魔",
    "附魔合剂齐的来 DPS=1",
    "海山带附魔的来，9等1",
    "来两个附魔毕业的近战",
    "来附魔齐全的 DPS，MM",
    "深穴来附魔齐全 DPS",
    "附魔齐的来TN",
    "黑石深渊 直接 大帝，来 奶 dps 附魔自备",
    "黑下小号任务队 来熟练 T N DPS 有FM的优先",
    "STSM双门全需 来 T奶DPS 附魔自备",
    "招奶骑，附魔合剂公会出",
    "XX公会招人，公会提供附魔和合剂，欢迎咨询",
    "强力增强萨求组，附魔合剂自带",
    "祖格来FS 大水管够=2",
    "深穴1-8 来个FS，大水自备",
    "厄运西 来个会开锁的DZ",
    "黑上 来个开锁DZ 免费拿钥匙",
    -- No class and no head count, but two signs of a raid.
    "深穴1-8 附魔合剂自备 来的M",
    "MC金团 附魔药剂拉满的来 M我",
    "黑上ROLL团 附魔蓝装即可 来的MM",
    "海山固定团，附魔必须有，今晚8点",
    "团长附魔免费 装备50起",
    -- Buyers who name enchants or services. The first two are real lines.
    "收个头腿8法伤FM",
    "长期收各种宝箱 强化钢质 40银 秘银80G银 瑟银2G 永恒宝箱2.5G+有偿开锁50Y 有偿开锁50Y+",
    "附魔材料 大棱光5G 幻影尘1G 高价收 人在铁桥",
    "附魔师收材料 大棱光5G 幻影尘1G 有的M我",
    "本人附魔，高价收大棱光 有的MM",
    "自己做附魔，65法伤缺材料，高价收大棱光",
    "收附魔图纸 十字军 65法伤 100治疗 15敏 价格美丽",
    "收武器 十字军50G 65法伤100G",
    "收[远古裁决]，65法伤的60G 十字军50G，白板40G MMM",
    "收把好弓 附魔齐全的优先 MMM",
    "高价收箱子，自己会开锁",
    "高价收箱子，附魔十字军多少钱",
    "传送门符文高价收 有的M我",
    "公会收人，附魔代工免费，收各种材料",
}

for _, msg in ipairs(NON_AD_CASES) do
    local info = C.Classify(msg, OPTS)
    check(not info.ad, "non-ad kept in normal chat: " .. msg,
        string.format("e=%d w=%d enc=%s wat=%s", info.escore, info.wscore,
            tostring(info.enchant), tostring(info.water)))
end

-- Shop phrases inside otherwise question-like lines still classify as ads.
for _, msg in ipairs({
    "附魔怎么卖，价格美丽，要的M",
    "十字军16G 要的M 哪个好？",
    "大水开门1G 人在桥头 有的M",
}) do
    check(C.Classify(msg, OPTS).ad, "shop-like question still caught: " .. msg)
end

-------------------------------------------------------------------------------
-- 4. Option toggles and custom keywords
-------------------------------------------------------------------------------

do
    local info = C.Classify("只附魔65法伤，价格美丽，要的m", { enchant = false, water = true })
    check(not info.ad, "enchant=false disables enchant ads")

    info = C.Classify("开门1G", { enchant = true, water = false })
    check(not info.ad, "water=false disables water ads")

    info = C.Classify("大水开门1g，65法强/灼热/启示/洞察/恢复，人在桥头", { enchant = false, water = true })
    check(info.ad and info.water and not info.enchant, "water-only ad recognized when enchant=false")

    info = C.Classify("免费开锁，人在铁桥，直接来就行", { enchant = true, water = true, lock = false })
    check(not info.ad, "lock=false disables lockpicking ads")

    info = C.Classify("求个buff 谢谢大佬", { enchant = true, water = true, lock = true, buffRequest = false })
    check(not info.ad, "buffRequest=false disables buff requests")
    info = C.Classify("免费开锁，人在铁桥，直接来就行", { enchant = true, water = true, lock = true, buffRequest = false })
    check(info.ad and info.lock and not info.buff, "lock ad still caught when buffRequest=false")

    info = C.Classify("求个buff 谢谢大佬", { enchant = false, water = false, lock = false, buffRequest = true })
    check(info.ad and info.buff and not info.enchant and not info.water and not info.lock,
        "buff-only request recognized when other categories are off")

    info = C.Classify("裁缝代工 符文布包 1G", { enchant = true, water = true, extraKeywords = "裁缝，制皮" })
    check(info.ad and info.custom, "custom keyword catches 裁缝")

    info = C.Classify("裁缝代工 符文布包 1G", { enchant = true, water = true, extraKeywords = "制皮、炼金" })
    check(not info.ad, "custom keyword list does not catch unrelated text")

    -- A keyword moves every line it is in, also the kinds that are otherwise
    -- kept: group calls, questions and buyers.
    for _, case in ipairs({
        { "金团", "MC金团 来治疗 4=1" },
        { "裁缝", "有人会裁缝吗" },
        { "裁缝", "求裁缝做个月布包 材料自备" },
        { "硬甲皮", "收购硬甲皮" },
    }) do
        local word, msg = case[1], case[2]
        check(not C.Classify(msg, OPTS).ad, "kept without the keyword: " .. msg)
        info = C.Classify(msg, { extraKeywords = word })
        check(info.ad and info.custom, "moved by the keyword " .. word .. ": " .. msg)
    end

    info = C.Classify("附魔十字军 15G", { enchant = false, water = false })
    check(not info.ad, "both categories off means no automatic ads")

    info = C.Classify("附魔十字军16G，要的M", OPTS)
    check(C.Classify("你好", OPTS, info) == info and not info.ad and not info.enchant and info.escore == 0,
        "a reused result table is reset")

    local parsed = C.ParseKeywords(" 裁缝，制皮、炼金 ; 工程\n制皮, FM ")
    check(#parsed == 5, "ParseKeywords count", "got " .. #parsed)
    eq(parsed[1], "裁缝", "ParseKeywords[1]")
    eq(parsed[2], "制皮", "ParseKeywords[2]")
    eq(parsed[3], "炼金", "ParseKeywords[3]")
    eq(parsed[4], "工程", "ParseKeywords[4]")
    eq(parsed[5], "fm", "ParseKeywords[5] lower-cased")
end

-------------------------------------------------------------------------------
-- 5. Repeat collapsing / message clean-up
-------------------------------------------------------------------------------

local NORM_CASES = {
    { "良心附魔，良心附魔，良心附魔，价格美丽，要的M", "良心附魔，价格美丽，要的M" },
    { "良心附魔 良心附魔 价格美丽 价格美丽", "良心附魔 价格美丽" },
    { "只附魔65法伤，价格美丽，要的m 只附魔65法伤，价格美丽，要的m", "只附魔65法伤，价格美丽，要的m" },
    { "只附魔65法伤，只附魔65法伤，要的M", "只附魔65法伤，要的M" },
    { "十字军16G十字军16G十字军16G，灼热5G，灼热5G", "十字军16G，灼热5G" },
    { "65法强/65法强/65法强，100治疗", "65法强/100治疗" },
    { "65法伤65法伤65法伤，要的MM", "65法伤，要的MM" },
    { "求大佬bufffffff，大佬发财 谢谢么么哒求大佬bufffffff，大佬发财 谢谢么么哒", "求大佬buff，大佬发财 谢谢么么哒" },
    { "bufffffff", "buff" },
    { "bufffffff，大佬发财 bufffffff，大佬发财", "buff，大佬发财" },
    { "65法伤，价格美丽65法伤，价格美丽", "65法伤，价格美丽" },
    { "求buff 谢谢大佬 大佬发大财！", "求buff 谢谢大佬 大佬发大财" },
    { "大哥们给个状态谢谢了大哥们给个状态谢谢了大哥们给个状态谢谢了", "大哥们给个状态谢谢了" },
    { "卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。卖水拉，快来买啊，开门1金。", "卖水拉，快来买啊，开门1金" },
    { "给我个状态 谢谢", "给我个状态 谢谢" },
    { "要的MMMMMMMM", "要的MM" },
    { "65法伤，价格美丽！！！！，要的m~~~~", "65法伤，价格美丽！要的m" },
    { "MLD来个布甲DPS4=1MLD来个布甲DPS4=1MLD来个布甲DPS4=1", "MLD来个布甲DPS4=1" },
    { "十字军15G 65法强100治疗 十字军15G 65法强100治疗", "十字军15G 65法强100治疗" },
    { "65法伤/100治疗/65法伤/100治疗/要的M", "65法伤/100治疗/要的M" },
    { "65法伤，价格美丽；65法伤，价格美丽；人在桥头", "65法伤，价格美丽；人在桥头" },
    { "10力/10力/10力/10耐", "10力/10耐" },
    { "1G1G1G 水/门", "1G 水/门" },
    { "A，B，A，B，C", "A，B，C" },
    { "好好，要的M", "好好，要的M" },
    { "要的MM", "要的MM" },
    { "8法强/1%攻速/法速头、裤", "8法强/1%攻速/法速头、裤" },
    { "65法伤，价格美丽，要的M", "65法伤，价格美丽，要的M" },
    { "（水/门1G）", "（水/门1G）" },
    { "【莫师傅】在线营业【武器】10军/65伤/100疗/启示/洞察/烈焰/15/25敏",
      "【莫师傅】在线营业【武器】10军/65伤/100疗/启示/洞察/烈焰/15/25敏" },
    { "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t良心附魔|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t附魔武器-十字军16G,灼热5G,恢复/启示/洞察",
      "良心附魔，附魔武器-十字军16G，灼热5G，恢复/启示/洞察" },
    { "{圆形}良心附魔{圆形}附魔武器-十字军16G,灼热5G,恢复/启示/洞察",
      "良心附魔，附魔武器-十字军16G，灼热5G，恢复/启示/洞察" },
    -- Each contiguous run of the repeated phrase shrinks to one copy.
    { "十字军/十字军/十字军，灼热5G，十字军/十字军/十字军", "十字军/灼热5G，十字军" },
    { "65法伤 / 100治疗", "65法伤/100治疗" },
    { "65法伤 / / / 100治疗", "65法伤/100治疗" },
    { "65法伤，，，100治疗", "65法伤，100治疗" },
    { "65法伤，，，。100治疗", "65法伤，100治疗" },
    { "附魔\n附魔\n价格美丽", "附魔 价格美丽" },
    { "！！！附魔十字军16G！！！", "附魔十字军16G" },
    -- Chat text spells a visible "|" as "||"; a lone one would start markup.
    { "附魔｜十字军||TOP", "附魔||十字军||TOP" },
}

for _, case in ipairs(NORM_CASES) do
    local input, expected = case[1], case[2]
    local display, key, changed = C.CleanMessage(input)
    eq(display, expected, "Normalize: " .. input)
    eq(C.Normalize(display), display, "Normalize idempotent: " .. input)
    check(changed == (display ~= input), "changed flag: " .. input)
    check(#key > 0, "non-empty key: " .. input)
end

-- Icon variants must share one dedupe key.
local ICON_VARIANT_1 = "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t良心附魔|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t附魔武器-十字军16G,灼热5G,恢复/启示/洞察|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t项链敏/力/法伤/防|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t披风 5敏/抗|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t胸甲 4属10智/耐|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t腕9力/耐/法/防|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_2:0|t手套10敏/力/加速鞋子8移速/盾9耐其他MM"
local ICON_VARIANT_2 = "{圆形}良心附魔{圆形}附魔武器-十字军16G,灼热5G,恢复/启示/洞察{圆形}项链敏/力/法伤/防{圆形}披风 5敏/抗{圆形}胸甲 4属10智/耐{圆形}腕9力/耐/法/防{圆形}手套10敏/力/加速鞋子8移速/盾9耐其他MM"
do
    local d1, k1 = C.CleanMessage(ICON_VARIANT_1)
    local d2, k2 = C.CleanMessage(ICON_VARIANT_2)
    eq(d1, d2, "icon variants produce identical display text")
    eq(k1, k2, "icon variants produce identical dedupe keys")
    for _, tag in ipairs({ "rt2", "RT2", "星形", "金币" }) do
        local display, key = C.CleanMessage((ICON_VARIANT_2:gsub("圆形", tag)))
        eq(display, d1, "same display text with {" .. tag .. "}")
        eq(key, k1, "same dedupe key with {" .. tag .. "}")
    end
    eq(d1, "良心附魔，附魔武器-十字军16G，灼热5G，恢复/启示/洞察，项链敏/力/法伤/防，披风 5敏/抗，胸甲 4属10智/耐，腕9力/耐/法/防，手套10敏/力/加速鞋子8移速/盾9耐其他MM",
        "icon variant display text")
end

-- Repeated phrase vs. distinct list entries.
do
    local d, k = C.CleanMessage("65法强/100治疗/65法强/100治疗")
    eq(d, "65法强/100治疗", "whole repeated block collapsed")
    check(k == C.MakeKey("65法强/100治疗"), "repeated block key equals single block key")

    local d2 = C.Normalize("15/25敏武，20奥伤/神圣/自然手，启示、洞察、恢复、灼热")
    eq(d2, "15/25敏武，20奥伤/神圣/自然手，启示、洞察、恢复、灼热", "distinct list untouched")

    local d3 = C.Normalize("65法强/100治疗武器，16法强/24治疗护腕，15/25敏武，十字军")
    eq(d3, "65法强/100治疗武器，16法强/24治疗护腕，15/25敏武，十字军", "price list untouched")
end

-- Idempotence + stable keys across the whole corpus.
for i, row in ipairs(corpus) do
    local display, key = C.CleanMessage(row.body)
    eq(C.Normalize(display), display, "corpus idempotent #" .. i)
    eq(C.MakeKey(display), key, "corpus key stable #" .. i)
    check(not display:find("|c%x%x%x%x%x%x%x%x"), "corpus markup stripped #" .. i)
    check(not display:find("|T", 1, true), "corpus icon tag stripped #" .. i)
end

-------------------------------------------------------------------------------
-- 6. Ordinary-chat cleaning (gentle mode + trailing punctuation preserved)
-------------------------------------------------------------------------------

local HEISHANG = "黑上，来个有钥匙的朋友，任何职业都可以~~~~黑上，来个有钥匙的朋友，任何职业都可以~~~~黑上，来个有钥匙的朋友，任何职业都可以~~~~"
local CHAT_CASES = {
    -- input, expected display, expected simplified flag
    { HEISHANG, "黑上，来个有钥匙的朋友，任何职业都可以~", true },
    { "来个有钥匙的朋友，任何职业都可以~~~~", "来个有钥匙的朋友，任何职业都可以~", true },
    { "周常速刷 来全需高装的 ...", "周常速刷 来全需高装的 ...", false },
    { "各位义父，来点药水，谢谢！", "各位义父，来点药水，谢谢！", false },
    { "求大佬bufffffff，大佬发财 谢谢么么哒求大佬bufffffff，大佬发财 谢谢么么哒", "求大佬bufffffff，大佬发财 谢谢么么哒", true },
    { "65法伤，价格美丽65法伤，价格美丽", "65法伤，价格美丽", true },
    { "新鲜的面包啦！", "新鲜的面包啦！", false },
    { "哈哈哈", "哈哈哈", false },
    { "哈哈哈哈", "哈哈", true },
    { "好好好", "好好好", false },
    { "1111", "1111", false },
    { "111111", "111111", false },
    { "2333", "2333", false },
    { "666666", "666666", false },
    { "谢谢！！！", "谢谢！", true },
    { "真的吗？！", "真的吗？！", false },
    { "真的吗？？？", "真的吗？", true },
    { "hello , world !", "hello , world !", false },
    { "65法伤 / 100治疗", "65法伤 / 100治疗", false },
    { "65法伤，，，100治疗", "65法伤，100治疗", true },
    { "65法伤，，，。100治疗", "65法伤，。100治疗", true },
    { "！！！附魔十字军16G！！！", "附魔十字军16G！", true },
    { "+++++ 速度来T ++++", "+ 速度来T +", true },
    { "黑上黑上黑上", "黑上", true },
    { "黑上 黑上 黑上", "黑上", true },
    { "来了来了", "来了", true },
    { "4=1 4=1", "4=1 4=1", false },
    { "A B A B", "A B A B", false },
    { "65法伤，价格美丽；65法伤，价格美丽；人在桥头", "65法伤，价格美丽；人在桥头", true },
    { "黑上，来个有钥匙的朋友，任何职业都可以，黑上，来个有钥匙的朋友，任何职业都可以",
      "黑上，来个有钥匙的朋友，任何职业都可以", true },
    { "出 [物品链接] 1G", "出 [物品链接] 1G", false },
    { "。。。。", "。。。。", false },
    { "  你好  ", "  你好  ", false },
    { "正常聊天，没有重复。", "正常聊天，没有重复。", false },
    { "价格美丽！！！！，要的m~~~~", "价格美丽！，要的m~", true },
    { "tank||cat||resto", "tank||cat||resto", false },
    { "好||||好", "好||好", true },
}

for _, case in ipairs(CHAT_CASES) do
    local input, expected, expectedSimplified = case[1], case[2], case[3]
    local display, key, simplified = C.CleanChatMessage(input)
    eq(display, expected, "CleanChatMessage display: " .. input)
    check(simplified == expectedSimplified, "CleanChatMessage simplified flag: " .. input,
        "expected " .. tostring(expectedSimplified) .. ", got " .. tostring(simplified))
    eq(key, C.MakeKey(input), "CleanChatMessage key equals MakeKey: " .. input)
    local norm = C.NormalizeChat(input)
    eq(C.NormalizeChat(norm), norm, "NormalizeChat idempotent: " .. input)
    if simplified then
        eq(norm, display, "simplified chat display matches NormalizeChat: " .. input)
    end
end

-------------------------------------------------------------------------------
-- 6b. Clickable quest / item links survive ordinary-chat cleaning
-------------------------------------------------------------------------------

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

local QUEST_LINK = "|cffffff00|Hquest:1234:60|h[晋升印章]|h|r"
local QUEST_LINK_ALT_COLOR = "|cffffd100|Hquest:1234:60|h[晋升印章]|h|r"
local ITEM_LINK = "|cnIQ2:|Hitem:18329::::::::60:1491::11:::::::|h[急速秘药]|h|r"
local FIRE_LINK = "|cffffff00|Hquest:999:60|h[烈焰之王]|h|r"

do
    -- Screenshot case: [晋升印章][晋升印章][晋升印章][晋升印章]来人啊！！！
    local raw = QUEST_LINK .. QUEST_LINK .. QUEST_LINK .. QUEST_LINK .. "来人啊！！！"
    local display, key, simplified = C.CleanChatMessage(raw)
    eq(display, QUEST_LINK .. "来人啊！", "repeated quest links collapse to one clickable link")
    check(simplified == true, "quest-link clean marks simplified")
    eq(key, C.MakeKey(raw), "quest-link clean key equals MakeKey")
    eq(C.NormalizeChat(raw), display, "NormalizeChat keeps quest link markup")
    eq(CountPlain(display, "|Hquest:1234:60|h[晋升印章]|h"), 1, "exactly one clickable quest link remains")
    check(display:find("|cffffff00", 1, true) ~= nil, "link colour prefix preserved")

    -- Link colour wrapper differing does not stop the collapse.
    local mixed = QUEST_LINK .. QUEST_LINK_ALT_COLOR .. QUEST_LINK .. "来人啊！！！"
    local d2, _, s2 = C.CleanChatMessage(mixed)
    eq(d2, QUEST_LINK .. "来人啊！", "same link with different colour wrapper still collapses")
    check(s2 == true, "mixed-colour link clean marks simplified")

    -- Link separated by punctuation from its duplicate.
    local d3 = C.CleanChatMessage(QUEST_LINK .. "，" .. QUEST_LINK .. "，来人啊")
    eq(d3, QUEST_LINK .. "，来人啊", "punctuation-separated duplicate link collapses to one")
    eq(CountPlain(d3, "|Hquest:1234:60|h[晋升印章]|h"), 1, "separated duplicate leaves one link")

    -- Screenshot case: [烈焰之王] 燃烧平原 来人++++++++++++
    local fireRaw = FIRE_LINK .. " 燃烧平原 来人++++++++++++"
    local fireDisplay, _, fireSimplified = C.CleanChatMessage(fireRaw)
    eq(fireDisplay, FIRE_LINK .. " 燃烧平原 来人+", "plus spam collapsed while keeping the quest link")
    check(fireSimplified == true, "fire link plus spam marked simplified")
    eq(CountPlain(fireDisplay, "|Hquest:999:60|h[烈焰之王]|h"), 1, "fire quest link markup intact")

    -- Mixed different links repeated as a block.
    local pairRaw = QUEST_LINK .. ITEM_LINK .. QUEST_LINK .. ITEM_LINK
    local pairDisplay = C.CleanChatMessage(pairRaw)
    eq(pairDisplay, QUEST_LINK .. ITEM_LINK, "repeated link pair collapses to one pair")
    eq(CountPlain(pairDisplay, "|Hquest:1234:60|h[晋升印章]|h"), 1, "quest link in pair kept once")
    eq(CountPlain(pairDisplay, "|Hitem:18329", 1) or 0, 1, "item link in pair kept once")

    -- Link plus repeated normal phrase.
    eq(C.CleanChatMessage(QUEST_LINK .. "黑上黑上黑上"), QUEST_LINK .. "黑上",
        "link kept while following repeated phrase collapses")

    -- Repeated item link in a trade line.
    local tradeRaw = "出 " .. ITEM_LINK .. " " .. ITEM_LINK .. " 1G，要的M"
    local tradeDisplay, tradeKey, tradeSimplified = C.CleanChatMessage(tradeRaw)
    eq(tradeDisplay, "出 " .. ITEM_LINK .. " 1G，要的M", "duplicate item links collapse to one clickable link")
    check(tradeSimplified == true, "duplicate item link marked simplified")
    eq(tradeKey, C.MakeKey(tradeRaw), "item link clean key equals MakeKey")

    -- A single item link with no repetition stays byte-for-byte identical.
    local singleRaw = "出 " .. ITEM_LINK .. " 1G"
    local singleDisplay, _, singleSimplified = C.CleanChatMessage(singleRaw)
    eq(singleDisplay, singleRaw, "single item link message untouched")
    check(singleSimplified == false, "single item link not marked simplified")

    -- Repeated quest-link spam and its already-collapsed form share one dedupe key.
    eq(C.MakeKey(raw), C.MakeKey(QUEST_LINK .. "来人啊"), "repeated-link shout dedupes against single-link version")
    eq(C.MakeKey(QUEST_LINK .. "，" .. QUEST_LINK .. "，来人啊"), C.MakeKey(QUEST_LINK .. "来人啊"),
        "punctuation-separated link shout dedupes against single-link version")

    -- Pure colour tags around plain repeated text still collapse (colour on
    -- non-link text is not preserved, but content is right).
    eq(C.CleanChatMessage("|cffff0000黑上|r，|cffff0000黑上|r，来人"), "黑上，来人",
        "coloured plain repeated text collapses")
end

-- Real normal-chat lines from the session corpus: none should be mangled.
for i, row in ipairs(corpus) do
    if not C.Classify(row.body, OPTS).ad then
        local display, _, simplified = C.CleanChatMessage(row.body)
        if not simplified then
            eq(display, row.body, "non-ad corpus message kept verbatim #" .. i)
        end
    end
end

-- "附魔" and "FM" boundary checks.
check(C.Classify("perform farm 65G", OPTS).ad == false, "FM inside English words is ignored")
check(C.Classify("FM附魔十字军16G 要的M", OPTS).ad == true, "FM adjacent to Chinese is recognized")
check(C.Classify("fm 1g", OPTS).ad == true, "lower-case fm is recognized")

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
