# sync.ps1 - download the auction house data that the collector of github.com/<cloud.repo> publishes every hour
# (EU auction house 113) as assets of a GitHub release (settings cloud.repo / cloud.tag): manifest.json + one
# gzipped asset per data file. Downloads only the files whose hash changed since the last sync.
# No API key, no GitHub account needed (public release). analyze -Refresh runs it; run it before an analysis.
#
# Synced: latest.json, items.json (merged: names this PC learned in game are kept), history\*.
# Never touched: game-scans\ (in-game scans), CraftAdvisor data, settings.
# Usage: sync.ps1 [-Settings path] [-Force]
param(
    [string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'),
    [switch]$Force   # check the cloud even when the local snapshot is < 1 h old
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

. (Join-Path $PSScriptRoot '..\lib\common.ps1')
$cfg = Get-WfSettings $Settings
if (-not $cfg.cloud.repo) { Write-Output 'sync: cloud AH data is off (settings cloud.repo is empty) - prices come from TSM and the in-game scans'; exit 0 }
$dataDir = $cfg.dataDir
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
function Write-Log($msg) {
    $line = "{0:yyyy-MM-dd HH:mm:ss}  sync: {1}" -f (Get-Date), $msg
    Write-Output $line
    Add-Content -Path (Join-Path $dataDir 'fetch.log') -Value $line -Encoding UTF8
}
$lock = Enter-WfLock   # two analyze -Refresh at once must not write the same files

# ---------- leftovers of the local collector (removed in 2.0.0) ----------
if ($cfg.PSObject.Properties['dataSource'] -and $cfg.dataSource -eq 'local') {
    Write-Log 'note: settings.json says dataSource = local, but local collection was removed in 2.0.0 - the data now always comes from the cloud (EU auction house 113); the key is ignored'
}
$rawDir = Join-Path $dataDir 'raw'
if (Test-Path $rawDir) { Remove-Item $rawDir -Recurse -Force; Write-Log 'removed raw\ (API snapshots of the old local collector)' }
foreach ($f in 'state.json', 'sales-state.json') { $p = Join-Path $dataDir $f; if (Test-Path $p) { Remove-Item $p -Force } }

# ---------- recipe catalog: its GitHub sources are checked at most once a day, a new game build rebuilds it ----------
$catOut = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'catalog.ps1') -Settings $Settings -Update | ForEach-Object { "$_" })
if ($catOut.Count -and $catOut[-1] -notlike 'CATALOG: up to date*') { Write-Log $catOut[-1] }

# ---------- skip the network while the snapshot we have is still the newest ----------
$haveUnix = Get-WfSnapshotUnix $dataDir
if (-not $Force -and $haveUnix) {
    $due = [DateTimeOffset]::FromUnixTimeSeconds($haveUnix).AddMinutes(60)
    if ([DateTimeOffset]::UtcNow -lt $due) {
        Write-Log ("snapshot {0:HH:mm} is the newest; next one is due at about {1:HH:mm} (+ a few minutes for the cloud job) - not checking" -f
            [DateTimeOffset]::FromUnixTimeSeconds($haveUnix).LocalDateTime, $due.LocalDateTime)
        return
    }
}

# ---------- manifest ----------
$base = "https://github.com/$($cfg.cloud.repo)/releases/download/$($cfg.cloud.tag)"
$client = New-Object System.Net.Http.HttpClient
$client.Timeout = [TimeSpan]::FromMinutes(5)
$client.DefaultRequestHeaders.Add('User-Agent', 'wow-forever-sync')
$client.DefaultRequestHeaders.Add('Cache-Control', 'no-cache')
$client.DefaultRequestHeaders.Add('Accept', '*/*')   # without an Accept header github.com answers 404
function Get-Bytes([string]$asset) {
    $r = $client.GetAsync("$base/$asset").Result
    if ($r.StatusCode -eq [System.Net.HttpStatusCode]::NotFound) { return $null }
    if (-not $r.IsSuccessStatusCode) { throw "HTTP $([int]$r.StatusCode) for $asset" }
    , $r.Content.ReadAsByteArrayAsync().Result   # leading comma: return the byte[] whole, not unrolled into the pipeline
}
try { $mb = Get-Bytes 'manifest.json' } catch { Write-Log "can't reach $base ($($_.Exception.InnerException.Message)$($_.Exception.Message))"; exit 1 }
if (-not $mb) { Write-Log "no data published at $base (cloud.repo / cloud.tag in settings.json?)"; exit 1 }
$man = [Text.Encoding]::UTF8.GetString($mb) | ConvertFrom-Json
if ([int]$man.v -ne 1) { Write-Log "the cloud publishes data format v$($man.v), this skill reads v1 - update the plugin (/plugin marketplace update)"; exit 1 }

# ---------- what changed since the last sync ----------
$statePath = Join-Path $dataDir 'cloud-state.json'   # path -> hash of the cloud file this PC has
$state = @{}
if (Test-Path $statePath) { (Get-Content $statePath -Raw | ConvertFrom-Json).files.PSObject.Properties | ForEach-Object { $state[$_.Name] = $_.Value } }
$files = @($man.files | Where-Object { -not $_.c })   # c = 1: the collector's own state, not for clients
$todo = @($files | Where-Object { $state[$_.p] -ne $_.h -or -not (Test-Path (Join-Path $dataDir $_.p)) })
# latest.json last: analyze sees the new snapshot only once everything else is in place
$todo = @($todo | Where-Object { $_.p -ne 'latest.json' }) + @($todo | Where-Object { $_.p -eq 'latest.json' })

