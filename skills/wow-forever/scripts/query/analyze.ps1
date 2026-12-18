# CraftAdvisor analyzer: craft profit table using the CraftAdvisor SavedVariables.
# Usage: & analyze.ps1 -File <CraftAdvisor.lua> [-Char Name] [-Market <itemID,...>]
#   -Market: print market depth / ladder / history for given item IDs instead of recipes.
#   -File is optional: by default the newest WTF\Account\*\SavedVariables\CraftAdvisor.lua under settings.wowPath.
#   -Sellers [-Top N]: biggest sellers in the last in-game scan (needs seller tracking on in the addon).
#   -Seller <name>: what one seller lists (items, qty, prices) and their history.
#   -Plan "Recipe A:3,Recipe B x6": one shopping list for several crafts (bags used first, vendor/AH/craft split, cash, profit).
#      Names: exact or a unique part of the name. Without a count = 1 craft.
#   -Refresh: run data\sync.ps1 first (instant when the snapshot is < 1 h old).
#   -All: also list losing recipes in full (by default they are collapsed into one line).
#   -MySales [-Days N]: own AH activity per item: posted, sold (avg price), expired, cancelled, bought, deposits.
#   -Journal [-Days N] [-Top N]: the same events one by one, newest first (incl. gold/items taken from mail).
#   -Learn [-Char Name] [-Prof text] [-Target N]: levelling route to skill N (default the profession's max) with known recipes
#      plus recipes still to learn (trainer, vendor, patterns on the AH), from the recipe catalog (data\catalog.ps1, built automatically per game build).
#      -Brief: only the route and the recipes to get (without the long list of every learnable recipe).
#   -NoLegend: the default report without the column/flag legend (for repeat runs in one conversation).
#   -Inventory [-Char Name] [-Top N]: what is in bags+bank and where it sells best (AH / vendor); reagents of own recipes are marked.
param([string]$File, [string]$Char, [string[]]$Market, [switch]$Sellers, [string]$Seller, [int]$Top = 25, [int]$Batch = 1,
      [string[]]$Plan, [switch]$Refresh, [switch]$All, [switch]$MySales, [switch]$Journal, [int]$Days = 30,
      [switch]$Learn, [string]$Prof, [int]$Target, [switch]$Brief, [switch]$NoLegend, [switch]$Inventory,
      [string]$AhSettings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json'))
$ErrorActionPreference = 'Stop'   # a failed read must stop the report, not print numbers from partial data
#
# The code lives in query\analyze\ as functions; these files run nothing by themselves. All data travels in ONE object, the context
# $ctx (a hashtable): every function that needs data gets it as its first parameter and reads nothing else from outside
# (tests\run-tests.ps1 checks that). Each field is written by exactly one function:
#   Get-AnalyzeData (data.ps1)   db, items, mItems (prices in use), gameItems, mk, mSrc, own, cfg, tsm, ahData, scanDir, histT, apiT, apiInfo,
#                                liveTs, liveT, liveNone, warnings, idx (cache)
#   Add-Costs       (costs.ps1)  owned, makers, and the caches costSrc, thin, ladders
#   Add-Catalog     (skillup.ps1) cat (Read-Catalog), catWant, faction
#   Add-History     (history.ps1) series, sAt, salesBy, salesCov, and the cache trendCache
# Order: Get-AnalyzeData -> (sellers | mysales | market need nothing else) -> Add-Costs, Add-Catalog, Add-History -> plan | learn | inventory | report.
$ScriptsDir = Split-Path $PSScriptRoot -Parent
. (Join-Path $ScriptsDir 'lib\common.ps1')   # Get-WfSettings, Fmt, Pct, LocalT, Out-Rows, $AhKeep
$mod = Join-Path $PSScriptRoot 'analyze'

. "$mod\data.ps1"
if ($Refresh) { Invoke-Refresh $ScriptsDir $AhSettings }
$ctx = Get-AnalyzeData $File $AhSettings
Write-SourceHeader $ctx $ScriptsDir $AhSettings
if ($Sellers -or $Seller) { . "$mod\sellers.ps1"; Show-Sellers $ctx $Seller $Top; return }
if ($MySales -or $Journal) { . "$mod\mysales.ps1"; Show-MySales $ctx $Days $Top ([bool]$Journal); return }
if ($Market) { . "$mod\market.ps1"; Show-Market $ctx $Market; return }

. "$mod\costs.ps1"
. "$mod\skillup.ps1"
. "$mod\history.ps1"
Add-Costs $ctx
Add-Catalog $ctx (-not $Plan) $ScriptsDir $AhSettings   # before Add-History: the catalog adds the ids whose history is read
Add-History $ctx
if ($Plan) { . "$mod\plan.ps1"; Show-Plan $ctx $Plan $Char; return }
if ($Learn) { . "$mod\learn.ps1"; Show-Learn $ctx $Char $Prof $Target ([bool]$Brief); return }
if ($Inventory) { . "$mod\inventory.ps1"; Show-Inventory $ctx $Char $Top; return }
. "$mod\report.ps1"
Show-Report $ctx $Char $Batch ([bool]$All) ([bool]$NoLegend)
