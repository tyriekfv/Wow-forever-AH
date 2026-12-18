# market.ps1 - -Market <id,...>: depth, ladder, sellers and history of single items.
# Part of analyze.ps1: one function, the data comes in the context $ctx (see the header of analyze.ps1). ASCII only.

# -Market = item ids.
function Show-Market($ctx, [string[]]$Market) {
    foreach ($id in (($Market -join ',') -split ',')) { $id = $id.Trim(); $m = $ctx.mItems[$id]
        "== $(Name $ctx $id) ($id)"
        if ($ctx.liveTs.ContainsKey($id)) { "  source: live refresh $(LocalT $ctx.liveTs[$id]), $(Age $ctx.liveTs[$id])$(if ($m -and $m['partial']) { ' (cheapest pages only)' })" }
        if ($m) { "  listings $([int]$m['n'])  qty $([int]$m['q'])  sellers $(if ($m['s']) { [int]$m['s'] } else { '?' })  min $(Fmt $m['min'])  p25 $(Fmt $m['p25'])  median $(Fmt $m['med'])"
                  "  ladder: " + (($m['ladder'] -split ',' | ForEach-Object { $p,$q = $_ -split ':'; "$(Fmt ([double]$p))x$q" }) -join '  ') }
        else { "  not on the AH in the last own scan" }
        $gi = $ctx.gameItems[$id]
        if ($gi -and $gi['sellers']) {
            "  sellers in in-game scan (name qty min listings):"
            foreach ($e in ($gi['sellers'] -split ',')) { $f = $e -split ':'; "    {0,-24} {1,6}  {2,8}  {3}" -f (SellerTag $ctx $f[0]), $f[1], (Fmt ([double]$f[2])), $f[3] }
        }
        $gh = @(Get-ScanHistory $ctx 'items' $id)
        if ($gh) { "  game scan history (time min p25 med qty listings sellers):"; foreach ($f in $gh) {
            "    {0:dd.MM HH:mm}  {1}  {2}  {3}  {4}  {5}  {6}" -f [DateTimeOffset]::FromUnixTimeSeconds([long]$f[0]).LocalDateTime, (Fmt $f[2]), (Fmt $f[3]), (Fmt $f[4]), $f[5], $f[6], $f[7] } }
        if ($ctx.ahData) {
            $daily = Get-ChildItem (Join-Path $ctx.ahData 'history\daily') -Filter *.csv -ErrorAction SilentlyContinue | Select-String -Pattern "^[^,]+,$id," | ForEach-Object { $_.Line }
            if ($daily) { "  API daily history (date min medAvg qtyAvg listingsAvg):"; $daily | ForEach-Object { $f = $_ -split ','; "    {0}  {1}  {2}  {3}  {4}" -f $f[0], (Fmt ([double]$f[2])), (Fmt ([double]$f[3])), $f[4], $f[5] } }
            $hourly = Get-ChildItem (Join-Path $ctx.ahData 'history\hourly') -Filter *.csv -ErrorAction SilentlyContinue | Select-String -Pattern "^\d+,$id," | ForEach-Object { $_.Line }
            if ($hourly) { "  API hourly history (time min p25 med qty listings):"; $hourly | ForEach-Object { $f = $_ -split ','
                "    {0:dd.MM HH:mm}  {1}  {2}  {3}  {4}  {5}" -f [DateTimeOffset]::FromUnixTimeSeconds([long]$f[0]).LocalDateTime, (Fmt ([double]$f[2])), (Fmt ([double]$f[3])), (Fmt ([double]$f[4])), $f[5], $f[6] } }
        }
    }
}
