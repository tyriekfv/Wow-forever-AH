# Part 'plan' of run-tests.ps1 (dot-sourced by it): the trade plan, and the gold report.
# ------------------------------------------------------------------ plan.ps1 / gold.ps1 (trade queue)
Write-Host 'plan.ps1 and gold.ps1'
$now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); $day = (Get-Date).ToString('yyyy-MM-dd')
$gl = Join-Path $tmp 'trade.lua'
# a character with 102g67s; bags: 18 Light Leather (market 1g), 20 Silk (market 20s), 5 Linen (vendor pays as much as the AH)
# last scan: Light Leather 10 at 65s below market; Silk 500 at 19s (too many to buy out); Linen ignored
# + 100 Wool (market 60s; 205 at 48s below market: pays, but less per gold than the leather, and both don't fit),
#   a soulbound Hearthstone, Copper Ore in keepItems, a grey Ruined Pelt (the merchant button sells it)
@"
CraftAdvisorDB = {
  ["pricesUpdated"] = $now,
  ["chars"] = { ["Tester-"] = { ["money"] = 1026750, ["bagsScanned"] = $now, ["bags"] = { [2318] = 18, [4306] = 20, [2589] = 5, [2592] = 100, [6948] = 1, [2770] = 4, [4865] = 3 }, ["bound"] = { [6948] = true }, ["canDE"] = true } },
  ["items"] = {
[2318] = { ["name"] = "Light Leather", ["market"] = 10000, ["vendorSell"] = 15, ["saleRate"] = 0.4, ["soldDay"] = 50 },
[4306] = { ["name"] = "Silk Cloth", ["market"] = 2000, ["vendorSell"] = 150, ["saleRate"] = 0.5, ["soldDay"] = 100 },
[2589] = { ["name"] = "Linen Cloth", ["market"] = 12, ["vendorSell"] = 13, ["quality"] = 1, ["class"] = 7 },
[2592] = { ["name"] = "Wool Cloth", ["market"] = 6000, ["vendorSell"] = 10, ["quality"] = 1, ["class"] = 7, ["saleRate"] = 0.3, ["soldDay"] = 500 },
[6948] = { ["name"] = "Hearthstone", ["quality"] = 1 },
[2770] = { ["name"] = "Copper Ore", ["market"] = 500, ["vendorSell"] = 5 },
[4865] = { ["name"] = "Ruined Pelt", ["vendorSell"] = 5, ["quality"] = 0, ["class"] = 15 },
[3575] = { ["name"] = "Iron Bar", ["market"] = 5000, ["vendorSell"] = 50, ["quality"] = 1, ["class"] = 7, ["saleRate"] = 0.4, ["soldDay"] = 20 },
[9999] = { ["name"] = "Green Sword", ["market"] = 12000, ["de"] = 15000, ["vendorSell"] = 500, ["quality"] = 2, ["class"] = 2 },
[2996] = { ["name"] = "Bolt of Linen Cloth", ["vendorSell"] = 40, ["quality"] = 1, ["class"] = 7 },
[2447] = { ["name"] = "Peacebloom", ["market"] = 100, ["vendorSell"] = 1, ["quality"] = 1, ["class"] = 7 },
  },
  ["market"] = { ["latest"] = { ["time"] = $now, ["items"] = {
[2318] = { ["ladder"] = "6500:10,12000:30" },
[4306] = { ["ladder"] = "1900:500,2100:40" },
[2592] = { ["ladder"] = "4800:205,6500:50" },
[3575] = { ["ladder"] = "2000:10,5200:30" },
[9999] = { ["ladder"] = "9000:1,20000:2" },
[2996] = { ["ladder"] = "10:20,60:5" },
[2447] = { ["ladder"] = "90:20" },
  } } },
  ["gold"] = {
["log"] = {
  { ["t"] = $($now - 300), ["char"] = "Tester-", ["d"] = -98100, ["bal"] = 901900, ["ctx"] = "ah", ["tag"] = "plan", ["id"] = 2318 },
  { ["t"] = $($now - 200), ["char"] = "Tester-", ["d"] = -150, ["bal"] = 901750, ["ctx"] = "ah", ["tag"] = "deposit", ["id"] = 2318 },
  { ["t"] = $($now - 100), ["char"] = "Tester-", ["d"] = 125000, ["bal"] = 1026750, ["ctx"] = "mail" },
},
["days"] = { ["Tester-|$day"] = { ["inc"] = 125000, ["out"] = 98250 } },
  },
  ["queue"] = {
["steps"] = { { ["a"] = "post", ["id"] = 2318, ["qty"] = 18, ["src"] = "resell" } },
["resell"] = { [2318] = 18 },
["cost"] = { [2318] = { ["qty"] = 18, ["paid"] = 98100 } },
  },
}
"@ | Set-Content $gl -Encoding ASCII

