# plan.ps1 - Claude's trade plan: draft it from the saved data, check it against the user's gold, write it into the
# installed addon (Interface\AddOns\CraftAdvisor\Plan.lua). /reload in game loads it; the user presses Next once per action.
# Usage: plan.ps1 -Draft [-Out draft.json] [-Reserve 10g] [-Char Name] [-File CraftAdvisor.lua]   (reads only; writes the draft json)
#        plan.ps1 -Steps <plan.json> [-Note text] [-Reserve 10g] [-Char Name] [-File CraftAdvisor.lua] [-AddonDir path]
#        plan.ps1 -Clear [-AddonDir path]
# plan.json = array of steps, in the order they should run. Money in copper or "1g20s".
#   { "a": "buy",    "id": 2318, "qty": 20, "max": 6000, "use": "resell|vendor|de|keep", "value": 10000, "why": "..." }
#   { "a": "post",   "id": 4306, "qty": 20, "price": 2100, "floor": 1500, "clear": true, "why": "..." }
#        var = the ending of gear ("of the Bear") as the addon's key (Endings.lua), on buy and post steps. Gear with an ending is
#        always priced in game by its ending, whatever price says.
#        price = the market price to post at (never undercut). In game, other players' listings below it are bought out
#        first when reselling them at that price pays and it fits the plan's budget (clear: false = never); else it posts at price.
#   { "a": "cancel", "id": 4306, "qty": 1, "why": "..." }   own active auctions of the item
#   { "a": "vendor", "id": 2589, "qty": 5, "why": "..." }   sell to a merchant (the merchant button sells it, with the junk)
# The whole plan must fit the gold of the character (minus -Reserve): every buy at its max, plus estimated deposits.
# A plan that doesn't fit is refused, so a written plan can always be completed in full. ASCII only.
param([string]$Steps, [string]$Note, [switch]$Clear, [switch]$Draft, [string]$Out, $Reserve = 0, [string]$Char, [string]$File,
      [string]$Settings = (Join-Path ([string]$env:USERPROFILE) 'wow-forever-ah\settings.json'), [string]$AddonDir)
$ErrorActionPreference = 'Stop'
trap { Write-Output "ERROR: $($_.Exception.Message)"; exit 1 }
. (Join-Path $PSScriptRoot '..\lib\common.ps1')

$cut = 0.05   # AH cut
# ---------- the saved data: gold, bags, TSM prices, last market scan ----------
function Load-Db {
    $cfg = if (Test-Path $Settings) { Get-WfSettings $Settings } else { $null }
    if (-not $File) {
        $f = Find-CraftAdvisorFile (Get-WfSettings $Settings).wowPath
        if (-not $f) { throw 'CraftAdvisor.lua not found - Save + Reload in game first.' }
        $script:File = $f.FullName
    }
    $db = Read-LuaSavedVar $File 'CraftAdvisorDB'
    if ($db -isnot [Collections.IDictionary] -or -not $db['chars']) { throw "no character data in $File - Save + Reload in game first." }
    $tsm = Merge-WfPrices $db $cfg   # fresh prices and sales of the TSM desktop app, for every item in the scan
    # the character: -Char, else the one whose bags were saved last
    $best = $null
    foreach ($k in $db['chars'].Keys) {
        $c = $db['chars'][$k]
        if ($Char -and ($k -split '-')[0] -ne $Char) { continue }
        if (-not $best -or [double]$c['bagsScanned'] -gt [double]$best.c['bagsScanned']) { $best = @{ key = $k; c = $c } }
    }
    if (-not $best) { throw "no character '$Char' in the saved data" }
    @{ db = $db; charKey = $best.key; char = $best.c; gold = [double]$best.c['money']; tsm = $tsm }
}
function Info($d, $id) { $it = $d.db['items']; if ($it) { $it[[string][int]$id] } }
function ItemName($d, $id) { $i = Info $d $id; if ($i -and $i['name']) { $i['name'] } else { "item $id" } }
function VendorSell($d, $id) { $i = Info $d $id; if ($i -and $i['vendorSell']) { [double]$i['vendorSell'] } else { 0 } }
# deposit estimate (the game shows the real one): 20% of the merchant price for 8 h (measured 2026-12-18), three times that for 24 h.
# Like the addon (Trade.lua, Duration): 24 h while that is at most 5% of the market value, else 8 h
function Deposit($d, $id, $qty) {
    $dep8 = (VendorSell $d $id) * $qty * 0.2
    $i = Info $d $id; $mv = if ($i -and $i['market']) { [double]$i['market'] * $qty } else { 0 }
    [Math]::Ceiling($(if ($dep8 * 3 -le $mv * 0.05) { $dep8 * 3 } else { $dep8 }))
}
$reserveC = ConvertTo-Copper $Reserve; if ($null -eq $reserveC) { throw "-Reserve '$Reserve' is not an amount" }

