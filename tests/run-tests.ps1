# Tests for the wow-forever scripts. No dependencies; run after changing anything in scripts\:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1
# They build tiny fixtures in a temp folder (never touch real data or the network) and run the
# real scripts against them. Exit code 0 = all passed.
$ErrorActionPreference = 'Stop'
$scripts = (Resolve-Path (Join-Path $PSScriptRoot '..\skills\wow-forever\scripts')).Path
. (Join-Path $scripts 'lib\common.ps1')

$script:failed = 0; $script:passed = 0
function Check([string]$name, $actual, $expected) {
    if ("$actual" -eq "$expected") { $script:passed++; Write-Host "  ok    $name" }
    else { $script:failed++; Write-Host "  FAIL  $name`n          expected: $expected`n          actual:   $actual" -ForegroundColor Red }
}
function CheckMatch([string]$name, $text, [string]$pattern) {
    if (($text -join "`n") -match $pattern) { $script:passed++; Write-Host "  ok    $name" }
    else { $script:failed++; Write-Host "  FAIL  $name`n          no match for: $pattern" -ForegroundColor Red }
}
function Write-Gz([string]$path, [string]$text) {
    $fs = [IO.File]::Create($path)
    $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Compress)
    $b = [Text.Encoding]::UTF8.GetBytes($text); $gz.Write($b, 0, $b.Length); $gz.Dispose(); $fs.Dispose()
}
function Run([string]$script, [string[]]$arguments) {
    $ErrorActionPreference = 'Continue'
    @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scripts $script) @arguments 2>&1 | ForEach-Object { "$_" })
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("wf-tests-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$data = Join-Path $tmp 'data'; $wow = Join-Path $tmp 'wow'
foreach ($d in $data, $wow) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
$settings = Join-Path $tmp 'settings.json'
# an "old" settings file: only the keys the first version had
@{ wowPath = $wow; dataDir = $data; historyDailyDays = 100 } | ConvertTo-Json | Set-Content $settings -Encoding ASCII

try {
    $env:WF_CATALOG_OFFLINE = '1'   # catalog.ps1 never touches the network in tests, also when analyze/status start it
    # ------------------------------------------------------------------ common.ps1
    Write-Host 'common.ps1'
    Check 'Fmt gold'            (Fmt 123456) '12g34s'
    Check 'Fmt silver'          (Fmt 318)    '3s18c'
    Check 'Fmt zero is a price' (Fmt 0)      '0c'
    Check 'Fmt negative'        (Fmt -250)   '-2s50c'
    Check 'Fmt no value'        (Fmt $null)  '-'
    Check 'Fmt csv string'      (Fmt '318')  '3s18c'
    Check 'Pct'                 (Pct 110 100) '+10%'
    $cfg = Get-WfSettings $settings
    Check 'settings: missing key gets the template default' $cfg.historyHourlyDays 7
    Check 'settings: new key gameScanDays gets its default' $cfg.gameScanDays 30
    Check 'settings: own values win' $cfg.historyDailyDays 100

    $lk = Enter-WfLock 'wf-test-lock' 5
    $other = @(& powershell -NoProfile -Command ". '$scripts\lib\common.ps1'; try { `$l = Enter-WfLock 'wf-test-lock' 1; 'got' } catch { 'busy' }")
    Check 'lock: a second process waits and gives up while it is held' ($other -join '') 'busy'
    Exit-WfLock $lk
    $other = @(& powershell -NoProfile -Command ". '$scripts\lib\common.ps1'; try { `$l = Enter-WfLock 'wf-test-lock' 1; 'got' } catch { 'busy' }")
    Check 'lock: free again after release' ($other -join '') 'got'

    Write-Host 'common.ps1 (Lua SavedVariables parser)'
    $lp = Join-Path $tmp 'parse.lua'
    @'
OtherAddonDB = { ["x"] = 1 }
CraftAdvisorDB = {
["s"] = "quote \" backslash \\ newline\
tab\t dec \65 end",
["neg"] = -12.5,
["exp"] = 1e3,
["t"] = true, ["f"] = false, ["nil"] = nil,
[12345] = { ["name"] = "Item", }, -- comment with { braces }
["arr"] = { "a", "b", { 1, 2 }, }, -- [3]
["Key"] = "case",
}
'@ | Set-Content $lp -Encoding ASCII
    $p = Read-LuaSavedVar $lp 'CraftAdvisorDB'
    Check 'lua: escapes'            $p['s'] "quote `" backslash \ newline`ntab`t dec A end"
    Check 'lua: numbers'            "$($p['neg']) $($p['exp'])" '-12.5 1000'
    Check 'lua: booleans and nil'   "$($p['t']) $($p['f']) $($null -eq $p['nil'])" 'True False True'
    Check 'lua: numeric keys become strings' $p['12345']['name'] 'Item'
    Check 'lua: array parts get 1..n'        "$($p['arr']['2']) $($p['arr']['3']['2'])" 'b 2'
    Check 'lua: keys are case-insensitive like [ordered]@{}' $p['key'] 'case'
    Check 'lua: picks the named global'      (Read-LuaSavedVar $lp 'OtherAddonDB')['x'] 1
    Check 'lua: missing global is null'      ($null -eq (Read-LuaSavedVar $lp 'Nope')) $true

    # sales estimate as the cloud publishes it (made by the collector's diff.ps1 in wow-forever-data):
    # one recent snapshot pair with activity only for an unrelated item
    $salesDir = Join-Path $data 'history\sales'; New-Item -ItemType Directory -Force -Path $salesDir | Out-Null
    $tS = [DateTimeOffset]::UtcNow.AddHours(-1).ToUnixTimeSeconds()
    $csv = Join-Path $salesDir ([DateTimeOffset]::FromUnixTimeSeconds($tS).UtcDateTime.ToString('yyyy-MM-dd') + '.csv')
    Set-Content $csv @('time,item,from,sold,soldValue,certain,cancel,ended,new,newLots', "$tS,100,$($tS - 3600),4,200,4,5,0,7,1") -Encoding ASCII

    # ------------------------------------------------------------------ analyze.ps1
    Write-Host 'analyze.ps1 (craft pricing)'
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $lua = Join-Path $tmp 'CraftAdvisor.lua'
    @"
CraftAdvisorDB = {
["chars"] = {
["Tester"] = {
["bagsScanned"] = $now,
["bags"] = {
[1001] = 4,
},
["professions"] = {
["Testing"] = {
["rank"] = 10,
["maxRank"] = 75,
["recipes"] = {
{
["name"] = "Test Widget",
["difficulty"] = "optimal",
["output"] = 2001,
["minMade"] = 1,
["maxMade"] = 1,
["reagents"] = {
{
["id"] = 1001,
["qty"] = 2,
}, -- [1]
{
["id"] = 1002,
["qty"] = 1,
}, -- [2]
},
}, -- [1]
},
},
},
},
},
["items"] = {
[1001] = {
["name"] = "Test Ore",
},
[1002] = {
["name"] = "Test Flux",
["vendorBuy"] = 30,
},
[2001] = {
["name"] = "Test Widget",
["vendorSell"] = 5,
},
},
["pricesUpdated"] = $now,
}
"@ | Set-Content $lua -Encoding ASCII
    # Ore: 1 unit at 1s, then 2s -> two units cost 3s. Flux: 50c on the AH but 30c at the vendor.
    [ordered]@{ snapshotUtc = 'x'; snapshotUnix = $now; house = 1; auctions = 10; itemCount = 3; items = [ordered]@{
        '1001' = @{ n = 2; q = 3; min = 100; p25 = 100; med = 200; ladder = '100:1,200:2' }
        '1002' = @{ n = 1; q = 10; min = 50; p25 = 50; med = 50; ladder = '50:10' }
        '2001' = @{ n = 3; q = 5; min = 1000; p25 = 1000; med = 1000; ladder = '1000:5' } } } |
        ConvertTo-Json -Depth 5 -Compress | Set-Content (Join-Path $data 'latest.json') -Encoding UTF8

    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings)
    $row = @($out | Where-Object { $_ -match '^\s+Test Widget\s+optimal' })[0]
    CheckMatch 'uses the API snapshot' $out 'MARKET PRICES: Battle\.net API snapshot'
    # cost = ore 100 + 200 (ladder) + flux 30 (vendor) = 3s30c; profit = 1000 x 0.95 - 330 = 6s20c; BE = 330 / 0.95
    CheckMatch 'cost walks the ladder and prefers the vendor' $row '\s3s30c\s+10s00c\s'
    CheckMatch 'profit after the AH cut, margin, break-even'   $row '\s6s20c\s+188\s+3s47c\s'
    CheckMatch 'now: 0 crafts from bags, 2 with vendor reagents' $row '\s0 \(2v\)\s'
    CheckMatch 'toBuy marks vendor reagents' $row 'Test Flux x1\(v\)'

    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Plan', 'Widget:2')
    CheckMatch 'plan: partial recipe name resolves'    $out '(?m)^\s+Test Widget\s+Tester\s+2\s'
    CheckMatch 'plan: owned ore is used, flux from vendor' $out 'BUY AT VENDOR: Test Flux x2 \(60c\)'
    CheckMatch 'plan: cash is only what must be bought'   $out 'Cash to spend:\s+60c'
    CheckMatch 'plan: revenue after the cut'              $out 'Revenue \(expected, -5%\):\s+19s00c'
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Plan', 'Nope:1')
    CheckMatch 'plan: unknown recipe is one ERROR line' $out "ERROR: 'Nope': no such recipe"

    # ------------------------------------------------------------------ recipe catalog (data\catalog.ps1) and analyze.ps1 -Learn
    Write-Host 'catalog.ps1 (client tables + CraftLib + Recipe Registry + QuestieDB, offline fixtures)'

    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Learn')
    CheckMatch 'learn: no catalog = one ERROR line' $out 'ERROR: no recipe catalog'
    CheckMatch 'learn: catalog.ps1 says why (no installed build known)' $out 'ERROR: catalog: no installed build found'
    # the installed build: <game>\..\.build.info, row of product wowf
    $buildInfo = Join-Path $tmp '.build.info'
    function Set-Build([string]$v) { "Branch!STRING:0|Active!DEC:1|Version!STRING:0|Product!STRING:0`neu|1|1.0.0.1|wow`neu|1|$v|wowf" | Set-Content $buildInfo -Encoding ASCII }
    Set-Build '9.9.9.1'
    Check 'installed build from .build.info (product wowf)' (Get-InstalledBuild $wow) '9.9.9.1'
    $cat = Join-Path $data 'catalog'; $db2 = Join-Path $cat '9.9.9.1\db2'; $src = Join-Path $cat 'src'
    foreach ($d in $db2, "$src\craftlib", "$src\rr", "$src\questie") { New-Item -ItemType Directory -Force -Path $d | Out-Null }
    # wago.tools DB2 exports: quoted fields may hold commas; extra columns are ignored.
    # Profession "Testing" (skill line 9001): Widget (known, trainer), Gadget (pattern 3001 from a Horde vendor, 5s), Spec (needs a
    # specialization), Gizmo (trainer, already grey at 10), plus a Season of Discovery recipe and one Recipe Registry marks as removed.
    # Leatherworking: Barbaric Bracers (pattern 18949, 130, 20s, Horde Vendor / Saenorion; not Joseph Moore: the real overrides file drops him), Barbaric Shoulders (trainer, CraftLib 150,
    # override 12s), Mender's Leather Belt (pattern 252832, but the override says trainer 150 for 20s).
    @{
        SkillLine          = 'DisplayName_lang,Extra,ID', '"Testing",x,9001', 'Leatherworking,x,165'
        SkillLineAbility   = 'ID,SkillLine,Spell,MinSkillLineRank,TrivialSkillLineRankHigh,TrivialSkillLineRankLow,TradeSkillCategoryID,AcquireMethod',
                             '1,9001,500,1,25,15,1,0', '2,9001,501,1,40,30,1,0', '3,9001,502,1,40,30,1,0', '4,9001,503,1,8,6,1,0', '5,9001,504,1,10,10,2,0',
                             '6,9001,505,1,10,10,1,0', '7,9001,9001,1,0,0,0,0', '11,9001,506,1,70,60,1,0', '8,165,23399,1,175,155,3,0', '9,165,7151,1,190,170,3,0', '10,165,1255075,1,155,155,3,0'
        TradeSkillCategory = 'ID,Name_lang,ParentTradeSkillCategoryID', '1,"Gadgets, ""misc""",0', '2,SEASON OF DISCOVERY,0', '3,Leather Bracers,0'
        SpellName          = 'ID,Name_lang', '500,Test Widget', '501,Test Gadget', '502,Test Spec', '503,Test Gizmo', '506,Test Doohickey', '504,Test Rune', '505,Test Removed', '9001,Testing',
                             '9999,Fancy Testing', '23399,Barbaric Bracers', '7151,Barbaric Shoulders', '1255075,"Mender''s Leather Belt"'
        SpellReagents      = 'ID,SpellID,Reagent_0,Reagent_1,Reagent_2,Reagent_3,Reagent_4,Reagent_5,Reagent_6,Reagent_7,ReagentCount_0,ReagentCount_1,ReagentCount_2,ReagentCount_3,ReagentCount_4,ReagentCount_5,ReagentCount_6,ReagentCount_7',
                             '1,500,1001,1002,0,0,0,0,0,0,2,1,0,0,0,0,0,0', '2,501,1002,0,0,0,0,0,0,0,1,0,0,0,0,0,0,0', '3,502,1002,0,0,0,0,0,0,0,1,0,0,0,0,0,0,0',
                             '4,503,1002,0,0,0,0,0,0,0,1,0,0,0,0,0,0,0', '5,7151,4234,4236,2321,0,0,0,0,0,8,1,2,0,0,0,0,0', '6,23399,4234,4236,0,0,0,0,0,0,8,2,0,0,0,0,0,0',
                             '7,1255075,4234,4233,5500,0,0,0,0,0,8,2,1,0,0,0,0,0', '8,506,1002,0,0,0,0,0,0,0,1,0,0,0,0,0,0,0'
        SpellEffect        = 'ID,Effect,EffectItemType,EffectBasePointsF,SpellID', '1,24,2001,1,500', '2,24,2002,1,501', '3,24,2003,1,502', '4,24,2001,1,503',
                             '5,24,5964,1,7151', '6,24,18948,1,23399', '7,24,252523,1,1255075', '8,36,0,0,402265', '9,24,2004,1,506'
        ItemSparse         = 'ID,Description_lang,Display_lang,RequiredSkill,RequiredSkillRank,BuyPrice,MinFactionID,MinReputation,RequiredAbility',
                             '3001,"Teaches you, briefly",Pattern: Test Gadget,9001,12,500,0,0,0', '3002,,Pattern: Test Spec,9001,11,100,0,0,9999',
                             '18949,,Pattern: Barbaric Bracers,165,130,2000,0,0,0', '252832,,Pattern: Mender''s Leather Belt,165,150,2000,0,0,0'
        ItemEffect         = 'ID,TriggerType,SpellID', '1,6,501', '2,6,502', '3,6,23399', '4,6,1255075', '5,0,402265'
        ItemXItemEffect    = 'ID,ItemEffectID,ItemID', '1,1,3001', '2,2,3002', '3,3,18949', '4,4,252832', '5,5,18949'
        AreaTable          = 'ID,ZoneName,AreaName_lang', '1497,x,Undercity', '1657,x,Darnassus', '1637,x,Orgrimmar'
        Faction            = 'ID,Name_lang', '1,Nobody'
    }.GetEnumerator() | ForEach-Object { Set-Content (Join-Path $db2 "$($_.Key).csv") $_.Value -Encoding UTF8 }
    @'
local recipes = {
    -- Test Widget (1)
    {
        id = 500,
        skillRequired = 1,
        source = {
            type = C.SOURCE_TYPE.TRAINER,
        },
    },
    {
        id = 503,
        skillRequired = 5,
        source = {
            type = C.SOURCE_TYPE.TRAINER,
        },
    },
    {
        id = 7151,
        name = "Barbaric Shoulders",
        skillRequired = 150,
        reagents = {
            { itemId = 4234, name = "Heavy Leather", count = 99 },
        },
        source = {
            type = C.SOURCE_TYPE.TRAINER,
            npcName = "Any Leatherworking Trainer",
        },
    },
}
'@ | Set-Content (Join-Path $src 'craftlib\Data_Forever_Leatherworking_Recipes.lua') -Encoding ASCII
    @'
RecipeRegistryRecipeMetadata = {
    recipesBySpellId = {
        [505] = {
            profession = "testing",
            removed = true,
        },
        [1255075] = {
            profession = "leatherworking",
            sourceKind = "vendor",
            requiredSkill = 150,
        },
    },
}
'@ | Set-Content (Join-Path $src 'rr\RecipeRegistry_Forever_Data_Metadata_RecipeMetadata_Generated.lua') -Encoding ASCII
    @'
QuestieDB.itemData = [[return {
[3001] = {'Pattern: Test Gadget',nil,nil,nil,nil,nil,nil,nil,1,0,0,9,1,{7001}},
[18949] = {'Pattern: Barbaric Bracers',nil,nil,nil,nil,nil,64,nil,31,0,0,9,1,{4225,4589}},
}]]
'@ | Set-Content (Join-Path $src 'questie\data_Forever_foreverItemDB.lua') -Encoding ASCII
    @'
QuestieDB.npcData = [[return {
[4225] = {'Saenorion',1002,1002,30,30,0,{[1657]={{63.69,22.28}}},nil,1657,nil,nil,80,"A","Leatherworking Supplies",6},
[4589] = {'Horde Vendor',1002,1002,30,30,0,{[1497]={{70.07,58.44}}},nil,1497,nil,nil,68,"H","Leatherworking Supplies",6},
[7001] = {'Vic\'s',1,1,30,30,0,{[1637]={{50.1,60.2}}},nil,1637,nil,nil,1,"H","Gadget Supplies",6},
}]]
'@ | Set-Content (Join-Path $src 'questie\data_Forever_foreverNpcDB.lua') -Encoding ASCII
    $out = Run 'data\catalog.ps1' @('-Settings', $settings)
    CheckMatch 'catalog: one line, counts per learn-skill source' $out '^CATALOG: built for build 9\.9\.9\.1: 8 recipes; learn skill from patterns 4, CraftLib 3, Recipe Registry 0, estimated 1 \(yellow - 14\).*left out: 1 not in the game, 1 Season of Discovery'
    $out = Run 'data\catalog.ps1' @('-Settings', $settings)
    CheckMatch 'catalog: second run is instant (cache of this build)' $out '^CATALOG: up to date for build 9\.9\.9\.1'
    $c = Read-Catalog $data
    $e = $c.bySpell['23399']
    Check '18949 Pattern: Barbaric Bracers: learn 130 from the pattern, 20s' "$($e['s']) $($e['ss']) $($e['k']) $($e['p'][0]['i']) $($e['p'][0]['b'])" '130 client vendor 18949 2000'
    Check '18949: vendors with zone and faction (QuestieDB + AreaTable)' (($e['p'][0]['v'] | ForEach-Object { "$($_['n'])/$($_['z'])/$($_['f'])/$($_['x'])" }) -join ' ') 'Saenorion/Darnassus/A/63.7 Horde Vendor/Undercity/H/70.1'
    Check 'colours: orange = learn skill, yellow / grey from the client, green between' ($e['c'] -join '/') '130/155/165/175'
    $e = $c.bySpell['7151']
    Check '7151 Barbaric Shoulders: trainer 150, override cost 12s' "$($e['s']) $($e['ss']) $($e['k']) $($e['tc']) $($e['tn'])" '150 override trainer 1200 Una (Thunder Bluff)'
    Check '7151: reagents from the client tables, never from CraftLib' $e['r'] '4234:8,4236:1,2321:2'
    $e = $c.recipes['Leatherworking']["Mender's Leather Belt"]
    Check "Mender's Leather Belt: the override (trainer 150, 20s) wins over the pattern" "$($e['s']) $($e['ss']) $($e['k']) $($e['tc'])" '150 override trainer 2000'
    Check 'no learn skill anywhere: yellow - the median gap of trainer recipes, marked est' "$($c.bySpell['506']['s']) $($c.bySpell['506']['ss']) $($c.bySpell['506']['c'] -join '/')" '46 est 46/60/65/70'
    Check 'specialization from the pattern (RequiredAbility)' $c.bySpell['502']['sp'] 'Fancy Testing'
    Check 'left out: removed (Recipe Registry), Season of Discovery, no category' "$($null -eq $c.bySpell['505']) $($null -eq $c.bySpell['504']) $($null -eq $c.bySpell['9001'])" 'True True True'
    Check 'overrides that match no recipe are listed' ($c.unmatched -join ',') "Dusky Leather Armor,Prowler's Leather Belt,Skirmisher's Leather Belt,Skulker's Leather Belt"
    CheckMatch 'CATALOG header line' (Get-CatalogLine $c) '^CATALOG: build 9\.9\.9\.1, built .*; 8 recipes, learn skill: patterns 4, CraftLib 3, Recipe Registry 0, estimated 1, overrides 3'
    $ovf = Join-Path $data 'ov-vendor.json'
    '{ "recipes": [ { "spell": 23399, "noVendor": ["Saenorion", "Horde Vendor"] }, { "spell": 23399, "vendor": [ { "n": "Web Seller", "z": "Orgrimmar", "f": "H" } ] } ] }' | Set-Content $ovf -Encoding UTF8
    $cv = Read-Catalog $data -OverridesPath $ovf; $p0 = $cv.bySpell['23399']['p'][0]
    Check 'override vendor: a seller confirmed on the web replaces "seller not in QuestieDB"' "$(($p0['v'] | ForEach-Object { "$($_['n'])/$($_['z'])/$($_['f'])" }) -join ' ') $($p0.ContainsKey('nv'))" 'Web Seller/Orgrimmar/H False'

    Write-Host 'analyze.ps1 (skill-up route, -Learn)'
    # Widget (known): orange to 15, then yellow/green to grey 25; it earns, so it is used while its chance is >= 30% (up to 22).
    # Gadget: learn at 12 from a Horde vendor for 5s, orange to 30; Spec needs a specialization and is never offered.
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Learn', '-Target', '30')
    CheckMatch 'learn: one CATALOG line in the header' $out '(?m)^CATALOG: build 9\.9\.9\.1, built'
    # sales data says Widget sold 0 in 24 h: the AH takes 2 crafts, after that it is priced at the vendor (5c) and Gadget is cheaper
    CheckMatch 'learn: known recipe only while the AH absorbs it' $out '(?m)^\s+10-12\s+Test Widget\s+orange\s+2\s+-12s40c\s'
    CheckMatch 'learn: then the recipe to buy, with skill source, vendor, zone and faction' $out "(?m)^\s+12-30\s+Test Gadget\s+orange\s.*learn at 12 \[client\]: vendor 5s00c: Vic's, Orgrimmar \(H\)"
    CheckMatch 'learn: recipe that fills a gap is marked needed' $out '(?m)^\s+Test Gadget\s+12 \[client\]\s.*needed: nothing else covers its levels'
    Check 'learn: specialization recipe is never offered' (@($out | Where-Object { $_ -match 'Test Spec' }).Count) 0
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings)
    CheckMatch 'skill-up: chance and colour changes from the catalog' $out '(?m)^\s+Test Widget\s+optimal\s+100%\s.*yellow@15 green@20 grey@25'
    CheckMatch 'skill-up: TIP names the recipe to get' $out "TIP: get Test Gadget \(learn at 12 \[client\]; vendor 5s00c: Vic's, Orgrimmar \(H\); not on the AH\)"

    Write-Host 'analyze modules (how to get a recipe: RecipeAcq)'
    foreach ($m in 'data', 'costs', 'history', 'skillup') { . (Join-Path $scripts "query\analyze\$m.ps1") }
    $h = @{ cat = $c; faction = 'H'; mItems = @{} }
    Check 'vendor of the own faction (H)' (RecipeAcq $h $c.bySpell['23399']).how 'vendor 20s00c: Horde Vendor, Undercity (H); not on the AH'
    $h.faction = 'A'
    Check 'vendor of the own faction (A)' (RecipeAcq $h $c.bySpell['23399']).how 'vendor 20s00c: Saenorion, Darnassus (A); not on the AH'
    $h.mItems = @{ '18949' = @{ min = 3000 } }
    Check 'vendor cheaper: the pattern AH price is still shown' (RecipeAcq $h $c.bySpell['23399']).how 'vendor 20s00c: Saenorion, Darnassus (A); also AH 30s00c'
    $h.mItems = @{}
    $g = RecipeAcq $h $c.bySpell['501']
    Check 'only the other faction sells it: priced but restricted, said so' "$($g.acq) $($g.restricted) $($g.notes -join ',') | $($g.how)" "500 only other-faction vendors only other-faction vendors | vendor 5s00c: Vic's, Orgrimmar (H); not on the AH"
    $g = RecipeAcq @{ cat = $c; faction = 'H'; mItems = @{} } @{ k = 'vendor'; p = @(@{ i = 9; n = 'Pattern: Rep'; b = 100000; rep = 'Earthen Ring Friendly' }) }
    Check 'vendor behind reputation: priced but restricted' "$($g.acq) $($g.restricted) | $($g.how)" '100000 vendor needs Earthen Ring Friendly | vendor 10g00s: seller not in QuestieDB; not on the AH'
    $h.mItems = @{ '3001' = @{ min = 154900 } }
    Check 'no own-faction vendor: the pattern on the AH' (RecipeAcq $h $c.bySpell['501']).how 'AH 15g49s: Pattern: Test Gadget'
    Check 'trainer: cost from the override' (RecipeAcq $h $c.bySpell['7151']).how 'trainer 12s00c: Una (Thunder Bluff)'
    Check "Mender's Leather Belt: trainer 20s (override)" "$((RecipeAcq $h $c.recipes['Leatherworking']["Mender's Leather Belt"]).how) $((RecipeAcq $h $c.recipes['Leatherworking']["Mender's Leather Belt"]).acq)" 'trainer 20s00c 2000'
    Check 'trainer without a known cost: "?", never 0' (RecipeAcq $h $c.bySpell['503']).how 'trainer, cost ?'
    Check 'SkillTxt: source marker, ~ for estimates' "$(SkillTxt 130 'client') / $(SkillTxt 150 'est')" '130 [client] / ~150 [est]'

    # ------------------------------------------------------------------ expected price, WORTH LEARNING, -Inventory
    Write-Host 'analyze.ps1 (expected price, WORTH LEARNING, -Inventory)'
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Inventory')
    # 4 ore in the bags, AH min 1s, nothing known about sales: 4 x 1s x 0.95
    CheckMatch 'inventory: value after the cut, reagent of an own recipe marked' $out '(?m)^\s+Test Ore\s+4\s+1s00c\s+-\s+3s80c\s+AH\b.*reagent'
    # Widget is listed at 10s but 4 units really sold at 5s on average: profit = 500 x 0.95 - 330
    Add-Content $csv "$($now - 1800),2001,$($now - 5400),4,2000,0,0,0,0,0" -Encoding ASCII
    # Gizmo (in the catalog): a trainer recipe learnable at 5 (the character has 10) that is already grey - useless for skill, but it earns
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings)
    $row = @($out | Where-Object { $_ -match '^\s+Test Widget\s+optimal\s+3s30c' })[0]
    CheckMatch 'profit uses what buyers really paid, the asking price stays in sell' $row '\s3s30c\s+10s00c\s+1s45c\s+44\s'
    CheckMatch 'the gap is flagged' $row 'ASK>SOLD\(5s00c\)'
    CheckMatch 'worth learning: a grey recipe that earns, compared with the known ones' $out '(?m)^\s+Test Gizmo\s+trainer, cost \?\s+30c\s+4s45c\s.*BEATS every known recipe'
    Check 'legend is printed by default' (@($out | Where-Object { $_ -like 'Columns: *' }).Count) 1
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-NoLegend')
    Check '-NoLegend hides it' (@($out | Where-Object { $_ -like 'Columns: *' }).Count) 0
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-Learn', '-Target', '30', '-Brief')
    CheckMatch 'learn -Brief keeps the route' $out '(?s)ROUTE:.*Test Gadget'
    Check 'learn -Brief drops the long list' (@($out | Where-Object { $_ -like '*RECIPES YOU CAN STILL LEARN*' }).Count) 0
    # every table with sales shows the same columns in the same order (SalesCols): no table with only some of them
    $heads = @()
    foreach ($mode in @(@(), @('-Inventory'), @('-Learn', '-Target', '30'))) {
        $heads += @(Run 'query\analyze.ps1' (@('-File', $lua, '-AhSettings', $settings, '-NoLegend') + $mode) | Where-Object { $_ -match '^\s+\S.*\bsold@' }) }
    Check 'sales columns: tables found in the report, -Inventory and -Learn' ($heads.Count -ge 4) $true
    Check 'sales columns: s2h s7h s24h s7d sold@ in every table' (@($heads | Where-Object { $_ -notmatch '\bs2h\s+s7h\s+s24h\s+s7d\s+sold@' }) -join ' | ') ''

    Write-Host 'common.ps1 (history CSV reader)'
    $cf = Join-Path $tmp 'rows.csv'
    "time,item,v`n100,1,a`n100,2,b`n200,1,c`n200,3,d`n300,1,e" | Set-Content $cf -Encoding ASCII
    $ts = @{}; $rr = [WfCsv]::Rows($cf, @{ '1' = $true }, 100, 200, $ts)
    Check 'csv: rows of the wanted items inside the time window' (($rr | ForEach-Object { $_ -join ',' }) -join ' ') '100,1,a 200,1,c'
    Check 'csv: every snapshot time in the window is reported' ((@($ts.Keys) | Sort-Object) -join ',') '100,200'
    Check 'csv: no item filter = all rows' ([WfCsv]::Rows($cf, $null, 200, 200, $null)).Count 2

    # ------------------------------------------------------------------ archive-scans.ps1
    Write-Host 'archive-scans.ps1 (in-game market scans -> files)'
    $svDir = Join-Path $wow 'WTF\Account\TEST\SavedVariables'; New-Item -ItemType Directory -Force -Path $svDir | Out-Null
    $sv = Join-Path $svDir 'CraftAdvisor.lua'
    function Scan($t, $min, $sellers) {
        $s = if ($sellers) { '["sellers"] = { ["Bob"] = { ["listings"] = 2, ["qty"] = 7, ["value"] = 700, ["items"] = 1, }, },' } else { '' }
        "{ [`"time`"] = $t, [`"listings`"] = 2, [`"itemCount`"] = 1, [`"items`"] = { [1001] = { [`"name`"] = `"Test Ore`", [`"n`"] = 2, [`"q`"] = 7, [`"s`"] = 1, [`"min`"] = $min, [`"p25`"] = $min, [`"med`"] = 120, [`"ladder`"] = `"${min}:3,120:4`", [`"sellers`"] = `"Bob:7:${min}:2`", }, }, $s }"
    }
    $tA = $now - 7200; $tB = $now - 3600
    "CraftAdvisorDB = {`n[`"market`"] = { [`"latest`"] = $(Scan $tB 110 $true), [`"older`"] = { $(Scan $tA 100 $false), }, },`n}" | Set-Content $sv -Encoding ASCII
    $out = Run 'data\archive-scans.ps1' @('-Settings', $settings)
    Check 'both buffered scans are archived' @($out | Where-Object { $_ -like 'game scan archived*' }).Count 2
    $gs = Join-Path $data 'game-scans'
    $itemLines = @(Get-ChildItem $gs -Filter 'items-*.csv' | ForEach-Object { [IO.File]::ReadAllLines($_.FullName) } | Where-Object { $_ -match '^\d' })
    Check 'one history line per item per scan' $itemLines.Count 2
    Check 'history line: time,item,min,p25,med,qty,listings,sellers' $itemLines[0] "$tA,1001,100,100,120,7,2,1"
    Check 'full scan files (+ sellers file for the scan that has them)' @(Get-ChildItem (Join-Path $gs 'scans')).Count 3
    $out = Run 'data\archive-scans.ps1' @('-Settings', $settings)
    CheckMatch 'unchanged file: nothing new' $out 'nothing new'
    (Get-Item $sv).LastWriteTime = Get-Date   # same scans, newer file: parsed again, nothing duplicated
    $out = Run 'data\archive-scans.ps1' @('-Settings', $settings)
    Check 'a scan is archived only once' @(Get-ChildItem $gs -Filter 'items-*.csv' | ForEach-Object { [IO.File]::ReadAllLines($_.FullName) } | Where-Object { $_ -match '^\d' }).Count 2
    $out = Run 'query\analyze.ps1' @('-File', $sv, '-AhSettings', $settings, '-Market', '1001')
    CheckMatch 'analyze -Market shows the archived history' $out '(?s)game scan history.*1s00c.*1s10c'
    $out = Run 'query\analyze.ps1' @('-File', $sv, '-AhSettings', $settings, '-Seller', 'Bob')
    CheckMatch 'analyze -Seller shows the archived seller history' $out '(?s)history from archived game scans.*\s2\s+7\s+7s00c\s+1'

    # ------------------------------------------------------------------ live per-item refresh (market.live)
    Write-Host 'analyze.ps1 (Refresh my items overlay)'
    # API snapshot is at $now: 1001 live is newer (used), 1002 live is older (ignored), 2001 live says not listed
    $tNew = $now + 60; $tOld = $now - 100
    $live = "[`"live`"] = { [`"time`"] = $tNew, [`"items`"] = { " +
        "[1001] = { [`"t`"] = $tNew, [`"n`"] = 1, [`"q`"] = 4, [`"s`"] = 1, [`"min`"] = 95, [`"p25`"] = 95, [`"med`"] = 95, [`"ladder`"] = `"95:4`", }, " +
        "[1002] = { [`"t`"] = $tOld, [`"n`"] = 1, [`"q`"] = 1, [`"s`"] = 1, [`"min`"] = 1, [`"p25`"] = 1, [`"med`"] = 1, [`"ladder`"] = `"1:1`", }, " +
        "[2001] = { [`"t`"] = $tNew, [`"none`"] = true, }, }, },"
    "CraftAdvisorDB = {`n[`"market`"] = { [`"latest`"] = $(Scan $tB 110 $true), $live },`n}" | Set-Content $sv -Encoding ASCII
    $out = Run 'query\analyze.ps1' @('-File', $sv, '-AhSettings', $settings, '-Market', '1001,1002,2001')
    CheckMatch 'live: header names the refresh' $out 'LIVE PRICES: .* 2 item\(s\) newer than the snapshot use it \(1 not on the AH then\)'
    CheckMatch 'live: newer live entry replaces the snapshot' $out '(?s)\(1001\)\s+source: live refresh[^\n]*\s+listings 1  qty 4  sellers 1  min 95c'
    CheckMatch 'live: older live entry is ignored' $out '(?s)\(1002\)\s+listings 1  qty 10'
    CheckMatch 'live: not listed now removes the snapshot price' $out '(?s)\(2001\)\s+source: live refresh[^\n]*\s+not on the AH'

    # ------------------------------------------------------------------ analyze modules: structure and single functions
    Write-Host 'analyze modules (no hidden shared variables)'
    # The rule of query\analyze\*.ps1: a file holds only functions (and constants), and a function reads only its parameters,
    # its own variables and those constants. Everything else must come through the context parameter.
    $auto = '_', 'null', 'true', 'false', 'Matches', 'args', 'PSItem', 'input', 'this', 'PSScriptRoot', 'AhKeep'
    $modFiles = @(Get-ChildItem (Join-Path $scripts 'query\analyze') -Filter *.ps1)
    $asts = @{}; $consts = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $stray = @(); $leaks = @()
    foreach ($mf in $modFiles) { $tk = $null; $er = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($mf.FullName, [ref]$tk, [ref]$er); $asts[$mf.Name] = $ast
        foreach ($st in $ast.EndBlock.Statements) {
            if ($st -is [System.Management.Automation.Language.FunctionDefinitionAst]) { continue }
            if ($st -is [System.Management.Automation.Language.AssignmentStatementAst] -and $st.Left -is [System.Management.Automation.Language.VariableExpressionAst]) { [void]$consts.Add($st.Left.VariablePath.UserPath); continue }
            $stray += "$($mf.Name):$($st.Extent.StartLineNumber)" } }
    function Targets($e) {   # the variables an assignment target defines
        if ($e -is [System.Management.Automation.Language.VariableExpressionAst]) { $e.VariablePath.UserPath }
        elseif ($e -is [System.Management.Automation.Language.AttributedExpressionAst]) { Targets $e.Child }
        elseif ($e -is [System.Management.Automation.Language.ArrayLiteralAst]) { foreach ($el in $e.Elements) { Targets $el } } }
    foreach ($name in $asts.Keys) { foreach ($fn in $asts[$name].EndBlock.Statements) {
        if ($fn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { continue }
        $def = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($n in $auto) { [void]$def.Add($n) }; foreach ($n in $consts) { [void]$def.Add($n) }
        foreach ($pa in $fn.FindAll({ param($a) $a -is [System.Management.Automation.Language.ParameterAst] }, $true)) { [void]$def.Add($pa.Name.VariablePath.UserPath) }
        foreach ($as in $fn.FindAll({ param($a) $a -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) { foreach ($n in @(Targets $as.Left)) { [void]$def.Add($n) } }
        foreach ($fe in $fn.FindAll({ param($a) $a -is [System.Management.Automation.Language.ForEachStatementAst] }, $true)) { [void]$def.Add($fe.Variable.VariablePath.UserPath) }
        foreach ($v in $fn.FindAll({ param($a) $a -is [System.Management.Automation.Language.VariableExpressionAst] }, $true)) { $n = $v.VariablePath.UserPath
            if ($n -like 'env:*' -or $def.Contains($n)) { continue }
            $leaks += "$name $($fn.Name): `$$n" } } }
    Check 'module files hold only functions and constants' ($stray -join ' ') ''
    Check 'functions read only their parameters, own variables and constants' (($leaks | Select-Object -Unique) -join '; ') ''
    $soldUse = @($modFiles | Where-Object { $_.Name -ne 'history.ps1' } | Select-String -Pattern '\bSoldTxt\b' | ForEach-Object { "$($_.Filename):$($_.LineNumber)" })
    Check 'sales columns come only from SalesCols (no SoldTxt outside history.ps1)' ($soldUse -join ' ') ''

    Write-Host 'analyze modules (single functions on a hand-made context)'
    foreach ($m in 'data', 'costs', 'history', 'skillup') { . (Join-Path $scripts "query\analyze\$m.ps1") }
    # Ore: 1 unit at 1s, 2 units at 2s, p25 1s50c. Flux: 50c on the AH, 30c at a vendor.
    $c = @{ db = @{ chars = @{} }; idx = @{}; liveTs = @{}; mSrc = 'API'
        items = @{ '1' = @{ name = 'Ore' }; '2' = @{ name = 'Flux'; vendorBuy = 30 } }
        mItems = @{ '1' = @{ n = 2; q = 3; min = 100; p25 = 150; med = 200; ladder = '100:1,200:2' }; '2' = @{ n = 1; q = 9; min = 50; p25 = 50; med = 50; ladder = '50:9' } } }
    Add-Costs $c
    Check 'FillUnit: average price walking up the ladder' (FillUnit $c '1' 2).unit 150
    $fu = FillUnit $c '1' 5   # 100 + 2x200 + 2 more at max(last tier, p25) = 900
    Check 'FillUnit: beyond the known tiers the rest is priced at the last tier, marked short' "$($fu.unit) $($fu.short)" '180 True'
    Check 'BuyCost: the vendor wins when cheaper, and the source is noted' "$(BuyCost $c 2) $($c.costSrc['2'])" '30 vendor'
    Check 'BuyCost: no price anywhere is null' ($null -eq (BuyCost $c 3)) $true
    Check 'Name: game data first, then #id' "$(Name $c 1) $(Name $c 99)" 'Ore #99'
    $si = @{ price = 100.0 }
    $c.salesBy = @{ '24h' = @{ '1' = [double[]](1, 10) }; '7d' = @{ '1' = [double[]](9, 90) } }
    Check 'RealSell: one sold unit does not lower the price' (RealSell $c 1 $si) 100
    $c.salesBy['24h']['1'] = [double[]](4, 200)
    Check 'RealSell: the avg really sold when below the asking price' (RealSell $c 1 $si) 50
    $c.salesBy['24h']['1'] = [double[]](4, 800)
    Check 'RealSell: never above the asking price' (RealSell $c 1 $si) 100
    Check 'RealSell: 7 d is used only without 24 h sales' (RealSell $c 2 $si) 100
    # A costs 10 per craft and always gives a point; B costs 4 with a 50% chance (8 per point), then 20% (below the minimum)
    $rt = SeqRoute @(@{ name = 'A'; ch = [double[]](1, 1); net = 10.0; netV = 10.0; cap = 1e9 }, @{ name = 'B'; ch = [double[]](0.5, 0.2); net = 4.0; netV = 4.0; cap = 1e9 }) 2
    Check 'SeqRoute: cheapest per expected point, low chances skipped' "$(($rt.pick | ForEach-Object { $_.name }) -join ',') $($rt.total)" 'B,A 18'
    Check 'ColTxt: only the colour changes still ahead' (ColTxt @(1, 15, 20, 25) 16) 'green@20 grey@25'
    Check 'ConvertTo-Copper: text and numbers' "$(ConvertTo-Copper '12s') $(ConvertTo-Copper '1g 20s') $(ConvertTo-Copper 2000) $($null -eq (ConvertTo-Copper 'abc'))" '1200 12000 2000 True'
    $qf = Join-Path $tmp 'q.csv'; Set-Content $qf @('a,ID,b', '"x, ""y""",7,"two', 'lines"', '1,8,') -Encoding UTF8
    $qt = [WfCsv]::Table($qf, [string[]]@('b', 'ID', 'a'))
    Check 'csv table: quoted commas, quotes and line breaks; columns by name' (($qt | ForEach-Object { $_ -join '|' }) -join ' ; ') "two`r`nlines|7|x, `"y`" ; |8|1"
    $err = try { [WfCsv]::Table($qf, [string[]]@('Nope')) } catch { $_.Exception.InnerException.Message }
    Check 'csv table: a missing column is named' $err 'q.csv has no column Nope'
    $lf = Join-Path $tmp 'q.lua'; Set-Content $lf @('X = [[return {', "[1] = {'a\'b',nil,{[5]={{1.5,2}}},'AH'},", '[2] = {broken', "[3] = {'c'},", '}]]') -Encoding ASCII
    $pl = [WfLua]::ParseLines($lf, $null)
    Check 'lua lines: one entry per line, nil keeps positions, bad lines skipped' "$($pl['1']['1']) $($pl['1']['3']['5']['1']['1']) $($pl['1']['4']) $($pl.ContainsKey('2')) $($pl['3']['1'])" "a'b 1.5 AH False c"
    Check 'lua lines: only the wanted ids' (@([WfLua]::ParseLines($lf, @{ '3' = $true }).Keys) -join ',') '3'

    # ------------------------------------------------------------------ new game build: catalog rebuilt by analyze / status
    Write-Host 'catalog: new game build, addon versions'
    Set-Build '9.9.9.2'   # no wago tables for it offline: the rebuild fails, the old catalog stays in use and says so
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-NoLegend')
    CheckMatch 'new build: analyze starts catalog.ps1, its ERROR is shown' $out 'ERROR: catalog: no wago tables for build 9\.9\.9\.2'
    CheckMatch 'new build: the old catalog is used and marked OLD' $out 'CATALOG: build 9\.9\.9\.1, .*OLD: the game is now 9\.9\.9\.2'
    $out = Run 'query\status.ps1' @('-Settings', $settings)
    CheckMatch 'new build: status makes it an ACTION' $out 'catalog:\s+ACTION: build 9\.9\.9\.1, .*the game is now 9\.9\.9\.2 and rebuilding failed'
    Copy-Item (Join-Path $cat '9.9.9.1') (Join-Path $cat '9.9.9.2') -Recurse   # the tables of the new build are there now
    Remove-Item (Join-Path $cat '9.9.9.2\recipes.json')
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-NoLegend')
    CheckMatch 'new build: rebuilt automatically, one CATALOG line' $out '(?m)^CATALOG: build 9\.9\.9\.2, built'
    Check 'new build: no ERROR' (@($out | Where-Object { $_ -like 'ERROR*' }).Count) 0
    Check 'new build: tables of older builds are removed' (Test-Path (Join-Path $cat '9.9.9.1')) $false
    $out = Run 'query\status.ps1' @('-Settings', $settings)
    CheckMatch 'status: catalog OK line' $out 'catalog:\s+OK\s+build 9\.9\.9\.2, built .*, 8 recipes, 3 override\(s\), no recipe for override\(s\): Dusky Leather Armor'
    Check 'status: no Mastercraft line any more' (@($out | Where-Object { $_ -match 'Mastercraft' }).Count) 0

    # an addon the tools depend on (Auctionator) got a new version: a NOTE in analyze, OK with a hint in status
    $auDir = Join-Path $wow 'Interface\AddOns\Auctionator'; New-Item -ItemType Directory -Force -Path $auDir | Out-Null
    "## Interface: 16001`n## Version: 99.0.0" | Set-Content (Join-Path $auDir 'Auctionator.toc') -Encoding ASCII
    Check 'compat: version from the .toc' (Get-AddonVersion $wow 'Auctionator') '99.0.0'
    $out = Run 'query\analyze.ps1' @('-File', $lua, '-AhSettings', $settings, '-NoLegend')
    CheckMatch 'compat: analyze notes a new version' $out 'NOTE: Auctionator 99\.0\.0 is newer than the scripts were checked against \([\d.]+\)'
    $out = Run 'query\status.ps1' @('-Settings', $settings)
    CheckMatch 'compat: status OK with the new version noted' $out 'Auctionator:\s+OK\s+99\.0\.0, scripts checked against [\d.]+ - new version'
    # price addons are one group: with Auctionator installed, a missing TSM is not an error
    CheckMatch 'compat: TSM missing but Auctionator is used' $out 'TradeSkillMaster:\s+OK\s+not installed \(Auctionator is used\)'
    # TSM installed: no version checked yet, so no NOTE in analyze and a plain OK in status
    $tsmDir = Join-Path $wow 'Interface\AddOns\TradeSkillMaster'; New-Item -ItemType Directory -Force -Path $tsmDir | Out-Null
    "## Interface: 16001`n## Version: v4.14.1" | Set-Content (Join-Path $tsmDir 'TradeSkillMaster.toc') -Encoding ASCII
    $tsm = Get-AddonCompat $wow | Where-Object { $_.name -eq 'TradeSkillMaster' }
    Check 'compat: TSM version from the .toc' $tsm.version 'v4.14.1'
    Check 'compat: TSM untested is not "changed"' ([bool]$tsm.changed) $false
    $out = Run 'query\status.ps1' @('-Settings', $settings)
    CheckMatch 'compat: status TSM OK, not checked yet' $out 'TradeSkillMaster:\s+OK\s+v4\.14\.1, not checked against a version yet'
    Remove-Item $tsmDir -Recurse -Force

    # ------------------------------------------------------------------ ah.ps1 lots
    Write-Host 'ah.ps1 lots (price tiers)'
    $out = Run 'query\ah.ps1' @('lots', '1001', '-Settings', $settings)
    CheckMatch 'lots: price tiers of the snapshot' $out '(?s)price tiers from the snapshot.*1s00c\s+1.*2s00c\s+2'

    # ------------------------------------------------------------------ plan.ps1 / gold.ps1 (trade queue)
    Write-Host 'plan.ps1 and gold.ps1'
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); $day = (Get-Date).ToString('yyyy-MM-dd')
    $gl = Join-Path $tmp 'trade.lua'
    # a character with 102g67s; bags: 18 Light Leather (market 1g), 20 Silk (market 20s), 5 Linen (vendor pays as much as the AH)
    # last scan: Light Leather 10 at 65s below market; Silk 500 at 19s (too many to buy out); Linen ignored
    # + 100 Wool (market 60s; 205 at 48s below market: pays, but less per gold than the leather, and both don't fit),
    #   a soulbound Hearthstone, Copper Ore in keepItems, a grey Ruined Pelt (the merchant button sells it)
    @"
