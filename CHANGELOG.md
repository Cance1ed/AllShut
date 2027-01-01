# AllShut 更新日志 / Changelog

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
