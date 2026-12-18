# top.ps1 - ah.ps1 top [-By ...] [-Class ...]
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

$L = Get-Latest; $idx = Get-Index
$rows = foreach ($p in $L.items.PSObject.Properties) { $m = $p.Value; $e = $idx[$p.Name]
    if ($Class -and -not ($e -and ("$($e.c)/$($e.s)" -like "*$Class*"))) { continue }
    [pscustomobject]@{ id = [int]$p.Name; name = Name $p.Name; class = if ($e) { "$($e.c)/$($e.s)" } else { '?' }; min = [double]$m.min; med = [double]$m.med; qty = [int]$m.q; listings = [int]$m.n; value = [double]$m.med * [int]$m.q } }
"snapshot $(LocalT $L.snapshotUnix) local; by $By$(if ($Class) { ", class ~ $Class" })"
$rows | Sort-Object $By -Descending | Select-Object -First $Top id, name, class, @{ n = 'min'; e = { Fmt $_.min } }, @{ n = 'median'; e = { Fmt $_.med } }, qty, listings, @{ n = 'value~'; e = { Fmt $_.value } } | Out-Rows
