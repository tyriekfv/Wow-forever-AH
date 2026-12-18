# plan.ps1 - writes Claude's trade plan into the installed addon (Interface\AddOns\CraftAdvisor\Plan.lua).
# /reload in game loads it into the trade queue; the user then presses Next (one AH action per press).
# Usage: plan.ps1 -Steps <plan.json> [-Note text] [-Settings path] [-AddonDir path]
#        plan.ps1 -Clear [-Settings path] [-AddonDir path]
# plan.json = array of steps, in the order they should run. Money in copper or "1g20s".
#   { "a": "buy",    "id": 2318, "qty": 20, "max": 6000, "use": "resell|vendor|de|keep", "value": 10000, "why": "..." }
#   { "a": "post",   "id": 4306, "qty": 20, "price": 2100, "floor": 1500, "why": "..." }   price = if nobody else sells; else 1c under the cheapest
#   { "a": "cancel", "id": 4306, "qty": 1, "why": "..." }                                    own active auctions of the item
# ASCII only.
param([string]$Steps, [string]$Note, [switch]$Clear,
      [string]$Settings = (Join-Path ([string]$env:USERPROFILE) 'wow-forever-ah\settings.json'), [string]$AddonDir)
$ErrorActionPreference = 'Stop'
trap { Write-Output "ERROR: $($_.Exception.Message)"; exit 1 }
. (Join-Path $PSScriptRoot '..\lib\common.ps1')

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

$list = @(Get-Content $Steps -Raw | ConvertFrom-Json)
$lines = @(); $n = 0; $summary = @{ buy = 0; post = 0; cancel = 0 }; $spend = 0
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
    }
    if ($null -ne $s.value) { $f += "value = $(Money $s.value 'value')" }
    if ($s.why) { $f += "why = $(LuaStr $s.why)" }
    $lines += "        { " + ($f -join ', ') + " },"
    $summary[$a]++
}
$made = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$noteLua = if ($Note) { "    note = $(LuaStr $Note),`n" } else { '' }
$body = $head + "CraftAdvisorPlan = {`n    made = $made,`n$noteLua    steps = {`n" + ($lines -join "`n") + "`n    },`n}`n"
[IO.File]::WriteAllText($out, $body)
"PLAN: $n step(s) written to $out (buy $($summary.buy), post $($summary.post), cancel $($summary.cancel)); buys spend at most $(Fmt $spend)."
"NEXT: the user does /reload in game, opens the auction house and presses Next (or the bound key) once per action."
