# First-time setup (and updates) for the wow-forever skill tools.
#
# Humans:  double-click setup.cmd        - finds the game, installs the addon, settings, profile
# Agents:  powershell -NoProfile -ExecutionPolicy Bypass -File setup.ps1 -NonInteractive [-WowPath <_forever_ folder>]
#          Never prompts. Ends with a "SETUP SUMMARY" block of key=value lines. Exit code 0 = core setup OK,
#          2 = game folder not found (ask the user for it, rerun with -WowPath), 1 = other error.
# Other:   -AddonOnly   just (re)install the CraftAdvisor addon
# AH data needs no setup: it comes ready-made from the cloud collector (scripts\data\sync.ps1).
param([string]$WowPath, [switch]$AddonOnly, [switch]$NonInteractive)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot                                   # scripts\setup
$skill = (Resolve-Path (Join-Path $here '..\..')).Path  # skill root (addon\, *.cmd)
$home2 = Join-Path $env:USERPROFILE 'wow-forever-ah'
$settingsPath = Join-Path $home2 'settings.json'
# no console to type into (agent, CI, redirected stdin) => never prompt
$interactive = -not $NonInteractive -and -not [Console]::IsInputRedirected -and [Environment]::UserInteractive
$summary = [ordered]@{}

function Write-Step($t) { Write-Host ''; Write-Host "== $t" -ForegroundColor Cyan }
function Write-Ok($t) { Write-Host "   OK  $t" -ForegroundColor Green }
function Write-Warn2($t) { Write-Host "   !!  $t" -ForegroundColor Yellow }
function Write-Summary([int]$code) {
    Write-Output ''
    Write-Output 'SETUP SUMMARY'
    foreach ($k in $summary.Keys) { Write-Output "$k=$($summary[$k])" }
    exit $code
}

# ---------- 1. settings ----------
New-Item -ItemType Directory -Force -Path $home2 | Out-Null
if (-not (Test-Path $settingsPath)) {
    Copy-Item (Join-Path $here 'settings.template.json') $settingsPath
    Write-Ok "created $settingsPath"
}
$settingsText = Get-Content $settingsPath -Raw
# the original author's hourly cloud feed is not used: prices come from TSM and the in-game scans
if ($settingsText -match '"repo":\s*"Yborshik/wow-forever-data"') {
    $settingsText = $settingsText -replace '"repo":\s*"Yborshik/wow-forever-data"', '"repo": ""'
    [IO.File]::WriteAllText($settingsPath, $settingsText, (New-Object Text.UTF8Encoding($false)))
    Write-Ok 'cloud AH data switched off in settings.json (prices come from TSM)'
}
$settings = $settingsText | ConvertFrom-Json
$summary.settings = $settingsPath
. (Join-Path $here '..\lib\common.ps1')

# the hourly watcher (ah-watch) is gone since 2.0.0: remove the launcher older versions wrote
$oldLauncher = Join-Path $home2 'ah-watch.cmd'
if (Test-Path $oldLauncher) { Remove-Item $oldLauncher -Force; Write-Ok 'removed the old ah-watch.cmd launcher (no longer needed: analyze -Refresh syncs the data)' }
# craft.cmd ("what to craft now" in Claude Code / Sonnet) doesn't depend on the skill path: copy it as is (UTF-8, no BOM)
$craftSrc = Join-Path $skill 'craft.cmd'
if (Test-Path $craftSrc) { Copy-Item $craftSrc (Join-Path $home2 'craft.cmd') -Force; $summary.craftLauncher = (Join-Path $home2 'craft.cmd') }
# plan.cmd = one double-click for the AH plan: copied next to craft.cmd and onto the Desktop as "WoW AH Plan.cmd"
$planSrc = Join-Path $skill 'plan.cmd'
if (Test-Path $planSrc) {
    Copy-Item $planSrc (Join-Path $home2 'plan.cmd') -Force
    $desk = [Environment]::GetFolderPath('Desktop')
    if ($desk -and (Test-Path $desk)) { Copy-Item $planSrc (Join-Path $desk 'WoW AH Plan.cmd') -Force; $summary.planLauncher = (Join-Path $desk 'WoW AH Plan.cmd') }
}

