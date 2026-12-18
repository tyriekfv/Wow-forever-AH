# costs.ps1 - reagent and craft costs: AH ladder, vendor, make-vs-buy, sell prices, cost of N crafts.
# Part of analyze.ps1: only functions, every one gets the context $ctx as its first parameter (see the header of analyze.ps1). ASCII only.

function Add-Costs($ctx) {   # what is owned, who can craft what, and the caches of the pricing functions
    $ctx.owned = @{}   # item id -> qty in bags+bank of all characters
    foreach ($c in $ctx.db['chars'].Values) { foreach ($b in 'bags','bank') { if ($c[$b]) { foreach ($k in $c[$b].Keys) { $ctx.owned[$k] = [int]$ctx.owned[$k] + [int]$c[$b][$k] } } } }
    $ctx.costSrc = @{}   # per reagent: which source priced it last (for the recipe's src column)
    $ctx.thin = @{}      # reagents whose cheapest ladder tiers can't cover the needed qty
    $ctx.ladders = @{}
    # make-vs-buy: every recipe output of any scanned character can be crafted instead of bought
    $ctx.makers = @{}
    foreach ($ck in $ctx.db['chars'].Keys) { foreach ($p in $ctx.db['chars'][$ck]['professions'].Values) { foreach ($r in $p['recipes'].Values) {
        if ($r['output']) { $oid = [string][int]$r['output']; if (-not $ctx.makers[$oid]) { $ctx.makers[$oid] = @() }; $ctx.makers[$oid] += @{ char = $ck; rec = $r } } } } }
}

function Ladder($ctx, $id) {   # cheapest price tiers of the snapshot: List of [price, qty]
    if ($ctx.ladders.ContainsKey($id)) { return ,$ctx.ladders[$id] }
    $l = New-Object 'System.Collections.Generic.List[double[]]'; $m = $ctx.mItems[$id]
    if ($m -and $m['ladder']) { foreach ($e in ([string]$m['ladder'] -split ',')) { $pq = $e -split ':'; if ($pq.Count -eq 2) { $l.Add([double[]]@([double]$pq[0], [double]$pq[1])) } } }
    $ctx.ladders[$id] = $l; return ,$l }
function FillUnit($ctx, $id, $need) {   # average unit price to buy $need units walking up the ladder
    $m = $ctx.mItems[$id]; if (-not $m) { return $null }
    $lad = Ladder $ctx $id; if ($need -lt 1) { $need = 1 }
    if ($lad.Count -eq 0) { return @{ unit = [double]$m['min']; short = $false } }
    $left = $need; $sum = 0.0; $last = [double]$m['min']
    foreach ($t in $lad) { $take = [Math]::Min($left, $t[1]); $sum += $take * $t[0]; $left -= $take; $last = $t[0]; if ($left -le 0) { break } }
    $short = $left -gt 0
    if ($short) { $last = [Math]::Max($last, [double]$m['p25']); $sum += $left * $last }   # beyond the known tiers: at least p25
    @{ unit = $sum / $need; short = $short; top = $last } }
function BuyCost($ctx, $id, $need = 1) { $id = [string]$id; $best = $null; $src = $null   # cheapest unit price to buy; notes the source in $ctx.costSrc / $ctx.thin
    $m = $ctx.mItems[$id]; $it = $ctx.items[$id]
    if ($m) { $f = FillUnit $ctx $id $need; $best = $f.unit; $src = MSrc $ctx $id; $ctx.thin[$id] = $f.short }
    elseif ($it -and $null -ne $it['ah']) { $best = [double]$it['ah']; $src = 'Auct' }
    if ($it -and $it['vendorBuy'] -and ($null -eq $best -or [double]$it['vendorBuy'] -lt $best)) { $best = [double]$it['vendorBuy']; $src = 'vendor' }
    $ctx.costSrc[$id] = $src
    $best }
