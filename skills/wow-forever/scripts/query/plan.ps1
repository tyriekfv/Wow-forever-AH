# plan.ps1 - Claude's trade plan: draft it from the saved data, check it against the user's gold, write it into the
# installed addon (Interface\AddOns\CraftAdvisor\Plan.lua). /reload in game loads it; the user presses Next once per action.
# Usage: plan.ps1 -Draft [-Out draft.json] [-Reserve 10g] [-Char Name] [-File CraftAdvisor.lua]   (reads only; writes the draft json)
#        plan.ps1 -Steps <plan.json> [-Note text] [-Reserve 10g] [-Char Name] [-File CraftAdvisor.lua] [-AddonDir path]
#        plan.ps1 -Clear [-AddonDir path]
# plan.json = array of steps, in the order they should run. Money in copper or "1g20s".
#   { "a": "buy",    "id": 2318, "qty": 20, "max": 6000, "use": "resell|vendor|de|keep", "value": 10000, "why": "..." }
#   { "a": "post",   "id": 4306, "qty": 20, "price": 2100, "floor": 1500, "clear": true, "why": "..." }
#        price = the market price to post at (never undercut). In game, other players' listings below it are bought out
#        first when reselling them at that price pays and it fits the plan's budget (clear: false = never); else it posts at price.
#   { "a": "cancel", "id": 4306, "qty": 1, "why": "..." }   own active auctions of the item
# The whole plan must fit the gold of the character (minus -Reserve): every buy at its max, plus estimated deposits.
# A plan that doesn't fit is refused, so a written plan can always be completed in full. ASCII only.
param([string]$Steps, [string]$Note, [switch]$Clear, [switch]$Draft, [string]$Out, $Reserve = 0, [string]$Char, [string]$File,
      [string]$Settings = (Join-Path ([string]$env:USERPROFILE) 'wow-forever-ah\settings.json'), [string]$AddonDir)
$ErrorActionPreference = 'Stop'
trap { Write-Output "ERROR: $($_.Exception.Message)"; exit 1 }
. (Join-Path $PSScriptRoot '..\lib\common.ps1')

$cut = 0.05   # AH cut
$durFactor = 2  # deposit estimate: 24 h posts (postDuration 2)
# ---------- the saved data: gold, bags, TSM prices, last market scan ----------
function Load-Db {
    if (-not $File) {
        $f = Find-CraftAdvisorFile (Get-WfSettings $Settings).wowPath
        if (-not $f) { throw 'CraftAdvisor.lua not found - Save + Reload in game first.' }
        $script:File = $f.FullName
    }
    $db = Read-LuaSavedVar $File 'CraftAdvisorDB'
    if ($db -isnot [Collections.IDictionary] -or -not $db['chars']) { throw "no character data in $File - Save + Reload in game first." }
    # the character: -Char, else the one whose bags were saved last
    $best = $null
    foreach ($k in $db['chars'].Keys) {
        $c = $db['chars'][$k]
        if ($Char -and ($k -split '-')[0] -ne $Char) { continue }
        if (-not $best -or [double]$c['bagsScanned'] -gt [double]$best.c['bagsScanned']) { $best = @{ key = $k; c = $c } }
    }
    if (-not $best) { throw "no character '$Char' in the saved data" }
    @{ db = $db; charKey = $best.key; char = $best.c; gold = [double]$best.c['money'] }
}
function Info($d, $id) { $it = $d.db['items']; if ($it) { $it[[string][int]$id] } }
function ItemName($d, $id) { $i = Info $d $id; if ($i -and $i['name']) { $i['name'] } else { "item $id" } }
function VendorSell($d, $id) { $i = Info $d $id; if ($i -and $i['vendorSell']) { [double]$i['vendorSell'] } else { 0 } }
function Deposit($d, $id, $qty) { [Math]::Ceiling((VendorSell $d $id) * $qty * 0.15 * $durFactor) }   # estimate; the game shows the real one
$reserveC = ConvertTo-Copper $Reserve; if ($null -eq $reserveC) { throw "-Reserve '$Reserve' is not an amount" }

