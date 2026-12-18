# catalog.ps1 - the recipe catalog: every recipe of the installed game build with reagents, output, skill colours,
# the skill to learn it, where to get it (trainer / pattern vendors with zone and faction / drop / quest) and the price.
# Built from public data, nothing is read from Interface\AddOns (docs\reference.md "Recipe catalog"):
#   wago.tools client tables (DB2 CSV) of the installed build    recipes, reagents, output, colours, pattern items + their skill, price, reputation
#   github.com/kaldown/CraftLib (Data/Forever/<Profession>)      learn skill of trainer recipes, source kind, specialization
#   github.com/colettamattia91-cloud/Recipe-Registry             learn skill / source kind when CraftLib lacks them; which client recipes are not in the game
#   github.com/Questie/QuestieDB (data/Forever)                  NPCs that sell each pattern (name, zone, x/y, faction), drops, quests
#   skills\wow-forever\data\trainer-overrides.json               user-checked facts; read at load time (common.ps1 Read-Catalog), not baked in
# Output: <dataDir>\catalog\<build>\recipes.json (+ db2\*.csv, the wago tables of that build), catalog\src\ (GitHub files),
#         catalog\state.json (commit SHAs, last check, installed build). Prints ONE line: "CATALOG: ..." or "ERROR: ...".
# Usage: catalog.ps1 [-Settings path] [-Update] [-Force] [-Offline] [-Build version]
#   (none)    no network and instant when the catalog of the installed build exists; builds it when it does not
#   -Update   also checks the GitHub sources for new commits, at most once a day (sync.ps1 runs this); rebuilds when one changed
#   -Force    checks GitHub now and rebuilds (wago tables are downloaded again)
#   -Offline  never uses the network: builds from the files already downloaded (tests)
#   -Build    use this build instead of the one in <game>\..\.build.info
param([string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'),
      [switch]$Update, [switch]$Force, [switch]$Offline, [string]$Build)
$ErrorActionPreference = 'Stop'
if ($env:WF_CATALOG_OFFLINE) { $Offline = [switch]$true }   # tests: never touch the network, also when another script starts this one
trap { Write-Output "ERROR: catalog: $($_.Exception.Message) (catalog.ps1 line $($_.InvocationInfo.ScriptLineNumber))"; exit 1 }
. (Join-Path $PSScriptRoot '..\lib\common.ps1')
$sw = [Diagnostics.Stopwatch]::StartNew()
$cfg = Get-WfSettings $Settings
$catDir = Get-CatalogDir $cfg.dataDir
$srcDir = Join-Path $catDir 'src'
New-Item -ItemType Directory -Force -Path $srcDir | Out-Null
$statePath = Join-Path $catDir 'state.json'
$state = if (Test-Path $statePath) { Get-Content $statePath -Raw | ConvertFrom-Json } else { $null }
$st = @{ checked = 0; installed = ''; build = ''; src = @{} }
if ($state) { $st.checked = [long]$state.checked; $st.installed = [string]$state.installed; $st.build = [string]$state.build
    if ($state.src) { foreach ($p in $state.src.PSObject.Properties) { $st.src[$p.Name] = @{ sha = [string]$p.Value.sha; t = [long]$p.Value.t } } } }
$nowU = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

$installed = if ($Build) { $Build } else { Get-InstalledBuild $cfg.wowPath }
if (-not $installed) { throw "no installed build found in $(Split-Path $cfg.wowPath)\.build.info (product wowf) - check wowPath in settings.json" }
$dataBuild = if ($st.installed -eq $installed -and $st.build) { $st.build } else { $installed }
$out = Join-Path $catDir "$dataBuild\recipes.json"
$dueCheck = $Force -or ($Update -and $nowU - $st.checked -ge 86400)
if (-not $Force -and -not $dueCheck -and $st.installed -eq $installed -and (Test-Path $out)) {
    Write-Output "CATALOG: up to date for build $installed$(if ($dataBuild -ne $installed) { " (tables of $dataBuild)" }), built $(LocalT ([long]((Get-Item $out).LastWriteTimeUtc - [datetime]'1970-01-01').TotalSeconds)); GitHub sources checked $(if ($st.checked) { LocalT $st.checked } else { 'never' })"
    return
}

Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$http = $null
function Get-Http { if (-not $script:http) { $script:http = New-Object System.Net.Http.HttpClient; $script:http.Timeout = [TimeSpan]::FromMinutes(3)
        $script:http.DefaultRequestHeaders.Add('User-Agent', 'wow-forever-catalog'); $script:http.DefaultRequestHeaders.Add('Accept', '*/*') }; $script:http }
function Save-Url([string]$Url, [string]$Path) {
    $r = (Get-Http).GetAsync($Url).Result
    if (-not $r.IsSuccessStatusCode) { return [int]$r.StatusCode }
    $tmp = "$Path.part"; [IO.File]::WriteAllBytes($tmp, $r.Content.ReadAsByteArrayAsync().Result); Move-Item $tmp $Path -Force; 200 }
function Get-Text([string]$Url) { $r = (Get-Http).GetAsync($Url).Result; if (-not $r.IsSuccessStatusCode) { throw "HTTP $([int]$r.StatusCode) for $Url" }; $r.Content.ReadAsStringAsync().Result }

# ---------- GitHub sources: newest commit of the data path; files are re-downloaded only when it changed ----------
$craftProfs = 'Alchemy', 'Blacksmithing', 'Cooking', 'Enchanting', 'Engineering', 'FirstAid', 'Leatherworking', 'Mining', 'Tailoring'
$gh = @(
    @{ key = 'questie'; repo = 'Questie/QuestieDB'; branch = 'master'; path = 'data/Forever'; files = @('data/Forever/foreverItemDB.lua', 'data/Forever/foreverNpcDB.lua') }
    @{ key = 'craftlib'; repo = 'kaldown/CraftLib'; branch = 'main'; path = 'Data/Forever'; files = @($craftProfs | ForEach-Object { "Data/Forever/$_/Recipes.lua" }) }
    @{ key = 'rr'; repo = 'colettamattia91-cloud/Recipe-Registry'; branch = 'main'; path = 'RecipeRegistry_Forever/Data/Metadata/RecipeMetadata_Generated.lua'; files = @('RecipeRegistry_Forever/Data/Metadata/RecipeMetadata_Generated.lua') }
)
function SrcFile($g, [string]$f) { Join-Path (Join-Path $srcDir $g.key) ($f -replace '[/\\]', '_') }
$notes = @()
foreach ($g in $gh) {
    $have = @($g.files | Where-Object { Test-Path (SrcFile $g $_) }).Count -gt 0
    if ($Offline -or (-not $dueCheck -and $have -and $st.src[$g.key])) { continue }
    try { $sha = ((Get-Text "https://api.github.com/repos/$($g.repo)/commits?sha=$($g.branch)&path=$($g.path)&per_page=1") | ConvertFrom-Json)[0].sha }
    catch { $notes += "$($g.key): GitHub not reachable ($($_.Exception.InnerException.Message)$($_.Exception.Message)), $(if ($have) { 'kept the old files' } else { 'left out' })"; continue }
    $old = $st.src[$g.key]
    if ($have -and $old -and $old.sha -eq $sha -and -not $Force) { continue }
    New-Item -ItemType Directory -Force -Path (Join-Path $srcDir $g.key) | Out-Null
    foreach ($f in $g.files) { $code = Save-Url "https://raw.githubusercontent.com/$($g.repo)/$sha/$f" (SrcFile $g $f)
        if ($code -ne 200) { $notes += "$($g.key): HTTP $code for $f" } }
    $st.src[$g.key] = @{ sha = $sha; t = $nowU }
}
if (-not $Offline -and $dueCheck) { $st.checked = $nowU }

# ---------- wago.tools client tables of the build ----------
$tables = [ordered]@{
    SkillLine          = 'ID', 'DisplayName_lang'
    SkillLineAbility   = 'SkillLine', 'Spell', 'TrivialSkillLineRankLow', 'TrivialSkillLineRankHigh', 'TradeSkillCategoryID', 'AcquireMethod'
    TradeSkillCategory = 'ID', 'Name_lang', 'ParentTradeSkillCategoryID'
    SpellName          = 'ID', 'Name_lang'
    SpellReagents      = @('SpellID') + @(0..7 | ForEach-Object { "Reagent_$_" }) + @(0..7 | ForEach-Object { "ReagentCount_$_" })
    SpellEffect        = 'SpellID', 'Effect', 'EffectItemType', 'EffectBasePointsF'
    ItemSparse         = 'ID', 'Display_lang', 'RequiredSkill', 'RequiredSkillRank', 'BuyPrice', 'MinFactionID', 'MinReputation', 'RequiredAbility'
    ItemEffect         = 'ID', 'TriggerType', 'SpellID'
    ItemXItemEffect    = 'ItemEffectID', 'ItemID'
    AreaTable          = 'ID', 'AreaName_lang'
    Faction            = 'ID', 'Name_lang'
}
function Get-Db2Dir([string]$b) { Join-Path $catDir "$b\db2" }
$missing = { param($b) @($tables.Keys | Where-Object { -not (Test-Path (Join-Path (Get-Db2Dir $b) "$_.csv")) }) }
if ($Force -or (& $missing $dataBuild).Count) {
    if ($Offline) { throw "no wago tables for build $dataBuild in $(Get-Db2Dir $dataBuild) (-Offline)" }
    $dataBuild = $installed
    $r = (Get-Http).GetAsync("https://wago.tools/db2/SkillLine/csv?build=$installed").Result
    if (-not $r.IsSuccessStatusCode) {   # a brand-new build wago.tools has not processed yet: take its newest wowf build
        $wb = @(((Get-Text 'https://wago.tools/api/builds') | ConvertFrom-Json).wowf | ForEach-Object { $_.version })
        if (-not $wb.Count) { throw "wago.tools lists no wowf builds" }
        $dataBuild = $wb[0]; $notes += "wago.tools has no tables for $installed yet, used $dataBuild"
    }
    $dd = Get-Db2Dir $dataBuild; New-Item -ItemType Directory -Force -Path $dd | Out-Null
    foreach ($t in $tables.Keys) { $code = Save-Url "https://wago.tools/db2/$t/csv?build=$dataBuild" (Join-Path $dd "$t.csv")
        if ($code -ne 200) { throw "wago.tools: HTTP $code for $t (build $dataBuild)" } }
}
$dd = Get-Db2Dir $dataBuild
$tbl = @{}; foreach ($t in $tables.Keys) { $tbl[$t] = [WfCsv]::Table((Join-Path $dd "$t.csv"), [string[]]$tables[$t]) }

# ---------- recipes from the client tables ----------
$skillName = @{}; foreach ($r in $tbl.SkillLine) { $skillName[$r[0]] = $r[1] }
$spellName = @{}; foreach ($r in $tbl.SpellName) { $spellName[$r[0]] = $r[1] }
$tsc = @{}; foreach ($r in $tbl.TradeSkillCategory) { $tsc[$r[0]] = $r }
$area = @{}; foreach ($r in $tbl.AreaTable) { $area[$r[0]] = $r[1] }
$faction = @{}; foreach ($r in $tbl.Faction) { $faction[$r[0]] = $r[1] }
$reag = @{}; foreach ($r in $tbl.SpellReagents) { $l = @(); for ($k = 0; $k -lt 8; $k++) { if ($r[1 + $k] -ne '0' -and $r[1 + $k]) { $l += "$($r[1 + $k]):$($r[9 + $k])" } }; if ($l.Count) { $reag[$r[0]] = $l -join ',' } }
$make = @{}; foreach ($r in $tbl.SpellEffect) { if ($r[1] -eq '24' -and $r[2] -ne '0' -and -not $make[$r[0]]) { $make[$r[0]] = @([long]$r[2], [Math]::Max(1, [int][double]::Parse($r[3], [Globalization.CultureInfo]::InvariantCulture))) } }
$item = @{}; foreach ($r in $tbl.ItemSparse) { $item[$r[0]] = $r }
$learnEff = @{}; foreach ($r in $tbl.ItemEffect) { if ($r[1] -eq '6') { $learnEff[$r[0]] = $r[2] } }   # TriggerType 6 = teaches the spell
$patterns = @{}   # spell -> pattern item ids
foreach ($r in $tbl.ItemXItemEffect) { $sp = $learnEff[$r[0]]; if ($sp) { if (-not $patterns[$sp]) { $patterns[$sp] = New-Object System.Collections.Generic.List[string] }; if (-not $patterns[$sp].Contains($r[1])) { $patterns[$sp].Add($r[1]) } } }

# ---------- CraftLib and Recipe Registry: learn skill, source kind, specialization (never reagents) ----------
$cl = @{}
foreach ($p in $craftProfs) { $f = SrcFile $gh[1] "Data/Forever/$p/Recipes.lua"; if (-not (Test-Path $f)) { continue }
    foreach ($b in ([IO.File]::ReadAllText($f) -split '(?m)^    \{\s*$')) {
        if ($b -notmatch '(?m)^\s+id = (\d+),') { continue }; $id = $Matches[1]; $e = @{}
        if ($b -match '(?m)^\s+skillRequired = (\d+),') { $e.s = [int]$Matches[1] }
        if ($b -match 'type = C\.SOURCE_TYPE\.(\w+)') { $e.k = $Matches[1].ToLower() }
        if ($b -match 'specialization = \{[^}]*name = "([^"]+)"') { $e.sp = $Matches[1] }
        $cl[$id] = $e } }
$rr = @{}; $rrFile = SrcFile $gh[2] $gh[2].files[0]
if (Test-Path $rrFile) {
    foreach ($m in [regex]::Matches([IO.File]::ReadAllText($rrFile), '(?s)\n        \[(\d+)\] = \{(.*?)\n        \},')) { $b = $m.Groups[2].Value; $e = @{ removed = $b -match '\bremoved = true' }
        if ($b -match '\brequiredSkill = (\d+)') { $e.s = [int]$Matches[1] }
        if ($b -match '\bsourceKind = "(\w+)"') { $e.k = $Matches[1] }
        $rr[$m.Groups[1].Value] = $e } }
$kindMap = @{ starter = 'start'; worldDrop = 'drop'; container = 'drop'; blueprint = 'item'; worldEvent = 'event'; reputation = 'vendor' }
function KindOf([string]$k) { if (-not $k -or $k -eq 'unknown') { return $null }; if ($kindMap[$k]) { $kindMap[$k] } else { $k } }

# ---------- QuestieDB: pattern vendors, drops, quests ----------
$qItemF = SrcFile $gh[0] 'data/Forever/foreverItemDB.lua'; $qNpcF = SrcFile $gh[0] 'data/Forever/foreverNpcDB.lua'
$qItems = @{}; $qNpcs = @{}
$allPat = @{}; foreach ($l in $patterns.Values) { foreach ($i in $l) { $allPat[$i] = $true } }
if ((Test-Path $qItemF) -and (Test-Path $qNpcF)) {
    $qItems = [WfLua]::ParseLines($qItemF, $allPat)
    $npcIds = @{}; foreach ($v in $qItems.Values) { $vs = $v['14']; if ($vs) { foreach ($n in $vs.Values) { $npcIds[[string][long]$n] = $true } } }
    $qNpcs = [WfLua]::ParseLines($qNpcF, $npcIds)
}
function Vendor([string]$id) {
    $n = $qNpcs[$id]; if (-not $n) { return $null }
    $z = [string][long]$n['9']; $xy = $null
    if ($n['7']) { $sp = $n['7'][$z]; if (-not $sp) { foreach ($k in $n['7'].Keys) { $z = [string]$k; $sp = $n['7'][$k]; break } }; if ($sp -and $sp['1']) { $xy = $sp['1'] } }
    $o = [ordered]@{ n = [string]$n['1']; z = $(if ($area[$z]) { $area[$z] } else { "zone $z" }) }
    if ($xy) { $o.x = [Math]::Round([double]$xy['1'], 1); $o.y = [Math]::Round([double]$xy['2'], 1) }
    if ($n['13']) { $o.f = [string]$n['13'] }
    $o }
$standing = 'Hated', 'Hostile', 'Unfriendly', 'Neutral', 'Friendly', 'Honored', 'Revered', 'Exalted'

# ---------- one entry per recipe ----------
$isSod = { param($c) $x = $tsc[$c]; while ($x) { if ($x[1] -match 'SEASON OF DISCOVERY') { return $true }; $x = $tsc[$x[2]] }; $false }
$list = New-Object System.Collections.Generic.List[object]; $drop = @{ unnamed = 0; removed = 0; sod = 0 }; $seen = @{}
foreach ($r in $tbl.SkillLineAbility) {
    if ($r[4] -eq '0') { continue }   # no trade skill category: profession ranks, specializations, internal spells
    $sid = $r[1]; if ($seen[$sid]) { continue }; $seen[$sid] = $true; $prof = $skillName[$r[0]]; $name = $spellName[$sid]
    if (-not $name -or -not $prof -or $name -eq $prof) { $drop.unnamed++; continue }
    $rre = $rr[$sid]
    if ($rre -and $rre.removed) { $drop.removed++; continue }   # in the client tables but not in the game (Recipe Registry)
    if (-not $rre -and (& $isSod $r[4])) { $drop.sod++; continue }
    $lo = [int]$r[2]; $hi = [int]$r[3]
    $e = [ordered]@{ i = [long]$sid; n = $name; pr = $prof }
    if ($make[$sid]) { $e.o = $make[$sid][0]; if ($make[$sid][1] -gt 1) { $e.q = $make[$sid][1] } }
    if ($reag[$sid]) { $e.r = $reag[$sid] }
    $pats = @(); $sPat = $null; $sp = $null
    foreach ($patId in @($patterns[$sid])) { if (-not $patId) { continue }; $it = $item[$patId]; if (-not $it) { continue }
        $po = [ordered]@{ i = [long]$patId; n = $it[1] }
        if ([int]$it[2] -eq [int]$r[0] -and [int]$it[3] -gt 0) { $po.s = [int]$it[3]; if ($null -eq $sPat -or $po.s -lt $sPat) { $sPat = $po.s } }
        if ([long]$it[4] -gt 0) { $po.b = [long]$it[4] }
        if ([int]$it[5] -gt 0) { $po.rep = "$(if ($faction[$it[5]]) { $faction[$it[5]] } else { "faction $($it[5])" }) $($standing[[Math]::Min(7, [int]$it[6])])" }
        if ([int]$it[7] -gt 0 -and $spellName[$it[7]]) { $sp = $spellName[$it[7]] }
        $q = $qItems[$patId]
        if ($q) { $vs = @(if ($q['14']) { foreach ($n in $q['14'].Values) { $vo = Vendor ([string][long]$n); if ($vo) { $vo } } })
            if ($vs.Count) { $po.v = $vs }
            if ($q['2']) { $po.d = @($q['2'].Values).Count }   # NPCs that drop it
            if ($q['6']) { $po.qr = @($q['6'].Values).Count } }   # quests that reward it
        $pats += $po }
    if ($pats.Count) { $e.p = $pats }
    $cle = $cl[$sid]
    # learn skill: pattern item (client, exact) > CraftLib > Recipe Registry > estimate (filled in below); overrides come at load time
    if ($null -ne $sPat) { $e.s = $sPat; $e.ss = 'client' } elseif ($cle -and $cle.s) { $e.s = $cle.s; $e.ss = 'CraftLib' } elseif ($rre -and $rre.s) { $e.s = $rre.s; $e.ss = 'RR' }
    $k = $null; if ($r[5] -eq '1') { $k = 'start' }
    if (-not $k -and $cle) { $k = KindOf $cle.k }; if (-not $k -and $rre) { $k = KindOf $rre.k }
    if (-not $k) { $k = if (@($pats | Where-Object { $_.v }).Count) { 'vendor' } elseif (@($pats | Where-Object { $_.d }).Count) { 'drop' } elseif (@($pats | Where-Object { $_.qr }).Count) { 'quest' } elseif ($pats.Count) { 'item' } else { 'trainer' } }
    $e.k = $k
    if ($cle -and $cle.sp) { $sp = $cle.sp }; if ($sp) { $e.sp = $sp }
    $e.c = @(0, $lo, [int][Math]::Floor(($lo + $hi) / 2), $hi)
    $list.Add($e)
}
# estimate for recipes no source gives a learn skill: the usual gap between learning a trainer recipe and its yellow
$gaps = @($list | Where-Object { $_.ss -in 'CraftLib', 'RR' -and $_.k -eq 'trainer' -and $_.c[1] -gt $_.s } | ForEach-Object { $_.c[1] - $_.s } | Sort-Object)
$gap = if ($gaps.Count) { $gaps[[int][Math]::Floor($gaps.Count / 2)] } else { 20 }
foreach ($e in $list) { if ($null -eq $e.s) { $e.s = [Math]::Max(1, $e.c[1] - $gap); $e.ss = 'est' }; $e.c[0] = [int]$e.s }

$cnt = [ordered]@{ recipes = $list.Count }; foreach ($k in 'client', 'CraftLib', 'RR', 'est') { $cnt[$k] = @($list | Where-Object { $_.ss -eq $k }).Count }
$cnt.vendorPatterns = @($list | ForEach-Object { $_.p } | Where-Object { $_ -and $_.v }).Count
$doc = [ordered]@{ v = 1; build = $dataBuild; installed = $installed; built = $nowU; estGap = $gap; counts = $cnt; dropped = $drop
    sources = [ordered]@{ wago = $dataBuild; craftlib = $st.src['craftlib'].sha; rr = $st.src['rr'].sha; questie = $st.src['questie'].sha }; recipes = $list }
New-Item -ItemType Directory -Force -Path (Split-Path $out) | Out-Null
$out = Join-Path $catDir "$dataBuild\recipes.json"
[IO.File]::WriteAllText("$out.part", ($doc | ConvertTo-Json -Depth 8 -Compress), (New-Object Text.UTF8Encoding($false))); Move-Item "$out.part" $out -Force
# keep only this build: older builds' tables are ~15 MB each
Get-ChildItem $catDir -Directory | Where-Object { $_.Name -ne 'src' -and $_.Name -ne $dataBuild } | Remove-Item -Recurse -Force
$st.installed = $installed; $st.build = $dataBuild
$sj = [ordered]@{ checked = $st.checked; installed = $installed; build = $dataBuild; src = [ordered]@{} }; foreach ($k in $st.src.Keys) { $sj.src[$k] = $st.src[$k] }
[IO.File]::WriteAllText($statePath, ($sj | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
$miss = @($gh | Where-Object { -not $st.src[$_.key] -and -not (Test-Path (SrcFile $_ $_.files[0])) } | ForEach-Object { $_.key })
Write-Output ("CATALOG: built for build $installed$(if ($dataBuild -ne $installed) { " (tables of $dataBuild)" }): $($cnt.recipes) recipes; learn skill from patterns $($cnt.client), CraftLib $($cnt.CraftLib), Recipe Registry $($cnt.RR), estimated $($cnt.est) (yellow - $gap); " +
    "$($cnt.vendorPatterns) patterns with vendors (QuestieDB); left out: $($drop.removed) not in the game, $($drop.sod) Season of Discovery; $([Math]::Round($sw.Elapsed.TotalSeconds, 1)) s" +
    $(if ($miss.Count) { "; MISSING sources: $($miss -join ', ')" }) + $(if ($notes.Count) { "; notes: $($notes -join '; ')" }))
