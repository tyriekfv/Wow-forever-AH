# Copies every in-game market scan held by the CraftAdvisor addon (market.latest + market.older) into
# <dataDir>\game-scans\ (full scan files + monthly price/seller history CSVs; see Save-GameScans in common.ps1).
# The addon keeps only its last few scans, so this should run after each Reload: analyze.ps1 does the
# same on every start. Cheap when nothing changed (checks the file time first).
# Usage: archive-scans.ps1 [-Settings path] [-Force]
param([string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'), [switch]$Force)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\lib\common.ps1')
$cfg = Get-WfSettings $Settings
$sv = Find-CraftAdvisorFile $cfg.wowPath
if (-not $sv) { 'no CraftAdvisor data yet'; return }
$dir = Get-GameScanDir $cfg.dataDir
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$stampPath = Join-Path $dir 'lastfile.txt'   # path|LastWriteTimeUtc ticks of the file archived last
$stamp = "$($sv.FullName)|$($sv.LastWriteTimeUtc.Ticks)"
if (-not $Force -and (Test-Path $stampPath) -and ([IO.File]::ReadAllText($stampPath).Trim() -eq $stamp)) { 'game scans: nothing new'; return }
$db = Read-LuaSavedVar $sv.FullName 'CraftAdvisorDB'
if ($db -isnot [Collections.IDictionary]) { 'no CraftAdvisorDB in the file'; return }
$out = @(Save-GameScans $db $cfg)
[IO.File]::WriteAllText($stampPath, $stamp)
if ($out.Count) { $out } else { 'game scans: nothing new' }
