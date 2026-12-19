# WoW Forever — trade reference (sub-skill of wow-forever)

Details behind `docs\trade.md`. **Don't read this for a normal "what to craft" report.** Read the section you need when you debug the data, change the scripts or addon, or answer a question about the API, sellers, the collector or the recipe catalog.

## Data pipeline (in-game side)

1. **TradeSkillMaster** (preferred) or **Auctionator** supplies fallback AH and vendor prices in game. TSM's AuctionDB normally comes from the TSM Desktop App; if it has no data for this client, `items[].ah` stays empty. Auctionator's own DB (`SavedVariables\Auctionator.lua`, `AUCTIONATOR_PRICE_DATABASE`) is **binary-serialized**, so don't try to parse it.
   **TSM app data (scripts, 2.8.0):** `Merge-WfPrices` (`common.ps1`) reads `Interface\AddOns\TradeSkillMaster_AppHelper\AppData.lua`, the file TSM itself loads in game, and puts market, hist, ah, saleRate, soldDay and saleAvg (region average sale price) over the saved `items`, for every saved item and every item of the last scan. It covers all items (the in-game values only those the addon asked for) and is refreshed while the game is closed. Realm: the only one in the file, else the one of settings `faction`, else `tsmRealm`; never another faction's. Name, vendor sell price, quality and "is gear" missing from the saved data come from the client table ItemSparse (recipe catalog). Not in the file: disenchant value (`de`) and `vendorBuy`. Nothing is written back.