function Get-Sha([byte[]]$b) { $s = [Security.Cryptography.SHA256]::Create(); try { ([BitConverter]::ToString($s.ComputeHash($b)) -replace '-').ToLower() } finally { $s.Dispose() } }
function Expand-Gzip([byte[]]$b) {
    $in = New-Object IO.MemoryStream(, $b); $gz = New-Object IO.Compression.GZipStream($in, [IO.Compression.CompressionMode]::Decompress)
    $out = New-Object IO.MemoryStream; try { $gz.CopyTo($out); , $out.ToArray() } finally { $gz.Dispose() }
}
# items.json: the cloud index + every name this PC has that the cloud lacks (names CraftAdvisor saw in game)
function Merge-Items([byte[]]$cloudBytes, [string]$path) {
    if (-not (Test-Path $path)) { return , $cloudBytes }
    $loc = Get-Content $path -Raw | ConvertFrom-Json
    $idx = [Text.Encoding]::UTF8.GetString($cloudBytes).TrimStart([char]0xFEFF) | ConvertFrom-Json
    $n = 0
    foreach ($p in $loc.PSObject.Properties) {
        if (-not $p.Value.n) { continue }
        $c = $idx.PSObject.Properties[$p.Name]
        if ($c -and $c.Value.n) { continue }
        $idx | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force; $n++
    }
    if ($n -eq 0) { return , $cloudBytes }
    $script:mergeNote = "items.json: kept $n local names the cloud index doesn't have"   # logged by the caller: output here would join the return value
    # with a BOM, like Set-Content -Encoding UTF8 (PowerShell 5.1 reads BOM-less files as ANSI)
    $ms = New-Object IO.MemoryStream; $ms.Write([byte[]](0xEF, 0xBB, 0xBF), 0, 3)
    $b = [Text.Encoding]::UTF8.GetBytes(($idx | ConvertTo-Json -Depth 3 -Compress)); $ms.Write($b, 0, $b.Length)
    , $ms.ToArray()
}

$got = 0; $bytesIn = 0
foreach ($f in $todo) {
    $dst = Join-Path $dataDir $f.p
    $data = $null
    for ($try = 1; $try -le 3 -and -not $data; $try++) {
        # the job may be replacing this asset right now: a missing asset or a wrong hash -> wait and retry
        $b = Get-Bytes $f.a
        if ($b) {
            $raw = if ($f.a -like '*.gz' -and $f.p -notlike '*.gz') { Expand-Gzip $b } else { $b }
            if ((Get-Sha $raw) -eq $f.h) { $data = $raw; $bytesIn += $b.Length }
        }
        if (-not $data -and $try -lt 3) { Start-Sleep -Seconds 10 }
    }
    if (-not $data) { Write-Log "$($f.p): download failed or changed during the download - try again in a few minutes"; exit 1 }
    New-Item -ItemType Directory -Force -Path (Split-Path $dst) | Out-Null
    if ($f.p -eq 'items.json') { $script:mergeNote = $null; $data = Merge-Items $data $dst; if ($script:mergeNote) { Write-Log $script:mergeNote } }
    $tmp = "$dst.tmp"; [IO.File]::WriteAllBytes($tmp, $data); Move-Item $tmp $dst -Force
    $state[$f.p] = $f.h; $got++
}

# files the cloud dropped (old hourly days compacted into daily): drop them here too, but only ones that came from the cloud
$inMan = @{}; foreach ($f in $files) { $inMan[$f.p] = $true }
foreach ($p in @($state.Keys)) {
    if ($inMan[$p]) { continue }
    $lp = Join-Path $dataDir $p
    if (Test-Path $lp) { Remove-Item $lp -Force }
    $state.Remove($p)
}
[ordered]@{ repo = $cfg.cloud.repo; snapshotUnix = $man.snapshotUnix; synced = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); files = $state } |
    ConvertTo-Json -Depth 3 | Set-Content $statePath -Encoding UTF8

# names CraftAdvisor saw in game
if ($todo | Where-Object { $_.p -eq 'items.json' }) {
    try { $null = & (Join-Path $PSScriptRoot '..\query\ah.ps1') index -Settings $Settings } catch { Write-Log "item index (game names) failed: $_" }
}

$snap = [DateTimeOffset]::FromUnixTimeSeconds([long]$man.snapshotUnix).LocalDateTime
if ($got -eq 0) {
    $age = ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$man.snapshotUnix) / 3600
    if ($age -gt 2) { Write-Log ("the cloud has not updated for {0:N0} h (newest snapshot {1:dd.MM HH:mm}) - the collector of {2} is not running: check its Actions page and the cron-job.org trigger" -f $age, $snap, $cfg.cloud.repo) }
    else { Write-Log ("no newer snapshot in the cloud yet (have {0:dd.MM HH:mm}; the job publishes a few minutes after :22 UTC)" -f $snap) }
}
else { Write-Log ("snapshot {0:dd.MM HH:mm}: {1} file(s) updated, {2:N1} MB downloaded" -f $snap, $got, ($bytesIn / 1MB)) }
