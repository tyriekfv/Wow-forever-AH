# report.ps1 - the default craft-profit report: per profession profit table, skill-up, TIP lines, make vs buy.
# Part of analyze.ps1: one function, the data comes in the context $ctx (see the header of analyze.ps1). ASCII only.

# -Char = only that character; -Batch = crafts the reagent cost is priced for; -All = losing recipes in full; -NoLegend = no column legend.
function Show-Report($ctx, [string]$Char, [int]$Batch = 1, [bool]$All, [bool]$NoLegend) {
    $rows = foreach ($ck in $ctx.db['chars'].Keys) { if ($Char -and $ck -ne $Char) { continue }
      $ch = $ctx.db['chars'][$ck]
      foreach ($pk in $ch['professions'].Keys) { $p = $ch['professions'][$pk]
        foreach ($r in $p['recipes'].Values) {
          $cost = 0.0; $miss = @(); $now = 999; $nowV = 999; $buy = @()
          $stale = @()
          $makeTxt = @(); $thinTxt = @(); $lowTxt = @()
          foreach ($rg in $r['reagents'].Values) { $id = [string][int]$rg['id']; $q = [int]$rg['qty']
              $u = UnitCost $ctx $id ($q * $Batch) 2
              if ($null -eq $u) { $miss += (Name $ctx $id) } else { $cost += $u.cost * $q
                  if ($u.make) { $makeTxt += "$(Name $ctx $id) $(Fmt $u.cost)<$(if ($null -ne $u.buy) { Fmt $u.buy } else { 'n/a' })" + $(if ($u.char -ne $ck) { " ($($u.char))" } else { '' }) } }
              [void](BuyCost $ctx $id ($q * $Batch))   # re-run so costSrc/thin refer to buying this reagent
              if ($ctx.thin[$id]) { $thinTxt += (Name $ctx $id) }
              if ($ctx.costSrc[$id] -eq 'Auct' -and $ctx.mSrc) { $stale += (Name $ctx $id) }
              $have = [int]$ctx.owned[$id]; $fit = [Math]::Floor($have / $q); $now = [Math]::Min($now, $fit)
              $vs = VendorSold $ctx $id; if (-not $vs) { $nowV = [Math]::Min($nowV, $fit) }
              if ($have -lt $q) { $buy += "$(Name $ctx $id) x$($q - $have)" + $(if ($vs) { '(v)' } else { '' }) }
              if ($u -and -not $u.make -and $ctx.mSrc -and $ctx.costSrc[$id] -in @($ctx.mSrc, 'live') -and $have -lt $q * $Batch) { $lt = LowTxt $ctx $id ($q * $Batch); if ($lt) { $lowTxt += $lt } } }
          $made = ([double]$r['minMade'] + [double]$r['maxMade']) / 2
          $oid = if ($r['output']) { [string][int]$r['output'] } else { $null }
          $si = if ($oid) { SellInfo $ctx $oid } else { $null }
          $sellR = RealSell $ctx $oid $si   # what it really sells for: min(AH min, avg sold)
          $profit = if ($si -and -not $miss) { $sellR * $made * $AhKeep - $cost } else { $null }
          $tr = if ($oid) { Trend $ctx $oid } else { $null }
          $fl = @(OutputFlags $ctx $oid $si $tr)
          if ($si -and $si.src -eq 'Auct' -and $ctx.mSrc) { $fl += 'not-listed-now(stale Auct price)' }
          if ($stale) { $fl += "stale-reagent:" + ($stale -join '/') }
          if ($thinTxt) { $fl += "thin-reagent:" + ($thinTxt -join '/') }
          if ($lowTxt) { $fl += "LOW-reagent:" + ($lowTxt -join '/') }
          if ($si -and $si.src -ne $ctx.mSrc) { $fl += "src=$($si.src)" }
          if ($miss) { $fl += "noPrice:" + ($miss -join '/') }
          $flag = $fl -join ' '
          $nowTxt = if ($now -ge 999) { '-' } elseif ($nowV -ne $now) { "$now ($(if ($nowV -ge 999) { 'any' } else { $nowV })v)" } else { "$now" }
          [pscustomobject]@{ char = $ck; prof = "$pk $([int]$p['rank'])/$([int]$p['maxRank'])"; recipe = $r['name']; diff = $r['difficulty']
            cost = $cost; sell = if ($si) { $si.price } else { $null }; sellR = $sellR; med = if ($si) { $si.med } else { $null }
            profit = $profit; margin = if ($null -ne $profit -and $cost -gt 0) { [Math]::Round(100 * $profit / $cost) } else { $null }
            be = if ($made -gt 0 -and -not $miss) { $cost / ($made * $AhKeep) } else { $null }; vend = if ($oid) { VendSell $ctx $oid } else { $null }
            depth = if ($si -and $null -ne $si.q) { "$($si.q)/$($si.n)L" + $(if ($si.s) { "/$($si.s)S" } else { '' }) } else { '' }
            trend = if ($tr) { $tr.txt } else { '' }; oid = $oid; now = $nowTxt; toBuy = ($buy -join ', '); noPrice = ($miss -join ', '); flag = $flag
            make = ($makeTxt -join ', '); made = $made; output = $r['output']; reagents = $r['reagents']; rec = $r; pk = $pk; rank = [int]$p['rank']; maxRank = [int]$p['maxRank'] } } } }

    if (-not $NoLegend) {
    "Columns: lvl = required character level to use the crafted item (empty = none: reagents, kits for any level); cost = reagents for 1 craft, each bought up the AH ladder for $Batch craft(s) (-Batch), or crafted when cheaper (MAKE vs BUY below); sell = AH min per unit;"
    "med = shown if >10% above min; BE = break-even AH price per unit (after 5% cut); vend = vendor sell price; depth = qty/Listings[/Sellers];"
    "3h = listed qty ~3h>2h>1h ago>now and min-price change over that time; now = crafts from bags+bank of all chars, (Nv) = if you also buy vendor reagents;"
    "N10 = crafts until one more craft costs >10% more than the first (reagent price tiers), '?' = known price tiers ran out first, 40+ = no rise within 40; (v) in toBuy = sold by a vendor."
    "s2h/s7h/s24h/s7d = estimated units sold in the last 2 h / 7 h / 24 h / 7 days, sold@ = avg price they sold at (24 h, else 7 d); diff of API snapshots, ah.ps1 sales <item> for detail."
    "profit / margin% = (expected price x made, after the 5% AH cut) - cost, where expected price = min(sell, sold@): what buyers really paid when that is below the asking price"
    "  (sold@ counts from 2 sold units). Rows are sorted by it; recipes that only look profitable at the asking price are among the losing ones. toBuy = shortfall for 1 craft after bags+bank."
    "Flags: FLOOD = listed qty more than doubled vs the 3h low (dumping); LOW-reagent = AH reagent: < 10x the need listed, or < 100x and qty -40% from 3h max;"
    "thin-reagent = cheapest 8 price tiers don't hold enough, the rest priced at >= p25; NO-SALES = listed but nothing sold in 6+ h of data;"
    "ASK>SOLD(x) = AH min is 25%+ above the avg price that really sold (x); min<<median = one cheap lot; 1-listing;"
    "not-listed-now / stale-reagent / src=Auct = a TSM/Auctionator fallback price (may be stale); noPrice:<reagents> = no price anywhere."
    "SKILL-UP = cheapest known recipes per expected skill point: net/craft = cost - result sold at the expected price (else to a vendor); chance from the catalog colours"
    "  (orange 100%, yellow/green (grey - skill) / (grey - yellow); without them approx. optimal 100%, medium ~60%, easy ~20%); colours = when the recipe changes colour; negative = you earn."
    "WORTH LEARNING = recipes the character can learn right now that earn per craft (same expected price); RESTRICTED VENDOR = the same for patterns whose vendor needs reputation or is of the other faction (note); TIP = recipes that make the next 40 skill points cheaper."
    "Losing recipes are collapsed (-All lists them); several crafts: -Plan; -NoLegend hides this legend."
    }
    "Sales data really covers: $(SalesCovTxt $ctx)."
    $sortKey = @{ e = { if ($null -eq $_.profit) { -1e12 } else { $_.profit } }; Descending = $true }
    foreach ($g in ($rows | Group-Object char, prof)) {
        ""
        "== $($g.Group[0].char) - $($g.Group[0].prof)"
        $show = if ($All) { $g.Group } else { @($g.Group | Where-Object { $null -ne $_.profit -and $_.profit -gt 0 }) }
        $show | Sort-Object $sortKey | ForEach-Object { JoinRow ([ordered]@{
            recipe = $_.recipe; lvl = ReqLvl $ctx $_.oid; diff = $_.diff; cost = Fmt $_.cost; sell = Fmt $_.sell
            med = if ($_.med -and $_.sell -and $_.med -gt 1.1 * $_.sell) { Fmt $_.med } else { '' }
            profit = Fmt $_.profit; 'margin%' = $_.margin; BE = Fmt $_.be; vend = Fmt $_.vend; depth = $_.depth; '3h' = $_.trend }) (SalesCols $ctx $_.oid) `
            ([ordered]@{ now = $_.now; N10 = $(if ($null -ne $_.profit -and $_.profit -gt 0) { CraftsUntil $ctx $_.rec } else { '' }); flag = $_.flag; toBuy = $_.toBuy }) } | Out-Rows
        if (-not $All) {
            $lose = @($g.Group | Where-Object { $null -ne $_.profit -and $_.profit -le 0 } | Sort-Object profit -Descending)
            $np = @($g.Group | Where-Object { $null -eq $_.profit })
            if ($lose.Count) { "  + $($lose.Count) losing (closest: " + (($lose | Select-Object -First 3 | ForEach-Object { "$($_.recipe) $(Fmt $_.profit)" }) -join ', ') + ")" }
            if ($np.Count) { "  + $($np.Count) without AH price: " + (($np | ForEach-Object { $_.recipe }) -join ', ') }
        }

        # skill-up: net cost of one craft (after selling the result) divided by the expected skill points
        $chance = @{ optimal = 1.0; medium = 0.6; easy = 0.2 }
        $su = @($g.Group | Where-Object { $chance.ContainsKey([string]$_.diff) -and -not $_.noPrice } | ForEach-Object {
            $oid = [string][int]$_.output
            $back = if ($null -ne $_.sellR) { $_.sellR * $_.made * $AhKeep } elseif ($ctx.items[$oid] -and $ctx.items[$oid]['vendorSell']) { [double]$ctx.items[$oid]['vendorSell'] * $_.made } else { 0 }
            $net = $_.cost - $back; $cl = CatColours $ctx $_.pk $_.rec
            $ch = if ($cl) { Get-SkillChance $cl $_.rank } else { $chance[[string]$_.diff] }
            if ($ch -le 0) { return }
            [pscustomobject]@{ recipe = $_.recipe; oid = $oid; diff = $_.diff; ch = $ch; net = $net; per = $(if ($net -gt 0) { $net / $ch } else { $net }); depth = $_.depth; flag = $_.flag; toBuy = $_.toBuy; cols = ColTxt $cl $_.rank } } |
            Sort-Object per | Select-Object -First 6)
        if ($su.Count) {
            ""
            "  SKILL-UP:"
            $su | ForEach-Object { [pscustomobject][ordered]@{
                recipe = $_.recipe; lvl = ReqLvl $ctx $_.oid; diff = $_.diff; chance = '{0:P0}' -f $_.ch; 'net/craft' = Fmt $_.net; 'per point' = Fmt $_.per; colours = $_.cols; depth = $_.depth; flag = $_.flag; toBuy = $_.toBuy } } | Out-Rows
        }
        $g0 = $g.Group[0]
        if (-not ($ctx.cat -and $ctx.cat.recipes[$g0.pk])) { continue }
        # recipes the character doesn't know yet: the ones that earn now, and the ones that make levelling cheaper (the full route: -Learn)
        $rp = $null; $tipTo = [Math]::Min($g0.maxRank, $g0.rank + 40)
        if ($g0.rank -lt $g0.maxRank) { $rp = PlanRoute $ctx $g0.char $g0.pk $tipTo }
        $opts = if ($rp) { $rp.all } else { SkillOptions $ctx $g0.char $g0.pk }
        $bestKnown = ($g.Group | Where-Object { $null -ne $_.profit } | Measure-Object profit -Maximum).Maximum
        $earn = @($opts | Where-Object { -not $_.known -and $_.ok -and $_.s -le $g0.rank -and $_.net -lt 0 } | Sort-Object { $_.net })
        foreach ($wlPart in @(
                @{ head = 'WORTH LEARNING (not known yet, learnable now, earns per craft):'; rows = @($earn | Where-Object { -not $_.restricted } | Select-Object -First 3) },
                @{ head = 'WORTH LEARNING, RESTRICTED VENDOR (reputation or other faction, see note; earns per craft):'; rows = @($earn | Where-Object { $_.restricted } | Select-Object -First 6) })) {
            $wl = $wlPart.rows; if (-not $wl.Count) { continue }
            ""
            "  $($wlPart.head)"
            $wl | ForEach-Object { $si = if ($_.oid) { SellInfo $ctx $_.oid } else { $null }
                JoinRow ([ordered]@{ recipe = $_.name; lvl = ReqLvl $ctx $_.oid; get = $_.how; cost = Fmt $_.cost; 'profit/craft' = Fmt (-$_.net)
                    depth = $(if ($si -and $null -ne $si.q) { "$($si.q)/$($si.n)L" } else { '' }) }) (SalesCols $ctx $_.oid) `
                    ([ordered]@{ note = (@($(if ($null -eq $bestKnown -or (-$_.net) -gt $bestKnown) { 'BEATS every known recipe' }), $_.restricted) | Where-Object { $_ }) -join '; ' }) } | Out-Rows
        }
        if ($rp) {
            foreach ($a in @($rp.added | Select-Object -First 3)) {
                "  TIP: get $($a.o.name) (learn at $(SkillTxt $a.o.s $a.o.ss); $($a.o.how)): " + $(if ($a.txt -like 'needed*') { "without it some levels before $tipTo have no usable recipe" } else { "saves ~$($a.txt) on the way to $tipTo" }) + $(if ($a.o.note) { " [$($a.o.note)]" } else { '' }) }
            if ($rp.added) { "  (route with these: analyze.ps1 -Learn -Brief -Char $($g0.char) -Prof $($g0.pk) -Target $tipTo)" }
        }
    }

    # make-vs-buy for intermediates used by the recipes above
    $inter = @{}
    foreach ($rw in $rows) { foreach ($rg in $rw.reagents.Values) { $id = [string][int]$rg['id']; if ($ctx.makers[$id]) { $inter[$id] = $true } } }
    if ($inter.Count) {
        ""
        "== MAKE vs BUY (intermediates used by these recipes; unit prices, buying 1 unit)"
        $inter.Keys | ForEach-Object { $b = BuyCost $ctx $_ 1; $mk1 = MakeCost $ctx $_ 1 2
            [pscustomobject]@{ item = Name $ctx $_; buy = $b; make = if ($mk1) { $mk1.cost } else { $null }; via = if ($mk1) { "$($mk1.recipe) ($($mk1.char))" } else { '' } } } |
            Sort-Object item | ForEach-Object { [pscustomobject][ordered]@{
                item = $_.item; buy = Fmt $_.buy; make = Fmt $_.make
                verdict = if ($null -eq $_.make) { '-' } elseif ($null -eq $_.buy -or $_.make -lt $_.buy) { 'MAKE, saves ' + (Fmt ($(if ($null -ne $_.buy) { $_.buy - $_.make } else { 0 }))) } else { 'BUY, saves ' + (Fmt ($_.make - $_.buy)) }
                via = $_.via } } | Out-Rows
    }
}
