# deals.ps1 - ah.ps1 deals
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

$L = Get-Latest; $idx = Get-Index
if ($idx.Count -eq 0) { throw 'No item index - run: ah.ps1 index' }
"snapshot $(LocalT $L.snapshotUnix) local. Buy-and-vendor = units listed below vendor sell price (profit after buying, no AH cut)."
$vend = foreach ($p in $L.items.PSObject.Properties) {
    $e = $idx[$p.Name]; if (-not $e -or -not $e.sell) { continue }
    $sell = [double]$e.sell; $units = 0; $profit = 0
    foreach ($lv in ($p.Value.ladder -split ',')) { $pq = $lv.Split(':'); if ([double]$pq[0] -lt $sell) { $units += [int]$pq[1]; $profit += ([double]$sell - [double]$pq[0]) * [int]$pq[1] } }
    if ($units -gt 0) { [pscustomobject]@{ id = [int]$p.Name; name = $e.n; min = Fmt $p.Value.min; vendor = Fmt $sell; units = $units; profit = $profit } }
}
$vend | Sort-Object profit -Descending | Select-Object -First $Top id, name, min, vendor, units, @{ n = 'profit'; e = { Fmt $_.profit } } | Out-Rows
'Cheap lots: min < 60% of p25 (possible underpriced listings or a single dumped lot):'
$cheap = foreach ($p in $L.items.PSObject.Properties) { $m = $p.Value
    if ($m.n -ge 3 -and [double]$m.p25 -gt 0 -and [double]$m.min -lt 0.6 * [double]$m.p25) {
        $first = ($m.ladder -split ',')[0].Split(':')
        [pscustomobject]@{ id = [int]$p.Name; name = Name $p.Name; min = Fmt $m.min; p25 = Fmt $m.p25; med = Fmt $m.med; qtyAtMin = [int]$first[1]; gain = ([double]$m.p25 * $AhKeep - [double]$m.min) * [int]$first[1] } } }
$cheap | Sort-Object gain -Descending | Select-Object -First $Top id, name, min, p25, med, qtyAtMin, @{ n = 'resell@p25'; e = { Fmt $_.gain } } | Out-Rows