# ---------- 2. find WoW Forever ----------
Write-Step 'WoW Forever install'
if (-not $WowPath -and $settings.wowPath) { $WowPath = [Environment]::ExpandEnvironmentVariables($settings.wowPath) }
if (-not $WowPath -or -not (Test-Path $WowPath)) {
    $candidates = New-Object System.Collections.Generic.List[string]
    $bnet = Join-Path $env:APPDATA 'Battle.net\Battle.net.config'
    if (Test-Path $bnet) {
        $m = [regex]::Match((Get-Content $bnet -Raw), '"DefaultInstallPath"\s*:\s*"([^"]+)"')
        if ($m.Success) { $candidates.Add((Join-Path ($m.Groups[1].Value -replace '\\/', '\') 'World of Warcraft\_forever_')) }
    }
    foreach ($d in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[A-Z]:\\$' })) {
        foreach ($rel in 'World of Warcraft\_forever_', 'Games\World of Warcraft\_forever_', 'Program Files (x86)\World of Warcraft\_forever_', 'Program Files\World of Warcraft\_forever_', 'Blizzard\World of Warcraft\_forever_') {
            $candidates.Add((Join-Path $d.Root $rel))
        }
    }
    $WowPath = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}
$tries = 0
while ((-not $WowPath -or -not (Test-Path $WowPath)) -and $interactive -and $tries -lt 3) {
    Write-Warn2 'WoW Forever folder not found automatically.'
    $WowPath = Read-Host '   Path to the _forever_ folder (e.g. D:\Games\World of Warcraft\_forever_)'
    $tries++
}
if (-not $WowPath -or -not (Test-Path $WowPath)) {
    Write-Warn2 'WoW Forever folder not found. Rerun with -WowPath "<...\World of Warcraft\_forever_>".'
    $summary.wowPath = 'NOT_FOUND'
    Write-Summary 2
}
$WowPath = (Resolve-Path $WowPath).Path
Write-Ok "game: $WowPath"
$summary.wowPath = $WowPath
$settingsText = $settingsText -replace '"wowPath":\s*"[^"]*"', ('"wowPath": ' + ($WowPath | ConvertTo-Json))
[IO.File]::WriteAllText($settingsPath, $settingsText, (New-Object Text.UTF8Encoding($false)))

# ---------- 3. addon ----------
Write-Step 'CraftAdvisor addon'
$addons = Join-Path $WowPath 'Interface\AddOns'
New-Item -ItemType Directory -Force -Path $addons | Out-Null
$firstInstall = -not (Test-Path (Join-Path $addons 'CraftAdvisor'))
$srcAddon = Join-Path $skill 'addon\CraftAdvisor'; $dstAddon = Join-Path $addons 'CraftAdvisor'
# the game reads the .toc file list only at client start: a changed list needs a restart, not /reload
function Get-TocFiles($dir) { $t = Join-Path $dir 'CraftAdvisor.toc'; if (Test-Path $t) { (Get-Content $t | Where-Object { $_ -and $_ -notmatch '^\s*#' }) -join '|' } }
$tocChanged = -not $firstInstall -and (Get-TocFiles $srcAddon) -ne (Get-TocFiles $dstAddon)
Copy-Item $srcAddon $addons -Recurse -Force
# files the skill no longer ships (e.g. Config.lua before 1.3) would linger in the game folder: remove them
$srcRoot = (Resolve-Path $srcAddon).Path
$keep = @{}; Get-ChildItem $srcAddon -Recurse -File | ForEach-Object { $keep[$_.FullName.Substring($srcRoot.Length)] = $true }
$dstRoot = (Resolve-Path $dstAddon).Path
Get-ChildItem $dstAddon -Recurse -File | Where-Object { -not $keep[$_.FullName.Substring($dstRoot.Length)] } |
    ForEach-Object { Remove-Item $_.FullName -Force; Write-Ok "removed old file $($_.FullName.Substring($dstRoot.Length + 1))" }
Write-Ok "installed to $dstAddon"
$summary.addon = if ($firstInstall) { 'installed-new (restart the game client)' } elseif ($tocChanged) { 'updated with new files (restart the game client; /reload is not enough)' } else { 'updated (/reload in game)' }
if ($AddonOnly) { Write-Summary 0 }
# one price addon is enough: TSM (preferred) or Auctionator
$priceDeps = @('TradeSkillMaster', 'Auctionator') | Where-Object { Test-Path (Join-Path $addons $_) }
if ($priceDeps) { Write-Ok "price addon found: $($priceDeps -join ', ')" } else { Write-Warn2 "no price addon - install TradeSkillMaster (or Auctionator)" }
$summary.priceAddon = if ($priceDeps) { $priceDeps -join ', ' } else { 'missing (TSM or Auctionator)' }

# ---------- 4. AH data ----------
Write-Step 'Auction house data'
$cfgNow = Get-WfSettings $settingsPath
if ($cfgNow.cloud.repo) {
    Write-Ok "hourly data for $($cfgNow.cloud.region.ToUpper()) auction house $($cfgNow.cloud.house) from github.com/$($cfgNow.cloud.repo) (no API key needed)"
    $summary.ahData = "$($cfgNow.cloud.repo) ($($cfgNow.cloud.region) house $($cfgNow.cloud.house))"
} else {
    Write-Ok 'prices from TSM and in-game scans (cloud AH data off)'
    $summary.ahData = 'TSM + in-game scans (cloud off)'
}

# ---------- 4b. recipe catalog (wago.tools client tables + CraftLib + Recipe Registry + QuestieDB) ----------
Write-Step 'Recipe catalog'
$catLine = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here '..\data\catalog.ps1') -Settings $settingsPath | ForEach-Object { "$_" })[-1]
if ($catLine -like 'CATALOG*') { Write-Ok $catLine } else { Write-Warn2 $catLine }
$summary.catalog = $catLine

# ---------- 5. personal profile for Claude ----------
Write-Step 'Profile for Claude'
$profilePath = Join-Path $home2 'profile.md'
$accounts = Get-ChildItem (Join-Path $WowPath 'WTF\Account') -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'SavedVariables' }
$chars = foreach ($a in $accounts) { Get-ChildItem $a.FullName -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'SavedVariables' } |
    ForEach-Object { Get-ChildItem $_.FullName -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'SavedVariables' } | ForEach-Object { $_.Name } } }