# ---------- -Draft: buy out cheaper listings where that pays, else post at market ----------
if ($Draft) {
    $d = Load-Db
    $scan = if ($d.db['market']) { $d.db['market']['latest'] } else { $null }
    $budget = $d.gold - $reserveC
    "DRAFT for $($d.charKey): gold $(Fmt $d.gold), reserve $(Fmt $reserveC), budget $(Fmt $budget)."
    "Prices: TSM saved $(if ($d.db['pricesUpdated']) { LocalT $d.db['pricesUpdated'] } else { 'never' }); market scan $(if ($scan) { LocalT $scan['time'] } else { 'none (no buyouts possible)' })."
    $drafted = New-Object System.Collections.Generic.List[object]; $rows = @()
    $bags = $d.char['bags']
    $cands = foreach ($k in $bags.Keys) {
        $i = Info $d $k; $mkt = if ($i) { $i['market'] } else { $null }
        if (-not $mkt) { continue }
        $vs = VendorSell $d $k
        if ($mkt * (1 - $cut) -le $vs) { continue }   # a merchant pays as much: not an AH item
        [pscustomobject]@{ id = [int]$k; qty = [int]$bags[$k]; market = [double]$mkt; value = $mkt * $bags[$k] }
    }
    foreach ($c in ($cands | Sort-Object value -Descending)) {
        $dep = Deposit $d $c.id $c.qty
        $tiers = @()
        if ($scan -and $scan['items'][[string]$c.id]) {
            foreach ($m in [regex]::Matches([string]$scan['items'][[string]$c.id]['ladder'], '(\d+):(\d+)')) { $tiers += , @([double]$m.Groups[1].Value, [int]$m.Groups[2].Value) }
        }
        $q = 0; $cost = 0; $gain = 0; $top = 0
        foreach ($t in $tiers) { if ($t[0] -ge $c.market) { break }; $q += $t[1]; $cost += $t[0] * $t[1]; $gain += ($c.market * (1 - $cut) - $t[0]) * $t[1]; $top = $t[0] }
        $decision = 'post at market'
        if ($q -gt 0) {
            if ($gain -lt 0) { $decision = "post at market ($q below market: buyout would lose $(Fmt (-$gain)))" }
            elseif ($cost + $dep + (Deposit $d $c.id $q) -gt $budget) { $decision = "post at market ($q below market: buyout $(Fmt $cost) does not fit the budget)" }
            else {
                $decision = "buy out $q below market for $(Fmt $cost), then post all at market"
                $drafted.Add([pscustomobject][ordered]@{ a = 'buy'; id = $c.id; qty = $q; max = [long]$top; use = 'resell'; value = [long]$c.market; why = "buy out $q below market $(Fmt $c.market)" })
                $budget -= $cost + (Deposit $d $c.id $q)
            }
        }
        if ($dep -gt $budget) { $decision = "SKIPPED: deposit about $(Fmt $dep) does not fit the budget"; $rows += [pscustomobject]@{ item = ItemName $d $c.id; qty = $c.qty; market = Fmt $c.market; decision = $decision }; continue }
        $budget -= $dep
        $drafted.Add([pscustomobject][ordered]@{ a = 'post'; id = $c.id; qty = $c.qty; price = [long]$c.market; floor = [long][Math]::Ceiling((VendorSell $d $c.id) / (1 - $cut)); why = "post at market $(Fmt $c.market)" })
        $rows += [pscustomobject]@{ item = ItemName $d $c.id; qty = $c.qty; market = Fmt $c.market; decision = $decision }
    }
    ''
    'IN YOUR BAGS WITH A TSM MARKET VALUE (biggest value first):'
    $rows | Out-Rows
    if (-not $Out) { $Out = Join-Path ([IO.Path]::GetTempPath()) 'wf-plan-draft.json' }
    ConvertTo-Json -InputObject ([object[]]$drafted.ToArray()) -Depth 4 | Set-Content $Out -Encoding ASCII
    "DRAFT: $($drafted.Count) step(s) written to $Out; budget left after it $(Fmt $budget)."
    'Review it (drop what the user wants to keep: gear, consumables), then: plan.ps1 -Steps <file> -Note "..."'
    exit 0
}

if (-not $AddonDir) { $AddonDir = Join-Path (Get-WfSettings $Settings).wowPath 'Interface\AddOns\CraftAdvisor' }
if (-not (Test-Path $AddonDir)) { throw "CraftAdvisor is not installed at $AddonDir - run setup.ps1 -AddonOnly first." }
$out = Join-Path $AddonDir 'Plan.lua'
$head = "-- CraftAdvisor trade plan, written by plan.ps1 on $(Get-Date -Format 'yyyy-MM-dd HH:mm'). /reload in game loads it.`n"

