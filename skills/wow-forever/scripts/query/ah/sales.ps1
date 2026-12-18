# sales.ps1 - ah.ps1 sales [<item>]
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

# estimates made by the cloud collector (wow-forever-data repo, collector\diff.ps1; rules in its header and reference.md)
$sDir = Join-Path $dataDir 'history\sales'
$files = @(Get-ChildItem $sDir -Filter '*.csv' -ErrorAction SilentlyContinue | Sort-Object Name)
if (-not $files) { throw 'No sales data yet - run scripts\data\sync.ps1.' }
$legend = 'sold = most likely bought (estimate; certain = commodity lot shrank); cancel = vanished early while a cheaper lot stayed; ended = vanished near expiry (expired or sold); new = units posted'
if ($Args2) {
    $id = (Resolve-Item ($Args2 -join ' '))[0]
    $cut = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Days * 86400
    $times = @{}; $mine = @{}
    foreach ($f in $files) { foreach ($line in [IO.File]::ReadLines($f.FullName)) {
        $c1 = $line.IndexOf(','); if ($c1 -lt 1 -or $line[0] -eq 't') { continue }
        $t = [long]$line.Substring(0, $c1); if ($t -lt $cut) { continue }
        $hr = [long]([math]::Floor($t / 3600)); $times[$hr] = $t
        $c2 = $line.IndexOf(',', $c1 + 1)
        if ($line.Substring($c1 + 1, $c2 - $c1 - 1) -eq [string]$id) { $mine[$hr] = $line.Split(',') } } }
    "$(Name $id) ($id): estimated sales per snapshot, local time. $legend"
    if ($Days -gt [int]$cfg.historyHourlyDays) {
        $d = Get-ChildItem (Join-Path $dataDir 'history\sales-daily') -Filter '*.csv' -ErrorAction SilentlyContinue | Select-String -Pattern "^[^,]+,$id," | ForEach-Object { $_.Line.Split(',') }
        if ($d) { 'daily:'; $d | Select-Object -Last $Days | ForEach-Object { [pscustomobject][ordered]@{ date = $_[0]; sold = [double]$_[2]
            avg = if ([double]$_[2]) { Fmt ([double]$_[3] / [double]$_[2]) } else { '' }; certain = $_[4]; cancel = $_[5]; ended = $_[6]; new = $_[7] } } | Out-Rows } }
    $tot = New-Object double[] 6
    $rows = foreach ($hr in ($times.Keys | Sort-Object)) { $v = $mine[$hr]
        if ($v) { for ($k = 0; $k -lt 6; $k++) { $tot[$k] += [double]$v[3 + $k] } }
        [pscustomobject][ordered]@{ time = LocalT $times[$hr]; sold = if ($v) { [double]$v[3] } else { 0 }
            avg = if ($v -and [double]$v[3]) { Fmt ([double]$v[4] / [double]$v[3]) } else { '' }
            certain = if ($v) { [double]$v[5] } else { 0 }; cancel = if ($v) { [double]$v[6] } else { 0 }
            ended = if ($v) { [double]$v[7] } else { 0 }; new = if ($v) { [double]$v[8] } else { 0 } } }
    $rows | Out-Rows
    $m = Get-Mkt $id
    "total over $($times.Count) snapshot(s): sold ~$($tot[0])" + $(if ($tot[0]) { " at avg $(Fmt ($tot[1] / $tot[0]))" } else { '' }) +
        ", certain $($tot[2]), cancelled $($tot[3]), ended $($tot[4]), posted $($tot[5]); listed now: " + $(if ($m) { "$($m.q) at min $(Fmt $m.min)" } else { 'none' })
} else {
    $cut = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Hours * 3600 - 600
    $agg = @{}; $times = @{}
    foreach ($f in ($files | Select-Object -Last ([math]::Ceiling($Hours / 24) + 1))) { foreach ($line in [IO.File]::ReadLines($f.FullName)) {
        if ($line[0] -eq 't') { continue }; $v = $line.Split(','); if ([long]$v[0] -lt $cut) { continue }
        $times[[math]::Floor([long]$v[0] / 3600)] = 1
        $a = $agg[$v[1]]; if (-not $a) { $a = New-Object double[] 5; $agg[$v[1]] = $a }
        $a[0] += [double]$v[3]; $a[1] += [double]$v[4]; $a[2] += [double]$v[5]; $a[3] += [double]$v[6]; $a[4] += [double]$v[8] } }
    $cls = if ($Class) { Get-Index } else { $null }
    "Top items by estimated sold value over the last $Hours h ($($times.Count) snapshot(s))$(if ($Class) { ", class ~ $Class" }). $legend"
    $agg.Keys | Where-Object { $agg[$_][0] -gt 0 -and (-not $Class -or ($cls[$_] -and "$($cls[$_].c)/$($cls[$_].s)" -like "*$Class*")) } |
        Sort-Object { $agg[$_][1] } -Descending | Select-Object -First $Top | ForEach-Object { $a = $agg[$_]; $m = Get-Mkt $_
            [pscustomobject][ordered]@{ id = [int]$_; name = Name $_; sold = $a[0]; avg = Fmt ($a[1] / $a[0]); value = Fmt $a[1]; certain = $a[2]; cancel = $a[3]; posted = $a[4]
                listed = if ($m) { $m.q } else { 0 }; min = if ($m) { Fmt $m.min } else { '-' } } } | Out-Rows
}
