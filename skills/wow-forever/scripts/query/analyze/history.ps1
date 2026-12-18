# history.ps1 - 3-hour listing trend and estimated sales (API hourly history, history\sales) and the flags built on them.
# Part of analyze.ps1: only functions, every one gets the context $ctx as its first parameter (see the header of analyze.ps1). ASCII only.

# Reads the history of every item the reports can ask about: recipe outputs and reagents, the catalog (Add-Catalog), what is owned (Add-Costs).
function Add-History($ctx) {
    # 3-hour trend (API hourly history): series[id][time] = [min, qty]; sAt[h] = the snapshot time closest to h hours ago
    $ctx.series = @{}; $ctx.sAt = @{}; $ctx.trendCache = @{}
    # estimated sales (cloud collector, diff.ps1 in the data repo) per window: 2sc = the last 2 API snapshots, then 7 h, 24 h, 7 days
    # salesBy[window][id] = [units sold, copper paid]; salesCov[window] = snapshots (2sc) or hours of data the window really has
    $wins = [ordered]@{ '2sc' = 0; '7h' = 7; '24h' = 24; '7d' = 168 }
    $ctx.salesBy = @{}; $ctx.salesCov = @{}; foreach ($w in $wins.Keys) { $ctx.salesBy[$w] = @{}; $ctx.salesCov[$w] = 0 }
    $histT = $ctx.histT; if (-not $histT) { return }

    $want = @{}; if ($ctx.catWant) { foreach ($k in $ctx.catWant.Keys) { $want[$k] = $true } }
    foreach ($c in $ctx.db['chars'].Values) { foreach ($p in $c['professions'].Values) { foreach ($r in $p['recipes'].Values) {
        if ($r['output']) { $want[[string][int]$r['output']] = $true }
        foreach ($rg in $r['reagents'].Values) { $want[[string][int]$rg['id']] = $true } } } }
    if ($ctx.owned) { foreach ($k in $ctx.owned.Keys) { $want[[string]$k] = $true } }   # -Inventory: sales of what is in the bags

    $snapTs = @{}; $from = $histT - 4 * 3600; $upTo = $histT - 600
    $files = Get-ChildItem (Join-Path $ctx.ahData 'history\hourly') -Filter *.csv -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 2
    foreach ($f in $files) { foreach ($v in [WfCsv]::Rows($f.FullName, $want, $from, $upTo, $snapTs)) {
        $id = $v[1]; if (-not $ctx.series[$id]) { $ctx.series[$id] = @{} }
        $ctx.series[$id][[long]$v[0]] = [double[]]@([double]$v[2], [double]$v[5]) } }
    foreach ($h in 3, 2, 1) { $hT = $histT - 3600 * $h; $best = $null; $bd = 1500
        foreach ($t in $snapTs.Keys) { $d = [Math]::Abs($t - $hT); if ($d -le $bd) { $bd = $d; $best = $t } }
        if ($best) { $ctx.sAt[$h] = $best } }

    $from7d = $histT - 168 * 3600 + 600; $salesTo = $histT + 600; $recs = New-Object System.Collections.Generic.List[object]; $saleTs = @{}
    foreach ($f in (Get-ChildItem (Join-Path $ctx.ahData 'history\sales') -Filter *.csv -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 9)) {
        foreach ($v in [WfCsv]::Rows($f.FullName, $want, $from7d, $salesTo, $saleTs)) { $recs.Add(@([long]$v[0], $v[1], [double]$v[3], [double]$v[4])) } }
    $times = @($saleTs.Keys | Sort-Object -Descending)
    if ($times.Count) {
        $cut = @{}; foreach ($w in $wins.Keys) {
            $cut[$w] = if ($wins[$w]) { $histT - $wins[$w] * 3600 + 600 } else { $times[[Math]::Min(1, $times.Count - 1)] }
            $in = @($times | Where-Object { $_ -ge $cut[$w] })
            $ctx.salesCov[$w] = if ($wins[$w]) { @($in | ForEach-Object { [math]::Floor($_ / 3600) } | Select-Object -Unique).Count } else { $in.Count } }
        foreach ($x in $recs) { foreach ($w in $wins.Keys) { if ($x[0] -lt $cut[$w]) { continue }
            $a = $ctx.salesBy[$w][$x[1]]; if (-not $a) { $a = New-Object double[] 2; $ctx.salesBy[$w][$x[1]] = $a }
            $a[0] += $x[2]; $a[1] += $x[3] } }
    }
}

