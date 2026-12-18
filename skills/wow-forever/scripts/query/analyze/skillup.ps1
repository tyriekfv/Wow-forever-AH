# skillup.ps1 - recipe catalog (scripts\data\catalog.ps1) and the skill-up route (known recipes + recipes to learn).
# Part of analyze.ps1: only functions, every one gets the context $ctx as its first parameter (see the header of analyze.ps1). ASCII only.

$MinChance = 0.3   # constant: the route skips crafts with a lower skill-up chance (too many crafts per point)
$GapCost = 1e7     # constant: a skill level no recipe covers counts as 1000g per point

# Recipe catalog: skill colours of known recipes and recipes still to learn (-Learn, WORTH LEARNING, TIP lines). Prints one CATALOG: line.
# Builds the catalog first (catalog.ps1, network) when the installed game build has none yet.
# Run before Add-History: catWant lists the catalog items whose history is read. $Load = $false leaves the catalog out (-Plan).
function Add-Catalog($ctx, [bool]$Load = $true, [string]$ScriptsDir, [string]$AhSettings) {
    $ctx.cat = $null; $ctx.catWant = @{}; $cfg = $ctx.cfg
    $ctx.faction = if ($cfg -and $cfg.faction) { ([string]$cfg.faction).Substring(0, 1).ToUpper() } else { $null }   # H / A: skips the other faction's vendors
    if (-not $Load -or -not $cfg) { return }
    foreach ($a in Get-AddonCompat $cfg.wowPath) { if ($a.changed) { "NOTE: $($a.name) $($a.version) is newer than the scripts were checked against ($($a.tested)) (docs\dev.md `"Other addons`")" } }
    $inst =Get-InstalledBuild $cfg.wowPath; $st = Get-CatalogState $cfg.dataDir
    $have = $st -and $st.build -and (Test-Path (Join-Path (Get-CatalogDir $cfg.dataDir) "$($st.build)\recipes.json"))
    if ($ScriptsDir -and (-not $have -or ($inst -and $st.installed -ne $inst))) {   # new game build (or no catalog yet): build it now
        $o = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $ScriptsDir 'data\catalog.ps1') -Settings $AhSettings | ForEach-Object { "$_" })
        if ($o.Count -and $o[-1] -like 'ERROR*') { $o[-1] } }
    try { $ctx.cat = Read-Catalog $cfg.dataDir } catch { "ERROR: recipe catalog unreadable: $($_.Exception.Message) - rebuild it: scripts\data\catalog.ps1 -Force" }
    if (-not $ctx.cat) { "CATALOG: none - no skill-up colours, -Learn, WORTH LEARNING or TIP; build it with scripts\data\catalog.ps1 (needs the network once)"; return }
    (Get-CatalogLine $ctx.cat) + $(if ($inst -and $ctx.cat.installed -ne $inst) { "; OLD: the game is now $inst, rebuilding failed (see the ERROR above)" } else { '' })
    $chars = $ctx.db['chars']
    foreach ($ck in $chars.Keys) { foreach ($pk in $chars[$ck]['professions'].Keys) {
        $p = $chars[$ck]['professions'][$pk]; $cat = $ctx.cat.recipes[$pk]; if (-not $cat) { continue }
        foreach ($e in $cat.Values) { if ([int]$e['s'] -gt [int]$p['maxRank']) { continue }
            if ($e['o']) { $ctx.catWant[[string]$e['o']] = $true }
            foreach ($pt in @($e['p'])) { if ($pt) { $ctx.catWant[[string]$pt['i']] = $true } }
            if ($e['r']) { foreach ($i in ($e['r'] -split ',')) { $ctx.catWant[($i -split ':')[0]] = $true } } } } }
}

# ---------- skill-up route (catalog colours + known recipes + recipes to learn) ----------
function CatColours($ctx, $pk, $rec) {   # int[4] colour thresholds of a scanned recipe, or $null
    $cat = $ctx.cat; if (-not $cat) { return $null }
    $e = if ($rec['id']) { $cat.bySpell[[string][long]$rec['id']] } else { $null }
    if (-not $e -and $cat.recipes[$pk]) { $e = $cat.recipes[$pk][[string]$rec['name']] }
    if ($e -and $e['c']) { return [int[]]@($e['c']) }
    $null }
function ColTxt($c, [int]$rank) {   # future colour changes: "yellow@145 green@155 grey@165"
    if (-not $c) { return '' }
    $t = @(); foreach ($k in @(@('yellow', $c[1]), @('green', $c[2]), @('grey', $c[3]))) { if ($k[1] -gt $rank) { $t += "$($k[0])@$($k[1])" } }
    $t -join ' ' }
function SkillTxt($s, $ss) {   # learn skill with its source: "130 [client]", "150 [CraftLib]", "~170 [est]"
    if ($ss -eq 'est') { "~$s [est]" } else { "$s [$ss]" } }
function SkillSell($ctx, $oid) {   # conservative unit price for selling the result: min(AH min, avg really sold), else vendor
    $si = SellInfo $ctx $oid; $p = if ($si) { $si.price } else { $null }
    foreach ($w in '24h', '7d') { $a = $ctx.salesBy[$w][[string]$oid]; if ($a -and $a[0] -gt 0) { $avg = $a[1] / $a[0]; if ($null -eq $p -or $avg -lt $p) { $p = $avg }; break } }
    if ($null -ne $p) { return @{ unit = $p * $AhKeep; src = 'AH' } }
    $v = VendSell $ctx $oid; if ($v) { return @{ unit = $v; src = 'vendor' } }
    @{ unit = 0.0; src = 'none' } }
function SkillOption($ctx, $r, $c, $extra) {   # one way to gain points: costs and selling of one craft
    $cc = if ($r['reagents'] -and $r['reagents'].Count) { CraftCost $ctx $r 1 } else { $null }
    $oid = if ($r['output']) { [string][int]$r['output'] } else { $null }; $made = Made $r
    $sell = if ($oid) { SkillSell $ctx $oid } else { @{ unit = 0.0; src = 'none' } }
    $vs = if ($oid) { VendSell $ctx $oid } else { $null }
    $cap = 1e9   # crafts whose results the AH absorbs (about one day of estimated sales); the rest go to a vendor
    if ($oid -and $sell.src -eq 'AH' -and $ctx.salesCov['24h']) { $a = $ctx.salesBy['24h'][$oid]; $cap = [Math]::Max(2.0, $(if ($a) { $a[0] } else { 0 })) / $made }
    $o = @{ name = [string]$r['name']; c = $c; oid = $oid; made = $made; sell = $sell; cap = $cap
        cost = $(if ($cc) { $cc.total } else { $null })
        net = $(if ($cc) { $cc.total - $sell.unit * $made } else { $null })
        netV = $(if ($cc) { $cc.total - $(if ($vs) { $vs } else { 0.0 }) * $made } else { $null }) }
    foreach ($k in $extra.Keys) { $o[$k] = $extra[$k] }
    $o }
# How to get one catalog recipe now: @{ acq = copper (null = not obtainable now); how = text; notes = @(); restricted = text or $null }.
# Ways: trainer (fee from the overrides file, else 0 and "cost ?"), a pattern vendor of the own faction (setting faction) that needs
# no reputation, the cheapest pattern on the AH. When none of these exists, a vendor behind reputation or of the other faction is used
# with its price and restricted = what it needs: such recipes are listed (WORTH LEARNING, -Learn lists) but never planned into a route.
function RecipeAcq($ctx, $e) {
    $faction = $ctx.faction; $notes = @()
    $ah = $null; $ahPat = $null
    foreach ($pt in @($e['p'])) { if (-not $pt) { continue }; $m = $ctx.mItems[[string]$pt['i']]
        if ($m -and $null -ne $m['min'] -and ($null -eq $ah -or [double]$m['min'] -lt $ah)) { $ah = [double]$m['min']; $ahPat = $pt } }
    $vend = $null; $vTxt = ''; $noNpc = $null; $rv = $null; $rvTxt = ''; $rvWhy = ''
    foreach ($pt in @($e['p'])) { if (-not $pt -or -not $pt['b'] -or $pt['nv']) { continue }
        $b = [double]$pt['b']; $why = @(); $who = 'seller not in QuestieDB'
        if ($pt['v']) {
            $own = @($pt['v'] | Where-Object { -not $faction -or ([string]$_['f']).Contains($faction) })
            if ($own.Count) { $v0 = $own[0]; $who = "$($v0['n']), $($v0['z'])$(if ($v0['f']) { " ($($v0['f']))" })" }
            else { $v0 = @($pt['v'])[0]; $who = "$($v0['n']), $($v0['z']) ($($v0['f']))"; $why += 'only other-faction vendors' } }
        elseif ($e['k'] -ne 'vendor') { continue }
        if ($pt['rep']) { $why += "vendor needs $($pt['rep'])" }
        if (-not $why.Count) {
            if (-not $pt['v']) { if ($null -eq $noNpc -or $b -lt $noNpc) { $noNpc = $b } }
            elseif ($null -eq $vend -or $b -lt $vend) { $vend = $b; $vTxt = $who } }
        elseif ($null -eq $rv -or $b -lt $rv) { $rv = $b; $rvTxt = $who; $rvWhy = $why -join ', ' } }
    if ($null -eq $vend -and $null -ne $noNpc) { $vend = $noNpc; $vTxt = 'seller not in QuestieDB' }
    if ($null -eq $vend -and $rv) { $notes += $rvWhy }
    $acq = $null; $how = ''; $restricted = $null
    if ($e['k'] -eq 'trainer') { $acq = if ($null -ne $e['tc']) { [double]$e['tc'] } else { 0.0 }
        $how = 'trainer' + $(if ($null -ne $e['tc']) { " $(Fmt $e['tc'])" } else { ', cost ?' }) + $(if ($e['tn']) { ": $($e['tn'])" } else { '' }) }
    if ($null -ne $vend -and ($null -eq $acq -or $vend -lt $acq) -and ($null -eq $ah -or $vend -le $ah)) { $acq = $vend; $how = "vendor $(Fmt $vend): $vTxt" }
    if ($null -ne $ah -and ($null -eq $acq -or $ah -lt $acq)) { $acq = $ah; $how = "AH $(Fmt $ah): $($ahPat['n'])" }
    elseif ($null -ne $ah) { $how += "; also AH $(Fmt $ah)" }   # cheaper elsewhere: still show the pattern's AH price for comparison
    elseif ($how -like 'vendor*') { $how += '; not on the AH' }
    if ($null -eq $acq -and $null -ne $rv) { $acq = $rv; $restricted = $rvWhy; $how = "vendor $(Fmt $rv): $rvTxt; not on the AH" }
    if ($null -eq $acq) {
        $d = (@($e['p']) | Where-Object { $_ } | ForEach-Object { [int]$_['d'] } | Measure-Object -Sum).Sum
        $how = "$($e['k'])$(if ($d) { " ($d mobs drop it)" }): not on the AH" }
    @{ acq = $acq; how = $how; notes = $notes; restricted = $restricted } }
function SkillOptions($ctx, $ck, $pk) {   # every way to gain points in one profession: known recipes + catalog recipes to learn
    $p = $ctx.db['chars'][$ck]['professions'][$pk]; $rank = [int]$p['rank']; $maxR = [int]$p['maxRank']
    $opts = New-Object System.Collections.Generic.List[object]; $known = @{}
    foreach ($r in $p['recipes'].Values) { $known[[string]$r['name']] = $true
        $c = CatColours $ctx $pk $r; if (-not $c) { continue }
        $o = SkillOption $ctx $r $c @{ s = 0; known = $true; acq = 0.0; how = 'known'; note = '' }
        if ($null -ne $o.net) { $o.ok = $true; $opts.Add($o) } }
    $cat = if ($ctx.cat) { $ctx.cat.recipes[$pk] } else { $null }
    if ($cat) { foreach ($e in $cat.Values) {
        if ($known[[string]$e['n']] -or [int]$e['s'] -gt $maxR -or $e['k'] -eq 'start') { continue }
        if ($e['sp']) { continue }   # needs a specialization: never offered
        $c = [int[]]@($e['c']); $grey = ($c[3] -gt 0 -and $c[3] -le $rank)   # gives no skill points any more: kept only for WORTH LEARNING
        $g = RecipeAcq $ctx $e; $notes = @($g.notes)
        $made = if ($e['q']) { [int]$e['q'] } else { 1 }
        $r = @{ name = [string]$e['n']; output = $e['o']; minMade = $made; maxMade = $made; reagents = @{} }
        $k = 0; foreach ($rg in ([string]$e['r'] -split ',')) { $f = $rg -split ':'; if ($f.Count -eq 2) { $k++; $r.reagents[$k] = @{ id = [int]$f[0]; qty = [int]$f[1] } } }
        $o = SkillOption $ctx $r $c @{ s = [int]$e['s']; ss = [string]$e['ss']; known = $false; grey = $grey; acq = $g.acq; how = $g.how; t = [string]$e['k']; restricted = $g.restricted }
        if ($null -eq $o.net) { $notes += 'reagent without price' }
        $o.note = $notes -join ', '; $o.ok = ($null -ne $g.acq -and $null -ne $o.net)
        $opts.Add($o) } }
    , $opts }
function SeqRoute($opts, [int]$n) {   # level by level, the cheapest usable recipe; results beyond a recipe's AH capacity are priced at the vendor
    $used = @{}; $tot = 0.0; $pick = New-Object object[] $n; $money = New-Object double[] $n
    for ($i = 0; $i -lt $n; $i++) { $best = $null; $bv = 0.0; $bm = 0.0
        foreach ($o in $opts) { $ch = $o.ch[$i]; if ($ch -lt $MinChance) { continue }
            $net = if ([double]$used[$o.name] -lt $o.cap) { $o.net } else { $o.netV }
            $val = if ($net -gt 0) { $net / $ch } else { $net }   # earning recipes: a low chance is not a bonus
            if ($null -eq $best -or $val -lt $bv) { $best = $o; $bv = $val; $bm = $net / $ch } }
        if ($best) { $tot += $bv; $used[$best.name] = [double]$used[$best.name] + 1 / $best.ch[$i]; $pick[$i] = $best; $money[$i] = $bm } else { $tot += $GapCost } }
    @{ total = $tot; pick = $pick; money = $money } }
function PlanRoute($ctx, $ck, $pk, [int]$to) {   # greedy: add the recipe to learn that cuts the route cost most (its price included), repeat
    $p = $ctx.db['chars'][$ck]['professions'][$pk]; $rank = [int]$p['rank']; $n = [Math]::Max(0, $to - $rank)
    $all = SkillOptions $ctx $ck $pk; $usable = New-Object System.Collections.Generic.List[object]
    foreach ($o in $all) { $chs = New-Object double[] $n; $any = $false
        for ($i = 0; $i -lt $n; $i++) { $L = $rank + $i
            if ($o.ok -and -not $o.grey -and -not $o.restricted -and $L -ge $o.s) { $chs[$i] = Get-SkillChance $o.c $L; if ($chs[$i] -ge $MinChance) { $any = $true } } }
        $o.ch = $chs; if ($any) { $usable.Add($o) } }
    $set = New-Object System.Collections.Generic.List[object]; foreach ($o in $usable) { if ($o.known) { $set.Add($o) } }
    $cand = @($usable | Where-Object { -not $_.known -and $_.s -lt $to }); $added = New-Object System.Collections.Generic.List[object]
    $cur = (SeqRoute $set $n).total
    while ($true) { $bestO = $null; $bestGain = 0.0
        foreach ($o in $cand) { if ($set.Contains($o)) { continue }
            $set.Add($o); $t = (SeqRoute $set $n).total; [void]$set.Remove($o)
            $g = $cur - $t - $o.acq; if ($g -gt $bestGain) { $bestGain = $g; $bestO = $o } }
        if (-not $bestO) { break }
        $set.Add($bestO); $added.Add($bestO); $cur = (SeqRoute $set $n).total }
    $route = SeqRoute $set $n
    $inUse = @{}; foreach ($o in $route.pick) { if ($o) { $inUse[$o.name] = $true } }
    foreach ($o in $added.ToArray()) { if (-not $inUse[$o.name]) { [void]$set.Remove($o); [void]$added.Remove($o) } }   # replaced by later picks
    $route = SeqRoute $set $n
    $res = foreach ($o in $added.ToArray()) { [void]$set.Remove($o); $t = (SeqRoute $set $n).total; $set.Add($o)
        $sv = $t - $route.total - $o.acq
        @{ o = $o; gain = $sv; txt = $(if ($t - $route.total -ge $GapCost / 2) { 'needed: nothing else covers its levels' } else { Fmt $sv }) } }
    @{ all = $all; added = @($res); route = $route; rank = $rank; to = $to } }
function RouteSegments($rp) {   # consecutive levels with the same recipe
    $segs = @(); $seg = $null
    for ($i = 0; $i -lt $rp.route.pick.Count; $i++) { $L = $rp.rank + $i; $o = $rp.route.pick[$i]
        $ch = if ($o) { $o.ch[$i] } else { 0 }
        $col = if ($o) { @{ optimal = 'orange'; medium = 'yellow'; easy = 'green' }[(Get-SkillColour $o.c $L)] } else { '' }
        if ($seg -and $seg.o -eq $o) { $seg.to = $L + 1; if ($o) { $seg.crafts += 1 / $ch; $seg.cost += $rp.route.money[$i] }; if ($seg.cols -notcontains $col) { $seg.cols += $col } }
        else { if ($seg) { $segs += $seg }
            $seg = @{ o = $o; from = $L; to = $L + 1; crafts = $(if ($o) { 1 / $ch } else { 0 }); cost = $(if ($o) { $rp.route.money[$i] } else { 0 }); cols = @($col) } } }
    if ($seg) { $segs += $seg }
    $segs }
