# lots.ps1 - ah.ps1 lots <item> [-Top N]: price tiers of the current snapshot (cheapest first, up to 8 tiers).
# Individual auctions are not available: the cloud publishes per-item summaries, not raw snapshots.
# Part of ah.ps1 (dot-sourced into its scope; see the header of ah.ps1). ASCII only.

$id = (Resolve-Item ($Args2 -join ' '))[0]
$lat = Get-Latest
$m = Get-Mkt $id
if (-not $m) { "$(Name $id) ($id): not listed in the snapshot $($lat.snapshotUtc)."; return }
$tiers = @(([string]$m.ladder) -split ',')
"$(Name $id) ($id): price tiers from the snapshot $($lat.snapshotUtc) (cheapest $($tiers.Count) tiers; $($m.n) lots, $($m.q) units in all):"
$tiers | Select-Object -First $Top | ForEach-Object { $pq = $_ -split ':'; [pscustomobject]@{ unit = Fmt ([double]$pq[0]); qty = $pq[1] } } | Out-Rows