function Trend($ctx, $id) {   # listed qty ~3h,2h,1h ago and now; FLOOD; drop from the 3h max
    $id = [string]$id; if ($ctx.trendCache.ContainsKey($id)) { return $ctx.trendCache[$id] }
    $res = $null
    if ($ctx.sAt.Count) {
        $m = $ctx.mItems[$id]; $qNow = if ($m) { [double]$m['q'] } else { 0.0 }; $pNow = if ($m) { [double]$m['min'] } else { $null }
        $qs = @(); $p0 = $null; $ser = $ctx.series[$id]
        foreach ($h in 3, 2, 1) { if (-not $ctx.sAt.ContainsKey($h)) { continue }
            $e = if ($ser) { $ser[$ctx.sAt[$h]] } else { $null }
            $qs += $(if ($e) { $e[1] } else { 0.0 }); if ($e -and $null -eq $p0) { $p0 = $e[0] } }
        $lo = ($qs | Measure-Object -Minimum).Minimum; $hi = ($qs | Measure-Object -Maximum).Maximum
        $res = @{ txt = ((@($qs) + $qNow | ForEach-Object { [int]$_ }) -join '>') + $(if ($p0 -and $pNow) { ' p' + (Pct $pNow $p0) } else { '' })
                  flood = ($qNow -gt 2 * $lo -and $qNow - $lo -ge 5)
                  drop = $(if ($hi -gt 0) { ($hi - $qNow) / $hi } else { 0.0 }); q = $qNow }
    }
    $ctx.trendCache[$id] = $res; $res }
function SoldTxt($ctx, $id, $w) {   # estimated units sold in window $w ('' without sales data)
    if (-not $id -or -not $ctx.salesCov[$w]) { return '' }; $a = $ctx.salesBy[$w][[string]$id]
    if (-not $a -or $a[0] -le 0) { return '0' }; [string][int]$a[0] }
function SoldAvg($ctx, $id) {   # avg price that really sold: 24 h, else 7 d
    if (-not $id) { return '' }
    foreach ($w in '24h', '7d') { $a = $ctx.salesBy[$w][[string]$id]; if ($a -and $a[0] -gt 0) { return Fmt ($a[1] / $a[0]) } }; '' }
function SalesCols($ctx, $id) {   # the sales columns every table shows, always all of them in this order ('' without an id or data)
    [ordered]@{ s2h = SoldTxt $ctx $id '2sc'; s7h = SoldTxt $ctx $id '7h'; s24h = SoldTxt $ctx $id '24h'; s7d = SoldTxt $ctx $id '7d'; 'sold@' = SoldAvg $ctx $id } }
function JoinRow {   # one table row from several ordered parts, keys in the given order: JoinRow $a (SalesCols $ctx $id) $b
    $o = [ordered]@{}; foreach ($p in $args) { if ($p) { foreach ($k in $p.Keys) { $o[$k] = $p[$k] } } }; [pscustomobject]$o }
function SalesCovTxt($ctx) {   # how much data each window really has
    $c = $ctx.salesCov; if (-not $c['2sc']) { return 'no sales data yet' }
    "s2h=last $($c['2sc']) hourly snapshots, s7h=$($c['7h'])h, s24h=$($c['24h'])h, s7d=$($c['7d'])h of data" }
function SalesFlags($ctx, $id, $si) {   # NO-SALES: listed but nothing sold for 6+ h; ASK>SOLD: AH min 25%+ above what really sold
    $hours = $ctx.salesCov['24h']
    if (-not $hours -or -not $si -or $si.src -eq 'Auct') { return @() }
    $a = $ctx.salesBy['24h'][[string]$id]; $f = @()
    if ((-not $a -or $a[0] -le 0) -and $hours -ge 6 -and $si.n -ge 3) { $f += 'NO-SALES' }
    if ($a -and $a[0] -ge 2 -and $si.price -gt 1.25 * ($a[1] / $a[0])) { $f += "ASK>SOLD($(Fmt ($a[1] / $a[0])))" }
    $f }
function RealSell($ctx, $id, $si) {   # unit price to expect: min(AH min, avg really sold); one sold unit is not enough to lower it
    if (-not $si) { return $null }; $p = $si.price
    foreach ($w in '24h', '7d') { $a = $ctx.salesBy[$w][[string]$id]; if ($a -and $a[0] -gt 0) { if ($a[0] -ge 2 -and $a[1] / $a[0] -lt $p) { $p = $a[1] / $a[0] }; break } }
    $p }
function OutputFlags($ctx, $oid, $si, $tr) {   # flags about the market of a crafted item (report and -Plan)
    $f = @()
    if ($si -and $si.med -and $si.price -lt 0.7 * $si.med) { $f += 'min<<median' }
    if ($si -and $si.n -eq 1) { $f += '1-listing' }
    if ($tr -and $tr.flood -and $si -and $si.src -eq 'API') { $f += 'FLOOD' }
    if ($oid) { $f += @(SalesFlags $ctx $oid $si) }
    $f }
function LowTxt($ctx, $id, $need) {   # AH reagent that is scarce: < 10x the need listed, or < 100x and qty fell >= 40% from the 3h max
    $m = $ctx.mItems[[string]$id]; if (-not $m) { return $null }
    $q = [double]$m['q']; $tr = Trend $ctx $id; $fell = $tr -and $tr.drop -ge 0.4 -and $q -lt 100 * $need
    if ($fell -or $q -lt 10 * $need) { "$(Name $ctx $id) $([int]$q)" + $(if ($fell) { "(-{0:0}%/3h)" -f (100 * $tr.drop) } else { '' }) } }
