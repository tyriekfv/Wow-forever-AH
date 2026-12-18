# common.ps1 - helpers shared by every script of the wow-forever skill.
# Dot-source it:  . (Join-Path $PSScriptRoot '..\lib\common.ps1')
# Keep this file ASCII-only (see docs\dev.md).

$WfLibDir = $PSScriptRoot

# Share of the buyout the seller keeps after the auction house cut (5%).
$AhKeep = 0.95

# settings.json with every missing key filled in from settings.template.json, so a settings file
# created by an older version keeps working (keys the template no longer has are ignored). wowPath / dataDir come back expanded.
function Get-WfSettings([string]$Path) {
    if (-not (Test-Path $Path)) { throw "No settings at $Path - run setup first (scripts\setup\setup.ps1)." }
    $cfg = Get-Content $Path -Raw | ConvertFrom-Json
    $tplPath = Join-Path $WfLibDir '..\setup\settings.template.json'
    if (Test-Path $tplPath) {
        $tpl = Get-Content $tplPath -Raw | ConvertFrom-Json
        foreach ($p in $tpl.PSObject.Properties) {
            if ($p.Name -like '_*') { continue }
            $cur = $cfg.PSObject.Properties[$p.Name]
            if (-not $cur -or $null -eq $cur.Value) { $cfg | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force; continue }
            if ($p.Value -is [System.Management.Automation.PSCustomObject] -and $cur.Value -is [System.Management.Automation.PSCustomObject]) {
                foreach ($q in $p.Value.PSObject.Properties) {
                    if ($q.Name -like '_*') { continue }
                    if (-not $cur.Value.PSObject.Properties[$q.Name]) { $cur.Value | Add-Member -NotePropertyName $q.Name -NotePropertyValue $q.Value }
                }
            }
        }
    }
    foreach ($k in 'wowPath', 'dataDir') { $cfg.$k = [Environment]::ExpandEnvironmentVariables([string]$cfg.$k) }
    $cfg
}

# Snapshot time (unix) of dataDir\latest.json, 0 when there is none. Reads only the header (the file is ~1 MB).
function Get-WfSnapshotUnix([string]$DataDir) {
    $p = Join-Path $DataDir 'latest.json'
    if (-not (Test-Path $p)) { return 0 }
    $sr = New-Object IO.StreamReader($p)
    try { $buf = New-Object char[] 400; $n = $sr.Read($buf, 0, 400); $head = New-Object string($buf, 0, $n) } finally { $sr.Dispose() }
    $m = [regex]::Match($head, '"snapshotUnix":\s*(\d+)')
    if ($m.Success) { [long]$m.Groups[1].Value } else { 0 }
}

# One sync at a time (two "analyze -Refresh" can start sync.ps1 together and would write the same files).
# Named mutex, per Windows session; re-entrant for the same thread. Released when the process ends even
# without Exit-WfLock (the next one gets AbandonedMutexException, which counts as acquired).
function Enter-WfLock([string]$Name = 'wow-forever-sync', [int]$TimeoutSec = 600) {
    $m = New-Object System.Threading.Mutex($false, "Local\$Name")
    try { $got = $m.WaitOne([TimeSpan]::FromSeconds($TimeoutSec)) } catch [System.Threading.AbandonedMutexException] { $got = $true }
    if (-not $got) { $m.Dispose(); throw "another sync has held the lock for over $TimeoutSec s - try again later" }
    $m
}
function Exit-WfLock($Lock) { if ($Lock) { try { $Lock.ReleaseMutex() } catch { }; $Lock.Dispose() } }

