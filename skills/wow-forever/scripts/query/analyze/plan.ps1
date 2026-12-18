# plan.ps1 - -Plan: one shopping list for several crafts.
# Part of analyze.ps1: one function, the data comes in the context $ctx (see the header of analyze.ps1). ASCII only.

# -Plan = "Recipe A:3,Recipe B x6" (exact name or a unique part of it); -Char = only recipes of that character.
function Show-Plan($ctx, [string[]]$Plan, [string]$Char) {
    $allRec = @(foreach ($ck in $ctx.db['chars'].Keys) { if ($Char -and $ck -ne $Char) { continue }
        foreach ($pk in $ctx.db['chars'][$ck]['professions'].Keys) { foreach ($r in $ctx.db['chars'][$ck]['professions'][$pk]['recipes'].Values) { @{ char = $ck; prof = $pk; rec = $r } } } })
    $entries = @(); $bad = @()
    foreach ($part in (($Plan -join ',') -split ',')) { $part = $part.Trim(); if (-not $part) { continue }
        $n = 1; if ($part -match '^(.+?)\s*(?::|\*|\sx)\s*(\d+)$') { $part = $Matches[1].Trim(); $n = [int]$Matches[2] }
        $hit = @($allRec | Where-Object { $_.rec['name'] -eq $part })
        if (-not $hit) { $hit = @($allRec | Where-Object { ([string]$_.rec['name']).IndexOf($part, [StringComparison]::OrdinalIgnoreCase) -ge 0 }) }
        $names = @($hit | ForEach-Object { $_.rec['name'] } | Select-Object -Unique)
        if ($names.Count -eq 1) { $entries += @{ e = $hit[0]; n = $n } }
        elseif ($names.Count -eq 0) { $bad += "'$part': no such recipe on scanned characters" }
        else { $bad += "'$part': ambiguous - $($names -join ' | ')" } }
    $bad | ForEach-Object { "ERROR: $_" }
    if (-not $entries) { return }

    # expand: bags+bank first, then craft intermediates when cheaper (their reagents go back into the queue), else buy
    $avail = @{}; foreach ($k in $ctx.owned.Keys) { $avail[$k] = [int]$ctx.owned[$k] }
    $info = [ordered]@{}; $crafts = [ordered]@{}; $missing = @()
    $work = New-Object System.Collections.Queue
    foreach ($en in $entries) { foreach ($rg in $en.e.rec['reagents'].Values) { $work.Enqueue(@([string][int]$rg['id'], ([int]$rg['qty'] * $en.n), 0)) } }
    while ($work.Count) { $w = $work.Dequeue(); $id = $w[0]; $qty = [int]$w[1]; $lvl = [int]$w[2]
        if (-not $info.Contains($id)) { $info[$id] = @{ need = 0; have = 0; craft = 0; buy = 0 } }
        $x = $info[$id]; $x.need += $qty
        $use = [Math]::Min([int]$avail[$id], $qty); $avail[$id] = [int]$avail[$id] - $use; $x.have += $use; $rest = $qty - $use
        if ($rest -le 0) { continue }
        $u = UnitCost $ctx $id $rest ([Math]::Max(0, 2 - $lvl))
        if ($null -eq $u) { $missing += "$(Name $ctx $id) x$rest"; continue }
        if ($u.make) { $k = [int][Math]::Ceiling($rest / $u.mm); $x.craft += $rest
            $key = "$($u.recipe) ($($u.char))"; if (-not $crafts.Contains($key)) { $crafts[$key] = 0 }; $crafts[$key] += $k
            foreach ($rg in $u.rec['reagents'].Values) { $work.Enqueue(@([string][int]$rg['id'], ([int]$rg['qty'] * $k), ($lvl + 1))) } }
        else { $x.buy += $rest } }

    # price the purchases at the TOTAL quantity per reagent (shared reagents walk the ladder once)
    $cash = 0.0; $ownVal = 0.0; $vendL = @(); $ahL = @()
    $reagRows = foreach ($id in $info.Keys) { $x = $info[$id]
        if ($x.have) { $u1 = BuyCost $ctx $id 1; if ($null -ne $u1) { $ownVal += $u1 * $x.have } }
        $unit = $null; $src = ''; $note = @()
        if ($x.buy) { $f = FillUnit $ctx $id $x.buy; $vb = if (VendorSold $ctx $id) { [double]$ctx.items[$id]['vendorBuy'] } else { $null }
            if ($null -ne $vb -and ($null -eq $f -or $vb -le $f.unit)) { $unit = $vb; $src = 'vendor'; $vendL += "$(Name $ctx $id) x$($x.buy) ($(Fmt ($vb * $x.buy)))" }
            elseif ($f) { $unit = $f.unit; $src = MSrc $ctx $id; $ahL += "$(Name $ctx $id) x$($x.buy) up to $(Fmt $f.top)$(if ($f.short) { '?' })"
                if ($f.short) { $note += 'thin: price tiers ran out, estimate' }
                $lt = LowTxt $ctx $id $x.buy; if ($lt) { $note += "LOW $lt" } }
            else { $unit = BuyCost $ctx $id $x.buy; $src = 'Auct'; $ahL += "$(Name $ctx $id) x$($x.buy) (~$(Fmt $unit) stale)" }
            $cash += $unit * $x.buy }
        $tr = Trend $ctx $id; $m = $ctx.mItems[$id]
        [pscustomobject][ordered]@{ item = Name $ctx $id; need = $x.need; bags = $x.have; craft = $x.craft; buy = $x.buy; from = $src
            unit = $(if ($x.buy) { Fmt $unit } else { '' }); total = $(if ($x.buy) { Fmt ($unit * $x.buy) } else { '' })
            'AH qty' = $(if ($m) { [int]$m['q'] } else { '' }); '3h qty' = $(if ($tr) { $tr.txt } else { '' }); note = ($note -join '; ') } }

    $rev = 0.0
    $recRows = foreach ($en in $entries) { $r = $en.e.rec; $n = $en.n; $made = Made $r
        $oid = if ($r['output']) { [string][int]$r['output'] } else { $null }
        $si = if ($oid) { SellInfo $ctx $oid } else { $null }; $sell = if ($si) { $si.price } else { $null }
        $c = CraftCost $ctx $r $n; $per = if ($c) { $c.total / $n } else { $null }
        $sellR = RealSell $ctx $oid $si   # expected price: min(AH min, avg really sold)
        if ($sellR) { $rev += $sellR * $made * $n * $AhKeep }
        $pc = if ($sellR -and $null -ne $per) { $sellR * $made * $AhKeep - $per } else { $null }
        $n10 = CraftsUntil $ctx $r; $tr = if ($oid) { Trend $ctx $oid } else { $null }
        $fl = @(OutputFlags $ctx $oid $si $tr)
        if ($n10 -match '^\d+' -and $n -gt [int]$Matches[0]) { $fl += "cost +10% after $n10" }
        if ($si -and $null -ne $si.q -and $n * $made -gt $si.q) { $fl += 'more than listed' }
        JoinRow ([ordered]@{ recipe = $r['name']; lvl = ReqLvl $ctx $oid; char = $en.e.char; crafts = $n; 'cost/craft' = Fmt $per; sell = Fmt $sell
            BE = $(if ($null -ne $per) { Fmt ($per / ($made * $AhKeep)) } else { '-' }); vend = Fmt (VendSell $ctx $oid)
            'profit/craft' = Fmt $pc; total = $(if ($null -ne $pc) { Fmt ($pc * $n) } else { '-' })
            depth = $(if ($si -and $null -ne $si.q) { "$($si.q)/$($si.n)L" } else { '' }); '3h qty' = $(if ($tr) { $tr.txt } else { '' }) }) `
            (SalesCols $ctx $oid) ([ordered]@{ N10 = $n10; flag = ($fl -join ' ') }) }

    "== PLAN"
    $recRows | Out-Rows
    ""
    "  Reagents (bags = taken from bags+bank of all chars, craft = made yourself, buy = to purchase):"
    $reagRows | Out-Rows
    ""
    if ($crafts.Count) { "  CRAFT FIRST:   " + (($crafts.Keys | ForEach-Object { "$_ x$($crafts[$_])" }) -join ', ') }
    if ($vendL) { "  BUY AT VENDOR: " + ($vendL -join ', ') }
    if ($ahL) { "  BUY ON AH:     " + ($ahL -join ', ') }
    if ($missing) { "  NO PRICE:      " + ($missing -join ', ') + '  (not counted)' }
    "  Cash to spend:            $(Fmt $cash)"
    "  Own materials used:       $(Fmt $ownVal) (market value)"
    "  Revenue (expected, -5%):  $(Fmt $rev)"
    "  Profit in cash:           $(Fmt ($rev - $cash))"
    "  Profit if own mats count: $(Fmt ($rev - $cash - $ownVal))"
    "  (BE = break-even AH price per unit; vend = vendor sell price; N10 = crafts until reagent cost per craft is +10%;"
    "   profit and revenue use the expected price = min(sell, sold@): what buyers really paid when that is below the asking price;"
    "   s2h/s7h/s24h/s7d = estimated units sold, sold@ = their avg price ($(SalesCovTxt $ctx));"
    "   'up to' = most expensive AH lot you will need; ? = estimate beyond the known price tiers; AH deposit not included)"
}
