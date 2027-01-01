-- Migration tests for AllShut: legacy AdTidyDB settings / custom tabName.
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

W.Install()
-- Simulate the legacy AdTidyDB table being present at init (e.g. an old
-- install still loaded next to AllShut, or a saved file migrated by hand).
_G.AdTidyDB = {
    enabled = true,
    hideBubbles = false,
    enchant = false,
    extraKeywords = "裁缝, 炼金",
    dedupeMinutes = 25,
    tabName = "广告专区",
    announced = true,
    diagSweep = 42,
}
W.LoadAddon(root)

print("-- AdTidyDB -> AllShutDB migration")
check(type(AllShutDB) == "table", "AllShutDB created on migration")
eq(AllShutDB.hideBubbles, false, "hideBubbles migrated from AdTidyDB")
eq(AllShutDB.enchant, false, "enchant migrated from AdTidyDB")
eq(AllShutDB.extraKeywords, "裁缝, 炼金", "extraKeywords migrated from AdTidyDB")
eq(AllShutDB.dedupeMinutes, 25, "dedupeMinutes migrated from AdTidyDB")
eq(AllShutDB.tabName, "广告专区", "tabName migrated from AdTidyDB")
eq(AllShutDB.cityOnlyBubbles, true, "cityOnlyBubbles defaults on when migrating old settings")
eq(AllShutDB.announced, true, "announced migrated from AdTidyDB")
eq(AllShutDB.diagSweep, nil, "old bubble diagnostics are dropped from the saved file")
check(_G.AdTidyDB == nil, "legacy AdTidyDB global cleared so only AllShutDB is saved")

print("-- custom tab name created directly after migration")
local win = W.windows[5]
check(win and win.active, "ad tab created after migration")
eq(win and win.name, "广告专区", "new chat tab uses the migrated custom name")

-- Chat prefix and status output follow the configured tab name.
local fn = SlashCmdList["ALLSHUT"]
assert(fn, "slash handler missing")
W.printed = {}
fn("status")
local printed = table.concat(W.printed, "\n")
check(printed:find("[广告专区]", 1, true) ~= nil, "chat prefix uses the custom tab name")
check(printed:find("标签名称：广告专区", 1, true) ~= nil, "status line shows the custom tab name")

-- The custom tab name can still be changed through the slash command.
fn("rename 过滤")
eq(win.name, "过滤", "renamed via /allshut rename")
eq(AllShutDB.tabName, "过滤", "renamed tabName stored in AllShutDB")

print("-- filters and routing are alive after migration")
local hasYell = false
for _, f in ipairs(W.filters["CHAT_MSG_YELL"] or {}) do
    if f then hasYell = true end
end
check(hasYell, "YELL filter registered after migration")

print(string.format("%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
