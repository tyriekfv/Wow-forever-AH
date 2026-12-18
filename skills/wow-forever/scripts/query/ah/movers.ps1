# movers.ps1 - ah.ps1 movers [-Hours N]
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

$L = Get-Latest; $now = [long]$L.snapshotUnix
$old = Get-SnapshotAt ($now - $Hours * 3600)
if (-not $old -or $old.time -eq $now) { "Not enough history for $Hours h yet (need an older snapshot)."; return }
"Changes $(LocalT $old.time) -> $(LocalT $now) local, ranked by p25 (robust to single odd lots);"
"only markets worth >= $(Fmt $MinValue) (med x qty) with >= 5 listings at both times"
$rows = foreach ($p in $L.items.PSObject.Properties) {
    $m = $p.Value; $o = $old.items[$p.Name]
    if (-not $o -or [double]$o[3] -le 0) { continue }
    if ([double]$m.med * [double]$m.q -lt $MinValue -or [int]$m.n -lt 5 -or [int]$o[6] -lt 5) { continue }
    [pscustomobject]@{ id = [int]$p.Name; name = Name $p.Name; p25Old = [double]$o[3]; p25 = [double]$m.p25; minOld = [double]$o[2]; min = [double]$m.min
        qtyOld = [int]$o[5]; qty = [int]$m.q; d = ([double]$m.p25 - [double]$o[3]) / [double]$o[3] }
}
$fmt = { $_ | Select-Object id, name, @{ n = 'p25'; e = { "$(Fmt $_.p25Old) -> $(Fmt $_.p25)" } }, @{ n = 'dP25'; e = { '{0:+0;-0}%' -f ($_.d * 100) } },
    @{ n = 'min'; e = { "$(Fmt $_.minOld) -> $(Fmt $_.min)" } }, @{ n = 'qty'; e = { "$($_.qtyOld) -> $($_.qty)" } } }
'UP:'; $rows | Where-Object { $_.d -gt 0 } | Sort-Object d -Descending | Select-Object -First ([Math]::Ceiling($Top / 2)) | ForEach-Object $fmt | Out-Rows
'DOWN:'; $rows | Where-Object { $_.d -lt 0 } | Sort-Object d | Select-Object -First ([Math]::Ceiling($Top / 2)) | ForEach-Object $fmt | Out-Rows