# Newest CraftAdvisor SavedVariables file of any account (FileInfo), or $null.
function Find-CraftAdvisorFile([string]$WowPath) {
    if (-not $WowPath) { return $null }
    Get-ChildItem (Join-Path $WowPath 'WTF\Account\*\SavedVariables\CraftAdvisor.lua') -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

. (Join-Path $PSScriptRoot 'lua.ps1')   # Read-LuaSavedVar (Lua SavedVariables parser, compiled C#)

# ---------- prices of the TSM desktop app, read from disk ----------
# The app refreshes <AddOns>\TradeSkillMaster_AppHelper\AppData.lua about every hour, also while the game is closed. It is the
# data TSM itself answers from in game, for every item, so it replaces the TSM values the addon saved (docs\reference.md).
# Returns @{ realm; time; regionTime; values (id -> field -> value) }, or @{ note } saying why it can't be used; $null = no file.
function Read-TsmAppData([string]$WowPath, [string]$Realm, [string]$Faction) {
    $p = if ($WowPath) { Join-Path $WowPath 'Interface\AddOns\TradeSkillMaster_AppHelper\AppData.lua' } else { $null }
    if (-not $p -or -not (Test-Path $p)) { return $null }
    try { $all = @([WfTsm]::Read($p)) } catch { return @{ note = "TSM app data not readable ($($_.Exception.GetBaseException().Message)) - using the TSM prices saved in game" } }
    $local = @($all | Where-Object { $_.Tag -like 'AUCTIONDB_NON_COMMODITY_*' })
    $names = @($local | ForEach-Object { $_.Realm } | Select-Object -Unique)
    $side = switch -Regex ($Faction) { '^[Hh]' { 'Horde' } '^[Aa]' { 'Alliance' } default { '' } }
    $pick = @(if ($Realm) { $names | Where-Object { $_ -eq $Realm } } elseif ($side) { $names | Where-Object { $_ -like "*-$side" } } else { $names })
    if ($pick.Count -ne 1) {
        return @{ note = "TSM app data has $(if ($names) { $names -join ', ' } else { 'no realm prices' })$(if ($Realm) { ", not $Realm" }) - set tsmRealm in settings.json to your realm; using the TSM prices saved in game" } }
    $mine = @($local | Where-Object { $_.Realm -eq $pick[0] })
    $market = @($mine | Where-Object { $_.Fields -contains 'marketValue' })
    if (-not $market) { return @{ note = "TSM app data for $($pick[0]) has no market values - using the TSM prices saved in game" } }
    $shared = @($all | Where-Object { $_.Tag -notlike 'AUCTIONDB_NON_COMMODITY_*' })
    $sale = @($shared | Where-Object { $_.Fields -contains 'regionSalePercent' })
    @{ realm = $pick[0]; time = $market[0].Time; regionTime = $(if ($sale) { $sale[0].Time } else { 0 })
       values = [WfTsm]::Values([WfTsmTable[]]@($shared + $mine)) }
}
# Puts the TSM app prices on top of $Db['items'] for every item the addon saved or the last scan saw, and fills what the game had
# not loaded yet (name, vendor price, quality, gear or not) from the client's item table. Nothing is written to disk.
# Returns Read-TsmAppData's result plus .count (items priced), or $null without the app file.
function Merge-WfPrices($Db, $Cfg) {
    if (-not $Cfg) { return $null }
    if (-not $Db['items']) { $Db['items'] = New-Object Collections.Specialized.OrderedDictionary ([StringComparer]::OrdinalIgnoreCase) }
    $items = $Db['items']
    $ids = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($k in $items.Keys) { [void]$ids.Add([string]$k) }
    $scan = if ($Db['market']) { $Db['market']['latest'] } else { $null }
    if ($scan -and $scan['items']) { foreach ($k in $scan['items'].Keys) { [void]$ids.Add([string]$k) } }
    $tsm = Read-TsmAppData $Cfg.wowPath $Cfg.tsmRealm $Cfg.faction
    $vals = if ($tsm) { $tsm.values } else { $null }
    $static = @{}
    $st = if ($Cfg.dataDir) { Get-CatalogState $Cfg.dataDir } else { $null }
    $sp = if ($st -and $st.build) { Join-Path (Get-CatalogDir $Cfg.dataDir) "$($st.build)\db2\ItemSparse.csv" } else { $null }
    if ($sp -and (Test-Path $sp)) {
        # a layout without these columns only means that nothing is filled in
        try { foreach ($r in [WfCsv]::Table($sp, [string[]]@('ID', 'Display_lang', 'SellPrice', 'OverallQualityID', 'InventoryType'))) { if ($ids.Contains($r[0])) { $static[$r[0]] = $r } } } catch { $static = @{} }
    }
    $n = 0
    foreach ($id in $ids) {
        $v = if ($vals -and $vals.ContainsKey($id)) { $vals[$id] } else { $null }
        $s = $static[$id]
        if (-not $v -and -not $s) { continue }
        $e = $items[$id]
        if (-not $e) { $e = New-Object Collections.Specialized.OrderedDictionary ([StringComparer]::OrdinalIgnoreCase); $items[$id] = $e }
        if ($s) {
            if (-not $e['name'] -and $s[1]) { $e['name'] = $s[1] }
            if ($null -eq $e['vendorSell']) { $e['vendorSell'] = [double]$s[2] }
            if ($null -eq $e['quality']) { $e['quality'] = [double]$s[3] }
            # InventoryType: 0 = not worn, 18 bag, 19 tabard, 24 ammo, 27 quiver; the rest is armor or a weapon (class 4 stands for both)
            if ($null -eq $e['class'] -and [int]$s[4] -notin 0, 18, 19, 24, 27) { $e['class'] = 4.0 }
        }
        if ($v -and $v.ContainsKey('marketValue')) {
            $n++
            $e['market'] = $v['marketValue']
            # same order as the addon: lowest buyout, else recent, else market value
            $e['ah'] = if ($v.ContainsKey('minBuyout')) { $v['minBuyout'] } elseif ($v.ContainsKey('marketValueRecent')) { $v['marketValueRecent'] } else { $v['marketValue'] }
            if ($v.ContainsKey('historical')) { $e['hist'] = $v['historical'] }
        }
        # region sales are stored x1000
        if ($v -and $v.ContainsKey('regionSalePercent')) {
            $e['saleRate'] = $v['regionSalePercent'] / 1000
            if ($v.ContainsKey('regionSale')) { $e['saleAvg'] = $v['regionSale'] }   # average price really paid
            $e['soldDay'] = if ($v.ContainsKey('regionSoldPerDay')) { $v['regionSoldPerDay'] / 1000 } else { 0.0 }
        }
    }
    if ($tsm) { $tsm.count = $n }
    $tsm
}
# one line for the report headers: which TSM prices are used and how old they are
function Get-TsmLine($Tsm, $SavedAt) {
    if ($Tsm -and $Tsm.values) {
        $h = ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Tsm.time) / 3600
        "TSM app data $($Tsm.realm), $(LocalT $Tsm.time) ($('{0:0.#}' -f $h) h old$(if ($h -gt 24) { ' - STALE: start the TSM desktop app' }))"
    } else { "TSM saved in game $(if ($SavedAt) { LocalT $SavedAt } else { 'never' })$(if ($Tsm -and $Tsm.note) { " (NOTE: $($Tsm.note))" })" }
}