CraftAdvisorDB = {
  ["pricesUpdated"] = $now,
  ["chars"] = { ["Tester-"] = { ["money"] = 1026750, ["bagsScanned"] = $now, ["bags"] = { [2318] = 18, [4306] = 20, [2589] = 5, [2592] = 100, [6948] = 1, [2770] = 4, [4865] = 3 }, ["bound"] = { [6948] = true }, ["canDE"] = true } },
  ["items"] = {
    [2318] = { ["name"] = "Light Leather", ["market"] = 10000, ["vendorSell"] = 15, ["saleRate"] = 0.4, ["soldDay"] = 50 },
    [4306] = { ["name"] = "Silk Cloth", ["market"] = 2000, ["vendorSell"] = 150, ["saleRate"] = 0.5, ["soldDay"] = 100 },
    [2589] = { ["name"] = "Linen Cloth", ["market"] = 12, ["vendorSell"] = 13, ["quality"] = 1, ["class"] = 7 },
    [2592] = { ["name"] = "Wool Cloth", ["market"] = 6000, ["vendorSell"] = 10, ["quality"] = 1, ["class"] = 7, ["saleRate"] = 0.3, ["soldDay"] = 500 },
    [6948] = { ["name"] = "Hearthstone", ["quality"] = 1 },
    [2770] = { ["name"] = "Copper Ore", ["market"] = 500, ["vendorSell"] = 5 },
    [4865] = { ["name"] = "Ruined Pelt", ["vendorSell"] = 5, ["quality"] = 0, ["class"] = 15 },
    [3575] = { ["name"] = "Iron Bar", ["market"] = 5000, ["vendorSell"] = 50, ["quality"] = 1, ["class"] = 7, ["saleRate"] = 0.4, ["soldDay"] = 20 },
    [9999] = { ["name"] = "Green Sword", ["market"] = 12000, ["de"] = 15000, ["vendorSell"] = 500, ["quality"] = 2, ["class"] = 2 },
    [2996] = { ["name"] = "Bolt of Linen Cloth", ["vendorSell"] = 40, ["quality"] = 1, ["class"] = 7 },
    [2447] = { ["name"] = "Peacebloom", ["market"] = 100, ["vendorSell"] = 1, ["quality"] = 1, ["class"] = 7 },
  },
  ["market"] = { ["latest"] = { ["time"] = $now, ["items"] = {
    [2318] = { ["ladder"] = "6500:10,12000:30" },
    [4306] = { ["ladder"] = "1900:500,2100:40" },
    [2592] = { ["ladder"] = "4800:205,6500:50" },
    [3575] = { ["ladder"] = "2000:10,4900:30" },
    [9999] = { ["ladder"] = "9000:1,20000:2" },
    [2996] = { ["ladder"] = "10:20,60:5" },
    [2447] = { ["ladder"] = "90:20" },
  } } },
  ["gold"] = {
    ["log"] = {
      { ["t"] = $($now - 300), ["char"] = "Tester-", ["d"] = -98100, ["bal"] = 901900, ["ctx"] = "ah", ["tag"] = "plan", ["id"] = 2318 },
      { ["t"] = $($now - 200), ["char"] = "Tester-", ["d"] = -150, ["bal"] = 901750, ["ctx"] = "ah", ["tag"] = "deposit", ["id"] = 2318 },
      { ["t"] = $($now - 100), ["char"] = "Tester-", ["d"] = 125000, ["bal"] = 1026750, ["ctx"] = "mail" },
    },
    ["days"] = { ["Tester-|$day"] = { ["inc"] = 125000, ["out"] = 98250 } },
  },
  ["queue"] = {
    ["steps"] = { { ["a"] = "post", ["id"] = 2318, ["qty"] = 18, ["src"] = "resell" } },
    ["resell"] = { [2318] = 18 },
    ["cost"] = { [2318] = { ["qty"] = 18, ["paid"] = 98100 } },
  },
}
"@ | Set-Content $gl -Encoding ASCII

    $addonDir = Join-Path $tmp 'addon'; New-Item -ItemType Directory -Force -Path $addonDir | Out-Null
    $pj = Join-Path $tmp 'plan.json'
    '[ { "a": "buy", "id": 2318, "qty": 20, "max": "60s", "use": "resell", "value": "1g", "why": "Leather is \"cheap\"" },
       { "a": "post", "id": 4306, "qty": 20, "price": 2100, "floor": "15s", "clear": false }, { "a": "cancel", "id": 4306 } ]' | Set-Content $pj -Encoding ASCII
    $out = Run 'query\plan.ps1' @('-Steps', $pj, '-Note', 'test', '-File', $gl, '-AddonDir', $addonDir)
    CheckMatch 'plan: summary with spend, deposits and gold' $out 'PLAN: 3 step\(s\) written .*buy 1, post 1, cancel 1, vendor 0\); buys spend at most 12g00s \+ deposits about 9s90c, of 102g67s gold \(Tester-\)'
    $plan = Get-Content (Join-Path $addonDir 'Plan.lua') -Raw
    CheckMatch 'plan: budget = gold' $plan 'budget = 1026750,'
    CheckMatch 'plan: buy step with money in copper' $plan '\{ a = "buy", id = 2318, qty = 20, max = 6000, use = "resell", value = 10000, why = "Leather is \\"cheap\\"" \}'
    CheckMatch 'plan: post step, buyouts switched off' $plan '\{ a = "post", id = 4306, qty = 20, price = 2100, floor = 1500, clear = false \}'
    '[ { "a": "buy", "id": 2318, "qty": 5 } ]' | Set-Content $pj -Encoding ASCII
    $out = Run 'query\plan.ps1' @('-Steps', $pj, '-File', $gl, '-AddonDir', $addonDir)
    CheckMatch 'plan: a buy without max is refused' $out "ERROR: step 1: max '' is not a price"
    '[ { "a": "buy", "id": 2318, "qty": 200, "max": "60s", "use": "keep" } ]' | Set-Content $pj -Encoding ASCII
    $out = Run 'query\plan.ps1' @('-Steps', $pj, '-File', $gl, '-AddonDir', $addonDir)
    CheckMatch 'plan: more than the gold is refused' $out 'ERROR: the plan needs up to 120g00s .*but Tester- has 102g67s\. Make it smaller'
    '[ { "a": "buy", "id": 2318, "qty": 100, "max": "60s", "use": "keep" } ]' | Set-Content $pj -Encoding ASCII
    $out = Run 'query\plan.ps1' @('-Steps', $pj, '-File', $gl, '-AddonDir', $addonDir, '-Reserve', '50g')
    CheckMatch 'plan: the reserve counts' $out 'ERROR: the plan needs up to 60g00s .* minus reserve 50g00s'
    CheckMatch 'plan: refused plans did not overwrite the file' (Get-Content (Join-Path $addonDir 'Plan.lua') -Raw) 'id = 2318, qty = 20'
    $out = Run 'query\plan.ps1' @('-Clear', '-AddonDir', $addonDir)
    CheckMatch 'plan: -Clear' (Get-Content (Join-Path $addonDir 'Plan.lua') -Raw) 'CraftAdvisorPlan = nil'

    $dj = Join-Path $tmp 'draft.json'
    $ks = Join-Path $tmp 'keep-settings.json'
    '{ "wowPath": "", "keepItems": [ 2770 ] }' | Set-Content $ks -Encoding ASCII
    $out = Run 'query\plan.ps1' @('-Draft', '-File', $gl, '-Out', $dj, '-Settings', $ks)
    CheckMatch 'draft: budget from gold' $out 'DRAFT for Tester-: gold 102g67s, reserve 0c, budget 102g67s'
    CheckMatch 'draft: leather below market is bought out' $out 'Light Leather\s+18\s+18g00s\s+buy out 10 below market for 6g50s .*then post all at market'
    CheckMatch 'draft: best gain per gold first: wool buyout no longer fits' $out 'Wool Cloth\s+100\s+60g00s\s+post at market \(205 below market: buyout 98g40s does not fit the budget\)'
    CheckMatch 'draft: 500 silk below market is more than a day of sales: post at market' $out 'Silk Cloth\s+20\s+4g00s\s+post at market \(500 below market: not bought out, more than a day of sales \(50% sell, 100/day\)\)'
    CheckMatch 'draft: slow sellers are never sniped' $out '1 found; 2 item\(s\) never sniped because they sell slowly or TSM has no sales data'
    CheckMatch 'draft: bag rows show the sales' $out 'Light Leather.*\[40% sell, 50/day\]'
    CheckMatch 'draft: merchant pays more: sell to merchant' $out 'Linen Cloth\s+5\s+65c\s+sell to merchant'
    CheckMatch 'draft: soulbound skipped' $out 'Hearthstone\s+1\s+-\s+soulbound: skipped'
    CheckMatch 'draft: keepItems kept' $out 'Copper Ore\s+4\s+-\s+keep \(keepItems\)'
    CheckMatch 'draft: junk left to the merchant button' $out 'Ruined Pelt\s+3\s+15c\s+junk'
    $dr = @(Get-Content $dj -Raw | ConvertFrom-Json)
    CheckMatch 'draft: checked the whole scan' $out '7 item\(s\) in the scan, 6 with a TSM market value'
    CheckMatch 'draft: snipes checked' $out 'snipes \(at or below 70% of market, resold at market\): 1 found'
    CheckMatch 'draft: disenchant checked' $out 'disenchant buys \(green-epic gear below its TSM disenchant value\): 1 found of 1 gear'
    CheckMatch 'draft: merchant buys checked' $out 'merchant buys \(listed below what a merchant pays\): 1 found'
    CheckMatch 'draft: deals taken' $out 'taken: 3 deal\(s\), spend 2g92s, profit about 3g32s'
    CheckMatch 'draft: deal row' $out 'Iron Bar\s+10\s+2g00s\s+2g73s\s+snipe'
    Check 'draft: steps (posts with buyouts, deals, then merchant)' (($dr | ForEach-Object { "$($_.a):$($_.id)" }) -join ',') 'post:2592,buy:2318,post:2318,post:4306,buy:2996,buy:3575,buy:9999,vendor:2589'
    Check 'draft: buyout max is the dearest tier below market' "$($dr[1].qty) $($dr[1].max) $($dr[1].value)" '10 6500 10000'
    Check 'draft: posts at market, never undercut' "$($dr[0].price) $($dr[2].price) $($dr[3].price)" '6000 10000 2000'
    $out = Run 'query\plan.ps1' @('-Steps', $dj, '-File', $gl, '-AddonDir', $addonDir)
    CheckMatch 'draft: the draft is a valid plan' $out 'PLAN: 8 step\(s\) written .*buy 4, post 3, cancel 0, vendor 1\)'
    CheckMatch 'plan: vendor step written' (Get-Content (Join-Path $addonDir 'Plan.lua') -Raw) '\{ a = "vendor", id = 2589, qty = 5, why = "merchant pays 65c" \}'

    $out = Run 'query\gold.ps1' @('-File', $gl, '-Days', '7')
    CheckMatch 'gold: balance now' $out 'GOLD now: 102g67s \(Tester-'
    CheckMatch 'gold: day totals' $out "$day\s+Tester-\s+12g50s\s+9g82s\s+2g67s"
    CheckMatch 'gold: plan buys by kind' $out 'plan buys\s+-\s+9g81s\s+1'
    CheckMatch 'gold: sales by mail' $out 'mail \(AH sales, other mail\)\s+12g50s'
    CheckMatch 'gold: bought and not sold yet, with average price' $out 'resell\s+Light Leather\s+18\s+54s50c\s+9g81s'
    CheckMatch 'gold: one waiting step counted as one' $out 'QUEUE: 1 step\(s\) waiting: 1 post \(resell\)'

    # ------------------------------------------------------------------ status.ps1
    Write-Host 'status.ps1 (read-only health check)'
    $out = Run 'query\status.ps1' @('-Settings', $settings)
    CheckMatch 'status: settings and a fresh snapshot are OK' $out '(?s)settings:\s+OK.*AH snapshot:\s+OK'
    CheckMatch 'status: an addon that is not installed is an ACTION' $out 'CraftAdvisor:\s+ACTION: CraftAdvisor is not installed'
    CheckMatch 'status: reads the game data file' $out 'market scan:\s+\d+ (min|h) ago'
}
finally { Write-Host "TMP=$tmp"; if (-not $env:WF_KEEP) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue } }

Write-Host ''
if ($script:failed) { Write-Host "$($script:failed) FAILED, $($script:passed) passed" -ForegroundColor Red; exit 1 }
Write-Host "all $($script:passed) tests passed" -ForegroundColor Green