$addonDir = Join-Path $tmp 'addon'; New-Item -ItemType Directory -Force -Path $addonDir | Out-Null
# own settings in every call: without them plan.ps1 would read the settings and TSM prices of this PC
$ks = Join-Path $tmp 'keep-settings.json'
'{ "wowPath": "", "dataDir": "", "keepItems": [ 2770 ] }' | Set-Content $ks -Encoding ASCII
$pj = Join-Path $tmp 'plan.json'
'[ { "a": "buy", "id": 2318, "qty": 20, "max": "60s", "use": "resell", "value": "1g", "why": "Leather is \"cheap\"" },
   { "a": "post", "id": 4306, "qty": 20, "price": 2100, "floor": "15s", "clear": false }, { "a": "cancel", "id": 4306 } ]' | Set-Content $pj -Encoding ASCII
$out = Run 'query\plan.ps1' @('-Steps', $pj, '-Note', 'test', '-File', $gl, '-Settings', $ks, '-AddonDir', $addonDir)
CheckMatch 'plan: summary with spend, deposits and gold' $out 'PLAN: 3 step\(s\) written .*buy 1, post 1, cancel 1, vendor 0\); buys spend at most 12g00s \+ deposits about 19s80c, of 102g67s gold \(Tester-\)'
if (-not (Test-Path (Join-Path $addonDir 'Plan.lua'))) { Write-Host ($out -join "`n") }
$plan = Get-Content (Join-Path $addonDir 'Plan.lua') -Raw
CheckMatch 'plan: budget = gold' $plan 'budget = 1026750,'
CheckMatch 'plan: buy step with money in copper' $plan '\{ a = "buy", id = 2318, qty = 20, max = 6000, use = "resell", value = 10000, why = "Leather is \\"cheap\\"" \}'
CheckMatch 'plan: post step, buyouts switched off' $plan '\{ a = "post", id = 4306, qty = 20, price = 2100, floor = 1500, clear = false \}'
'[ { "a": "buy", "id": 2318, "qty": 5 } ]' | Set-Content $pj -Encoding ASCII
$out = Run 'query\plan.ps1' @('-Steps', $pj, '-File', $gl, '-Settings', $ks, '-AddonDir', $addonDir)
CheckMatch 'plan: a buy without max is refused' $out "ERROR: step 1: max '' is not a price"
'[ { "a": "buy", "id": 2318, "qty": 200, "max": "60s", "use": "keep" } ]' | Set-Content $pj -Encoding ASCII
$out = Run 'query\plan.ps1' @('-Steps', $pj, '-File', $gl, '-Settings', $ks, '-AddonDir', $addonDir)
CheckMatch 'plan: more than the gold is refused' $out 'ERROR: the plan needs up to 120g00s .*but Tester- has 102g67s\. Make it smaller'
'[ { "a": "buy", "id": 2318, "qty": 100, "max": "60s", "use": "keep" } ]' | Set-Content $pj -Encoding ASCII
$out = Run 'query\plan.ps1' @('-Steps', $pj, '-File', $gl, '-Settings', $ks, '-AddonDir', $addonDir, '-Reserve', '50g')
CheckMatch 'plan: the reserve counts' $out 'ERROR: the plan needs up to 60g00s .* minus reserve 50g00s'
CheckMatch 'plan: refused plans did not overwrite the file' (Get-Content (Join-Path $addonDir 'Plan.lua') -Raw) 'id = 2318, qty = 20'
$out = Run 'query\plan.ps1' @('-Clear', '-AddonDir', $addonDir)
CheckMatch 'plan: -Clear' (Get-Content (Join-Path $addonDir 'Plan.lua') -Raw) 'CraftAdvisorPlan = nil'

