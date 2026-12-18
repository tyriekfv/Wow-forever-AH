# WoW Forever: changing the tools (sub-skill of wow-forever)

Read this only when you edit the CraftAdvisor addon or the scripts in this skill. The file map is below; launchers `setup.cmd`, `craft.cmd` (opens Claude Code on Sonnet with "what to craft now?"; setup copies it to `%USERPROFILE%\wow-forever-ah\`), `plan.cmd` (installs the plugin if missing, then asks Claude for the AH plan; setup copies it there and to the Desktop as "WoW AH Plan.cmd"). There is no AH collector: the cloud feed is off (reference.md "AH data"); prices come from TSM in game.

## Files

| File | What it is |
|---|---|
| `addon\CraftAdvisor\` | **Canonical source** of our in-game addon (the modules listed under "Editing the addon", `.toc`, and `Libs\`: LibStub, CallbackHandler-1.0, LibDataBroker-1.1, LibDBIcon-1.0 for the minimap icon, copied unchanged from Questie's `Libs`) |
| `setup.cmd` → `scripts\setup\setup.ps1` | setup and updates (see `docs\setup.md`) |
| `scripts\lib\common.ps1` | shared helpers, dot-sourced by every script: recipe catalog (`Read-Catalog` = recipes.json + overrides, `Get-CatalogLine`, `Get-InstalledBuild` from `.build.info`, `Get-CatalogState`, `Get-CatalogDir`, `ConvertTo-Copper`, `Get-SkillColour` / `Get-SkillChance`), `$WfAddonCompat` / `Get-AddonCompat` (see "Other addons"), `Get-WfSettings` (settings.json with missing keys filled from the template, paths expanded), `Find-CraftAdvisorFile`, `Read-LuaSavedVar` (SavedVariables parser, compiled C#), `Save-GameScans` (game scan archive), `Enter-WfLock` / `Exit-WfLock` (named mutex: one sync at a time), `Read-GzipFile`, `Fmt`, `Pct`, `LocalT`, `Out-Rows`, `$AhKeep` (0.95 = after the 5% AH cut) |
| `scripts\setup\settings.template.json` | defaults for `%USERPROFILE%\wow-forever-ah\settings.json`; also the source of defaults for keys an older settings.json lacks |
| `scripts\setup\check-addon.ps1` | addon version check: skill vs installed vs loaded in game; one `ADDON OK` / `ADDON ACTION:` line |
| `scripts\data\archive-scans.ps1` | copies the in-game market scans held by the addon into `dataDir\game-scans\` (see reference.md "Game scan archive") on demand (analyze.ps1 does the same on every start); cheap when the game file hasn't changed |
| `scripts\data\sync.ps1` | downloads the AH data the cloud collector publishes (GitHub release `ah-latest`, see reference.md "AH data"); `analyze -Refresh` runs it. Reads manifest format `v` 1: a format change in the data repo needs a change here too |
| `scripts\data\catalog.ps1` | builds the recipe catalog of the installed game build from wago.tools client tables + CraftLib + Recipe Registry + QuestieDB into `dataDir\catalog\` (reference.md "Recipe catalog"); one `CATALOG:` / `ERROR:` line. `analyze` / `status` run it on a new game build, `sync.ps1` with `-Update` (GitHub check at most daily); `-Offline` / env `WF_CATALOG_OFFLINE` for tests |
| `data\trainer-overrides.json` | user-checked recipe facts (learn skill, trainer fee, trainer, kind) that win over every catalog source; applied by `Read-Catalog` on every load (no rebuild). Add an entry when the game contradicts the catalog |
| `scripts\query\ah.ps1` | compact AH queries (see `docs\trade.md`); only params + dispatch, the code is in `query\ah\` (see "Editing the scripts") |
| `scripts\query\analyze.ps1` | craft-profit report (see `docs\trade.md`; data formats in `docs\reference.md`); only params + dispatch, the code is in `query\analyze\` |
| `scripts\query\plan.ps1` | `-Draft`: applies the selling rule (buy out below market if feasible, else post at market) to the bag items and writes a draft JSON; `-Steps`: validates a plan, refuses it if it doesn't fit the gold, writes `Plan.lua` with its budget; `-Clear` |
| `scripts\query\gold.ps1` | gold report from the ledger: by day, by kind, what the queue bought and hasn't sold |
| `scripts\query\status.ps1` | health check: one `OK` / `ACTION:` line per part; no network and no writes, except that it builds the recipe catalog when the game build has none (`catalog.ps1`). A new requirement or data file gets a line here |
| `scripts\lib\lua.ps1` | compiled C# (one `Add-Type`), dot-sourced by `common.ps1`: `Read-LuaSavedVar` (SavedVariables parser), `[WfLua]::ParseLines(path, wanted)` (one-entry-per-line Lua data such as QuestieDB: `[id] = {...},`, only the wanted ids), `[WfCsv]::Rows(path, ids, from, to, times)`, the reader for the `time,item,...` history CSVs, and `[WfCsv]::Table(path, columns)`, a real CSV reader (quoted commas, quotes, line breaks) for the wago.tools DB2 exports that names a missing column. Read those files with them, never with a PowerShell line loop or by splitting on commas |
| `README.md` | human-readable guide (Ukrainian), for sharing |

Cross-script calls use paths relative to `$PSScriptRoot` (e.g. `..\query\ah.ps1`). Keep them in sync if files move.

## Editing the addon

The addon is split into modules: open only the one you change. Load order = `.toc` order.

| File | What it holds |
|---|---|
| `Core.lua` | the shared table `ns` (`local ADDON, ns = ...`), shared state (`ns.ahOpen`, `ns.marketBusy`, `ns.charKey`, ...), helpers (`ns.Char`, `ns.Market`, `ns.Soon`, `ns.Money`, `ns.AgoText`), settings (`DEFAULTS`, `ns.Settings`), the save popup, the event dispatcher `ns.On`, `ADDON_LOADED` / login |
| `Inventory.lua` | bags, bank, character location, auction mails (`mySales`) |
| `Prices.lua` | TSM/Auctionator prices (`ns.RefreshPrices`, TSM first), `/ca top` |
| `Professions.lua` | recipe scans, `/ca update` (`ns.UpdateAll`) |
| `MarketScan.lua` | full AH scan (replicate): `ns.RequestMarketScan`, `ns.PriceStats`, the 15-min limit |
| `LiveScan.lua` | "Refresh my items" (`ns.RefreshMyItems`, state in `ns.live`) |
| `AhLog.lua` | log of the user's own AH / mailbox actions (`ahLog`), own auctions (`ns.owned`) |
| `UI.lua` | the CraftAdvisor window, tooltips, minimap icon |
| `AHFrame.lua` | the auction house window shown in place of the game's: trade queue and own auctions, switches to TSM / the game's window. The game's window is only scaled down (hiding it ends the AH visit) and gets its scale back when ours closes |
| `Ledger.lua` | gold ledger (`gold`): every money change with where (`ctx`) and, for trade-queue actions, what for (`tag`, set by `ns.LedgerTag` just before the action) |
| `Endings.lua` | gear with random endings ("of the Bear"): reads the ending from an item link, prices each ending from the scans, finds good endings listed cheap |
| `Plan.lua` | `CraftAdvisorPlan`, the plan Claude wrote; overwritten by `plan.ps1`, imported once per `made` by Trade.lua |
| `Trade.lua` | trade queue (shown by AHFrame.lua): live search per step, Next = ONE protected AH call (buy / post / cancel) made directly in the click; deals from the last market scan, undercut check, resale posts, merchant "Sell vendor flips", secure Disenchant button. **Never call a protected AH function from a timer, an event or a loop** |
| `Bindings.xml` | key bindings: trade queue Next, Disenchant button |
| `Commands.lua` | `/ca` slash commands |

Module rules:
- Each file registers its own events with `ns.On("EVENT", function(event, arg1, arg2) ... end)`. Handlers of one event run in load order, each protected (an error goes to the game's error handler and the others still run). Before `PLAYER_LOGIN` only `ADDON_LOADED` (ours) and `PLAYER_LOGIN` are delivered.
- Code other files call is `function ns.Name()`; everything else stays `local`. Never create new globals (only `CraftAdvisorDB`, `SLASH_*`, `StaticPopupDialogs` entries).
- Scalars that change at runtime are always read as `ns.x`, never copied into a file-level local (the copy goes stale). Functions and tables may be cached at the top of a file (`local Char = ns.Char`), but only ones defined by an **earlier** file in the `.toc`.
- A new file must be added to the `.toc`; the user then restarts the client (`/reload` doesn't pick up new files).

- Edit `addon\CraftAdvisor\` in this skill, then run `powershell -ExecutionPolicy Bypass -File "<skill>\scripts\setup\setup.ps1" -AddonOnly -NonInteractive` to copy it into the game. The user then does `/reload`. A new file in the `.toc` or a brand-new addon needs a client restart. **Never edit only the copy in the game folder.**
- **Bump `## Version` in `CraftAdvisor.toc` on every addon change** (and the plugin `version` in `.claude-plugin/plugin.json` on release). `check-addon.ps1` compares the skill's version, the installed copy (version + hashes of all files, `Libs\` included; setup removes installed files the skill no longer ships) and `CraftAdvisorDB.addonVersion`, which the addon writes on `ADDON_LOADED`. Note: that value reaches disk only at the *next* save, so straight after a `/reload` it still shows the old build until another `/reload` or logout.
- `.toc` needs `## Interface: 16001`. If that changes after a patch, copy the number from a working addon.
- Use API fallbacks (`C_Container.*` or `GetContainer*`) and register events with `pcall`, because some events don't exist on this client.
- A reference for API usage on this exact client is the source of Auctionator (`Source_ModernAH\`).
- `C_AuctionHouse.GetItemCommodityStatus` takes an ItemLocation (an item in the bags) on this client and raises for an item ID.
- Code that runs from timers or AH events must pcall and print its error: script errors are hidden by default, so a failure there just looks like the addon hanging.
- Default WoW fonts may lack Cyrillic, so use English text on buttons.
- Gotcha: `/ca save` writes data *before* the reload, so after updating the addon files the user must `/reload` first, or the old code writes the file.
- Addon settings live in `CraftAdvisorDB.settings` and are changed in the CraftAdvisor window (minimap icon / `/ca`). A new setting: add it to `DEFAULTS` in `Core.lua`, a control in `CreateWindow` (`UI.lua`), and document it in reference.md. Scripts only read settings; the game overwrites the file on every save.
- **Item search rows (1.11.1).** `GetItemSearchResultInfo` groups identical auctions: `quantity` = how many, `buyoutAmount` = price of one, `PlaceBid(auctionID, buyoutAmount)` buys one. `SendSearchQuery` on a gear key finds only the plain item; `SendSellSearchQuery` with `itemLevel` and `itemSuffix` 0 finds all endings.
- **Item endings (1.11.0).** TSM app data, `ValueOf` and the item ID know only the base item, a blend of all endings. Never buy green gear for resale or post it by that value. A queue step's `var` is the ending key: the bonus IDs of the link (field 13 = count, 14+ = IDs; 12727 = "of the Tiger" on any item), `""` = without an ending, nil = not gear / not known. `PreparePost` splits a post without `var` into one step per ending in the bags; `PrepareBuy` refuses a resale buy without `var` when the listings have endings. Prices: `ns.EndingValue` (same item and ending only, live listings first, then the scans); fewer than 3 listings count only when not below the blend; not known = the item is kept. Never above `ns.ENDING_MAX` (2.5) times TSM's average sale price of the base item: asks are no proof of sales, so such gear may be posted below the others. The addon finds the deals (`scan.endingDeals`), `plan.ps1` only reads them.
- **Auction house window (1.10.0, the user's request; replaces the side panel and the 1.3.4 rule "no buttons on the AH frame").** `CraftAdvisorAHFrame` opens 0.1 s after `AUCTION_HOUSE_SHOW`, after the game and TSM have opened theirs. Setting `openFirst` (default on). Rules:
  - Never hide or move `AuctionHouseFrame`, only scale it. Scale below 0.01 without our own `savedScale` = TSM put it away: don't touch it, ours lies on top.
  - To TSM: our window closes first (scale back), then TSM's tab (`LibAHTab-1-0`, id `TSM_AH_TAB`) is clicked. TSM remembers the last choice (`auctionUIContext.showDefault`).
  - It holds the secure Disenchant button, so no Show/Hide/move of it or its queue page in combat.
  - If it can't be built, the game's window stays and a message is printed.
- `REPLICATE_ITEM_LIST_UPDATE` fires many times per full scan (each time more item info loads): read the replicate list once per our own `ReplicateItems()` call (hooked; other addons' calls are ignored), never on every event.
- No automatic scans on opening windows (profession, AH): recipes and the market are scanned only by the window buttons / `/ca` commands (user request). Passive reads (bags, bank, mail, location) are fine.
- No Lua interpreter is installed here: after an addon change ask the user to check for Lua errors in game (restart the client when the `.toc` file list changed).

## Other addons and data sources

One file of another addon is read: the TSM desktop app's `AppData.lua` (Mastercraft was dropped in 2.1.0 after its 2.3.0 silently changed its layout and lost its vendor data). Guards:
- **TSM app data** (`[WfTsm]` in `lua.ps1`, `Read-TsmAppData` / `Merge-WfPrices` in `common.ps1`): columns are found by name and every value is checked; anything unexpected becomes a `NOTE:` and the prices saved in game are used. Format reference: TSM's own loader, `TradeSkillMaster\LibTSMService\Source\AuctionDB\AuctionDB.lua`.
- **`$WfAddonCompat`** (`common.ps1`): the addons the tools depend on (TradeSkillMaster, read in game by CraftAdvisor `Prices.lua` through `TSM_API.GetCustomPriceValue`, and Auctionator through `Auctionator.API.v1` as the fallback; both in group `price`, so one installed is enough) and the version last checked (`tested = $null` = not checked yet: no NOTE, status says so). `Get-AddonVersion` reads `## Version` from the `.toc`; `analyze.ps1` (in `Add-Catalog`) prints **`NOTE:`** for a new version and `status.ps1` an OK line with a hint. After a new Auctionator version, check that "TSM/Auctionator prices from" in the analyze header moves after an Auctionator scan + Reload, then set `tested`.
- **Recipe catalog sources** (wago.tools, CraftLib, Recipe Registry, QuestieDB; reference.md "Recipe catalog") are downloaded, not installed. A changed table layout makes `catalog.ps1` print `ERROR: catalog: <table>.csv has no column X` (wago) and the old catalog stays in use; a changed GitHub file format shows as falling counts in the `CATALOG:` line (learn skill from CraftLib / Recipe Registry, patterns with vendors). Fix the parser in `catalog.ps1`, adjust the fixtures in `tests\run-tests.ps1` ("recipe catalog" section), update reference.md and bump the plugin version.
- When the game contradicts the catalog (learn skill, trainer, fee): add an entry to `data\trainer-overrides.json` rather than special-casing code.

## Editing the scripts

- The two query scripts are split into modules: open only the one you change. Use `$ScriptsDir` (analyze) instead of `$PSScriptRoot`, which inside a module points at the module's folder.
- **`query\analyze\*.ps1` hold only functions** (plus constants such as `$MinChance`); loading a file runs nothing. All data travels in one hashtable, the context **`$ctx`**, passed as the first parameter: `Name $ctx $id`, `BuyCost $ctx $id $n`. `analyze.ps1` builds it step by step (`Get-AnalyzeData` -> `Add-Costs`, `Add-Catalog`, `Add-History`) and then calls one `Show-*` function with the command-line values as parameters. The header of `analyze.ps1` lists every field of `$ctx` and the one function that writes it; a new field goes into that list. A function must not read a variable it doesn't own (no `$Char`, `$Top` or `$script:x` from outside): two tests enforce this by parsing the files, so a violation fails the test run with the file, function and variable named. Caches live in `$ctx` too (`costSrc`, `thin`, `ladders`, `trendCache`, `idx`).
- Don't name the context `$x` or any single letter: variables are case-insensitive and the modules use `$a`..`$x` for temporaries.
- `query\ah\*.ps1` still work the old way: each command file is **dot-sourced** into `ah.ps1` and shares its variables (`$script:` means the entry script); `return` there ends the module, never use `break` outside a loop. They are 10-50 lines each, so keep them that way rather than growing shared state.

| File | What it holds |
|---|---|
| `query\analyze\data.ps1` | `Invoke-Refresh` (`-Refresh`), `Get-AnalyzeData` (loads `CraftAdvisorDB`, picks the price source: API snapshot / game scan / live refresh / Auctionator; prints nothing), `Write-SourceHeader` (the source lines), `Name`, `Idx`, `Age`, `MSrc`, `SellerTag`, `Get-ScanHistory` |
| `query\analyze\sellers.ps1` / `mysales.ps1` / `market.ps1` | `Show-Sellers`, `Show-MySales`, `Show-Market` (need only `Get-AnalyzeData`) |
| `query\analyze\costs.ps1` | `Add-Costs` (owned items, who crafts what), `Ladder`, `FillUnit`, `BuyCost`, `MakeCost`/`UnitCost` (make-vs-buy), `SellInfo`, `VendSell`, `CraftCost`, `CraftsUntil`, `Made` |
| `query\analyze\skillup.ps1` | `Add-Catalog` (recipe catalog: `$ctx.cat`, `$ctx.catWant`; starts `catalog.ps1` on a new game build, prints the `CATALOG:` line; run it before `Add-History`), `CatColours`, `RecipeAcq` (trainer / own-faction vendor / AH), `SkillTxt`, skill-up route: `SkillOptions`, `SeqRoute`, `PlanRoute`, `RouteSegments` |
| `query\analyze\history.ps1` | `Add-History` (3-hour trend series and estimated sales: `$ctx.salesBy`, `$ctx.salesCov`), `Trend`, `SoldTxt`, `SoldAvg`, **`SalesCols`** (the s2h/s7h/s24h/s7d/sold@ columns: every table takes them from here, joined with `JoinRow`; a test fails on `SoldTxt` used elsewhere), `SalesFlags`, `RealSell` (expected price = min(AH min, avg sold): every profit in every mode goes through it), `OutputFlags` (market flags shared by the report and `-Plan`), `LowTxt` |
| `query\analyze\plan.ps1` / `learn.ps1` / `inventory.ps1` / `report.ps1` | `Show-Plan`, `Show-Learn`, `Show-Inventory`, `Show-Report` (profit table, skill-up, WORTH LEARNING, TIP, make vs buy) |
| `query\ah\common.ps1` | data paths, `Get-Latest`, `Get-Index`, `Name`, `Resolve-Item`, `Get-HourlyRows`, `Get-SnapshotAt` |
| `query\ah\index.ps1` | `Update-Index` (items.json) |
| `query\ah\<command>.ps1` | one file per command (`find`, `price`, `history`, `lots`, `sales`, `movers`, `deals`, `top`): `ah.ps1 <command>` runs `query\ah\<command>.ps1`; a new command = a new file + a line in the `ah.ps1` header |

- Because the pricing functions take `$ctx`, they can be tested alone: build a small hashtable by hand and call the function (see "single functions on a hand-made context" in `tests\run-tests.ps1`). Prefer such a test to a full `analyze.ps1` run when you change one rule.
- `SkillOptions` returns every catalog recipe the character doesn't know, including ones that are already grey (`grey = $true`): the route ignores those, WORTH LEARNING uses them.
- `Read-ItemIndex` (`common.ps1`) is the fast read-only loader of `items.json`; `ah.ps1 index` keeps its own loader because it rewrites the file.
- Scripts run on **Windows PowerShell 5.1**. Not there: `Measure-Object { script block }` (silently sums nothing), and `@(... | ConvertFrom-Json)` nests a JSON array (assign first, then `@($x)`). Never `return` out of `foreach ($l in [IO.File]::ReadLines(...))`: the file stays open.
- Keep `.ps1` files **ASCII-only**, because PowerShell 5.1 reads BOM-less UTF-8 as ANSI, so Cyrillic turns into mojibake.
- PowerShell variables are case-insensitive: a parameter `$A` and a variable `$a` are the same variable. Also, `@(@('a','b'))` flattens to `@('a','b')`; use `,@('a','b')` for a one-element array of pairs.
- Read settings with `Get-WfSettings` (default `%USERPROFILE%\wow-forever-ah\settings.json`); never hard-code user paths, because the skill is shared. A new setting goes into `settings.template.json` with its default, and existing users get it automatically.
- Don't copy helpers between scripts: put them in `scripts\lib\common.ps1`. Use `$AhKeep` instead of a literal `0.95`.
- Use the `Out-Rows` helper instead of `Format-Table`, which silently drops columns in narrow hosts.
- **After changing any script, run the tests:** `powershell -NoProfile -ExecutionPolicy Bypass -File "<repo>\tests\run-tests.ps1"` (about 20 s; temp fixtures only, no network, no real data). Its parts run at the same time: `core` and `build` in `run-tests.ps1`, `plan` in `part-plan.ps1`, `tsm` in `part-tsm.ps1`; `-Part <name>` runs one. Always pass `-Settings` to scripts in tests, or they read this PC's data. They cover the craft pricing, expected price, WORTH LEARNING, `-Plan`, `-Learn` and `-Inventory` in `analyze.ps1`, the recipe catalog (`catalog.ps1` built offline from fixture tables, overrides, `RecipeAcq`, the rebuild on a new game build), `status.ps1`, `ah.ps1 lots`, `common.ps1` (incl. the Lua, CSV and DB2 table readers), the structure rule of `query\analyze` and single pricing functions. Add a case when you change those rules. `plan.ps1` and `gold.ps1` are covered there too.
- **Addon tests (Lua):** `lua5.1 tests/lua/test-trade.lua` from the repo root runs the trade queue and the gold ledger against a fake client (`tests/lua/mockwow.lua`: scripted AH answers, bags, money). It checks that no protected call happens outside a press. Run it after changing Trade.lua, AHFrame.lua, Ledger.lua, MarketScan.lua, Endings.lua or Prices.lua.
- Scripts that agents run must never prompt (see `setup.ps1` for the `-NonInteractive` pattern).
