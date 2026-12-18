# data.ps1 - loads CraftAdvisorDB and picks the price sources (API snapshot / in-game scan / live refresh / TSM/Auctionator); prints the source header.
# Part of analyze.ps1: only functions, every one gets the context $ctx as its first parameter (see the header of analyze.ps1). ASCII only.

function Invoke-Refresh([string]$ScriptsDir, [string]$AhSettings) {   # -Refresh: one data\sync.ps1 run, its last line is printed
    $fa = Join-Path $ScriptsDir 'data\sync.ps1'
    $fo = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $fa -Settings $AhSettings | ForEach-Object { "$_" })
    "Refresh (sync): " + $(if ($fo.Count) { $fo[-1] } else { 'no output' })
}

# Builds the context: the game data file plus the market prices to use. Prints nothing (what went wrong on the way is in $ctx.warnings).
function Get-AnalyzeData([string]$File, [string]$AhSettings) {
    if (-not $File) {
        if (-not (Test-Path $AhSettings)) { throw "No -File and no settings at $AhSettings - run setup.cmd first." }
        $wow = (Get-WfSettings $AhSettings).wowPath
        $caFile = Find-CraftAdvisorFile $wow
        if ($caFile) { $File = $caFile.FullName }
        if (-not $File) { throw "CraftAdvisor.lua not found under $wow\WTF\Account - run the addon in game and /reload first." }
    }
    $db = Read-LuaSavedVar $File 'CraftAdvisorDB'
    if ($db -isnot [Collections.IDictionary]) { throw "No CraftAdvisorDB table in $File - /reload in game so the addon saves its data." }

    $ctx = @{ db = $db; warnings = @(); idx = $null   # idx = items.json (static item index), loaded on first need
        cfg = $null; tsm = $null; ahData = $null; scanDir = $null; histT = 0; apiT = $null; apiInfo = $null
        liveTs = @{}; liveT = 0; liveNone = 0 }
    $ctx.items = if ($db['items']) { $db['items'] } else { @{} }
    $ctx.mk = if ($db['market']) { $db['market']['latest'] } else { $null }
    $ctx.mItems = if ($ctx.mk) { $ctx.mk['items'] } else { @{} }
    $ctx.gameItems = $ctx.mItems   # in-game scan items keep seller data even when API prices replace mItems
    $ctx.own = @{}; if ($db['chars']) { foreach ($k in $db['chars'].Keys) { $ctx.own[($k -split '-')[0]] = $true } }
    $ctx.mSrc = if ($ctx.mk) { 'game' } else { $null }   # where mItems came from: game | API | live
    # Battle.net API snapshot (cloud, data\sync.ps1): used instead of the in-game scan when newer
    if (Test-Path $AhSettings) {
        $ctx.cfg = Get-WfSettings $AhSettings
        $ctx.tsm = Merge-WfPrices $db $ctx.cfg; if ($db['items']) { $ctx.items = $db['items'] }
        $ctx.ahData = $ctx.cfg.dataDir; $ctx.scanDir = Get-GameScanDir $ctx.ahData
        # the addon holds only its last few scans: copy new ones into the archive before anything else
        try { $null = Save-GameScans $db $ctx.cfg } catch { $ctx.warnings += "WARNING: game scan archive failed: $($_.Exception.Message)" }
        $lp = Join-Path $ctx.ahData 'latest.json'
        if (Test-Path $lp) {
            $al = Get-Content $lp -Raw | ConvertFrom-Json
            $gameT = if ($ctx.mk) { [long]$ctx.mk['time'] } else { 0 }
            $ctx.histT = [long]$al.snapshotUnix   # API history (trend, sales) is used whichever source gives the prices
            if ([long]$al.snapshotUnix -gt $gameT) {
                $api = @{}
                foreach ($pr in $al.items.PSObject.Properties) { $v = $pr.Value
                    $api[$pr.Name] = @{ n = $v.n; q = $v.q; s = $null; min = $v.min; p25 = $v.p25; med = $v.med; ladder = $v.ladder } }
                $ctx.mItems = $api; $ctx.mSrc = 'API'
                $ctx.apiT = $al.snapshotUnix; $ctx.apiInfo = "$($al.auctions) auctions, $($al.itemCount) items"
            }
        }
    }
    # "Refresh my items" (addon, live per-item AH searches): an item's live entry replaces the snapshot when newer
    $lv = if ($db['market']) { $db['market']['live'] } else { $null }
    if ($lv -and $lv['items']) {
        $snapT = switch ($ctx.mSrc) { 'API' { [long]$ctx.apiT } 'game' { [long]$ctx.mk['time'] } default { 0 } }
        $merged = @{}; foreach ($k in $ctx.mItems.Keys) { $merged[[string]$k] = $ctx.mItems[$k] }   # copy: gameItems keeps the scan as it was
        foreach ($k in $lv['items'].Keys) { $e = $lv['items'][$k]; $t = [long]$e['t']; $id = [string]$k
            if ($t -le $snapT) { continue }
            if ($e['none']) { [void]$merged.Remove($id); $ctx.liveNone++ }
            else { $merged[$id] = @{ name = $e['name']; n = $e['n']; q = $e['q']; s = $e['s']; min = $e['min']; p25 = $e['p25']; med = $e['med']; ladder = $e['ladder']; partial = $e['partial'] } }
            $ctx.liveTs[$id] = $t; if ($t -gt $ctx.liveT) { $ctx.liveT = $t } }
        if ($ctx.liveTs.Count) { $ctx.mItems = $merged; if (-not $ctx.mSrc) { $ctx.mSrc = 'live' } }
    }
    if (-not $db['chars']) { $db['chars'] = [ordered]@{} }   # market scan only, no character scanned yet
    $ctx
}