if (-not (Test-Path $profilePath)) {
    @"
# My WoW Forever profile (read by Claude; not part of the shared skill)

- Game folder: ``$WowPath``
- Account folder(s): $((@($accounts | ForEach-Object { '`' + $_.FullName + '`' })) -join ', ')
- Characters (WTF folders): $(@($chars) -join ', ')
- Faction / ruleset: (fill in, e.g. Horde, PvP)
- AH data: $(if ($cfgNow.cloud.repo) { "$($cfgNow.cloud.region.ToUpper()) auction house $($cfgNow.cloud.house) (cloud)" } else { 'TSM + in-game scans' })

## Notes
(Claude adds facts here: professions per character, goals, preferences.)
"@ | Set-Content $profilePath -Encoding UTF8
    Write-Ok "created $profilePath"
} else { Write-Ok "profile exists: $profilePath" }
$summary.profile = $profilePath
$summary.characters = (@($chars) -join ',')
$caData = Get-ChildItem (Join-Path $WowPath 'WTF\Account\*\SavedVariables\CraftAdvisor.lua') -ErrorAction SilentlyContinue | Select-Object -First 1
$summary.craftadvisorData = if ($caData) { 'present' } else { 'none yet (in game: Scan professions + Reload)' }

Write-Step 'Next steps'
$next = New-Object System.Collections.Generic.List[string]
if ($summary.addon -like 'installed-new*' -or $summary.addon -like '*new files*') { $next.Add('restart the game client so it loads CraftAdvisor') } else { $next.Add('/reload in game') }
$next.Add('in game at the auction house: Scan professions (and Scan market once), then Reload')
if ($cfgNow.cloud.repo) { $next.Add('AH data: run scripts\data\sync.ps1 once (a few seconds); after that analyze -Refresh keeps it current') }
else { $next.Add('at the auction house: TSM scan and CraftAdvisor Scan market, then Save + Reload') }
foreach ($n in $next) { Write-Host "   - $n" }
$summary.next = ($next -join ' | ')
if ($interactive) { Write-Host ''; Read-Host 'Press Enter to close' | Out-Null }
Write-Summary 0