# ---------- -Draft: every bag item goes where it pays most; buyouts below market by best return per gold ----------
# Per item (not soulbound, not in settings keepItems): post at market when market*0.95*qty - deposit beats the merchant,
# else sell it to the merchant (never gear: a merchant item that is gear stays). Then all below-market listings that
# resell at market with a gain, best gain per gold first, while the budget lasts.
if ($Draft) {
    $d = Load-Db
    $scan = if ($d.db['market']) { $d.db['market']['latest'] } else { $null }
    $budget = $d.gold - $reserveC
    "DRAFT for $($d.charKey): gold $(Fmt $d.gold), reserve $(Fmt $reserveC), budget $(Fmt $budget)."
    "Prices: $(Get-TsmLine $d.tsm $d.db['pricesUpdated']); market scan $(if ($scan) { LocalT $scan['time'] } else { 'none (no buyouts possible)' })."
    $st = $d.db['settings']
    function SetNum($k, $def) { if ($st -and $null -ne $st[$k]) { [double]$st[$k] } else { $def } }
    $minRate = (SetNum 'minSaleRate' 10) / 100; $minDay = SetNum 'minSoldDay' 1
    # TSM region sales: sale rate (0-1) and sold per day; $null when TSM had none
    function Sales($i) { if ($i -and $null -ne $i['saleRate']) { @([double]$i['saleRate'], [double]$i['soldDay']) } }
    # what a resale is really worth: what buyers pay (TSM region sale average) when that is below the market value;
    # a few joke listings can pull the market value of a cheap item up tenfold
    function RealValue($i, $mkt) { if ($i -and $i['saleAvg']) { [Math]::Min($mkt, [double]$i['saleAvg']) } else { $mkt } }
    function SellsWell($sv) { $sv -and $sv[0] -ge $minRate -and $sv[1] -ge $minDay }
    function SalesTxt($sv) { if ($sv) { '{0:0}% sell, {1:0.#}/day' -f ($sv[0] * 100), $sv[1] } else { 'no TSM sales data' } }
    $keep = @{}
    if (Test-Path $Settings) { foreach ($k in @((Get-WfSettings $Settings).keepItems)) { if ($k) { $keep[[string][int]$k] = $true } } }
    $bound = $d.char['bound']
    $bags = $d.char['bags']
    $posts = @(); $vend = @(); $opts = @(); $rows = @(); $notes = @{}
    foreach ($k in $bags.Keys) {
        $id = [int]$k; $qty = [int]$bags[$k]; $i = Info $d $id
        $name = ItemName $d $id; $vs = VendorSell $d $id
        if ($keep[[string]$id]) { $rows += [pscustomobject]@{ item = $name; qty = $qty; value = '-'; decision = 'keep (keepItems)' }; continue }
        if ($bound -and $bound[[string]$id]) { $rows += [pscustomobject]@{ item = $name; qty = $qty; value = '-'; decision = 'soulbound: skipped' }; continue }
        $gear = $i -and ([int]$i['class'] -in 2, 4)
        $grey = $i -and $null -ne $i['quality'] -and [int]$i['quality'] -eq 0
        $mkt = if ($i -and $i['market']) { [double]$i['market'] } else { 0 }
        $dep = Deposit $d $id $qty
        # a listing that doesn't sell expires and is posted again: expect deposit / sale rate in deposits
        $sv = Sales $i
        $expDep = if ($sv) { $dep / [Math]::Max($sv[0], 0.05) } else { $dep }
        $postNet = $mkt * (1 - $cut) * $qty - $expDep
        if ($mkt -gt 0 -and $postNet -gt $vs * $qty) {
            $posts += [pscustomobject]@{ id = $id; qty = $qty; market = $mkt; dep = $dep; net = $postNet; name = $name; sales = $sv }
        } elseif ($vs -gt 0 -and -not $gear -and -not $grey) {
            $vend += [pscustomobject]@{ id = $id; qty = $qty; total = $vs * $qty }
            $rows += [pscustomobject]@{ item = $name; qty = $qty; value = Fmt ($vs * $qty); decision = "sell to merchant (pays more than the AH after cut and expected deposits; $(SalesTxt $sv))" }
        } elseif ($vs -gt 0 -and $grey) {
            $rows += [pscustomobject]@{ item = $name; qty = $qty; value = Fmt ($vs * $qty); decision = 'junk: merchant button sells it' }
        } else {
            $rows += [pscustomobject]@{ item = $name; qty = $qty; value = '-'; decision = $(if ($gear) { 'gear without a better AH price: left alone' } else { 'no TSM price and no vendor price: left alone' }) }
        }
    }
    # already listed by this character (addon 1.14.0 saves it; older than a day = all expired), and all it holds to sell
    $own = $d.char['auctions']
    if ($own -and ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [double]$own['t']) -ge 86400) { $own = $null }
    $resell = if ($d.db['queue']) { $d.db['queue']['resell'] }
    function Listed($id) { if ($own -and $own['items'] -and $own['items'][[string]$id]) { [int]$own['items'][[string]$id] } else { 0 } }
    function Holding($id) {
        $b = if ($bags[[string]$id]) { [int]$bags[[string]$id] } else { 0 }
        $r = if ($resell -and $resell[[string]$id]) { [int]$resell[[string]$id] } else { 0 }
        [Math]::Max($b, $r) + (Listed $id)
    }
    # the posts' deposits come first: what is already in the bags is sold before any gold is spent
    $posts = @($posts | Sort-Object net -Descending)
    $postOk = @{}
    foreach ($p in $posts) { if ($p.dep -le $budget) { $budget -= $p.dep; $postOk[$p.id] = $true } }
    # buyout options of items being posted: all tiers below market, as one block per item
    $hold = @{}   # posts that wait: too many listed far below market
    $postIds = @{}; foreach ($p in $posts) { if ($postOk[$p.id]) { $postIds[$p.id] = $p } }
    if ($scan -and $scan['items']) {
        foreach ($p in $postIds.Values) {
            $e = $scan['items'][[string]$p.id]; if (-not $e) { continue }
            if ($e['v']) { $notes[$p.id] = 'priced in game by its ending'; continue }   # listings of other endings say nothing
            $q = 0; $cost = 0; $gain = 0; $top = 0; $half = 0
            $real = RealValue (Info $d $p.id) $p.market
            foreach ($m in [regex]::Matches([string]$e['ladder'], '(\d+):(\d+)')) {
                $u = [double]$m.Groups[1].Value; $n2 = [int]$m.Groups[2].Value
                if ($u -ge $p.market) { break }
                if ($u * 2 -lt $p.market) { $half += $n2 }
                $q += $n2; $cost += $u * $n2; $gain += ($real * (1 - $cut) - $u) * $n2; $top = $u
            }
            if ($q -le 0) { continue }
            # more than a day of sales listed at less than half our price: a post at market can't sell now (same rule in game, Trade.lua CheapWall)
            if ($p.sales -and $half -gt [Math]::Max(1, [Math]::Floor($p.sales[1]))) { $hold[$p.id] = $half; $budget += $p.dep; continue }
            # bought to resell: it must sell, and not more than about a day of region sales
            if (-not (SellsWell $p.sales)) { $notes[$p.id] = "$q below market: not bought out, $(SalesTxt $p.sales)"; continue }
            if ($q + (Listed $p.id) -gt [Math]::Max(1, [Math]::Floor($p.sales[1]))) { $notes[$p.id] = "$q below market$(if (Listed $p.id) { " and $(Listed $p.id) of yours listed" }): not bought out, more than a day of sales ($(SalesTxt $p.sales))"; continue }
            $dq = Deposit $d $p.id $q
            $opts += [pscustomobject]@{ id = $p.id; q = $q; cost = $cost + $dq; need = $top * $q + $dq; gain = $gain - $dq; top = $top; market = $p.market; spend = $cost; real = $real }
        }
    }
    # deals anywhere in the scan (same rules as the addon's Find deals): snipes to resell at market, disenchant buys,
    # items a merchant pays more for. Items being posted from the bags are covered by their buyout above.
    $minProfit = SetNum 'minProfit' 500; if ($minProfit -eq 5000) { $minProfit = 500 }       # old default
    $vendMin = SetNum 'vendorMinProfit' 50; if ($vendMin -eq 200) { $vendMin = 50 }
    $minRoi = (SetNum 'minRoi' 15) / 100; $snipePct = (SetNum 'snipePct' 70) / 100; $maxUnit = SetNum 'maxBuyUnit' 0
    $canDE = [bool]$d.char['canDE']
    # a deal must earn this much per press. Stackable items: 2 presses to buy all of them, 1 to post; the others are one auction
    # per item and press, and what is resold or disenchanted takes a second press each (same rule in game, Trade.lua WorthClicks)
    $perPress = SetNum 'minPerPress' 200
    function OneByOne($i, $e) {
        if ($i -and $null -ne $i['stack']) { return [int]$i['stack'] -le 1 }
        $e -and [double]$e['n'] -gt 1 -and [double]$e['n'] -eq [double]$e['q']   # every listing is a single item
    }
    # units listed below the market value, bought ones included. The ladder has only the 8 cheapest prices: when all of them are
    # below market, the units beyond it count as below market too
    function BelowMarket($e, $tiers, $mkt) {
        $below = 0; $all = 0; $last = 0
        foreach ($t in $tiers) { $all += $t[1]; $last = $t[0]; if ($t[0] -lt $mkt) { $below += $t[1] } }
        if ($last -lt $mkt -and [double]$e['q'] -gt $all) { $below += [double]$e['q'] - $all }
        $below
    }
    $chk = [ordered]@{ held = 0; clicks = 0; scanned = 0; priced = 0; snipe = 0; de = 0; vendor = 0; deGear = 0; slow = 0; wall = 0 }
    if ($scan -and $scan['items']) {
        foreach ($k in $scan['items'].Keys) {
            $id = [int]$k; $chk.scanned++
            $i = Info $d $id
            $mkt = if ($i -and $i['market']) { [double]$i['market'] } else { 0 }
            if ($mkt -gt 0) { $chk.priced++ }
            if ($postIds[$id]) { continue }
            $vs = VendorSell $d $id
            $dev = if ($i -and $i['de']) { [double]$i['de'] } else { 0 }
            $q2 = if ($i -and $null -ne $i['quality']) { [int]$i['quality'] } else { -1 }
            $isGear = $i -and ([int]$i['class'] -in 2, 4)
            if ($isGear -and $q2 -ge 2 -and $q2 -le 4) { $chk.deGear++ }
            $uses = @{}
            if ($vs -gt 0) { $uses.vendor = { param($p) $vs - $p } }
            if ($canDE -and $isGear -and $q2 -ge 2 -and $q2 -le 4 -and $dev -gt 0) { $uses.de = { param($p) $dev * (1 - $cut) - $p } }
            $sv = Sales $i
            $real = RealValue $i $mkt
            # gear with random endings: the market value is a blend of all endings, so no snipe by it (the addon finds good endings)
            $blended = $scan['items'][$k]['v'] -or (-not $scan['ends'] -and $isGear -and $q2 -eq 2)
            if ($blended) { }
            elseif ($mkt -gt 0 -and (SellsWell $sv)) { $uses.snipe = { param($p) if ($p -le $real * $snipePct) { $real * (1 - $cut) - $p } else { 0 } } }
            elseif ($mkt -gt 0) { $chk.slow++ }
            $capDay = if ($sv) { [Math]::Max(1, [Math]::Floor($sv[1])) } else { 0 }
            $room = $capDay
            if ($uses.snipe) { $room = $capDay - (Holding $id); if ($room -le 0) { $uses.Remove('snipe'); $chk.held++ } }   # what is held already counts
            $tiers = @(foreach ($m in [regex]::Matches([string]$scan['items'][$k]['ladder'], '(\d+):(\d+)')) { , @([double]$m.Groups[1].Value, [int]$m.Groups[2].Value) })
            $best = $null
            $single = OneByOne $i $scan['items'][$k]
            foreach ($use in $uses.Keys) {
                $each = if ($single) { $perPress * $(if ($use -eq 'vendor') { 1 } else { 2 }) } else { 0 }
                $all = if ($single) { 0 } else { $perPress * $(if ($use -eq 'vendor') { 2 } else { 3 }) }
                $tooLittle = $false
                $a = @{ use = $use; q = 0; gain = 0; spend = 0; top = 0 }
                foreach ($t in $tiers) {
                    if ($maxUnit -gt 0 -and $t[0] -gt $maxUnit) { break }
                    $pu = & $uses[$use] $t[0]
                    if ($pu -le 0) { break }
                    if ($pu -lt $each) { $tooLittle = $true; break }
                    $n3 = $t[1]
                    if ($use -eq 'snipe') { if ($a.q -ge $room) { break }; $n3 = [Math]::Min($n3, $room - $a.q) }   # a day of sales at most, with what is held
                    $a.q += $n3; $a.gain += $pu * $n3; $a.spend += $t[0] * $n3; $a.top = $t[0]
                }
                if ($use -eq 'snipe') {
                    $a.gain -= Deposit $d $id $a.q
                    # posted at market (never undercut), it sells only after everything that stays listed below market
                    $a.wall = $a.q -gt 0 -and (BelowMarket $scan['items'][$k] $tiers $mkt) -gt $capDay
                }
                $ok = if ($use -eq 'vendor') { $a.gain -ge $vendMin } else { $a.gain -ge $minProfit -and $a.gain -ge $a.spend * $minRoi }
                if ($ok -and $a.gain -lt $all) { $ok = $false; $tooLittle = $true }
                if ($tooLittle -and -not $ok) { $chk.clicks++ }
                if ($a.wall) { if ($ok) { $chk.wall++ }; continue }
                if ($a.q -gt 0 -and $ok -and (-not $best -or $a.gain -gt $best.gain)) { $best = $a }
            }
            if ($best) {
                $chk[$best.use]++
                $opts += [pscustomobject]@{ id = $id; q = $best.q; cost = $best.spend + $(if ($best.use -eq 'snipe') { Deposit $d $id $best.q } else { 0 });
                    need = $best.top * $best.q + $(if ($best.use -eq 'snipe') { Deposit $d $id $best.q } else { 0 });
                    gain = $best.gain; top = $best.top; market = $mkt; spend = $best.spend; kind = $best.use; name = ItemName $d $id }
            }
        }
    }
    # gear with a good ending listed far below the others with that ending: found by the addon right after the scan
    $endings = 0
    if ($scan -and $scan['endingDeals']) {
        foreach ($e in @($scan['endingDeals'].Values)) {
            if (-not $e['id'] -or -not $e['var']) { continue }
            $endings++
            if ([double]$e['profit'] -lt [int]$e['qty'] * 2 * $perPress) { $chk.clicks++; continue }
            $id = [int]$e['id']; $q = [int]$e['qty']; $dq = Deposit $d $id $q
            $end = if ($d.db['endings'] -and $d.db['endings']['names']) { $d.db['endings']['names'][[string]$e['var']] }
            $opts += [pscustomobject]@{ id = $id; q = $q; cost = [double]$e['cost'] + $dq; need = [double]$e['max'] * $q + $dq; gain = [double]$e['profit'];
                top = [double]$e['max']; market = [double]$e['value']; spend = [double]$e['cost']; kind = 'ending'; name = "$(ItemName $d $id) $end".Trim(); var = [string]$e['var'] }
        }
    }
    # .cost = what the listings cost; .need = what must be free for it, every unit at the step's max: -Steps and the game
    # reserve that much, so the budget has to count it too or the finished plan would be refused
    $buys = @{}; $deals = @(); $dealSkip = 0; $dealSpend = 0; $dealGain = 0
    foreach ($o in @($opts | Sort-Object @{ e = { if ($_.cost -gt 0) { $_.gain / $_.cost } else { 0 } } } -Descending)) {
        if (-not $o.kind) {
            if ($o.gain -le 0) { $notes[$o.id] = "$($o.q) below market: buyout would not pay$(if ($o.real -lt $o.market) { ", buyers really pay $(Fmt $o.real)" })"; continue }
            if ($o.need -gt $budget) { $notes[$o.id] = "$($o.q) below market: buyout $(Fmt $o.spend) does not fit the budget"; continue }
            $budget -= $o.need; $buys[$o.id] = $o; continue
        }
        if ($o.need -gt $budget -or $deals.Count -ge 100) { $dealSkip++; continue }
        $budget -= $o.need; $deals += $o; $dealSpend += $o.spend; $dealGain += $o.gain
    }
    $drafted = New-Object System.Collections.Generic.List[object]
    foreach ($p in $posts) {
        if (-not $postOk[$p.id]) { $rows += [pscustomobject]@{ item = $p.name; qty = $p.qty; value = Fmt ($p.market * $p.qty); decision = "SKIPPED: deposit about $(Fmt $p.dep) does not fit the budget" }; continue }
        if ($hold[$p.id]) { $rows += [pscustomobject]@{ item = $p.name; qty = $p.qty; value = Fmt ($p.market * $p.qty); decision = "kept for now: $($hold[$p.id]) listed at less than half of market, more than a day of sales [$(SalesTxt $p.sales)]" }; continue }
        $dec = 'post at market'
        if ($buys[$p.id]) {
            $o = $buys[$p.id]
            $drafted.Add([pscustomobject][ordered]@{ a = 'buy'; id = $p.id; qty = $o.q; max = [long]$o.top; use = 'resell'; value = [long]$p.market; why = "buy out $($o.q) below market $(Fmt $p.market)" })
            $dec = "buy out $($o.q) below market for $(Fmt $o.spend) (gain about $(Fmt $o.gain)), then post all at market"
        } elseif ($notes[$p.id]) { $dec = "post at market ($($notes[$p.id]))" }
        $drafted.Add([pscustomobject][ordered]@{ a = 'post'; id = $p.id; qty = $p.qty; price = [long]$p.market; floor = [long][Math]::Ceiling((VendorSell $d $p.id) / (1 - $cut)); why = "post at market $(Fmt $p.market)" })
        $rows += [pscustomobject]@{ item = $p.name; qty = $p.qty; value = Fmt ($p.market * $p.qty); decision = "$dec [$(SalesTxt $p.sales)]" }
    }
    $kindWhy = @{ ending = 'good ending listed cheap: resell'; snipe = 'snipe: resell at market'; de = 'buy to disenchant'; vendor = 'buy to sell to a merchant' }
    $dealRows = foreach ($o in $deals) {
        $use = if ($o.kind -in 'snipe', 'ending') { 'resell' } else { $o.kind }
        $step = [ordered]@{ a = 'buy'; id = $o.id; qty = $o.q; max = [long]$o.top; use = $use }
        if ($o.kind -eq 'ending') { $step.var = $o.var }
        if ($use -eq 'resell') { $step.value = [long]$o.market }
        $step.why = "$($kindWhy[$o.kind]), profit about $(Fmt $o.gain)"
        $drafted.Add([pscustomobject]$step)
        [pscustomobject]@{ item = $o.name; qty = $o.q; cost = Fmt $o.spend; profit = Fmt $o.gain; kind = $kindWhy[$o.kind] }
    }
    foreach ($v in $vend) { $drafted.Add([pscustomobject][ordered]@{ a = 'vendor'; id = $v.id; qty = $v.qty; why = "merchant pays $(Fmt $v.total)" }) }
    ''
    'YOUR BAGS:'
    $rows | Out-Rows
    ''
    'CHECKED IN THE MARKET SCAN:'
    if (-not $scan) { '  no market scan saved: no snipes, disenchant or merchant buys could be checked (Scan market, then Save + Reload).' }
    else {
        "  $($chk.scanned) item(s) in the scan, $($chk.priced) with a TSM market value."
        "  snipes (at or below $([int]($snipePct * 100))% of market, resold at market): $($chk.snipe) found; $($chk.slow) item(s) never sniped because they sell slowly or TSM has no sales data (needs $([int]($minRate * 100))% sale rate and $minDay+ sold a day); $($chk.wall) look cheap but more than a day of sales is listed below market"
        if ($canDE) { "  disenchant buys (green-epic gear below its TSM disenchant value): $($chk.de) found of $($chk.deGear) gear item(s)" }
        else { "  disenchant buys: off - this character can't disenchant ($($chk.deGear) gear item(s) seen)" }
        if ($scan['ends']) { "  good endings (gear like 'of the Bear' listed far below the same item with the same ending): $endings found; endings read for $($scan['ends']['read']) of $($scan['ends']['gear']) gear listings" }
        else { '  good endings: not checked, this scan was made by an addon older than 1.11.0 (Scan market again)' }
        "  merchant buys (listed below what a merchant pays): $($chk.vendor) found"
        "  a day of sales or more already held (bags, mail, listed): $($chk.held)"
        "  not worth the clicking (under $(Fmt $perPress) per press): $($chk.clicks)"
        "  rules: at least $(Fmt $minProfit) and $([int]($minRoi * 100))% profit per deal (merchant buys: $(Fmt $vendMin)); best profit per gold first, while the budget lasts."
        "  taken: $($deals.Count) deal(s), spend $(Fmt $dealSpend), profit about $(Fmt $dealGain)$(if ($dealSkip) { "; $dealSkip more did not fit the budget" })."
    }
    if ($dealRows) { ''; 'DEALS IN THE PLAN:'; $dealRows | Out-Rows }
    if (-not $Out) { $Out = Join-Path ([IO.Path]::GetTempPath()) 'wf-plan-draft.json' }
    ConvertTo-Json -InputObject ([object[]]$drafted.ToArray()) -Depth 4 | Set-Content $Out -Encoding ASCII
    "DRAFT: $($drafted.Count) step(s) written to $Out; budget left after it $(Fmt $budget)."
    'Write it as is: plan.ps1 -Steps <file> -Note "..." (the user does not review plans).'
    exit 0
}