2. **CraftAdvisor** is our addon (source in `addon\CraftAdvisor\` in this skill, deployed to `<wowPath>\Interface\AddOns\`). It gets prices through `TSM_API.GetCustomPriceValue` (sources `DBMinBuyout` → `DBRecent` → `DBMarket`, and `VendorBuy`) or, if TSM isn't loaded, `Auctionator.API.v1` in-game and writes everything readable to
   `<wowPath>\WTF\Account\<account>\SavedVariables\CraftAdvisor.lua`. `analyze.ps1` finds that file by itself.
3. "Scan professions" (`/ca update`) opens, scans and closes every profession window through `C_TradeSkillUI.OpenTradeSkill`, then shows a Reload popup that writes the data to disk. Recipes are scanned only this way (since 1.5.2 opening a profession window by hand does not scan it).
   - `/ca` shows status, `/ca top [N]` shows a quick in-game profit list, and `/ca save` saves and reloads without scanning.
   - Gotcha: `/ca save` writes the data *before* the reload, so after editing the addon files the user must `/reload` first, or the old code writes the file.
   - The bank and the AH can't be opened from an addon (they need the NPC), and AH scanning must stay manual (no automation).

## CraftAdvisorDB schema

```
CraftAdvisorDB = {
  version = 1, pricesUpdated = <unix>, auctionator = true|false (true if TSM or Auctionator gave prices), priceAddon = "TSM"|"Auctionator"|nil,
  chars = {
    -- each character also has auctions = { t, items = { [id] = qty } }: its active auctions (addon 1.14.0)
    ["Name"] = {          -- name only (the realm is empty in Forever); old data may use "Name-"
      class, level, money (copper), bagsScanned, bankScanned,
      location = { zone, subZone?, map?, mapID?, x?, y? (percent, like /way; nil in instances),
                   instance? ("party"|"raid"|"pvp"|"arena"|"scenario"), t },  -- last known, as of the last save
      bags = { [itemID] = count }, bank = { [itemID] = count }, bound = { [itemID] = true },   -- bound: a soulbound copy is in the bags (addon 1.8.0+)
      professions = {
        ["Tailoring"] = { rank, maxRank, scanned, isCraft?,   -- isCraft = Enchanting craft window
          recipes = { { name, difficulty ("optimal"/"medium"/"easy"/"trivial"),
                        output = itemID|nil, minMade, maxMade, cooldown?,
                        reagents = { { id, qty } } } } } } } },
  items = { [itemID] = { name, quality, stack, vendorSell, ah, ageDays, vendorBuy, market?, hist?, de?, class?, bind? } },   -- market / hist / de: TSM DBMarket / DBHistorical / Destroy; class / bind: GetItemInfo classID (2 weapon, 4 armor) and bindType (1.8.0+)
  endings = { names = { ["12727"] = "of the Tiger" }, seen = { [id] = { [key] = { v (price), n (scans), t } } } },  -- gear endings (1.11.0); in a scan: items[id].v = { [key] = "price:qty,..." }, ends = { gear, read }, endingDeals = { buy steps }
  settings = { trackSellers (false), scansToKeep (1-3, default 3), openFirst (true: our auction house window opens first), ahPos = { point, relPoint, x, y }?, minimap = { hide?, minimapPos? } },  -- set in the in-game window
  market = {                                   -- our own full AH scans: the newest + a small buffer
    older? = { <scan>, ... },                  -- previous scans, oldest first (scansToKeep - 1 at most)
    latest = { time, listings, itemCount, seconds,       -- <scan>:
      items = { [itemID] = { name?, n = listings, q = total qty, s = distinct sellers,
                             min, p25, med,        -- per-unit buyout; p25/med weighted by quantity
                             ladder = "price:qty,price:qty,...",   -- first 8 price levels
                             sellers? = "name:qty:minUnit:listings,..." } },   -- top 10 by qty, only with tracking
      sellers? = { [name] = { listings, qty, value (listed copper), items } } },   -- only with tracking
    live? = { time, items = { [itemID] = { t, name, n, q, s, min, p25, med, ladder, partial? } | { t, name, none } } },  -- "Refresh my items"
    -- (before 1.3: history / sellerHistory lived here; the addon deletes them on load, the archive below replaces them)
  },
  mySales = { { kind, item, qty, price, net, cut, id?, t, exp, char } },   -- own AH mails, see "Own AH results"
  ahLog = { { t, char, kind, id?, item?, qty?, unit?, price?, bid?, deposit?, duration?, auction?, ok?, bidOnly?, from?, subject? } },  -- live actions
  gold = {   -- Ledger.lua (1.6.0): every money change
    log = { { t, char, d (+ earned / - spent), bal, ctx = ah|vendor|mail|trade|taxi|other|offline, tag? = snipe|de|vendor|plan|deposit, id? } },  -- last 20000
    days = { ["<char>|YYYY-MM-DD"] = { inc, out } },   -- kept forever
    last = { [char] = money at logout },
  },
  queue = {  -- Trade.lua (1.6.0): the trade queue
    steps = { { a = buy|post|cancel, id, qty, max?, price?, floor?, use? = resell|vendor|de|keep, value?, src = plan|snipe|de|vendor|undercut|resell|clear, plan?, clear?, clears?, why?, auction?, mail? } },
    resell = { [id] = qty }, vendor = { [id] = qty }, de = { [id] = qty },   -- bought through the queue, not sold / used yet
    cost = { [id] = { qty, paid } },   -- cost basis of everything bought through the queue
    planMade = <made of the last imported Plan.lua>, planBudget, planSpent,   -- the plan's budget (gold - reserve when written) and what it spent
  },
  addonVersion = "1.2.0", addonLoaded = <unix>,   -- build the game loaded (check-addon.ps1)
}
```
All money values are in copper (1g = 10000c). `ah` is the TSM/Auctionator price (TSM: min buyout, else recent, else market value; Auctionator: latest price). `ageDays` is set only by Auctionator. `vendorBuy` is TSM's `VendorBuy` or, with Auctionator, set only for items it has seen at a merchant.

## Seller tracking

**Opt-in, in game:** the CraftAdvisor window (minimap icon or `/ca`) → "Save seller names in market scans" (`CraftAdvisorDB.settings.trackSellers`, default false for people the skill is shared with). It applies to the next market scan. Without it only the seller *count* is stored. Names come only from in-game scans; the Battle.net API has none. Scripts can't change addon settings (the game owns the file); tell the user where to click.
- Reports: `analyze.ps1 -Sellers [-Top N]` (biggest sellers by listed value, with the user's own characters marked "(you)"), `-Seller <Name>` (what they list, their share of each item's quantity, and history), and `-Market <ids>` also lists sellers per item.
- Use it for competition: who dominates a market, who undercuts, and whether a market is one big seller (risky to enter) or many small ones. Don't use it to single out or harass players. Present it as market structure.

## In-game market scan (Forever has the modern AH)
- `C_AuctionHouse.ReplicateItems()` returns **every listing at once**. The server allows it once per 15 min.
- `C_AuctionHouse.ReplicateItems()` scans are read **only when the user presses "Scan market"** (`/ca scan`, at an open AH); since 1.5.2 full scans other addons start by themselves (Auctionator replicate mode, **Blackthornes Tradeskills "Auto Scan"** on every AH visit) are ignored. They still use up the per-player 15-min limit, so the "Scan market" cooldown counts them. `market.latest.by` is always CraftAdvisor in new scans (older ones may say Auctionator / Blackthornes / another addon). The AH must stay open until "market scan saved" is printed. After that a Reload popup appears.
- Prefer `market.latest` over `items[].ah`: it has depth (q, n, s) and median, so outliers can be spotted. `items[].ah` is just the TSM/Auctionator fallback price.
- One scan of the whole AH (~7000 items) is ~1.7 MB in `CraftAdvisor.lua` (~2x with seller names). So the addon keeps only `scansToKeep` scans (`latest` + `older`, the buffer covers scans made without a Reload in between), and the scripts archive them.

### Refresh my items (live per-item prices)
- CraftAdvisor window → **"Refresh my items"** (or `/ca refresh`), at an open AH. One click = one pass of `C_AuctionHouse.SendSearchQuery` per item, like Auctionator's shopping list: no 15-min limit, but paced (>= 1.5 s between requests, 10 s pause after `AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED`) because the request channel is shared with the player and other addons; about 2 s per item. The progress bar text says what it waits for (item info, pacing, "AH busy", "too fast" pause, answer). Clicking again stops it. It never repeats by itself.
- Items: own auctions (`QueryOwnedAuctions`) plus outputs and reagents of every scanned character's recipes; items with a known `vendorBuy` and bind-on-pickup items are skipped.
- Stored in `market.live = { time, items = { [itemID] = { t, name, n, q, s, min, p25, med, ladder, partial? } | { t, name, none = true } } }`. Same fields as a scan item; `n` = result rows (commodities: price rows, not single auctions, so n is much smaller than in a full scan; gear: about one row per auction), `s` = approximate seller count (from the owners the AH lists per row; not comparable with a scan), non-commodity `buyoutAmount` is per unit (1.4.2-1.5.0 divided it by quantity: their prices of stacked non-commodities such as quivers are far too low), `partial` = only the cheapest result pages loaded (q is still the server total), `none` = not on the AH at time `t`. Entries older than 3 days are dropped on the next refresh.
- `analyze.ps1` overlays an item's live entry on the snapshot (API or game scan) when `t` is newer: it prints a `LIVE PRICES:` header line, such items get `src=live`, and `none` removes the item (so it falls back to the TSM/Auctionator price and is flagged not-listed-now). `-Market` prints `source: live refresh <time>`. History/trends still come from the snapshots.

### Game scan archive
`analyze.ps1` (every start; `data\archive-scans.ps1` does the same on demand) copies each scan still in the file into `dataDir\game-scans\`, once per scan time (`archived.txt`):
- `scans\<yyyy-MM-ddTHH-mm-ss>.tsv.gz`: the full scan (`item name n q s min p25 med ladder sellers`), ~200 KB; `...-sellers.tsv.gz` with per-seller totals when names were saved. Kept `gameScanDays` (30).
- `items-<yyyy-MM>.csv`: `time,item,min,p25,med,qty,listings,sellers`, one line per item per scan (~300 KB per scan); `sellers-<yyyy-MM>.csv`: `time,seller,listings,qty,value,items`. Kept `historyDailyDays`. `analyze.ps1 -Market` / `-Seller` print this history.
- A scan that drops out of the addon's buffer before any script ran (more scans than `scansToKeep` between two runs with the game file saved) is lost; that is rare.

## AH data (cloud collector; OFF by default since 2.4.0)

**Off:** `settings.json` `cloud.repo` is empty, `sync.ps1` exits at once, and prices come from TSM and the in-game scans. The rest of this section describes the optional cloud format, used only if a collector repo is set in `cloud.repo`.

The skill does not call the Battle.net API. A collector repo (`cloud.repo`) would collect one auction house every hour and publish the result; this skill only downloads it. Settings, profile and data are in `%USERPROFILE%\wow-forever-ah\` (created by `setup.cmd` from `settings.template.json`).
- **`settings.json`** (user-editable): `wowPath` (the `_forever_` folder), `faction`, `cloud` (`repo`, `tag`, `house`, `region`), `dataDir`, `historyHourlyDays` (7: how long the cloud keeps hourly rows before compacting them to daily; readers use it to pick hourly or daily files), `historyDailyDays` (365, game-scan history), `gameScanDays` (30, full in-game scan files). Change values here; never hard-code them in scripts. Keys of older versions (`dataSource`, `apiConfig`, `endpoints`, `rawRetentionDays`, `fetchMinute`, ...) are ignored; addon settings live in the game (`CraftAdvisorDB.settings`).
- **Collector** (in the data repo, not here): the workflow `collect.yml` (Windows runner, `workflow_dispatch` only) runs `collector\run.ps1`: restore the last published state from the release → `fetch.ps1` (API snapshot of commodities + items, `latest.json`, hourly → daily history, `diff.ps1` sales estimate, `index.ps1` item names) → `publish.ps1`. Settings in its `collector\config.json`; API credentials = repo secret `BNET_API`. It is triggered by an external cron (a cron-job.org job POSTs `/actions/workflows/collect.yml/dispatches` at :27 and :52 UTC with a fine-grained PAT that has Actions read/write on the data repo only); GitHub's own `schedule` trigger fired about 1 of 17 slots, so it is not used. Manual "Run workflow" works too. A change of the collector is a change in that repo, not in this skill.
- **Release `ah-latest`:** `manifest.json` (`{v, house, region, snapshotUnix, snapshotUtc, published, files: [{p, a, h, n, c}]}`: path, asset name, sha256 of the file as stored, size, `c=1` = collector-only state, skipped by clients) + one gzipped asset per file (`history.hourly.2026-11-29.csv.gz`, ...). The format is the contract between the two repos: `sync.ps1` refuses a manifest `v` other than 1. Download URL: `https://github.com/<repo>/releases/download/<tag>/<asset>`. GitHub answers 404 when the request has no `Accept` header.
- **Client `scripts\data\sync.ps1`** (`analyze -Refresh` runs it; trade.md says to run it before an analysis):
  - skips the network while `latest.json` is < 1 h old (`-Force` checks anyway);
  - downloads only files whose hash differs from `cloud-state.json`, checks each hash, retries while the job is replacing an asset, and writes `latest.json` last;
  - deletes files the cloud dropped, but only ones it got from the cloud;
  - `items.json`: keeps local names the cloud index lacks (in-game names), then runs `ah.ps1 index` (adds names seen in game; no network);
  - removes leftovers of the old local collector once (`raw\`, `state.json`, `sales-state.json`); never touches `game-scans\` or the CraftAdvisor data. A full first sync is about 2 MB and 3 s;
  - when the cloud has not updated for > 2 h it says so: the collector is not running (its Actions page, the cron-job.org trigger or its PAT).
- Output in `dataDir`:
  - `latest.json`: `{snapshotUtc, snapshotUnix, house, auctions, itemCount, items: {id: {n, q, min, p25, med, ladder}}}`, about 0.75 MB (`ladder` = the cheapest 8 price tiers `unit:qty`);
  - `history\hourly\yyyy-MM-dd.csv`: `time,item,min,p25,med,qty,listings`, about 270 KB per snapshot;
  - `history\daily\yyyy-MM.csv`: `date,item,min,medAvg,qtyAvg,listingsAvg,points`;
  - `history\sales\` and `history\sales-daily\`: the sales estimate (see "Sales estimation");
  - `items.json`: the item name index (below); `cloud-state.json`, `fetch.log` (sync log).
- No individual auctions: the cloud publishes per-item summaries, so `ah.ps1 lots` shows the price tiers of `latest.json`.
- **Delays:** Blizzard publishes at about :22 UTC; the cloud copy is ready a few minutes after the job runs (:27 or :52 UTC + about 1-2 min).
- **Other houses/regions:** fork the data repo, change `collector\config.json`, set its own `BNET_API` secret and an external trigger, and point `cloud.repo` / `cloud.house` at it.

## Item index (`items.json`)

About 2 MB of static item data, **not AH prices** (those are in `latest.json` and `history\`). It holds ~19.6k items with `n` name, `q` quality, `c/s` class/subclass, `lvl` (item level), `rl` (required character level; 0 = none or unknown; older indexes get it backfilled once by `index`, about 100 search calls), `src`, `sell` (what a vendor pays the player: the price floor, used by `deals`) and `buy`.
- **`buy` is Blizzard's base purchase price and exists for every item, even ones no vendor sells (e.g. Light Leather), so never use it as a reagent cost or as proof that a vendor sells the item.** For real vendor availability and prices of reagents use CraftAdvisor `vendorBuy` (TSM/Auctionator vendor prices); pattern vendors are in the recipe catalog (QuestieDB).
- Sources in order: `forever` (static-forever search), `classic` (static-classic1x search or direct `/item/{id}`; old items Forever didn't re-publish, e.g. 647 Destiny), `game` (names CraftAdvisor saw in game) and `miss` (about 200 brand-new Forever items unknown to every API, shown as `#id`; they get names after an in-game "Scan market" plus `ah.ps1 index`).
- Built by the collector (`index.ps1` in the data repo, after every new snapshot; `-Full` there retries the unknown ids) and synced with the rest; `ah.ps1 index` here only adds names seen in game (`src = game`).

## Battle.net API (used by the collector in wow-forever-data)

Facts for working on the collector; the skill itself makes no API calls. Endpoint facts verified 2026-11-28 on EU.
- Token: `POST https://oauth.battle.net/token`, basic auth id:secret, `grant_type=client_credentials`. Lasts 24 h.
- Houses: `GET https://eu.api.blizzard.com/data/wow/ruleset/1/auctions/?namespace=dynamic-forever-eu`. IDs 110–125 (no 122); 112/115/118 are always empty. Every ruleset lists the same houses, so the API does not say which ruleset a house serves.
- Listings: `.../ruleset/1/auctions/{house}/commodities?namespace=dynamic-forever-eu` → `auctions[] = {item:{id}, quantity, unit_price (copper), time_left}`. About 10 MB, refreshed hourly at about :22 UTC. `If-Modified-Since` returns 304. No seller names.
- **Non-commodities (gear and other unstackable items) have a separate endpoint:** `.../ruleset/1/auctions/{house}?namespace=dynamic-forever-eu` (without `/commodities`). About 20 MB, about 207k auctions and 5.7k items. Each entry is `{id, item:{id, bonus_lists, modifiers}, buyout (total, copper), quantity, time_left}`, so per-unit price = buyout/quantity. Some entries have no buyout (bid only). **Crafted gear (e.g. Dark Leather Tunic 2317) is only here.** `/commodities` covers only stackables (about 150k auctions, 1.35k items). `/items` returns 404.
- **Which house is the user's:** the API doesn't say. Each faction has several houses (one per ruleset group), and Blackwater is the neutral AH. House 113 (Horde) was chosen by comparing every house's commodity prices with in-game prices (median deviation about 16% vs 33%+ for the next one).
- `connected-realm/index` returns 404 for Forever: use the ruleset paths.
- In PowerShell, build URLs as `"$b/recipe/$($id)?$ns"`. `"$id?..."` breaks because `?` becomes part of the variable name.
- Static data (`namespace=static-forever-eu`): `/profession/index`, `/profession/{id}/skill-tier/{tier}` (categories → recipes), `/recipe/{id}` = name, crafted item, quantity and reagents only. **No learn skill, source or skill-up data.** Tier min/max skill is wrong (Leatherworking says 1–75 for 593 recipes), and it includes a "SEASON OF DISCOVERY" category that may not exist in Forever. Not used: the recipe catalog comes from the client tables (see "Recipe catalog").
- Source of these endpoint facts: public repo FrancoisCordier/forever-broke, `docs/api-notes.md`.

## Recipe catalog (`scripts\data\catalog.ps1`, since 2.1.0)

Every recipe of the installed game build, built from public data. Nothing is read from `Interface\AddOns` (Mastercraft was used before 2.1.0 and is no longer needed), so the result doesn't depend on which addons the user has. Used for the SKILL-UP chances and colours, `TIP:`, WORTH LEARNING and `-Learn`.

| Source | What is taken from it | Fetched |
|---|---|---|
| **wago.tools client tables** of the installed build: `https://wago.tools/db2/<Table>/csv?build=<version>` (builds: `https://wago.tools/api/builds`, key `wowf`) | recipes, reagents, output + quantity, colours, pattern items with their learn skill, vendor price and reputation, specialization, zone and faction names | once per game build (~15 MB into `catalog\<build>\db2\`) |
| **CraftLib** `github.com/kaldown/CraftLib`, `Data/Forever/<Profession>/Recipes.lua` | learn skill of trainer recipes (`skillRequired`), source kind, specialization. **Never reagents** (its reagents are older than the client's) | commit SHA of `Data/Forever` checked at most once a day |
| **Recipe Registry** `github.com/colettamattia91-cloud/Recipe-Registry`, `RecipeRegistry_Forever/Data/Metadata/RecipeMetadata_Generated.lua` | learn skill and source kind when CraftLib lacks them; `removed = true` = in the client tables but not in the game (left out) | same |
| **QuestieDB** `github.com/Questie/QuestieDB` (branch master), `data/Forever/foreverItemDB.lua` + `foreverNpcDB.lua` | who sells each pattern (name, zone, x/y, faction), how many NPCs drop it, quests that reward it | same |
| `data\trainer-overrides.json` (in this skill) | facts checked in game: learn skill, trainer fee, trainer, kind, vendors that do not sell the pattern (`noVendor`), sellers confirmed by players (`vendor`). **Win over every other source** | read on every load, no rebuild |

Client tables used (column names checked on build 1.60.1.71139; `[WfCsv]::Table` throws `<table>.csv has no column X` when one changes):
- `SkillLineAbility`: `SkillLine` (165 = Leatherworking; names from `SkillLine.DisplayName_lang`), `Spell`, `TrivialSkillLineRankLow` = turns yellow, `TrivialSkillLineRankHigh` = turns grey, `TradeSkillCategoryID` (0 = not a recipe: ranks, specializations), `AcquireMethod` (1 = learnt with the profession). **`MinSkillLineRank` is 1 for every recipe**: the client has no learn skill for trainer recipes. Green = floor((yellow + grey) / 2), which matched Mastercraft for all 2140 of its recipes and the in-game difficulty of all 61 scanned recipes.
- `SpellName`, `SpellReagents` (`Reagent_0..7` / `ReagentCount_0..7`), `SpellEffect` (`Effect` 24 = create item: `EffectItemType`, quantity `EffectBasePointsF`).
- `ItemSparse`: `Display_lang`, `RequiredSkill` + `RequiredSkillRank` (= exact learn skill of a pattern; 18949 Pattern: Barbaric Bracers = 165/130), `BuyPrice` (vendor price without reputation discount; 18949 = 2000), `MinFactionID` + `MinReputation` (0 Hated .. 7 Exalted), `RequiredAbility` (specialization spell).
- Pattern -> recipe: `ItemXItemEffect` (`ItemID`, `ItemEffectID`) -> `ItemEffect` with `TriggerType` 6 -> `SpellID` is the taught recipe (18949 -> 23399 Barbaric Bracers).
- `TradeSkillCategory` (a "SEASON OF DISCOVERY" category is left out unless Recipe Registry lists the recipe), `AreaTable` (QuestieDB zone ids = area ids), `Faction`.

Learn skill (`ss` = its source, shown as `130 [client]`, `150 [CraftLib]`, `~170 [est]`): override > pattern item (`client`, exact) > CraftLib > Recipe Registry (`RR`) > estimate (`est`: yellow minus the median yellow-minus-skill gap of trainer recipes, 20 on 1.60.1). Orange = the learn skill. Trainer fees are in no source: without an override they print as `cost ?` and count as 0. Source kind: override > `AcquireMethod` 1 (`start`) > CraftLib > Recipe Registry > derived from QuestieDB (vendor / drop / quest / `item`) > `trainer`.

Files in `<dataDir>\catalog\`:
- `<build>\recipes.json`: `{v, build, installed, built, estGap, counts, dropped, sources: {wago, craftlib, rr, questie}, recipes: [...]}`, one entry per recipe: `i` spell, `n` name, `pr` profession, `o` output, `q` made (only when > 1), `r` "item:qty,...", `c` [orange, yellow, green, grey], `s` learn skill, `ss` its source, `k` kind (trainer | start | vendor | drop | quest | item | event), `sp` specialization, `p` patterns `[{i, n, s, b buy price, rep "Faction Standing", v vendors [{n, z, x, y, f A|H|AH}], d drop NPCs, qr quests}]`. Overrides add `tc` (trainer fee, copper) and `tn` (trainer) at load time. ~0.5 MB.
- `<build>\db2\*.csv`: the wago tables (kept for rebuilds when only a GitHub source changed); other builds are deleted.
- `src\<source>\`: the GitHub files; `state.json`: `{checked (last GitHub check), installed, build (tables used), src: {<source>: {sha, t}}}`.

When it runs (one output line: `CATALOG: ...` or `ERROR: ...`):
- no arguments: no network and instant while the catalog of the installed build exists (`<game>\..\.build.info`, row `Product` = `wowf`, column `Version`); builds it otherwise;
- `analyze.ps1` / `status.ps1` start it themselves when the installed build has no catalog (a game patch); `analyze` then prints one `CATALOG:` header line (build, age, counts per learn-skill source, QuestieDB commit) and `status` one `catalog:` OK / ACTION line;
- `sync.ps1` (`analyze -Refresh`) runs it with `-Update`: GitHub commit check at most once a day, a rebuild only when a source changed;
- `-Force` rebuilds and downloads everything again; `-Offline` (or env `WF_CATALOG_OFFLINE`, the tests) never uses the network.
- A build wago.tools hasn't processed yet: its newest `wowf` build is used and the line says so. GitHub not reachable: the old files are kept (noted in the line).

Known gaps (2026-11-30): QuestieDB lists vendors for only ~290 of ~1700 patterns (e.g. none for the new Forever Mender's / Prowler's sets): those show `vendor <price>: seller not in QuestieDB`. CraftLib and Recipe Registry both lack the trainer versions of Mender's / Prowler's / Skirmisher's / Skulker's Leather Belt (they are in the overrides file). **Reagents:** for the 61 recipes the user's character knows, the scanned in-game reagents equal the client tables exactly; the user reported Barbaric Shoulders (7151) as 12x4234, 2x4236, 1x8343, 3x6260 in game, while the client tables (and the local hotfix cache `Cache\ADB\enUS\DBCache.bin`) say 8x4234, 1x4236, 2x2321. The catalog keeps the client tables; scan the recipe in game once it is learnt to compare.

Read by `Read-Catalog` (`common.ps1`, applies the overrides); `Get-SkillColour` / `Get-SkillChance` turn `c` into a colour and a skill-up chance; known recipes are matched by the scanned recipe `id` (= spell id), else by name. `RecipeAcq` (`skillup.ps1`) picks how to get a recipe: trainer (fee from overrides), a pattern vendor of the own faction (setting `faction`) that needs no reputation, or the pattern on the AH; when none of these exists, a vendor behind reputation or of the other faction gives the price with `restricted` set (`vendor needs ...` / `only other-faction vendors`): such recipes are listed (WORTH LEARNING, RESTRICTED VENDOR; -Learn lists) but `PlanRoute` never uses them.

## Sales estimation (built 2026-11-28; `collector\diff.ps1` in the data repo)

The collector's `fetch.ps1` calls `diff.ps1` after every new snapshot. It compares each raw file with the previous one of the same endpoint, auction id by auction id, and catches up on every pair not processed yet (`sales-state.json` = last processed file per endpoint; `-Rebuild` redoes the hours the raw files still cover and keeps older rows, which can't be recomputed). About 10 s per pair.
- Auction `id`s are stable between snapshots. Classification of each old lot:
  - same id, smaller quantity (commodities only) → `certain` sale, also counted in `sold`;
  - vanished while it had `SHORT`/`MEDIUM` left (or `LONG` when snapshots are > 2 h apart), or a bid-only lot → `ended` (expired or sold, unknown);
  - vanished with `LONG`/`VERY_LONG` left: `sold` if no cheaper old lot of the same item survived (same bonus variant for gear: `bonus_lists`/`modifiers` minus `context`), else `cancel` (buyers take the cheapest lot first). Ties count as sold.
  - lots that appeared → `new` / `newLots`.
- Pairs more than 6 h apart are skipped.
- Output: `history\sales\yyyy-MM-dd.csv` = `time,item,from,sold,soldValue,certain,cancel,ended,new,newLots` (one row per item with activity, about 6.7k rows / 300 KB per hour); days older than `historyHourlyDays` are summed into `history\sales-daily\yyyy-MM.csv` = `date,item,sold,soldValue,certain,cancel,ended,new,snapshots`.
- **Limits, say them when quoting:** it is an estimate. A seller cancelling the cheapest lot looks like a sale. A gear lot with a unique variant always counts as sold when it vanishes early. A cancel+repost can't be told apart from a buy at a tie price. Compare `sold` with `cancel`/`new` and with the user's own results (`-MySales`).
- Readers: `ah.ps1 sales <item>|[-Hours N] [-Class]`, and `analyze.ps1` (`s2h`/`s7h`/`s24h`/`s7d` + `sold@` columns, `NO-SALES` and `ASK>SOLD` flags).
- In-game replicate data has no auction id and the API has no seller names. Joining them would need fingerprints of (item, quantity, buyout).

## Own AH results (`CraftAdvisorDB.mySales`, added 2026-11-28)

The addon reads the mailbox on `MAIL_SHOW` / `MAIL_INBOX_UPDATE` (only while the user has it open): `GetInboxInvoiceInfo` gives `seller` (sold) and `buyer` (bought) invoices, and the subjects `AUCTION_EXPIRED_MAIL_SUBJECT` / `AUCTION_REMOVED_MAIL_SUBJECT` give expired and cancelled lots. Entries: `{ kind = sold|bought|expired|cancelled, item (name), qty, price (total buyout), net (gold received), cut, id? (expired/cancelled only), t (≈ arrival = mail expiry - 30 d), exp, char }`, last 3000 kept. A mail is not logged twice: it matches on kind/item/price/qty and an expiry within 10 min. It records only mails still in the box when it's opened, so sales whose mail was taken before the addon update are lost. Report: `analyze.ps1 -MySales [-Days N]`.
- **Live actions (`ahLog`, addon 1.2.0):** passive `hooksecurefunc` post-hooks, each wrapped in `pcall`, on calls the user makes (nothing is automated):
  - `C_AuctionHouse.PostItem` / `PostCommodity` → `posted` (unit price, qty, deposit from `Calculate*Deposit`). `AUCTION_HOUSE_AUCTION_CREATED` sets `ok` + `auction`, and `OWNED_AUCTIONS_UPDATED` fills a missing item.
  - `CancelAuction` → `cancelled`. Item, qty and price come from the owned-auctions cache, which is filled when the Auctions tab has been open. `AUCTION_CANCELED` sets `ok`.
  - `ConfirmCommoditiesPurchase` + the `COMMODITY_PRICE_UPDATED` quote → `bought` (exact unit and total), logged on `COMMODITY_PURCHASE_SUCCEEDED`.
  - `PlaceBid` → `buyout` (gear: amount paid; item via `GetAuctionInfoByID` when available; `bidOnly` when below the buyout).
  - `TakeInboxMoney` / `TakeInboxItem` / `AutoLootMailItem` → `mailMoney` / `mailItem` for any mail (sender, subject).
  - Untested in game when written: whether the mail header still holds the money/items inside the post-hook, and whether `AUCTION_HOUSE_AUCTION_CREATED` / `GetAuctionInfoByID` exist on this client (they fail silently if not; posts stay `unconfirmed`).
- Sales and expiries come only from the mail invoices (`mySales`). The reports don't double count: `mailMoney` from a sold mail is shown separately as "taken from mail".
- Reports: `analyze.ps1 -MySales [-Days N]` (per item: posted, sold, avg/unit, net, expired, cancelled, bought, spent, deposits) and `-Journal [-Days N] [-Top N]` (events one by one).
- Auctionator's `AUCTIONATOR_POSTING_HISTORY` has only postings made through Auctionator (it was empty for this user), not sales.

## Extending

- Before adding in-game data sources, check `AddOns\Auctionator\Source\API\v1\` for what Auctionator already exposes.
- Never add AH automation (auto-buy, auto-post loops): that is a ToS and ban risk.
