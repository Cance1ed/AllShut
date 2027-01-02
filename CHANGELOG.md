# AllShut 更新日志 / Changelog

## 1.8.2 — 2027-01-02

### 中文

- 修复附魔店顺带收东西时，整条广告都被当成收货消息放过的问题，例如 `真人附魔 十字军17G … 回收各种箱`、`… 另高价收箱子~今日十字军15G`，聊天栏和头顶气泡都会留着。现在会先拿掉「收」的那一句，再看剩下的内容是不是广告；卖水、开门、开锁的也一样。真正收货的消息仍留在原来的聊天栏，包括收附魔材料、图纸和带附魔装备的。
- 修复带 `{rt6}`、`{星形}`、`{金币}` 这类图标的重复喊话，在聊天栏里去掉了、头顶气泡却还留着的问题。精简广告文字时，这些图标现在和 `{圆形}` 一样变成逗号。

### English

- Fixed ads of shops that also buy something being left alone entirely, bubble included. `真人附魔 十字军17G … 回收各种箱` (an enchanter who also buys chests) counted as a buyer's message. The purchase is now set aside and the rest of the message decides; the same goes for mage water, portals and lockpicking. Genuine buyers stay in your normal tabs, including those looking for enchanting materials, recipes or enchanted gear.
- Fixed the bubble of a repeated shout staying up when the text had an icon such as `{rt6}`, `{星形}` or `{金币}`. In shortened ads these icons now turn into commas, as `{圆形}` already did.

## 1.8.1 — 2027-01-01

### 中文

- 修复招人消息被当成广告搬走的问题。例如 `来附魔合剂药剂拉满的ZQS，ND=2` 里的「附魔」是对来人的要求，不是在卖附魔，现在会留在原来的聊天栏；提到大水、开门、开锁的招人消息也一样。
- 修复闲聊里提到附魔就被搬走的问题，例如 `附魔来个链接`、`头附魔`、`找人附魔就行`。现在除了「附魔」或「FM」，同一句里还要有价格、联系方式、营业用语或具体的附魔（如 `65法伤`）才算广告。只写「附魔」两个字的喊话会留在原来的聊天栏。
- `卖水的呢`、`附魔的人在哪` 这类提问不再被搬走。
- `/allshut check 一段文字` 会写明某句话是不是因为在组队或招人而留下。

### English

- Fixed recruiting messages being moved as ads. When a raid leader looks for players with enchants and flasks, 附魔 describes the players and is not a service for sale, so the message now stays in your normal tabs. The same goes for recruiting messages that mention mage water, portals or lockpicking.
- Fixed plain chat being moved just for mentioning enchanting, such as `附魔来个链接` (asking for a link). Besides 附魔 or FM, a message now needs a price, a contact, a shop phrase or the enchants on offer (such as `65法伤`) to count as an ad. A shout that says nothing but 附魔 stays in your normal tabs.
- Questions such as `卖水的呢` and `附魔的人在哪` (asking where the sellers are) are no longer moved.
- `/allshut check <text>` now says when a message stays because it is looking for players.

## 1.8.0 — 2027-01-01

### 中文

- 大幅降低内存占用：重写了聊天处理和气泡拦截，几乎不再产生临时数据。离线模拟 14 分钟繁忙聊天，累计分配从约 68 MB 降到约 1.3 MB；取消每 0.5 秒一次的气泡扫描，没有喊话需要隐藏时气泡部分完全不运行。
- 重新设计设置面板：左侧四页（识别范围、去重与精简、喊话气泡、独立标签），总开关、运行状态和本次统计固定在顶部；每个选项都有一句说明，整行可点；重复判定时间改为滑块；标签名不可用时，直接在输入框下方说明原因。
- 修复普通聊天混进独立标签的问题：在副本、团本和战场里，游戏不让插件读取聊天，过滤会被整个跳过，标签就收下了所有消息。现在标签在这些地方自动暂停接收，离开后恢复；期间广告留在原来的聊天栏，面板顶部会显示「已暂停」。
- 修复把群组（社区）聊天加进聊天栏后，群组消息全部出现在独立标签里的问题。
- 自定义关键词现在只要出现就会移走消息。以前像组队、提问或收购的消息会被漏掉，例如关键词设为「金团」时的 `MC金团 来治疗 4=1`。
- 关闭「包括「说」频道」后，被搬走的「喊」仍会隐藏气泡（以前整个气泡拦截会一起失效）。
- 修正误判：`水3队`、`开门3队` 这类数字后接「队 / 马 / 门 / 项」的话不再被当成价格，`1金水` 现在能识别为卖水。
- 修正消息里带竖线 `|` 时，精简后丢字的问题。
- 修正皮肤插件（如 EllesmereUI）稍晚画出的气泡偶尔没有隐藏的问题。

### English

