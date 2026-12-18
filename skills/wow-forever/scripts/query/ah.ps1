# ah.ps1 - compact queries over the AH data (hourly Battle.net API snapshots from the cloud, data\sync.ps1).
# Designed for Claude: few rows, one line per item, names and ids both accepted.
#
#   ah.ps1 index                         add names seen in game to the item index (items.json comes from the cloud)
#   ah.ps1 find <text> [-Top N]          item ids by (part of) name, with current AH min/qty
#   ah.ps1 price <item> [<item> ...]     min/p25/median, qty, listings, change vs 1h and 24h, vendor sell
#   ah.ps1 history <item> [-Days N]      hourly history (daily rows for older days)
#   ah.ps1 lots <item> [-Top N]          price tiers (unit price : qty) of the current snapshot
#   ah.ps1 sales <item> [-Days N]        estimated sales per snapshot (sold/cancelled/expired, avg sold price)
#   ah.ps1 sales [-Hours N] [-Class text] [-Top N]   items with the most estimated sales by value
#   ah.ps1 movers [-Hours N] [-MinValue copper] [-Top N]   biggest price moves vs N hours ago
#   ah.ps1 deals [-Top N]                lots below vendor sell price; min far below p25
#   ah.ps1 top [-By value|qty|listings] [-Class text] [-Top N]   biggest markets
#
# <item> = item id, or a name (exact match wins, otherwise a unique partial match).
param(
    [Parameter(Position = 0)][string]$Command = 'help',
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)][object[]]$Args2,
    [int]$Top = 20, [int]$Days = 2, [int]$Hours = 24, [long]$MinValue = 100000,
    [ValidateSet('value', 'qty', 'listings')][string]$By = 'value', [string]$Class,
    [string]$Settings = (Join-Path $env:USERPROFILE 'wow-forever-ah\settings.json')
)
$ErrorActionPreference = 'Stop'
# `& ah.ps1 price "A","B"` arrives as one array argument: flatten it so each name is resolved separately
$Args2 = @($Args2 | ForEach-Object { $_ } | ForEach-Object { [string]$_ })

# The code lives in query\ah\: common.ps1 (shared helpers), index.ps1 (Update-Index), and one file per command.
. (Join-Path $PSScriptRoot '..\lib\common.ps1')   # Get-WfSettings, Fmt, Pct, LocalT, Out-Rows
trap { Write-Output "ERROR: $($_.Exception.Message)"; exit 1 }   # one short line, no stack trace (saves tokens)
$cfg = Get-WfSettings $Settings
$mod = Join-Path $PSScriptRoot 'ah'
. "$mod\common.ps1"
. "$mod\index.ps1"

if ($Command -eq 'index') { Update-Index }
elseif ($Command -match '^[a-z]+$' -and $Command -ne 'common' -and (Test-Path "$mod\$Command.ps1")) { . "$mod\$Command.ps1" }
else { foreach ($l in (Get-Content $PSCommandPath | Select-Object -Skip 1)) { if ($l -notmatch '^#') { break }; $l -replace '^# ?', '' } }