function MakeCost($ctx, $id, $need, $depth) {   # cheapest unit cost to craft $id (reagents themselves bought or made), or $null
    $id = [string]$id; if ($depth -le 0 -or -not $ctx.makers[$id]) { return $null }
    $best = $null
    foreach ($mr in $ctx.makers[$id]) { $rec = $mr.rec; $mm = ([double]$rec['minMade'] + [double]$rec['maxMade']) / 2; if ($mm -le 0) { $mm = 1 }
        $sum = 0.0; $ok = $true
        foreach ($rg in $rec['reagents'].Values) { $rid = [string][int]$rg['id']; $rq = [int]$rg['qty']
            $u = UnitCost $ctx $rid ([Math]::Ceiling($rq * $need / $mm)) ($depth - 1)
            if ($null -eq $u) { $ok = $false; break }; $sum += $u.cost * $rq }
        if ($ok -and ($null -eq $best -or $sum / $mm -lt $best.cost)) { $best = @{ cost = $sum / $mm; char = $mr.char; recipe = $rec['name']; rec = $rec; mm = $mm } } }
    $best }
function UnitCost($ctx, $id, $need, $depth) {   # cheaper of buying and crafting
    $b = BuyCost $ctx $id $need; $mk = MakeCost $ctx $id $need $depth
    if ($mk -and ($null -eq $b -or $mk.cost -lt $b)) { return @{ cost = $mk.cost; make = $true; buy = $b; char = $mk.char; recipe = $mk.recipe; rec = $mk.rec; mm = $mk.mm } }
    if ($null -eq $b) { return $null }
    @{ cost = $b; make = $false; buy = $b } }
function SellInfo($ctx, $id) { $id = [string]$id; $m = $ctx.mItems[$id]   # what the item is listed for: AH min, median, depth, source
    if ($m) { return @{ price = [double]$m['min']; med = [double]$m['med']; q = [int]$m['q']; n = [int]$m['n']; s = [int]$m['s']; src = (MSrc $ctx $id) } }
    $it = $ctx.items[$id]; if ($it -and $null -ne $it['ah']) { return @{ price = [double]$it['ah']; med = $null; q = $null; n = $null; s = $null; src = 'Auct' } }
    $null }

function VendorSold($ctx, $id) { $it = $ctx.items[[string]$id]; [bool]($it -and $it['vendorBuy']) }   # Auctionator saw it at a merchant
function VendSell($ctx, $id) { $it = $ctx.items[[string]$id]; if ($it -and $it['vendorSell']) { return [double]$it['vendorSell'] }
    if ($id) { $e = Idx $ctx $id; if ($e -and $e.sell) { return [double]$e.sell } }; $null }

function CraftCost($ctx, $r, $n) {   # total cost of $n crafts, reagents bought up the ladder for that volume (or crafted)
    $sum = 0.0; $short = $false
    foreach ($rg in $r['reagents'].Values) { $id = [string][int]$rg['id']; $q = [int]$rg['qty']
        $u = UnitCost $ctx $id ($q * $n) 2; if ($null -eq $u) { return $null }
        $sum += $u.cost * $q * $n
        if (-not $u.make -and $ctx.costSrc[$id] -ne 'vendor' -and $ctx.thin[$id]) { $short = $true } }
    @{ total = $sum; short = $short } }
function CraftsUntil($ctx, $r, $cap = 40) {   # crafts until one more craft costs > 110% of the first ('?' = the known price tiers ran out first, 'cap+' = never)
    $c1 = CraftCost $ctx $r 1; if (-not $c1 -or $c1.total -le 0 -or $c1.short) { return '' }
    $prevT = $c1.total
    for ($n = 2; $n -le $cap; $n++) { $c = CraftCost $ctx $r $n; if (-not $c) { return "$($n - 1)" }
        if ($c.short) { return "$($n - 1)?" }
        if ($c.total - $prevT -gt 1.1 * $c1.total) { return "$($n - 1)" }
        $prevT = $c.total }
    "$cap+" }
function Made($r) { $mm = ([double]$r['minMade'] + [double]$r['maxMade']) / 2; if ($mm -le 0) { 1.0 } else { $mm } }