- Much lower memory use: chat processing and bubble hiding were rewritten and create almost no temporary data. An offline simulation of 14 busy minutes went from about 68 MB to about 1.3 MB of total allocations. The twice-a-second bubble scan is gone; nothing runs for bubbles while there is nothing to hide.
- Redesigned options panel: four pages on the left (Detection, Dedupe & Simplify, Speech Bubbles, Ad Tab) with the main switch, current state and session counters always on top. Every option has a one-line explanation and a fully clickable row, the repeat time is a slider, and an unusable tab name is explained right below its box.
- Fixed ordinary chat showing up in the ad tab. In dungeons, raids and PvP matches the game keeps chat text from addons and skips their chat filters, so the tab received everything. It now pauses there and resumes when you leave; meanwhile ads stay in your normal tabs and the panel says that moving is paused.
- Fixed community chat appearing in the ad tab once it was added to a chat window.
- Custom keywords now move every message they appear in. Group calls, questions and buying posts used to be left behind even with a keyword in them.
- With "include /say" switched off, bubbles of yells that were moved are still hidden (previously all bubble hiding stopped).
- Fixed numbers followed by 队 / 马 / 门 / 项 being read as a price (e.g. 水3队), and 1金水 not being recognized as a water ad.
- Fixed lost characters when a tidied message contained a vertical bar.
- Fixed bubbles drawn late by skin addons such as EllesmereUI occasionally staying visible.

## 1.7.0 — 2027-01-01

### 中文

- 新增「只在主城屏蔽气泡」选项，默认开启：只在暴风城、铁炉堡、奥格瑞玛等主城运行气泡拦截和兜底扫描；野外、副本等非主城区域不安排气泡定时器、不扫描气泡，聊天栏过滤/去重/精简仍正常生效。离开主城恢复已压制气泡帧，回城后自动重新接管；关闭该选项则恢复所有野外地图拦截。
- 设置面板按功能分为四个分类标签页：**常规**（总开关、标签名、自定义关键词）、**识别范围**（附魔/大水/开锁/求BUFF/说）、**去重与精简**、**气泡拦截**（含当前主城状态）；状态、统计和操作按钮固定在底部，面板高度缩至 560。
- 主城判定支持中英文区名，`/allshut status` 显示 `气泡=开(仅主城)` 与当前区域类型。
- 修复离开主城或关闭气泡拦截后，池化气泡帧被回收给普通消息时子帧可能保持隐藏的问题。

### English

- New "Suppress bubbles in main cities only" option (on by default): bubble interception and its fallback scan run only in main cities (Stormwind, Ironforge, Orgrimmar, etc.). Outside cities no bubble timers or scans are scheduled while chat filtering, deduplication and text tidying keep working. Leaving a city restores suppressed bubble frames and entering a city resumes interception; turning the option off restores world-wide bubble suppression.
- The options panel is split into four category tabs: General, Detection, Dedupe & Simplify, and Bubble Interception, with status, stats and action buttons pinned at the bottom (panel height 560).
- Main-city detection accepts zhCN and enUS zone names; `/allshut status` reports `气泡=开(仅主城)` and the current zone type.
- Fixed a pooled bubble's balloon child staying hidden when recycled for an ordinary message after leaving a city or switching bubble interception off.

## 1.6.1 — 2027-01-01

### 中文

- 性能优化：气泡兜底扫描从每 0.1 秒降为每 0.5 秒；缓存气泡帧结构/FontString、分类结果、匹配键和皮肤覆盖层列表；皮肤覆盖层只在首次压制后的短窗口内补扫；去掉逐个 `UIParent` 子帧分配闭包的开销。修复主城人多时 FPS 明显下降的问题。

### English

- Performance: reduced the fallback bubble sweep from 10 Hz to 2 Hz; cached bubble frame/region structure, classification results, match keys and skin overlay lists; limited UIParent overlay rescans to a short window after first suppression; removed per-child closure allocations. Fixes the noticeable FPS drop in crowded cities.

## 1.6.0 — 2027-01-01

### 中文

- 插件整体由 AdTidy 改名为 **AllShut**：文件夹、TOC、Lua 文件、SavedVariables（`AllShutDB`）、全局名和主命令 `/allshut`（旧命令 `/adtidy`、`/fmds` 保留兼容）。
- 设置面板可自定义独立标签名称（默认「附魔大水」），保存后原地改名并同步聊天前缀，也可用 `/allshut rename 新名字`。
- 新增卖水喊话识别（如 `卖水拉，快来买啊，开门1金。`，连刷六遍会合并为一条）并支持中文价格单位「金」。

### English

- Renamed the addon from AdTidy to **AllShut** across the folder, TOC, Lua files, SavedVariables (`AllShutDB`), globals and the `/allshut` command (`/adtidy` and `/fmds` remain as aliases).
- Added a customizable tab name in the options panel (default 附魔大水) and `/allshut rename <name>`, renaming the live tab in place.
- Added water-selling ad detection (e.g. 卖水拉，快来买啊，开门1金。) and Chinese gold price units (金).

## 1.5.x — 2027-01-01

- 重写喊话气泡拦截：同时隐藏外层帧、子帧与透明度，挂 `OnShow` 钩子并恢复被回收帧，支持皮肤气泡覆盖层。
- 新增每 0.5 秒兜底扫描与 `/allshut bubbles` 诊断命令。
- 修正「状态」类求 BUFF 喊话与相关气泡。

## 1.4.0 — 2027-01-01

- 新增开锁与求 BUFF 喊话识别；补齐去重、广告精简、普通聊天温和精简与可点击链接保护。

## 1.0.0

- 初版：附魔/大水喊话搬入独立聊天标签，支持广告去重与重复文字合并。
