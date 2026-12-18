# gold.ps1 - gold earned and spent, from the addon's gold ledger (CraftAdvisorDB.gold), plus what the trade queue holds.
# Usage: gold.ps1 [-Days 7] [-Char Name] [-File CraftAdvisor.lua] [-Settings path]
# The ledger records every money change in game (AH buys and deposits, vendor, mail, trade, taxi, other) since addon 1.6.0;
# it reaches disk on /reload or logout. ASCII only.
param([int]$Days = 7, [string]$Char, [string]$File,
      [string]$Settings = (Join-Path ([string]$env:USERPROFILE) 'wow-forever-ah\settings.json'))
$ErrorActionPreference = 'Stop'
trap { Write-Output "ERROR: $($_.Exception.Message)"; exit 1 }
. (Join-Path $PSScriptRoot '..\lib\common.ps1')

if (-not $File) {
    $f = Find-CraftAdvisorFile (Get-WfSettings $Settings).wowPath
    if (-not $f) { throw 'CraftAdvisor.lua not found - /reload in game first.' }
    $File = $f.FullName
}
$db = Read-LuaSavedVar $File 'CraftAdvisorDB'
$g = $db['gold']
if (-not $g -or -not $g['log']) { 'GOLD: no ledger yet - it starts with addon 1.6.0; play a bit, then /reload.'; exit 0 }

function ItemName($id) {
    $k = [string][int]$id
    if ($db['items'] -and $db['items'][$k] -and $db['items'][$k]['name']) { return $db['items'][$k]['name'] }
    $m = $db['market']; if ($m -and $m['latest'] -and $m['latest']['items'][$k]) { $n = $m['latest']['items'][$k]['name']; if ($n) { return $n } }
    "item $k"
}
$since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Days * 86400
$log = @($g['log'].Values | Where-Object { (-not $Char -or ($_['char'] -split '-')[0] -eq $Char) })
$last = $log | Select-Object -Last 1
"GOLD now: $(Fmt $last['bal']) ($($last['char']), last change $(LocalT $last['t'])). Ledger: $($log.Count) change(s) since $(LocalT $log[0]['t'])."

# per day (kept for every day, also older than the log)
''
"BY DAY (last $Days):"
$rows = foreach ($k in $g['days'].Keys) {
    $c, $d = $k -split '\|', 2
    if ($Char -and ($c -split '-')[0] -ne $Char) { continue }
    if ([datetime]::ParseExact($d, 'yyyy-MM-dd', $null) -lt (Get-Date).Date.AddDays(-$Days + 1)) { continue }
    $e = $g['days'][$k]
    [pscustomobject]@{ day = $d; char = $c; earned = Fmt $e['inc']; spent = Fmt $e['out']; net = Fmt ($e['inc'] - $e['out']); n = $e['inc'] - $e['out'] }
}
$rows | Sort-Object day, char | Select-Object day, char, earned, spent, net | Out-Rows
$tot = ($rows | Measure-Object n -Sum).Sum
"  total net: $(Fmt $tot)"

# by kind: the trade-queue purpose when known, else where it happened
$label = @{ 'tag:snipe' = 'snipe buys'; 'tag:de' = 'disenchant buys'; 'tag:vendor' = 'vendor-flip buys'; 'tag:plan' = 'plan buys'; 'tag:deposit' = 'AH deposits'
            'ctx:ah' = 'at the AH (other)'; 'ctx:vendor' = 'merchants (sales and purchases, repairs)'; 'ctx:mail' = 'mail (AH sales, other mail)'
            'ctx:trade' = 'player trades'; 'ctx:taxi' = 'flights'; 'ctx:other' = 'other (quests, loot...)'; 'ctx:offline' = 'while not tracked' }
''
"BY KIND (last $Days days):"
$recent = @($log | Where-Object { $_['t'] -ge $since })
$recent | Group-Object { if ($_['tag']) { "tag:$($_['tag'])" } else { "ctx:$($_['ctx'])" } } | ForEach-Object {
    $inc = ($_.Group | ForEach-Object { $_['d'] } | Where-Object { $_ -gt 0 } | Measure-Object -Sum).Sum   # no script block for Measure-Object: PowerShell 5.1 ignores it
    $out = ($_.Group | ForEach-Object { -$_['d'] } | Where-Object { $_ -gt 0 } | Measure-Object -Sum).Sum
    [pscustomobject]@{ kind = $(if ($label[$_.Name]) { $label[$_.Name] } else { $_.Name }); earned = $(if ($inc) { Fmt $inc } else { '-' }); spent = $(if ($out) { Fmt $out } else { '-' }); changes = $_.Count; s = $out }
} | Sort-Object s -Descending | Select-Object kind, earned, spent, changes | Out-Rows

# what the trade queue holds: items bought through it that are not sold yet, and the steps waiting
$q = $db['queue']
if ($q) {
    ''
    'BOUGHT THROUGH THE QUEUE, NOT SOLD YET:'
    $open = foreach ($kind in 'resell', 'vendor', 'de') {
        if (-not $q[$kind]) { continue }
        foreach ($id in $q[$kind].Keys) {
            $n = [int]$q[$kind][$id]; if ($n -le 0) { continue }
            $c = $q['cost'][$id]
            $avg = if ($c -and $c['qty'] -gt 0) { $c['paid'] / $c['qty'] } else { $null }
            [pscustomobject]@{ for = $kind; item = ItemName $id; qty = $n; avgPaid = Fmt $avg; tiedUp = Fmt $(if ($avg) { $avg * $n }) }
        }
    }
    $open | Out-Rows
    $steps = @(if ($q['steps']) { $q['steps'].Values })
    "QUEUE: $($steps.Count) step(s) waiting" + $(if ($steps.Count) { ': ' + (($steps | Group-Object { "$($_['a']) ($($_['src']))" } | ForEach-Object { "$($_.Count) $($_.Name)" }) -join ', ') })
}
