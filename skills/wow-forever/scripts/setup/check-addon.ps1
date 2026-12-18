# check-addon.ps1 - is the CraftAdvisor addon in the game the same as the one in this skill?
# Compares three things:
#   skill     = addon\CraftAdvisor\CraftAdvisor.toc  (## Version) - what the skill ships
#   installed = <wowPath>\Interface\AddOns\CraftAdvisor (## Version + file contents) - what setup copied
#   loaded    = CraftAdvisorDB.addonVersion in SavedVariables - what the game last loaded (written on load,
#               saved on /reload or logout)
# Prints one line starting with "ADDON OK" or "ADDON ACTION:" plus the fix. Never prompts.
# Usage: check-addon.ps1 [-Settings path] [-Quiet]   (-Quiet: print nothing when everything is OK)
param(
    [string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'),
    [switch]$Quiet
)
$ErrorActionPreference = 'Stop'
trap { Write-Output "ADDON CHECK failed: $($_.Exception.Message)"; exit 0 }

$skillAddon = Join-Path $PSScriptRoot '..\..\addon\CraftAdvisor'
function Get-TocVersion($dir) {
    $toc = Join-Path $dir 'CraftAdvisor.toc'
    if (-not (Test-Path $toc)) { return $null }
    $m = Select-String -Path $toc -Pattern '^##\s*Version:\s*(.+?)\s*$' | Select-Object -First 1
    if ($m) { $m.Matches[0].Groups[1].Value } else { '?' }
}
function Get-VerKey($v) { try { [version]($v -replace '[^\d\.]', '') } catch { [version]'0.0' } }

$skillV = Get-TocVersion $skillAddon
if (-not (Test-Path $Settings)) { Write-Output "ADDON ACTION: no settings.json - run setup (scripts\setup\setup.ps1); skill addon v$skillV"; exit 0 }
. (Join-Path $PSScriptRoot '..\lib\common.ps1')
$wow = (Get-WfSettings $Settings).wowPath
$instDir = Join-Path $wow 'Interface\AddOns\CraftAdvisor'
$fix = 'run: powershell -NoProfile -ExecutionPolicy Bypass -File "<skill>\scripts\setup\setup.ps1" -AddonOnly -NonInteractive, then /reload in game'

if (-not (Test-Path $instDir)) { Write-Output "ADDON ACTION: CraftAdvisor is not installed in the game (skill v$skillV) - $fix (first install: restart the client)"; exit 0 }
$instV = Get-TocVersion $instDir

# file contents, including Libs\
$diff = @()
$root = (Resolve-Path $skillAddon).Path
foreach ($f in Get-ChildItem $skillAddon -File -Recurse) {
    $rel = $f.FullName.Substring($root.Length + 1)
    $other = Join-Path $instDir $rel
    if (-not (Test-Path $other)) { $diff += "$rel missing"; continue }
    if ((Get-FileHash $f.FullName).Hash -ne (Get-FileHash $other).Hash) { $diff += $rel }
}

# what the game loaded last
$loadedV = $null; $loadedT = $null
$sv = Find-CraftAdvisorFile $wow
if ($sv) {
    $txt = [IO.File]::ReadAllText($sv.FullName)
    $m = [regex]::Match($txt, '\["addonVersion"\]\s*=\s*"([^"]*)"'); if ($m.Success) { $loadedV = $m.Groups[1].Value }
    $m = [regex]::Match($txt, '\["addonLoaded"\]\s*=\s*(\d+)'); if ($m.Success) { $loadedT = [DateTimeOffset]::FromUnixTimeSeconds([long]$m.Groups[1].Value).LocalDateTime }
}
$loadedTxt = if ($loadedV) { "v$loadedV" + $(if ($loadedT) { " ({0:dd.MM HH:mm})" -f $loadedT } else { '' }) } elseif ($sv) { 'unknown (a build older than 1.1.0)' } else { 'never (no SavedVariables yet)' }
$state = "skill v$skillV, installed v$instV, loaded in game $loadedTxt"

if ((Get-VerKey $instV) -lt (Get-VerKey $skillV)) { Write-Output "ADDON ACTION: game has an older addon ($state) - $fix"; exit 0 }
if ($diff) { Write-Output "ADDON ACTION: installed files differ from the skill ($($diff -join ', ')) at the same version ($state) - $fix (and bump ## Version in the .toc when changing the addon)"; exit 0 }
if (-not $loadedV -or (Get-VerKey $loadedV) -lt (Get-VerKey $instV)) {
    Write-Output "ADDON ACTION: the update is installed but the game hasn't loaded it yet ($state) - /reload in game (the version is saved after the next /reload or logout)"; exit 0 }
if (-not $Quiet) { Write-Output "ADDON OK: $state" }
