# Part 'tsm' of run-tests.ps1 (dot-sourced by it): TSM desktop app prices and the snipe rules of plan.ps1 -Draft.
# ------------------------------------------------------------------ TSM desktop app prices (AppData.lua)
Write-Host 'TSM desktop app prices'
$now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); $dj = Join-Path $tmp 'draft.json'
$tw = Join-Path $tmp 'tsmwow'; $td = Join-Path $tmp 'tsmdata'
$ta = Join-Path $tw 'Interface\AddOns\TradeSkillMaster_AppHelper'; $tdb = Join-Path $td 'catalog\1.2.3\db2'
foreach ($x in $ta, $tdb) { New-Item -ItemType Directory -Force -Path $x | Out-Null }
$af = Join-Path $ta 'AppData.lua'
function TsmLine($tag, $realm, $fields, $rows, $t = $now) { 'select(2, ...).LoadData("{0}","{1}",[[return {{downloadTime={2},fields={{"itemString",{3}}},data={{{4}}}}}]]) --<{0},{1},{2}>' -f $tag, $realm, $t, $fields, $rows }
# base 32: 9OG = 10000, 4O = 152, CG = 400, 1ET8 = 48040, 1000000 = 32^6; 3575 has no lowest buyout (0)
$tl = @(
    (TsmLine 'AUCTIONDB_REGION_SALE' 'Forever-US' '"regionSale","regionSoldPerDay","regionSalePercent"' '{2318,9OG,1ET8,CG},{3575,1,0,4O},{"i:2318::i1",1,1,1}'),
    (TsmLine 'AUCTIONDB_COMMODITY_HISTORICAL' 'Forever-US' '"historical"' ''),
    (TsmLine 'AUCTIONDB_NON_COMMODITY_SCAN_STAT' 'Normal-Alliance' '"marketValue"' '{2318,9OG},{3575,4O},{7777,1000000}' ($now - 3600)),
    (TsmLine 'AUCTIONDB_NON_COMMODITY_DATA' 'Normal-Alliance' '"minBuyout","numAuctions","marketValueRecent"' '{2318,CG,1,4O},{3575,0,1,CG}'),
    'select(2, ...).LoadData("APP_INFO","Global",[[return {version="1.0.17",lastSync=1,message={id=0,msg=""},news={}}]]) --<APP_INFO,Global,1>')
$tl | Set-Content $af -Encoding ASCII
$a = Read-TsmAppData $tw '' ''
Check 'tsm: the only realm is used, time of its market values' "$($a.realm) $($a.time -eq $now - 3600)" 'Normal-Alliance True'
Check 'tsm: base-32 values, also above 32 bits' "$($a.values['2318']['marketValue']) $($a.values['7777']['marketValue'])" '10000 1073741824'
Check 'tsm: 0 means no value' $a.values['3575'].ContainsKey('minBuyout') $false
Check 'tsm: items with bonus ids do not replace the plain item' $a.values['2318']['regionSalePercent'] 400
CheckMatch 'tsm: another faction is never priced from this one' (Read-TsmAppData $tw '' 'H').note 'has Normal-Alliance - set tsmRealm'
Check 'tsm: no file = nothing' ($null -eq (Read-TsmAppData (Join-Path $tmp 'nowhere') '' '')) $true
($tl + (TsmLine 'AUCTIONDB_NON_COMMODITY_SCAN_STAT' 'Normal-Horde' '"marketValue"' '{2318,1}')) | Set-Content $af -Encoding ASCII
CheckMatch 'tsm: several realms need a choice' (Read-TsmAppData $tw '' '').note 'has Normal-Alliance, Normal-Horde - set tsmRealm'
Check 'tsm: the faction setting chooses' (Read-TsmAppData $tw '' 'A').realm 'Normal-Alliance'
Check 'tsm: tsmRealm chooses' (Read-TsmAppData $tw 'Normal-Horde' 'A').realm 'Normal-Horde'
TsmLine 'AUCTIONDB_NON_COMMODITY_SCAN_STAT' 'Normal-Alliance' '"marketValue"' '{2318,x!}' | Set-Content $af -Encoding ASCII
CheckMatch 'tsm: a changed format is a note, not a crash' (Read-TsmAppData $tw '' '').note "not readable \(bad value 'x!'"
$tl | Set-Content $af -Encoding ASCII

