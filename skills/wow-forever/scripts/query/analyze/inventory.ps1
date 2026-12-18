# inventory.ps1 - -Inventory: what is in bags+bank and where it sells best.
# Part of analyze.ps1: one function, the data comes in the context $ctx (see the header of analyze.ps1). ASCII only.

# -Char = only that character (default: all scanned); -Top = rows to print.
function Show-Inventory($ctx, [string]$Char, [int]$Top = 25) {
    # what the scanned characters' recipes use (selling those may cost more than it brings)
    $usedBy = @{}
    foreach ($c in $ctx.db['chars'].Values) { foreach ($p in $c['professions'].Values) { foreach ($r in $p['recipes'].Values) {
        foreach ($rg in $r['reagents'].Values) { $usedBy[[string][int]$rg['id']] = $true } } } }
    $inv = @{}   # id -> qty (bags+bank of the chosen characters)
    foreach ($ck in $ctx.db['chars'].Keys) { if ($Char -and $ck -ne $Char) { continue }
        foreach ($b in 'bags', 'bank') { $t = $ctx.db['chars'][$ck][$b]; if ($t) { foreach ($k in $t.Keys) { $inv[[string]$k] = [int]$inv[[string]$k] + [int]$t[$k] } } } }
    if (-not $inv.Count) { "No bags/bank data$(if ($Char) { " for $Char" }) - in game: Scan professions + Reload (open the bank first)."; return }

    $rows = foreach ($id in $inv.Keys) { $q = $inv[$id]; $si = SellInfo $ctx $id; $vs = VendSell $ctx $id
        $unit = RealSell $ctx $id $si
        $ahNet = if ($null -ne $unit) { $unit * $AhKeep } else { $null }
        $best = [Math]::Max([double]$ahNet, [double]$vs); if ($best -le 0) { continue }
        $sold = $ctx.salesBy['24h'][$id]; $soldQ = if ($sold) { $sold[0] } else { 0 }
        $where = if ($null -eq $ahNet -or [double]$vs -ge $ahNet) { 'VENDOR' }
            elseif ($si.src -eq 'Auct') { 'AH? (not listed now, old price)' }
            elseif ($ctx.salesCov['24h'] -ge 6 -and $soldQ -le 0) { 'AH (no sales seen - slow)' }
            elseif ($ctx.salesCov['24h'] -ge 6 -and $q -gt $soldQ) { 'AH (more than sells in a day)' }
            else { 'AH' }
        [pscustomobject]@{ id = $id; item = Name $ctx $id; qty = $q; unit = $unit; ahNet = $ahNet; vs = $vs; value = $best * $q; where = $where
            depth = $(if ($si -and $null -ne $si.q) { "$($si.q)/$($si.n)L" } else { '' }); reagent = [bool]$usedBy[$id] } }
    $rows = @($rows | Sort-Object value -Descending)
    "== Inventory$(if ($Char) { " of $Char" } else { ' (all scanned characters)' }): bags + bank, $($rows.Count) sellable item types, top $Top by value"
    "   AH price = min(AH min, avg really sold); value = qty x the better of AH (after the 5% cut) and vendor; own = a reagent of your known recipes"
    "   (crafting may pay more: see the default report). Soulbound items can show up with a vendor value only. $(SalesCovTxt $ctx)"
    $rows | Select-Object -First $Top | ForEach-Object { JoinRow ([ordered]@{
        item = $_.item; lvl = ReqLvl $ctx $_.id; qty = $_.qty; 'AH price' = Fmt $_.unit; vend = Fmt $_.vs; value = Fmt $_.value; sell = $_.where; depth = $_.depth }) `
        (SalesCols $ctx $_.id) ([ordered]@{ own = $(if ($_.reagent) { 'reagent' } else { '' }) }) } | Out-Rows
    $sumAh = ($rows | Where-Object { $_.where -like 'AH*' } | Measure-Object value -Sum).Sum
    $sumV = ($rows | Where-Object { $_.where -eq 'VENDOR' } | Measure-Object value -Sum).Sum
    $sumR = ($rows | Where-Object { $_.reagent } | Measure-Object value -Sum).Sum
    "  Total: $(Fmt ($sumAh + $sumV))  (AH $(Fmt $sumAh) after the cut, vendor $(Fmt $sumV)); of that $(Fmt $sumR) are reagents of your own recipes"
}