if ($Clear) {
    [IO.File]::WriteAllText($out, $head + "CraftAdvisorPlan = nil`n")
    "PLAN: cleared ($out). /reload in game."
    exit 0
}
if (-not $Steps -or -not (Test-Path $Steps)) { throw "-Steps <plan.json> is required (or -Clear)." }

function LuaStr([string]$s) { '"' + ($s -replace '\\', '\\' -replace '"', '\"' -replace "`r?`n", ' ') + '"' }
function Money($v, [string]$what) {
    $c = ConvertTo-Copper $v
    if ($null -eq $c -or $c -le 0) { throw "step ${n}: $what '$v' is not a price" }
    [long][Math]::Round($c)
}

$d = Load-Db
$list = @(Get-Content $Steps -Raw | ConvertFrom-Json)
$lines = @(); $n = 0; $summary = @{ buy = 0; post = 0; cancel = 0 }; $spend = 0; $deps = 0
foreach ($s in $list) {
    $n++
    $a = [string]$s.a; $id = [int]$s.id
    $qty = if ($null -ne $s.qty) { [int]$s.qty } else { 1 }
    if ($a -notin 'buy', 'post', 'cancel') { throw "step ${n}: a must be buy, post or cancel (got '$a')" }
    if ($id -le 0) { throw "step ${n}: id is missing" }
    if ($qty -le 0) { throw "step ${n}: qty must be above 0" }
    $f = @("a = `"$a`"", "id = $id", "qty = $qty")
    if ($a -eq 'buy') {
        $max = Money $s.max 'max'
        $f += "max = $max"; $spend += $max * $qty
        $use = if ($s.use) { [string]$s.use } else { 'keep' }
        if ($use -notin 'resell', 'vendor', 'de', 'keep') { throw "step ${n}: use must be resell, vendor, de or keep (got '$use')" }
        $f += "use = `"$use`""
        if ($use -eq 'resell' -and $null -eq $s.value) { throw "step ${n}: a resell buy needs value (the price to post it at)" }
    }
    if ($a -eq 'post') {
        if ($null -ne $s.price) { $f += "price = $(Money $s.price 'price')" }
        if ($null -ne $s.floor) { $f += "floor = $(Money $s.floor 'floor')" }
        if ($s.clear -eq $false) { $f += 'clear = false' }
        $deps += Deposit $d $id $qty
    }
    if ($a -eq 'buy' -and $s.use -eq 'resell') { $deps += Deposit $d $id $qty }
    if ($null -ne $s.value) { $f += "value = $(Money $s.value 'value')" }
    if ($s.why) { $f += "why = $(LuaStr $s.why)" }
    $lines += "        { " + ($f -join ', ') + " },"
    $summary[$a]++
}
# the whole plan must fit: every buy at its max price plus the deposits, within gold minus the reserve
$budget = $d.gold - $reserveC
if ($spend + $deps -gt $budget) {
    throw ("the plan needs up to $(Fmt ($spend + $deps)) (buys $(Fmt $spend) + deposits about $(Fmt $deps)), but $($d.charKey) has $(Fmt $d.gold)" +
        $(if ($reserveC) { " minus reserve $(Fmt $reserveC)" }) + ". Make it smaller: it must be completable in full.")
}
$made = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$noteLua = if ($Note) { "    note = $(LuaStr $Note),`n" } else { '' }
$body = $head + "CraftAdvisorPlan = {`n    made = $made,`n    char = $(LuaStr $d.charKey),`n    budget = $([long]$budget),`n$noteLua    steps = {`n" + ($lines -join "`n") + "`n    },`n}`n"
[IO.File]::WriteAllText($out, $body)
"PLAN: $n step(s) written to $out (buy $($summary.buy), post $($summary.post), cancel $($summary.cancel)); buys spend at most $(Fmt $spend) + deposits about $(Fmt $deps), of $(Fmt $d.gold) gold ($($d.charKey)); left for buyouts at post time: $(Fmt ($budget - $spend - $deps))."
"NEXT: the user does /reload in game, opens the auction house and presses Next (or the bound key) once per action."