'{ "installed": "1.2.3", "build": "1.2.3" }' | Set-Content (Join-Path $td 'catalog\state.json') -Encoding ASCII
@('ID,Display_lang,SellPrice,OverallQualityID,InventoryType', '3575,Iron Bar,50,1,0', '7777,"Big, Sword",900,2,13', '2318,Wrong Name,99,1,0') | Set-Content (Join-Path $tdb 'ItemSparse.csv') -Encoding UTF8
$tc = [pscustomobject]@{ wowPath = $tw; dataDir = $td; tsmRealm = ''; faction = '' }
$tg = Join-Path $tmp 'tsm.lua'
"CraftAdvisorDB = { [`"pricesUpdated`"] = 1, [`"chars`"] = { [`"T-`"] = { [`"money`"] = 100000, [`"bagsScanned`"] = $now, [`"bags`"] = { [2318] = 3 } } },
  [`"items`"] = { [2318] = { [`"name`"] = `"Light Leather`", [`"vendorSell`"] = 15, [`"market`"] = 1, [`"de`"] = 7 }, [5] = { [`"market`"] = 33 } },
  [`"market`"] = { [`"latest`"] = { [`"time`"] = $now, [`"items`"] = { [3575] = { [`"ladder`"] = `"20:14,160:1`" }, [7777] = { [`"ladder`"] = `"1000000000:1`" } } } } }" | Set-Content $tg -Encoding ASCII
$tb = Read-LuaSavedVar $tg 'CraftAdvisorDB'; $m = Merge-WfPrices $tb $tc; $i = $tb['items']
Check 'merge: app prices replace the saved ones, other fields stay' "$($i['2318']['market']) $($i['2318']['ah']) $($i['2318']['de']) $($i['2318']['name']) $($i['2318']['vendorSell'])" '10000 400 7 Light Leather 15'
Check 'merge: an item the app does not know keeps its saved price' $i['5']['market'] 33
Check 'merge: region sales are scaled' "$($i['2318']['saleRate']) $($i['2318']['soldDay']) $($i['2318']['saleAvg'])" '0.4 48.04 10000'
Check 'merge: scan items get a price and the client item data' "$($i['3575']['name']) $($i['3575']['market']) $($i['3575']['ah']) $($i['3575']['vendorSell']) $($m.count)" 'Iron Bar 152 400 50 3'
Check 'merge: gear is recognised, goods are not' "$($i['7777']['class']) $($null -eq $i['3575']['class'])" '4 True'
$ts = Join-Path $tmp 'tsm-settings.json'; $tc | ConvertTo-Json | Set-Content $ts -Encoding ASCII
$out = Run 'query\plan.ps1' @('-Draft', '-File', $tg, '-Out', $dj, '-Settings', $ts)
CheckMatch 'draft: says which TSM prices it used' $out 'Prices: TSM app data Normal-Alliance, .* \(1 h old\); market scan'
CheckMatch 'draft: the whole scan is priced from the app data' $out '2 item\(s\) in the scan, 2 with a TSM market value'
CheckMatch 'draft: a merchant buy found through the client item data' $out 'Iron Bar\s+14\s+2s80c\s+4s20c\s+buy to sell to a merchant'

# snipes: Iron Bar, 20 sold a day, market 50s
Write-Host 'plan.ps1 (what is a snipe)'
function Snipe([string]$ladder, [int]$q, [string]$extra = '') {
    "CraftAdvisorDB = { [`"chars`"] = { [`"T-`"] = { [`"money`"] = 1000000, [`"bagsScanned`"] = $now, [`"bags`"] = { } } },
      [`"items`"] = { [3575] = { [`"name`"] = `"Iron Bar`", [`"market`"] = 5000, [`"vendorSell`"] = 50, [`"quality`"] = 1, [`"class`"] = 7, [`"saleRate`"] = 0.4, [`"soldDay`"] = 20, $extra } },
      [`"market`"] = { [`"latest`"] = { [`"time`"] = $now, [`"items`"] = { [3575] = { [`"q`"] = $q, [`"ladder`"] = `"$ladder`" } } } } }" | Set-Content $tg -Encoding ASCII
    Run 'query\plan.ps1' @('-Draft', '-File', $tg, '-Out', $dj, '-Settings', $ks)
}
$ks = Join-Path $tmp 'own-settings.json'; '{ "wowPath": "", "dataDir": "" }' | Set-Content $ks -Encoding ASCII
CheckMatch 'snipe: few others below market' (Snipe '2000:10,4900:5,6000:9' 24) 'Iron Bar\s+10\s+2g00s\s+2g72s\s+snipe'
CheckMatch 'snipe: a wall still below market would sell first' (Snipe '2000:10,4900:30,6000:9' 49) '0 found; .*; 1 look cheap but more than a day'
CheckMatch 'snipe: units beyond the 8 known prices count when those are all below market' (Snipe '2000:10,4900:5' 400) '0 found; .*; 1 look cheap but'
# 10 at 10s + 10 at 30s = 4g, but the step may pay 30s for each: 6g must be free, with 5g the deal is left out
$null = Snipe '1000:10,3000:10,6000:9' 29
$pd = Join-Path $tmp 'addon'; New-Item -ItemType Directory -Force -Path $pd | Out-Null
CheckMatch 'draft -> plan: several price tiers, accepted as drafted' (Run 'query\plan.ps1' @('-Steps', $dj, '-File', $tg, '-Settings', $ks, '-AddonDir', $pd)) 'PLAN: 1 step\(s\) written .*buys spend at most 6g00s'
CheckMatch 'draft: a deal that only fits at the listed prices is left out' (Run 'query\plan.ps1' @('-Draft', '-Reserve', '95g', '-File', $tg, '-Out', $dj, '-Settings', $ks)) 'taken: 0 deal\(s\), .*1 more did not fit'
$out = Snipe '2000:10,6000:9' 19 '["saleAvg"] = 2500'
CheckMatch 'snipe: buyers pay 25s, so 20s is not cheap whatever the market value says' $out '0 found; .*; 0 look cheap'
CheckMatch 'snipe: profit at the price really paid' (Snipe '1000:10,6000:9' 19 '["saleAvg"] = 2500') 'Iron Bar\s+10\s+1g00s\s+1g34s\s+snipe'

# the same check for buyouts: 5 bars in the bags to post at 50s, 10 listed at 30s by others
Write-Host 'plan.ps1 (buyouts at what buyers really pay)'
function Buyout([string]$extra) {
    $null = Snipe '3000:10,6000:9' 19 $extra
    (Get-Content $tg -Raw).Replace('["bags"] = { }', '["bags"] = { [3575] = 5 }') | Set-Content $tg -Encoding ASCII
    Run 'query\plan.ps1' @('-Draft', '-File', $tg, '-Out', $dj, '-Settings', $ks)
}
CheckMatch 'buyout: pays at market' (Buyout '') 'Iron Bar\s+5\s+2g50s\s+buy out 10 below market for 3g00s'
CheckMatch 'buyout: buyers pay 25s, so it would lose; still posted at market' (Buyout '["saleAvg"] = 2500') 'Iron Bar\s+5\s+2g50s\s+post at market \(10 below market: buyout would not pay, buyers really pay 25s00c\)'
CheckMatch 'buyout: a sale average above market changes nothing' (Buyout '["saleAvg"] = 9000') 'buy out 10 below market for 3g00s .gain about 1g72s'
