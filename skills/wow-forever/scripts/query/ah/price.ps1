# price.ps1 - ah.ps1 price <item> [<item> ...]
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

if (-not $Args2) { throw 'Usage: ah.ps1 price <item> [<item> ...]' }
# resolve each query separately: one bad name must not hide the others
$ids = @(); $problems = @()
foreach ($a in $Args2) {
    $parts = if ($a -match '^[\d,\s]+$') { $a -split '[,\s]+' } else { $a -split ',' }   # "1,2 3" or "Name A,Name B"
    foreach ($x in $parts) { if ($x.Trim()) {
        try { $ids += Resolve-Item $x.Trim() } catch { $problems += "  ? $($_.Exception.Message)" } } } }
if ($ids.Count -eq 0) { $problems; return }
$L = Get-Latest; $now = [long]$L.snapshotUnix
$hist = Get-HourlyRows $ids 2
"snapshot $(LocalT $now) local"
$rows = foreach ($id in $ids) {
    $m = Get-Mkt $id; $h = $hist[[string]$id]
    $h1 = $h | Where-Object { [long]$_[0] -le $now - 3000 } | Select-Object -Last 1
    $h24 = $h | Where-Object { [long]$_[0] -le $now - 23 * 3600 } | Select-Object -Last 1
    $e = (Get-Index)[[string]$id]
    [pscustomobject]@{
        id = $id; name = Name $id
        min = if ($m) { Fmt $m.min } else { 'not listed' }; p25 = if ($m) { Fmt $m.p25 } else { '' }; med = if ($m) { Fmt $m.med } else { '' }
        qty = if ($m) { $m.q } else { 0 }; lots = if ($m) { $m.n } else { 0 }
        'min1h' = if ($m -and $h1) { Pct $m.min $h1[2] } else { '' }; 'qty1h' = if ($m -and $h1) { Pct $m.q $h1[5] } else { '' }
        'min24h' = if ($m -and $h24) { Pct $m.min $h24[2] } else { 'n/a' }; 'qty24h' = if ($m -and $h24) { Pct $m.q $h24[5] } else { 'n/a' }
        vendor = if ($e -and $null -ne $e.sell) { (Fmt $e.sell) + $(if ($e.src -eq 'classic') { '*' } else { '' }) } else { '?' }
    } }
$rows | Out-Rows
if ($problems) { 'not resolved:'; $problems }