# ---------- archive of in-game market scans ----------
# The addon keeps only its last few scans (market.latest + market.older). Every scan found there is
# written once into <dataDir>\game-scans\:
#   scans\<yyyy-MM-ddTHH-mm-ss>.tsv.gz          the full scan: item, name, n, q, s, min, p25, med, ladder, sellers
#   scans\<yyyy-MM-ddTHH-mm-ss>-sellers.tsv.gz  per-seller totals (only when seller names were saved)
#   items-<yyyy-MM>.csv     time,item,min,p25,med,qty,listings,sellers   one line per item per scan (price history)
#   sellers-<yyyy-MM>.csv   time,seller,listings,qty,value,items         one line per seller per scan
# Full scan files are kept gameScanDays, the monthly CSVs historyDailyDays. Returns status lines.
function Write-GzipText([string]$Path, [string]$Text) {
    $fs = [IO.File]::Create($Path)
    try { $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Compress)
        $b = [Text.Encoding]::UTF8.GetBytes($Text); $gz.Write($b, 0, $b.Length); $gz.Dispose() } finally { $fs.Dispose() }
}
function Get-GameScanDir([string]$DataDir) { Join-Path $DataDir 'game-scans' }
function Save-GameScans($Db, $Cfg) {
    $m = $Db['market']; if (-not $m) { return }
    $scans = @(); if ($m['older']) { $scans += @($m['older'].Values) }; if ($m['latest']) { $scans += , $m['latest'] }
    $dir = Get-GameScanDir $Cfg.dataDir; $sdir = Join-Path $dir 'scans'
    New-Item -ItemType Directory -Force -Path $sdir | Out-Null
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $cut = [DateTimeOffset]::UtcNow.AddDays(-[double]$Cfg.gameScanDays).ToUnixTimeSeconds()
    $donePath = Join-Path $dir 'archived.txt'   # unix times of scans already archived, one per line
    $done = @{}; if (Test-Path $donePath) { foreach ($l in [IO.File]::ReadAllLines($donePath)) { if ($l) { $done[$l.Trim()] = $true } } }
    foreach ($sc in $scans) {
        $t = [long]$sc['time']; if (-not $t -or -not $sc['items'] -or $done["$t"]) { continue }
        $stamp = [DateTimeOffset]::FromUnixTimeSeconds($t).LocalDateTime.ToString('yyyy-MM-ddTHH-mm-ss')
        $file = Join-Path $sdir "$stamp.tsv.gz"
        $its = $sc['items']; $sel = $sc['sellers']
        $full = New-Object Text.StringBuilder; $hist = New-Object Text.StringBuilder
        [void]$full.AppendLine("item`tname`tn`tq`ts`tmin`tp25`tmed`tladder`tsellers")
        foreach ($id in $its.Keys) { $v = $its[$id]
            $c = foreach ($k in 'n', 'q', 's', 'min', 'p25', 'med') { if ($null -eq $v[$k]) { '' } else { ([double]$v[$k]).ToString($inv) } }
            [void]$full.AppendLine(("{0}`t{1}`t{2}`t{3}`t{4}" -f $id, ([string]$v['name'] -replace '[\t\r\n]', ' '), ($c -join "`t"), $v['ladder'], $v['sellers']))
            [void]$hist.AppendLine(("{0},{1},{2},{3},{4},{5},{6},{7}" -f $t, $id, $c[3], $c[4], $c[5], $c[1], $c[0], $c[2])) }
        $month = [DateTimeOffset]::FromUnixTimeSeconds($t).LocalDateTime.ToString('yyyy-MM')
        if ($t -ge $cut) { Write-GzipText $file $full.ToString() }   # older than gameScanDays: history lines only
        $hf = Join-Path $dir "items-$month.csv"
        if (-not (Test-Path $hf)) { Set-Content $hf 'time,item,min,p25,med,qty,listings,sellers' -Encoding ASCII }
        [IO.File]::AppendAllText($hf, $hist.ToString())
        if ($sel -and $sel.Count) {
            $sf = New-Object Text.StringBuilder; $sh = New-Object Text.StringBuilder
            [void]$sf.AppendLine("seller`tlistings`tqty`tvalue`titems")
            foreach ($n in $sel.Keys) { $g = $sel[$n]
                $c = foreach ($k in 'listings', 'qty', 'value', 'items') { ([Math]::Round([double]$g[$k])).ToString($inv) }
                [void]$sf.AppendLine("$n`t$($c -join "`t")"); [void]$sh.AppendLine("$t,$n,$($c -join ',')") }
            if ($t -ge $cut) { Write-GzipText (Join-Path $sdir "$stamp-sellers.tsv.gz") $sf.ToString() }
            $shf = Join-Path $dir "sellers-$month.csv"
            if (-not (Test-Path $shf)) { Set-Content $shf 'time,seller,listings,qty,value,items' -Encoding UTF8 }
            [IO.File]::AppendAllText($shf, $sh.ToString(), (New-Object Text.UTF8Encoding($false)))
        }
        [IO.File]::AppendAllText($donePath, "$t`r`n")
        "game scan archived: $stamp ($($its.Count) items$(if ($sel) { ", $($sel.Count) sellers" }))"
    }
    # retention: full scans gameScanDays, monthly CSVs historyDailyDays
    $old = (Get-Date).AddDays(-[double]$Cfg.gameScanDays)
    Get-ChildItem $sdir -Filter '*.gz' | Where-Object { $_.LastWriteTime -lt $old } | Remove-Item -Force
    $mcut = (Get-Date).AddDays(-[double]$Cfg.historyDailyDays)
    Get-ChildItem $dir -Filter '*-????-??.csv' | Where-Object { [datetime]::ParseExact($_.BaseName.Substring($_.BaseName.Length - 7), 'yyyy-MM', $null).AddMonths(1) -lt $mcut } |
        ForEach-Object { Remove-Item $_.FullName -Force; "game scan history pruned: $($_.Name)" }
}

function Read-GzipFile([string]$Path) {
    $fs = [IO.File]::OpenRead($Path)
    $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Decompress)
    $sr = New-Object IO.StreamReader($gz, [Text.Encoding]::UTF8)
    try { $sr.ReadToEnd() } finally { $sr.Dispose() }
}

# items.json (static item index, ~2 MB) for reading: id -> entry with .n, .sell, .c, ... ; empty when there is none.
# JavaScriptSerializer is ~4x faster here than ConvertFrom-Json. Read-only use (ah.ps1 index keeps its own loader).
function Read-ItemIndex([string]$DataDir) {
    $p = if ($DataDir) { Join-Path $DataDir 'items.json' } else { $null }
    if (-not $p -or -not (Test-Path $p)) { return @{} }
    try {
        Add-Type -AssemblyName System.Web.Extensions
        $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $js.MaxJsonLength = [int]::MaxValue
        $d = $js.DeserializeObject([IO.File]::ReadAllText($p))
        if ($d -is [Collections.IDictionary]) { return $d }
    } catch { }
    @{}
}

# ---------- recipe catalog (scripts\data\catalog.ps1 builds it; docs\reference.md "Recipe catalog") ----------
function Get-CatalogDir([string]$DataDir) { Join-Path $DataDir 'catalog' }
# Version of the installed game build: <game>\..\.build.info, the row whose Product is wowf. $null when not found.
function Get-InstalledBuild([string]$WowPath) {
    if (-not $WowPath) { return $null }
    $bi = Join-Path (Split-Path $WowPath -Parent) '.build.info'
    if (-not (Test-Path $bi)) { return $null }
    $lines = @([IO.File]::ReadAllLines($bi) | Where-Object { $_ })
    if ($lines.Count -lt 2) { return $null }
    $h = @($lines[0] -split '\|' | ForEach-Object { ($_ -split '!')[0] })
    $iv = [array]::IndexOf($h, 'Version'); $ip = [array]::IndexOf($h, 'Product')
    if ($iv -lt 0 -or $ip -lt 0) { return $null }
    foreach ($l in $lines | Select-Object -Skip 1) { $f = $l -split '\|'; if ($f.Count -gt [Math]::Max($iv, $ip) -and $f[$ip] -eq 'wowf') { return $f[$iv] } }
    $null }
# catalog\state.json (installed build the catalog was built for, data build, GitHub SHAs), $null when there is none
function Get-CatalogState([string]$DataDir) {
    $p = Join-Path (Get-CatalogDir $DataDir) 'state.json'
    if (Test-Path $p) { try { return (Get-Content $p -Raw | ConvertFrom-Json) } catch { } }
    $null }
# "12s", "1g 20s", "1g20s50c", 1200 -> copper; $null for anything else
function ConvertTo-Copper($v) {
    if ($null -eq $v -or "$v" -eq '') { return $null }
    if ($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal]) { return [double]$v }
    $s = ([string]$v).Trim(); if ($s -match '^\d+$') { return [double]$s }
    if ($s -notmatch '^(\s*\d+\s*[gsc]\s*)+$') { return $null }
    $c = 0.0; foreach ($m in [regex]::Matches($s, '(\d+)\s*([gsc])')) { $c += [double]$m.Groups[1].Value * @{ g = 10000; s = 100; c = 1 }[$m.Groups[2].Value] }; $c }
# The catalog of a build (default: the one state.json names) with the overrides file applied. $null when there is none.
#   .recipes[profession][name] = entry, .bySpell[spell id] = entry; entry keys (recipes.json, see reference.md):
#   i spell, n name, pr profession, o output item, q made (default 1), r "item:qty,...", c [orange (= learn skill), yellow, green, grey],
#   s learn skill, ss its source (client | CraftLib | RR | est | override), k source kind (trainer | start | vendor | drop | quest | item | ...),
#   sp specialization needed, p patterns [{ i, n, s, b buy price, rep "Faction Standing", v vendors [{ n, z, x, y, f A|H|AH }], d drops, qr quests }],
#   tc trainer cost (copper, overrides only), tn trainer (overrides only)
function Read-Catalog([string]$DataDir, [string]$Build, [string]$OverridesPath = (Join-Path $WfLibDir '..\..\data\trainer-overrides.json')) {
    if (-not $Build) { $s = Get-CatalogState $DataDir; if ($s) { $Build = [string]$s.build } }
    if (-not $Build) { return $null }
    $p = Join-Path (Get-CatalogDir $DataDir) "$Build\recipes.json"
    if (-not (Test-Path $p)) { return $null }
    Add-Type -AssemblyName System.Web.Extensions
    $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $js.MaxJsonLength = [int]::MaxValue
    $d = $js.DeserializeObject([IO.File]::ReadAllText($p))
    $cat = @{ build = $d['build']; installed = $d['installed']; built = [long]$d['built']; estGap = $d['estGap']; counts = $d['counts']; sources = $d['sources']
        recipes = @{}; bySpell = @{}; overrides = 0; unmatched = @(); path = $p }
    foreach ($e in $d['recipes']) { $pr = [string]$e['pr']; if (-not $cat.recipes[$pr]) { $cat.recipes[$pr] = @{} }
        $nm = [string]$e['n']; $old = $cat.recipes[$pr][$nm]
        if (-not $old -or [int]$e['s'] -lt [int]$old['s']) { $cat.recipes[$pr][$nm] = $e }   # same name twice (faction variants): the one learnt first
        $cat.bySpell[[string]$e['i']] = $e }
    if ($OverridesPath -and (Test-Path $OverridesPath)) {
        $ov = Get-Content $OverridesPath -Raw | ConvertFrom-Json
        foreach ($o in @($ov.recipes)) { if (-not $o) { continue }
            $hits = @(if ($o.spell) { $cat.bySpell[[string]$o.spell] } elseif ($o.name) { foreach ($pc in $cat.recipes.Values) { $pc[[string]$o.name] } }) | Where-Object { $_ }
            if (-not $hits.Count) { $cat.unmatched += $(if ($o.name) { $o.name } else { "spell $($o.spell)" }); continue }
            foreach ($e in $hits) { $cat.overrides++
                if ($o.skill) { $e['s'] = [int]$o.skill; $e['ss'] = 'override'; $c = @($e['c']); $c[0] = [int]$o.skill; $e['c'] = $c }
                $e['k'] = if ($o.kind) { [string]$o.kind } elseif ($o.cost -or $o.trainer -or $o.skill) { 'trainer' } else { $e['k'] }
                if ($o.vendor) { $add = @($o.vendor | ForEach-Object { @{ n = [string]$_.n; z = [string]$_.z; f = [string]$_.f } })   # sellers confirmed in game / on the web
                    foreach ($pt in @($e['p'])) { if ($pt -and $pt['b']) { $have = @($pt['v'] | Where-Object { $_ } | ForEach-Object { [string]$_['n'] })
                        $pt['v'] = @(@($pt['v'] | Where-Object { $_ }) + @($add | Where-Object { $have -notcontains $_.n })); $pt.Remove('nv') } } }
                if ($o.noVendor) { $drop = @($o.noVendor); foreach ($pt in @($e['p'])) { if ($pt -and $pt['v']) { $pt['v'] = @($pt['v'] | Where-Object { $drop -notcontains [string]$_['n'] }); if (-not $pt['v'].Count) { $pt['nv'] = $true } } } }
                $tc = ConvertTo-Copper $o.cost; if ($null -ne $tc) { $e['tc'] = $tc }
                if ($o.trainer) { $e['tn'] = [string]$o.trainer } } } }
    $cat }
# one line about the catalog for analyze headers: build, age, counts, sources
function Get-CatalogLine($Cat) {
    if (-not $Cat) { return 'CATALOG: none' }
    $c = $Cat.counts; $n = 0; foreach ($pc in $Cat.recipes.Values) { $n += $pc.Count }
    $age = [int](([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Cat.built) / 3600)
    "CATALOG: build $($Cat.build), built $(LocalT $Cat.built) ($(if ($age -lt 48) { "$age h" } else { "$([int]($age / 24)) days" }) ago); $n recipes, learn skill: patterns $($c['client']), CraftLib $($c['CraftLib']), Recipe Registry $($c['RR']), estimated $($c['est']), overrides $($Cat.overrides)" +
        $(if ($Cat.unmatched.Count) { " (no recipe for: $($Cat.unmatched -join ', '))" }) + "; vendors: QuestieDB $(([string]$Cat.sources['questie']) -replace '^(.{7}).*', '$1')" }

# ---------- other addons: versions ----------
# Third-party addons the tools depend on, and the version they were last checked against.
# After checking a new version (docs\dev.md "Other addons") put its number here.
$WfAddonCompat = [ordered]@{
    # group 'price': one installed addon of the group is enough (CraftAdvisor prefers TSM)
    TradeSkillMaster = @{ tested = $null; group = 'price'; reads = 'in game, through CraftAdvisor (TSM_API.GetCustomPriceValue): fallback prices, vendor-buy prices' }
    Auctionator = @{ tested = '357'; group = 'price'; reads = 'in game, through CraftAdvisor (Auctionator.API.v1): fallback prices, vendor-buy prices (used when TSM is not loaded)' }
}
function Get-AddonVersion([string]$WowPath, [string]$Name) {   # "## Version:" of Interface\AddOns\<Name>\<Name>.toc; $null = not installed, '?' = no version found
    $dir = Join-Path $WowPath "Interface\AddOns\$Name"; $toc = Join-Path $dir "$Name.toc"
    if (-not (Test-Path $dir)) { return $null }
    if (-not (Test-Path $toc)) { return '?' }
    foreach ($l in [IO.File]::ReadAllLines($toc)) {   # not ReadLines: returning out of it leaves the file open
        if ($l -match '^##\s*Version:\s*(.+?)\s*$') { return $Matches[1] } }
    '?' }
# one entry per addon in $WfAddonCompat: installed version, tested version
function Get-AddonCompat([string]$WowPath) {
    foreach ($name in $WfAddonCompat.Keys) { $t = $WfAddonCompat[$name]; $v = Get-AddonVersion $WowPath $name
        [pscustomobject]@{ name = $name; version = $v; tested = $t.tested; group = $t.group; changed = ($v -and $v -ne '?' -and $t.tested -and $v -ne $t.tested) } } }
# colour of a recipe at a skill from its catalog thresholds c = [orange (learn skill), yellow, green, grey]: optimal | medium | easy | trivial
function Get-SkillColour([int[]]$c, [int]$skill) {
    if ($c[3] -gt 0 -and $skill -ge $c[3]) { 'trivial' } elseif ($c[2] -gt 0 -and $skill -ge $c[2]) { 'easy' }
    elseif ($c[0] -eq 0 -or $skill -ge $c[1]) { if ($c[1] -gt 0 -or $c[0] -gt 0) { 'medium' } else { 'easy' } } else { 'optimal' }
}
# chance of a skill point (classic rule): orange 100%, yellow/green (grey - skill) / (grey - yellow), grey 0
function Get-SkillChance([int[]]$c, [int]$skill) {
    switch (Get-SkillColour $c $skill) { 'optimal' { return 1.0 } 'trivial' { return 0.0 } }
    $y = if ($c[1] -gt 0) { $c[1] } elseif ($c[0] -gt 0) { $c[0] } else { $c[2] }
    if ($c[3] -le $y) { return 0.0 }
    [Math]::Min(1.0, ($c[3] - $skill) / [double]($c[3] - $y))
}

# copper -> "12g34s" / "5s06c" / "7c"; '-' for no value
function Fmt($c) {
    if ($null -eq $c -or ($c -is [string] -and $c -eq '')) { return '-' }
    $c = [double]$c; $neg = $c -lt 0; $c = [Math]::Abs([Math]::Round($c))
    $g = [Math]::Floor($c / 10000); $s = [Math]::Floor(($c % 10000) / 100); $cu = $c % 100
    $r = if ($g) { "{0}g{1:00}s" -f $g, $s } elseif ($s) { "{0}s{1:00}c" -f $s, $cu } else { "{0}c" -f $cu }
    if ($neg) { "-$r" } else { $r }
}
function Pct($new, $old) { if (-not $old -or $null -eq $new) { return '' }; '{0:+0;-0;0}%' -f (100 * ([double]$new - [double]$old) / [double]$old) }
function LocalT($unix) { '{0:dd.MM HH:mm}' -f [DateTimeOffset]::FromUnixTimeSeconds([long]$unix).LocalDateTime }

# Plain aligned table that never drops columns (Format-Table does in narrow hosts)
function Out-Rows {
    param([Parameter(ValueFromPipeline = $true)]$InputObject)
    begin { $list = New-Object System.Collections.Generic.List[object] }
    process { if ($null -ne $InputObject) { $list.Add($InputObject) } }
    end {
        if ($list.Count -eq 0) { '  (none)'; return }
        $cols = @($list[0].PSObject.Properties | ForEach-Object { $_.Name })
        $w = @{}; foreach ($c in $cols) { $w[$c] = $c.Length }
        foreach ($r in $list) { foreach ($c in $cols) { $l = ([string]$r.$c).Length; if ($l -gt $w[$c]) { $w[$c] = $l } } }
        ('  ' + (($cols | ForEach-Object { $_.PadRight($w[$_]) }) -join '  ')).TrimEnd()
        foreach ($r in $list) { '  ' + (($cols | ForEach-Object { ([string]$r.$_).PadRight($w[$_]) }) -join '  ').TrimEnd() }
    }
}
