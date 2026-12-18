# common.ps1 - data paths, latest snapshot, item index, name resolution, history readers.
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

$cfg = Get-WfSettings $Settings
$dataDir = $cfg.dataDir
$indexPath = Join-Path $dataDir 'items.json'
$hourDir = Join-Path $dataDir 'history\hourly'
$dayDir = Join-Path $dataDir 'history\daily'

$script:latest = $null
function Get-Latest {
    if (-not $script:latest) {
        $p = Join-Path $dataDir 'latest.json'
        if (-not (Test-Path $p)) { throw 'No latest.json - run scripts\data\sync.ps1 first.' }
        $script:latest = Get-Content $p -Raw | ConvertFrom-Json
    }
    $script:latest
}
function Get-Mkt($id) { (Get-Latest).items.PSObject.Properties[[string]$id].Value }

$script:index = $null
function Get-Index {
    if ($null -eq $script:index) {
        $script:index = @{}
        if (Test-Path $indexPath) {
            foreach ($p in (Get-Content $indexPath -Raw | ConvertFrom-Json).PSObject.Properties) { $script:index[$p.Name] = $p.Value }
        } elseif ($Command -ne 'index') {
            Write-Host 'No item index (items.json) yet - run scripts\data\sync.ps1; names show as #id until then.'
        }
    }
    $script:index
}
function Name($id) { $e = (Get-Index)[[string]$id]; if ($e -and $e.n) { $e.n } else { "#$id" } }

function Resolve-Item([string]$q) {
    if ($q -match '^\d+$') { return @([int]$q) }
    $idx = Get-Index
    if ($idx.Count -eq 0) { throw "No item index - run: ah.ps1 index" }
    $exact = @($idx.Keys | Where-Object { $idx[$_].n -and $idx[$_].n -eq $q })
    if ($exact.Count) { return @($exact | ForEach-Object { [int]$_ }) }
    $part = @($idx.Keys | Where-Object { $idx[$_].n -and $idx[$_].n -like "*$q*" })
    if ($part.Count -eq 1) { return @([int]$part[0]) }
    if ($part.Count -eq 0) { throw "no item matches '$q' (try: ah.ps1 find <part of name>)" }
    # short hint: items currently on the AH first (by qty), then the rest
    $ranked = $part | Sort-Object @{ e = { $m = Get-Mkt $_; if ($m) { [int]$m.q } else { -1 } }; Descending = $true }, @{ e = { $idx[$_].n.Length } }
    $list = ($ranked | Select-Object -First 6 | ForEach-Object { "$_ $($idx[$_].n)" }) -join '; '
    $more = if ($part.Count -gt 6) { "; +$($part.Count - 6) more" } else { '' }
    throw "'$q' is ambiguous: $list$more - use an id or the exact name"
}

# hourly history rows for given ids: returns hashtable id -> list of [time,min,p25,med,qty,listings]
function Get-HourlyRows([int[]]$ids, [int]$days) {
    $want = @{}; foreach ($i in $ids) { $want[[string]$i] = New-Object System.Collections.Generic.List[object] }
    $cut = (Get-Date).Date.AddDays(-$days)
    foreach ($f in (Get-ChildItem $hourDir -Filter '*.csv' -ErrorAction SilentlyContinue | Where-Object { [datetime]::ParseExact($_.BaseName, 'yyyy-MM-dd', $null) -ge $cut } | Sort-Object Name)) {
        foreach ($line in [IO.File]::ReadLines($f.FullName)) {
            $c1 = $line.IndexOf(','); if ($c1 -lt 0) { continue }
            $c2 = $line.IndexOf(',', $c1 + 1); if ($c2 -lt 0) { continue }
            $id = $line.Substring($c1 + 1, $c2 - $c1 - 1)
            if ($want.ContainsKey($id)) { $want[$id].Add($line.Split(',')) }
        }
    }
    $want
}

# all items at one snapshot time closest to $target (unix): id -> [min,p25,med,qty,listings]
function Get-SnapshotAt([long]$target) {
    $files = @(Get-ChildItem $hourDir -Filter '*.csv' -ErrorAction SilentlyContinue | Sort-Object Name)
    # a day file holds the snapshots of one UTC day, so the closest one is in the files around the target day
    $day = [DateTimeOffset]::FromUnixTimeSeconds($target).UtcDateTime.Date
    $near = @($files | Where-Object { [Math]::Abs(([datetime]::ParseExact($_.BaseName, 'yyyy-MM-dd', $null) - $day).TotalDays) -le 1 })
    if (-not $near.Count) { $near = $files }
    $times = @{}
    foreach ($f in $near) { $null = [WfCsv]::Rows($f.FullName, @{}, 0, [long]::MaxValue, $times) }   # no ids: only collects the times
    if ($times.Count -eq 0) { return $null }
    $best = [long]($times.Keys | Sort-Object { [Math]::Abs($_ - $target) } | Select-Object -First 1)
    $res = @{}
    foreach ($f in $near) { foreach ($p in [WfCsv]::Rows($f.FullName, $null, $best, $best, $null)) { $res[$p[1]] = $p } }
    @{ time = $best; items = $res }
}