if (-not $AddonDir) { $AddonDir = Join-Path (Get-WfSettings $Settings).wowPath 'Interface\AddOns\CraftAdvisor' }
if (-not (Test-Path $AddonDir)) { throw "CraftAdvisor is not installed at $AddonDir - run setup.ps1 -AddonOnly first." }
$out = Join-Path $AddonDir 'Plan.lua'
$head = "-- CraftAdvisor trade plan, written by plan.ps1 on $(Get-Date -Format 'yyyy-MM-dd HH:mm'). /reload in game loads it.`n"

if ($Clear) {
    [IO.File]::WriteAllText($out, $head + "CraftAdvisorPlan = nil`n")
    "PLAN: cleared ($out). /reload in game."
    exit 0
}
if (-not $Steps -or -not (Test-Path $Steps)) { throw "-Steps <plan.json> is required (or -Clear)." }

function LuaStr([string]$s) { '"' + ($s -replace '\\', '\\' -replace '"', '\"' -replace "`r?`n", ' ') + '"' }
function Money($v, [string]$what) {
    $c = ConvertTo-Copper $v
    if ($null -eq $c -or $c -le 0) { throw "step ${n}: $what '$v' is not a price" }
    [long][Math]::Round($c)
}

$d = Load-Db
$list = Get-Content $Steps -Raw | ConvertFrom-Json   # not inside @(): Windows PowerShell 5.1 would nest the array
$list = @($list)
$lines = @(); $n = 0; $summary = @{ buy = 0; post = 0; cancel = 0; vendor = 0 }; $spend = 0; $deps = 0
foreach ($s in $list) {
    $n++
    $a = [string]$s.a; $id = [int]$s.id
    $qty = if ($null -ne $s.qty) { [int]$s.qty } else { 1 }
    if ($a -notin 'buy', 'post', 'cancel', 'vendor') { throw "step ${n}: a must be buy, post, cancel or vendor (got '$a')" }
    if ($id -le 0) { throw "step ${n}: id is missing" }
    if ($qty -le 0) { throw "step ${n}: qty must be above 0" }
    $f = @("a = `"$a`"", "id = $id", "qty = $qty")
    if ($null -ne $s.var) {
        if ([string]$s.var -notmatch '^(s?-?\d+(\+\d+)*)?$') { throw "step ${n}: var '$($s.var)' is not an ending key" }
        $f += "var = $(LuaStr $s.var)"
    }
    if ($a -eq 'buy') {
        $max = Money $s.max 'max'
        $f += "max = $max"; $spend += $max * $qty
        $use = if ($s.use) { [string]$s.use } else { 'keep' }
        if ($use -notin 'resell', 'vendor', 'de', 'keep') { throw "step ${n}: use must be resell, vendor, de or keep (got '$use')" }
        $f += "use = `"$use`""
        if ($use -eq 'resell' -and $null -eq $s.value) { throw "step ${n}: a resell buy needs value (the price to post it at)" }
    }
    if ($a -eq 'post') {
        if ($null -ne $s.price) { $f += "price = $(Money $s.price 'price')" }
        if ($null -ne $s.floor) { $f += "floor = $(Money $s.floor 'floor')" }
        if ($s.clear -eq $false) { $f += 'clear = false' }
        $deps += Deposit $d $id $qty
    }
    if ($a -eq 'buy' -and $s.use -eq 'resell') { $deps += Deposit $d $id $qty }
    if ($null -ne $s.value) { $f += "value = $(Money $s.value 'value')" }
    if ($s.why) { $f += "why = $(LuaStr $s.why)" }
    $lines += "        { " + ($f -join ', ') + " },"
    $summary[$a]++
}
# the whole plan must fit: every buy at its max price plus the deposits, within gold minus the reserve
$budget = $d.gold - $reserveC
if ($spend + $deps -gt $budget) {
    throw ("the plan needs up to $(Fmt ($spend + $deps)) (buys $(Fmt $spend) + deposits about $(Fmt $deps)), but $($d.charKey) has $(Fmt $d.gold)" +
        $(if ($reserveC) { " minus reserve $(Fmt $reserveC)" }) + ". Make it smaller: it must be completable in full.")
}
$made = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$noteLua = if ($Note) { "    note = $(LuaStr $Note),`n" } else { '' }
$body = $head + "CraftAdvisorPlan = {`n    made = $made,`n    char = $(LuaStr $d.charKey),`n    budget = $([long]$budget),`n$noteLua    steps = {`n" + ($lines -join "`n") + "`n    },`n}`n"
[IO.File]::WriteAllText($out, $body)
"PLAN: $n step(s) written to $out (buy $($summary.buy), post $($summary.post), cancel $($summary.cancel), vendor $($summary.vendor)); buys spend at most $(Fmt $spend) + deposits about $(Fmt $deps), of $(Fmt $d.gold) gold ($($d.charKey)); left for buyouts at post time: $(Fmt ($budget - $spend - $deps))."
"NEXT: the user does /reload in game, opens the auction house and presses Next (or the bound key) once per action."