$dj = Join-Path $tmp 'draft.json'
$out = Run 'query\plan.ps1' @('-Draft', '-File', $gl, '-Out', $dj, '-Settings', $ks)
CheckMatch 'draft: budget from gold' $out 'DRAFT for Tester-: gold 102g67s, reserve 0c, budget 102g67s'
CheckMatch 'draft: leather below market is bought out' $out 'Light Leather\s+18\s+18g00s\s+buy out 10 below market for 6g50s .*then post all at market'
CheckMatch 'draft: best gain per gold first: wool buyout no longer fits' $out 'Wool Cloth\s+100\s+60g00s\s+post at market \(205 below market: buyout 98g40s does not fit the budget\)'
CheckMatch 'draft: 500 silk below market is more than a day of sales: post at market' $out 'Silk Cloth\s+20\s+4g00s\s+post at market \(500 below market: not bought out, more than a day of sales \(50% sell, 100/day\)\)'
CheckMatch 'draft: slow sellers are never sniped' $out '1 found; 1 item\(s\) never sniped because they sell slowly or TSM has no sales data'
CheckMatch 'draft: bag rows show the sales' $out 'Light Leather.*\[40% sell, 50/day\]'
CheckMatch 'draft: merchant pays more: sell to merchant' $out 'Linen Cloth\s+5\s+65c\s+sell to merchant'
CheckMatch 'draft: soulbound skipped' $out 'Hearthstone\s+1\s+-\s+soulbound: skipped'
CheckMatch 'draft: keepItems kept' $out 'Copper Ore\s+4\s+-\s+keep \(keepItems\)'
CheckMatch 'draft: junk left to the merchant button' $out 'Ruined Pelt\s+3\s+15c\s+junk'
$dr = Get-Content $dj -Raw | ConvertFrom-Json; $dr = @($dr)   # two steps: PowerShell 5.1 nests the array inside @()
CheckMatch 'draft: checked the whole scan' $out '7 item\(s\) in the scan, 6 with a TSM market value'
CheckMatch 'draft: snipes checked' $out 'snipes \(at or below 70% of market, resold at market\): 1 found'
CheckMatch 'draft: nothing hidden under a wall of listings here' $out '; 0 look cheap but more than a day of sales is listed below market'
CheckMatch 'draft: disenchant checked' $out 'disenchant buys \(green-epic gear below its TSM disenchant value\): 1 found of 1 gear'
CheckMatch 'draft: merchant buys checked' $out 'merchant buys \(listed below what a merchant pays\): 1 found'
CheckMatch 'draft: deals taken' $out 'taken: 3 deal\(s\), spend 2g92s, profit about 3g30s'
CheckMatch 'draft: deal row' $out 'Iron Bar\s+10\s+2g00s\s+2g72s\s+snipe'
Check 'draft: steps (posts with buyouts, deals, then merchant)' (($dr | ForEach-Object { "$($_.a):$($_.id)" }) -join ',') 'post:2592,buy:2318,post:2318,post:4306,buy:2996,buy:3575,buy:9999,vendor:2589'
# gear with random endings: a scan of addon 1.11.0, with one cheap "of the Bear" found by the addon
CheckMatch 'draft: an older scan says nothing about endings' $out 'good endings: not checked, this scan was made by an addon older than 1\.11\.0'
# 150 Silk below half of market, more than the 100 sold a day: it waits in the bags
$gl3 = Join-Path $tmp 'trade-wall.lua'; $dj3 = Join-Path $tmp 'draft-wall.json'
[IO.File]::WriteAllText($gl3, [IO.File]::ReadAllText($gl).Replace('"1900:500,2100:40"', '"900:150,2100:40"'))
$out3 = Run 'query\plan.ps1' @('-Draft', '-File', $gl3, '-Out', $dj3, '-Settings', $ks)
CheckMatch 'draft: a wall far below market: kept for now' $out3 'Silk Cloth\s+20\s+4g00s\s+kept for now: 150 listed at less than half of market, more than a day of sales'
Check 'draft: no step for it, the others stay' (@(Get-Content $dj3 -Raw | ConvertFrom-Json | ForEach-Object { $_ } | Where-Object { $_.a -eq 'post' } | ForEach-Object { $_.id }) -join ',') '2592,2318'
# a writ: one auction each, 5s25c each for two presses pays, 3s50c doesn't; a stack must earn 2s a press in all
function Clicks([string]$ladder, [int]$n, [int]$q) {
    $t = [IO.File]::ReadAllText($gl).Replace('[2447] = { ["ladder"] = "90:20" },', "[2447] = { [`"ladder`"] = `"90:20`" }, [7010] = { [`"ladder`"] = `"$ladder`", [`"n`"] = $n, [`"q`"] = $q },")
    $t = $t.Replace('[2447] = { ["name"]', '[7010] = { ["name"] = "Cheap Writ", ["market"] = 1000, ["saleRate"] = 0.5, ["soldDay"] = 20 }, [2447] = { ["name"]')
    $f = Join-Path $tmp 'trade-clicks.lua'; [IO.File]::WriteAllText($f, $t)
    Run 'query\plan.ps1' @('-Draft', '-File', $f, '-Out', $dj3, '-Settings', $ks)
}
CheckMatch 'draft: one by one, only those worth two presses' (Clicks '425:3,600:4' 7 7) 'Cheap Writ\s+3\s+12s75c\s+15s75c\s+snipe'
CheckMatch 'draft: the same as a stack takes them all' (Clicks '425:3,600:4' 2 7) 'Cheap Writ\s+7\s+36s75c\s+29s75c\s+snipe'
CheckMatch 'draft: not worth the clicking is counted' (Clicks '600:4' 4 4) 'not worth the clicking \(under 2s00c per press\): 1'
# iron: 20 sold a day, 10 cheap ones listed. 12 of our own auctions and 3 bought ones in the mail leave room for 5
function Held([string]$t, [int]$listed) {
    $x = [IO.File]::ReadAllText($gl).Replace('["canDE"] = true }', "[`"canDE`"] = true, [`"auctions`"] = { [`"t`"] = $t, [`"items`"] = { [3575] = $listed } } }")
    $x = $x.Replace('["resell"] = { [2318] = 18 }', '["resell"] = { [2318] = 18, [3575] = 3 }')
    $f = Join-Path $tmp 'trade-held.lua'; [IO.File]::WriteAllText($f, $x)
    Run 'query\plan.ps1' @('-Draft', '-File', $f, '-Out', $dj3, '-Settings', $ks)
}
CheckMatch 'draft: what is listed and in the mail leaves room for 5' (Held $now 12) 'Iron Bar\s+5\s+1g00s'
CheckMatch 'draft: a day of sales held: none' (Held $now 17) 'a day of sales or more already held \(bags, mail, listed\): 1'
CheckMatch 'draft: auctions seen over a day ago have expired' (Held ($now - 90000) 17) 'Iron Bar\s+10\s+2g00s'
$gl2 = Join-Path $tmp 'trade-endings.lua'; $dj2 = Join-Path $tmp 'draft-endings.json'
$txt = [IO.File]::ReadAllText($gl)
$txt = $txt.Replace('["latest"] = {', '["latest"] = { ["ends"] = { ["gear"] = 40, ["read"] = 39 }, ["endingDeals"] = { { ["id"] = 7001, ["var"] = "12001", ["qty"] = 1, ["max"] = 350, ["value"] = 9000, ["profit"] = 8110, ["cost"] = 350, ["a"] = "buy" } },')
$txt = $txt.Replace('[2447] = { ["ladder"] = "90:20" },', '[2447] = { ["ladder"] = "90:20" }, [7001] = { ["ladder"] = "350:1,9000:3", ["v"] = { ["12001"] = "350:1,9000:3" } },')
$txt = $txt.Replace('[2447] = { ["name"]', '[7001] = { ["name"] = "Ring Gloves", ["market"] = 2500, ["vendorSell"] = 300, ["quality"] = 2, ["class"] = 4, ["saleRate"] = 0.5, ["soldDay"] = 6 }, [2447] = { ["name"]')
$txt = $txt.Replace('  ["pricesUpdated"]', '  ["endings"] = { ["names"] = { ["12001"] = "of the Bear" } }, ["pricesUpdated"]')
[IO.File]::WriteAllText($gl2, $txt)
$out2 = Run 'query\plan.ps1' @('-Draft', '-File', $gl2, '-Out', $dj2, '-Settings', $ks)
CheckMatch 'draft: endings read and the good one found' $out2 "good endings .*: 1 found; endings read for 39 of 40 gear listings"
CheckMatch 'draft: the good ending is a deal, by its full name' $out2 'Ring Gloves of the Bear\s+1\s+3s50c\s+81s10c\s+good ending'
CheckMatch 'draft: not sniped at the blended value as well' $out2 'resold at market\): 1 found'
$e2 = Get-Content $dj2 -Raw | ConvertFrom-Json; $e2 = @(@($e2) | Where-Object { $_.id -eq 7001 })
Check 'draft: the step names the ending' "$($e2.Count) $($e2[0].var) $($e2[0].max) $($e2[0].use)" '1 12001 350 resell'
$out2 = Run 'query\plan.ps1' @('-Steps', $dj2, '-File', $gl2, '-Settings', $ks, '-AddonDir', $addonDir)
CheckMatch 'plan: the ending reaches the addon' (Get-Content (Join-Path $addonDir 'Plan.lua') -Raw) 'id = 7001, qty = 1, var = "12001", max = 350'
'[ { "a": "post", "id": 7001, "qty": 1, "var": "x\" }" } ]' | Set-Content $pj -Encoding ASCII
$out2 = Run 'query\plan.ps1' @('-Steps', $pj, '-File', $gl2, '-Settings', $ks, '-AddonDir', $addonDir)
CheckMatch 'plan: a bad ending key is refused' $out2 'is not an ending key'
Check 'draft: buyout max is the dearest tier below market' "$($dr[1].qty) $($dr[1].max) $($dr[1].value)" '10 6500 10000'
Check 'draft: posts at market, never undercut' "$($dr[0].price) $($dr[2].price) $($dr[3].price)" '6000 10000 2000'
$out = Run 'query\plan.ps1' @('-Steps', $dj, '-File', $gl, '-Settings', $ks, '-AddonDir', $addonDir)
CheckMatch 'draft: the draft is a valid plan' $out 'PLAN: 8 step\(s\) written .*buy 4, post 3, cancel 0, vendor 1\)'
CheckMatch 'plan: vendor step written' (Get-Content (Join-Path $addonDir 'Plan.lua') -Raw) '\{ a = "vendor", id = 2589, qty = 5, why = "merchant pays 65c" \}'

$out = Run 'query\gold.ps1' @('-File', $gl, '-Days', '7')
CheckMatch 'gold: balance now' $out 'GOLD now: 102g67s \(Tester-'
CheckMatch 'gold: day totals' $out "$day\s+Tester-\s+12g50s\s+9g82s\s+2g67s"
CheckMatch 'gold: plan buys by kind' $out 'plan buys\s+-\s+9g81s\s+1'
CheckMatch 'gold: sales by mail' $out 'mail \(AH sales, other mail\)\s+12g50s'
CheckMatch 'gold: bought and not sold yet, with average price' $out 'resell\s+Light Leather\s+18\s+54s50c\s+9g81s'
CheckMatch 'gold: one waiting step counted as one' $out 'QUEUE: 1 step\(s\) waiting: 1 post \(resell\)'