function SellerTag($ctx, $n) { if ($ctx.own[$n]) { "$n (you)" } else { $n } }
# history lines from the game scan archive (Save-GameScans): $kind = items | sellers, $key = item id | seller name
function Get-ScanHistory($ctx, [string]$kind, [string]$key) {
    if (-not $ctx.scanDir -or -not (Test-Path $ctx.scanDir)) { return }
    Get-ChildItem $ctx.scanDir -Filter "$kind-*.csv" | Sort-Object Name |
        Select-String -SimpleMatch ",$key," -Encoding UTF8 | ForEach-Object { $f = $_.Line -split ','; if ($f[1] -ceq $key) { , $f } }
}
function Idx($ctx, $id) {
    if ($null -eq $ctx.idx) { $ctx.idx = Read-ItemIndex $ctx.ahData }
    $ctx.idx[[string]$id] }
# required character level to use an item ('' = none / unknown: reagents, or an index built before 'rl' existed)
function ReqLvl($ctx, $id) {
    if (-not $id) { return '' }
    $e = Idx $ctx $id; if ($e -and $null -ne $e.rl -and [int]$e.rl -gt 1) { return [int]$e.rl }
    return '' }
function Name($ctx, $id) { $id = [string]$id
    $it = $ctx.items[$id]; if ($it -and $it['name']) { return $it['name'] }
    $m = $ctx.mItems[$id]; if ($m -and $m['name']) { return $m['name'] }
    $e = Idx $ctx $id; if ($e -and $e.n) { return $e.n }
    return "#$id" }
function Age($unix) { if (-not $unix) { return '' }
    $m = [int](([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$unix) / 60)
    if ($m -lt 60) { "$m min ago" } elseif ($m -lt 2880) { "{0}h{1:00} ago" -f [Math]::Floor($m / 60), ($m % 60) } else { "$([Math]::Floor($m / 1440)) days ago" } }
function MSrc($ctx, $id) { if ($ctx.liveTs.ContainsKey([string]$id)) { 'live' } else { $ctx.mSrc } }   # price source of one item

function Write-SourceHeader($ctx, [string]$ScriptsDir, [string]$AhSettings) {   # which data the numbers below come from, and how old it is
    $db = $ctx.db; $mk = $ctx.mk
    $ctx.warnings
    try { & (Join-Path $ScriptsDir 'setup\check-addon.ps1') -Settings $AhSettings -Quiet } catch { }   # one line, only when the addon needs action
    $tz = [TimeZoneInfo]::Local.GetUtcOffset([DateTime]::Now)
    "All times are local time, UTC{0}{1:hh\:mm}." -f $(if ($tz -lt 0) { '-' } else { '+' }), $tz
    switch ($ctx.mSrc) {
        'API'  { "MARKET PRICES: Battle.net API snapshot $(LocalT $ctx.apiT), $(Age $ctx.apiT) ($($ctx.apiInfo))  [src=API]" }
        'game' { "MARKET PRICES: in-game market scan $(LocalT $mk['time']), $(Age $mk['time']) ($([int]$mk['listings']) listings)  [src=game]" }
        'live' { "MARKET PRICES: no snapshot, only the in-game 'Refresh my items' for the items below  [src=live]" }
        default { "MARKET PRICES: none - only TSM/Auctionator minimums, no depth  [src=Auct]" }
    }
    if ($ctx.mSrc -eq 'API' -and [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$ctx.apiT -gt 7500) {
        "STALE DATA: that snapshot is over 2 h old (a new one appears every hour) - run with -Refresh; if it stays old, the data source is not delivering (scripts\query\status.ps1 says why)" }
    if ($mk -and $ctx.mSrc -eq 'API') { "  (in-game market scan $(LocalT $mk['time']) is older, so not used for prices)" }
    if ($ctx.liveTs.Count) { "LIVE PRICES: in-game 'Refresh my items' $(LocalT $ctx.liveT), $(Age $ctx.liveT): $($ctx.liveTs.Count) item(s) newer than the snapshot use it ($($ctx.liveNone) not on the AH then)  [src=live]" }
    "FALLBACK for items missing from that snapshot: $(if ($ctx.tsm -and $ctx.tsm.values) { Get-TsmLine $ctx.tsm } else { "TSM/Auctionator prices from $(LocalT $db['pricesUpdated']), $(Age $db['pricesUpdated'])" })  [src=Auct, may be stale]"
    if ($ctx.tsm -and $ctx.tsm.note) { "NOTE: $($ctx.tsm.note)" }
    "Vendor-buy prices for reagents: TSM/Auctionator vendor prices  [src=vendor]"
    $invT = (@($db['chars'].Values | ForEach-Object { $_['bagsScanned'] } | Where-Object { $_ }) | Measure-Object -Maximum).Maximum
    "Recipes/inventory: " + $(if ($invT) { "CraftAdvisor scan $(LocalT $invT), $(Age $invT)" } else { 'none yet - in game: Scan professions + Reload' })
    ""
}
