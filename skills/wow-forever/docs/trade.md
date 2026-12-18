# WoW Forever — trade & crafting (sub-skill of wow-forever)

Read this for professions, crafting, the AH, prices, gold, trade plans, "what to craft", "analyze". The user's paths, characters and AH house are in `%USERPROFILE%\wow-forever-ah\profile.md`.
Schema, the cloud AH data, sellers, the item index and the recipe catalog are in **`docs\reference.md`**: open it only when a question needs those details.

Scripts: `$q = "<skill>\scripts\query"`; `$d = "<skill>\scripts\data"`.

## Which source for what (decided with the user 2026-12-18)

| Need | Source |
|---|---|
| Prices (market, historical, min buyout, disenchant value) | **TSM desktop app file**, read from disk by the scripts (fresh about every hour, no game needed; reference.md "TSM app data"). Disenchant value and vendor-buy prices, and everything without that file: TSM in game, saved by CraftAdvisor on every Save + Reload |
| Depth, every listing's price tier, sellers | in-game **"Scan market"** (CraftAdvisor window, or its auction house window) |
| Cloud AH data (`sync.ps1`) | **off** (settings `cloud.repo` is empty). Don't run or suggest sync; history only builds up from the user's own scans |
| Recipes, skill, bags, bank, gold | **CraftAdvisor "Scan professions"** (only in game) |
| Seller names | in-game **"Scan market"** with "Save seller names" ticked in the CraftAdvisor window (see reference.md) |
| A price "right now" | in-game "Scan market" (optional) |
| Live prices of the user's own crafts/reagents right before crafting or posting | in-game **"Refresh my items"** + Reload (optional; `src=live` in analyze, see reference.md) |

- **Prices and sale rates are fresh by themselves** while the TSM desktop app runs (header: `TSM app data <realm>, N h old`). **What is listed right now still needs the user in game:** CraftAdvisor "Scan market" at the AH, then Save + Reload. Say how old both are before trusting them.
- Do ask for "Scan professions" (CraftAdvisor window: minimap icon or `/ca`; or `/ca update`) when recipes or inventory are stale, or a character was never scanned. Open the bank first if it changed.

## "What to craft": one command

`& "$q\analyze.ps1" -Refresh [-Char <Name>] [-Batch N] [-All]` prints, per character and profession, the **profitable** recipes sorted by profit; losing ones are collapsed into one line (`-All` lists them). `-Refresh` runs `sync.ps1` first (skip it in plan mode). The header gives the snapshot time **and its age** (all times are local).
The report prints its own legend for every column and flag right under the header: read it there, it is the single source (don't restate it from memory). On a repeat run in the same conversation add **`-NoLegend`** (saves ~2.5k characters). `cost` walks the AH ladder for `-Batch` crafts (default 1); `sell` is the AH min (what sellers ask); **`profit`/`margin%` use the expected price = min(`sell`, `sold@`)**, i.e. what buyers really paid when that is below the asking price, so a recipe that only looks good at the asking price is already among the losing ones; `s2h`/`s7h`/`s24h`/`s7d` (units sold) and `sold@` (their avg price) are estimates; `N10` says how many crafts fit before reagents get 10% dearer. A `STALE DATA:` line in the header means the snapshot is over 2 h old: say so, and run `scripts\query\status.ps1` if `-Refresh` doesn't cure it.
After each profession:
- **SKILL-UP**: the 6 cheapest known recipes per expected skill point (net cost after selling the result ÷ chance). The chance is the real one at the current skill (colours from the game's client tables, via the recipe catalog) and `colours` says when each recipe turns yellow/green/grey.
- **WORTH LEARNING**: up to 3 recipes the character does **not** know but can learn right now (trainer, vendor, pattern on the AH) that earn per craft, with where to get them, sales and the note `BEATS every known recipe`. **When that note is there, lead the answer with that recipe** ("buy recipe X"), not with the known ones. The cost of the pattern is in `get`; relate it to profit/craft and `s24h` (how many crafts pay it back, and whether the market takes that many).
- **WORTH LEARNING, RESTRICTED VENDOR**: up to 6 more that earn per craft but whose pattern vendor needs reputation or is of the other faction (note says which). Show them too, with the note: the user decides whether they can get them.
- up to 3 **`TIP:`** lines: recipes that make the next 40 skill points cheaper.
At the end: **MAKE vs BUY** for every craftable intermediate used by those recipes.

**"How to level / which recipe to buy for skill" → `-Learn`:** `& "$q\analyze.ps1" -Learn [-Brief] [-Char <Name>] [-Prof <text>] [-Target N]` (default target = the profession's current max). Use **`-Brief`** unless the user asks for every learnable recipe: it prints only ROUTE and RECIPES TO GET (~3k characters instead of ~15k). It prints:
- **ROUTE**: skill ranges, the recipe for each, colour, expected crafts and cost (negative = earns), and how to get it (`known` / `learn at 150 [CraftLib]: trainer, cost ?` / `trainer 12s00c: <trainer>` / `vendor <price>: <NPC>, <zone> (H)` / `AH <price>: Pattern: ...`; when the pattern is cheaper elsewhere it adds `; also AH <price>` or `; not on the AH`, quote both prices), plus depth and sales of the result. The `[source]` after the learn skill: `client` = from the pattern item (exact), `CraftLib` / `RR` = public lists for trainer recipes, `override` = checked in game, `~N [est]` = estimate (say so);
- **RECIPES TO GET**: what to buy/learn and how much each saves on the route (`needed` = no other usable recipe for some levels);
- **RECIPES YOU CAN STILL LEARN** before the target with cost, sell, net/craft and sales, then the ones not obtainable now (left out with `-Brief`).
The route sells results at min(AH min, avg really sold), and only about one day of estimated sales per recipe: beyond that the result is priced at the vendor, so it doesn't plan 40 crafts into a market that buys 20 a day. Crafts under 30% chance are not used. Vendors of the other faction (setting `faction`) and vendors that need reputation are never used in the ROUTE unless the pattern is on the AH; they are still listed with their price, cost and profit in RECIPES YOU CAN STILL LEARN and WORTH LEARNING, RESTRICTED VENDOR (the note says `only other-faction vendors` / `vendor needs ...`): every recipe is shown so that the user decides whether they can get it; specialization recipes are never offered. Trainer fees are known only from `data\trainer-overrides.json` (`cost ?` = unknown, counted as 0). `vendor <price>: seller not in QuestieDB` = a vendor pattern whose seller the data doesn't name (many new Forever sets): it may be the other faction's, so tell the user to check before planning around it. Catalog: the header line `CATALOG:` (game build, age, how many learn skills come from each source); it rebuilds itself after a game patch. When the user reports a different learn skill or a trainer fee from the game, or that a listed vendor does not sell the pattern (`noVendor`), add it to `data\trainer-overrides.json` (format in that file).

**Check pattern vendors on the web before recommending them.** QuestieDB's vendor lists are mostly Classic data, and Forever moved patterns (Barbaric Bracers: Joseph Moore does not sell it). For every recipe you recommend whose `get` is a vendor (ROUTE, RECIPES TO GET, WORTH LEARNING, TIP), and always for `seller not in QuestieDB`, `only other-faction vendors` or `vendor needs ...`, search the web unless the overrides file already has a `checked` entry for it:
- sources, best first: forum posts and player reports about Forever (Blizzard EU/US forums, Reddit, Wowhead comments), then the Forever databases (`warcraft.wiki.gg/wiki/Forever_leatherworking_patterns` and the same page for other professions: its Source column says Vendor / Drop / Trainer; `wow-professions.com/forever/npc/...`, which says when a vendor "was not checked in WoW Forever yet"; `metaforge.app/wow-forever`, `wowhead.com/forever`). Search in English with the pattern and vendor names plus "Forever";
- in the answer give a verdict per pattern (confirmed / contradicted / unverified) with the source links, and quote the AH price as the fallback (`also AH` in `get`);
- write only player-confirmed facts to the overrides file, with `checked` = date and `src` = URL: a vendor that does not sell it → `noVendor`; a seller found for a pattern without one → `vendor` [{ n, z, f }]. Database conflicts alone (wiki says Drop, a vendor page lists it) are not confirmed: say "unverified, check in game" and leave the file alone.

**Several crafts → `-Plan`**, not hand calculations: `& "$q\analyze.ps1" -Plan "Dark Leather Tunic:3,Handstitched Leather Pants:6"` (`:N`, `xN` or `*N`; a unique part of the name works, an ambiguous one prints `ERROR:` with the candidates). It prints per recipe cost/craft at that volume, sell, BE, vend, profit, 3h trend, N10 and warnings (`FLOOD`, `cost +10% after N`, `more than listed`); then one reagent table (bags+bank used first and shared between recipes, intermediates crafted when cheaper, purchases priced at the total qty), the lists CRAFT FIRST / BUY AT VENDOR / BUY ON AH (with the most expensive lot needed), cash to spend, own materials used, revenue and profit (at the expected price, like the report). The AH deposit is not included.

**"What to sell / what is in my bags" → `-Inventory`:** `& "$q\analyze.ps1" -Inventory [-Char <Name>] [-Top N]` lists bags+bank by value: AH price (expected), vendor price, where it sells better (`AH`, `VENDOR`, `AH (no sales seen - slow)`, `AH (more than sells in a day)`), depth, sales, and `reagent` for items the user's own recipes consume (compare with the craft profit before advising to sell those). Soulbound items can't be told apart: they show a vendor value only.

This is normally enough. Use `ah.ps1` only for follow-ups.

## Judgement checklist

1. **Quote sources correctly:** prices come from the source in "MARKET PRICES" (normally the API). TSM/Auctionator prices are only a fallback; mention them only for rows flagged `not-listed-now` / `stale-reagent`. Warn when the snapshot or the profession scan is old (> ~1–2 days).
2. Intermediates (Cured Hide, Medium Leather, Armor Kit) are compared by the script (`make` column, MAKE vs BUY block): quote its verdict. Only intermediates of **scanned** characters' recipes are known.
3. Use `now` and `toBuy`: say what can be crafted right now from owned materials, and what to buy otherwise. Owned reagents still cost their AH price (opportunity cost).
4. Skill-ups: use the SKILL-UP block and the `TIP:` lines; for "how to level / which recipe to buy" run `-Learn -Brief` instead of computing by hand. Always read WORTH LEARNING: an unlearned recipe that beats the known ones is the main recommendation, not a footnote. Skip `FLOOD` / thin markets. Flag when selling raw mats beats crafting (`-Inventory`), and recipes on cooldown.
5. **Size by depth:** don't suggest crafting more than roughly the listed qty. Avoid `FLOOD` markets or advise 1–2 units. Many lots and a thin ladder = crowded market.
6. **Listed price ≠ selling price.** `sell` is what sellers *ask*; `profit` already uses min(`sell`, `sold@`), so quote it as is and don't recompute. Still check `s2h`..`s7d` and the flags: `NO-SALES` means the profit is theoretical, `ASK>SOLD` explains why profit is lower than `sell - cost`, and a price that jumped in `3h` may fall back. Sales are an **estimate** from snapshot diffs (cancels of the cheapest lot look like sales; see reference.md), so say "≈" and how many hours of data there are; with < ~6 h say the data is still thin. The user's own results (`-MySales`) beat the estimate when they exist. Recommend moderate quantities for illiquid items.
7. Output a short **transposed** table in g/s/c: one column per item (full item names exactly as in the game, never abbreviated: users type them into the AH search; 3-5 items), one row per metric: **required level (`lvl`)**, profit/craft, margin, **sold ≈2h, 7h, 24h, 7d as four separate rows** (copy `s2h`, `s7h`, `s24h`, `s7d` from the report, never only one of them; write "-" where a window has no data yet), sold@, depth/trend, verdict. A wide one-row-per-item table wraps in a terminal; use it only if `profile.md` says the user prefers it. Say how many hours of sales data there are (the "sales data really covers" line). Point out when `s2h` is far below its share of `s7h` (demand is fading) or above it (demand is growing). Then give 2–4 concrete recommendations. Reply in the user's language.
   **The same applies to every item table you show**, including the levelling route (`-Learn`, one column per route step: skill range, crafts, cost, where to get, plus `lvl`, the four sold rows and sold@ copied from the ROUTE columns) and `-Inventory`: never drop the sales rows.

## Follow-up queries: `ah.ps1`

`& "$q\ah.ps1" <command>`. One line per item, rows capped by `-Top` (default 20). Names and ids both work. Several items: `price "Deviate Scale Belt","Dark Leather Tunic"`, `price "A,B"` or `price 2318,6470`.
| Command | Answers |
|---|---|
| `find <text>` | item ids by name, listed items first |
| `price <items>` | min/p25/med, qty, lots, change vs 1 h and 24 h, vendor sell (`*` = Classic data) |
| `history <item> [-Days N]` | the trend of one item |
| `lots <item> [-Top N]` | price tiers of the current snapshot (unit price : qty, the cheapest 8); individual auctions are not available |
| `sales <item> [-Days N]` | **does it actually sell?** per snapshot: sold (≈), avg sold price, certain, cancelled, ended (expired or sold), posted |
| `sales [-Hours 24] [-Class text]` | items with the most estimated sales by value (what really moves) |
| `movers [-Hours 24] [-MinValue copper]` | biggest p25 moves among markets worth ≥ MinValue with ≥ 5 lots |
| `deals` | units below vendor sell price, and items whose min is < 60% of p25 |
| `top [-By value/qty/listings] [-Class text]` | biggest markets, e.g. `-Class Leather`, `-Class Herb` |

Other `analyze.ps1` modes: `-Market <ids>` (ladder, in-game sellers, API history), `-Sellers`, `-Seller <Name>`, **`-MySales [-Days 30]`** (the user's own AH activity per item: posted, sold with avg price, net, expired, cancelled, bought, spent, deposits: real sale prices and how often their lots expire), **`-Journal`** (the same events one by one, plus gold/items taken from mail). Sold/expired come from auction mails (seen when the user opens a mailbox); posted/cancelled/bought are logged live.
Errors print one `ERROR:` line. An unresolved name is listed under "not resolved" with candidates; retry with the id. Write an ad-hoc script only when these can't answer, and consider adding a command instead.

## Trading at the AH: the trade queue (buy, sell, snipe, disenchant, below-vendor)

**How the user wants to work (2026-12-18): Claude decides everything, the user only presses buttons.** Gold-making bores them; they need gold to play. Don't ask them to choose items, review a draft or pick between options: take the most profitable actions across everything (posts, buyouts, snipes, disenchant buys, merchant sales), write the plan, and tell them which buttons to press. Merchant sales must always make money. Crafting waits until there is gold for it.

The user trades in **CraftAdvisor's auction house window** (addon 1.10.0), which opens in place of the game's; its TSM and WoW UI buttons switch to the other windows, the green CraftAdvisor button leads back. Every press of **Next** (or its key binding) does **one** AH action (buy, post or cancel) after a live check of the listing. The game allows nothing else: never promise "one click does everything".

**Selling rule (decided with the user 2026-12-18): never undercut.** Everything is posted at the market price (TSM market value, or the plan's `price`). When other players list below that price, either **buy them all out and then post at market** (if feasible), or **post at market anyway**. Feasible = every unit below market can be bought (gear: one per auction), reselling them all still gains after the 5% cut at **min(market, TSM region sale average)**, i.e. what buyers really pay (agreed 2026-12-18, 2.8.1 / addon 1.9.2; the post itself stays at market), and the whole buyout fits the budget. The game re-checks this live before every post.

What fills the queue:
- **in game, without Claude:** "Find deals" (runs by itself after every Scan market): snipes (at or below `snipePct`% of the TSM market value, resold at market), disenchant buys (gear below its TSM disenchant value; only if the character knows Disenchant), below-vendor buys. "Check my auctions": cheaper listings below market are bought out when feasible; own auctions more than 5% above market are cancelled and reposted at market. "Post resale items" queues what was bought to resell, plus enchanting mats.
- **from Claude: a plan that can be completed in full.**
  1. `& "$q\plan.ps1" -Draft [-Reserve 10g]` reads the user's gold, bags, TSM prices and the last scan and decides every bag item: **post at market** when market x 0.95 x qty minus the deposit beats the merchant; else **sell to the merchant** (a `vendor` step; never gear); grey junk is left to the merchant button; soulbound items and settings `keepItems` are skipped. Then the buyouts below market of the posted items, **best gain per gold first, while the budget lasts**. It writes a draft JSON and prints a table (item, qty, value, decision). Snipes / disenchant / below-vendor buys from the scan come from "Find deals" in game, ranked the same way.
  **What counts as a snipe (2.8.0, in game since addon 1.9.1):** profit is counted at min(market, TSM region sale average), because joke listings inflate the market value of cheap items; and everything listed below market, bought units included, must fit in about a day of sales. We never undercut, so cheaper listings left behind would sell first. The draft prints how many it rejected for that (`look cheap but ...`).
  **Sales count (2.7.0):** TSM region sale rate and sold per day (`items.saleRate` / `soldDay`) decide what is bought to resell: snipes and buyouts only for items with sale rate >= `minSaleRate` (10%) and >= `minSoldDay` (1) sold a day, and never more than about a day of sales; no TSM sales data = no resale buy. Posting expects deposit / sale rate in deposits (relists), so slow sellers go to the merchant when that pays more. Disenchant and merchant buys don't depend on sales. The draft also checks the whole scan for snipes, disenchant buys and merchant buys and prints CHECKED IN THE MARKET SCAN (what was looked at, found, taken): quote it to the user in a line or two.
  2. Write the draft as it is (step 3). Don't ask the user to review it. Only edit it when you know better (an item the user said to keep: add it to `keepItems` in settings.json).
  3. `& "$q\plan.ps1" -Steps <file.json> -Note "<one line>" [-Reserve 10g]`. It **refuses a plan whose buys (at max) plus estimated deposits exceed the character's gold minus the reserve**, so a written plan can always be completed. The plan's budget is the gold minus the reserve; in game, the money the plan's remaining buys need is reserved from deals and buyouts.
  4. The user does `/reload` and presses Next.
  Step format is at the top of `plan.ps1`: `buy` needs `max` and `use` (`resell` also needs `value`); `post` has `price` (= market, the price it is posted at), `floor`, and `clear: false` to never buy out for it; `vendor` (id, qty) marks items for the merchant button. Crafting is on hold until the user has gold for it.
- **Order of a trip (addon 1.8.2):** Next runs every buy first, then cancels, then posts of what is in the bags. Bought items (and cancelled auctions) arrive **by mail**; their post steps wait "(in mail)", and when only those are left the panel says to go to the mailbox, press Collect all, come back and press Next. One mailbox trip per plan; a buyout found live at post time (new cheaper listings) can need a second one. At the mailbox, the **Collect all** button (under the mail window) takes every mail's gold and items, skips cash-on-delivery mail, stops when bags are full; press it again to stop.
- At a merchant, the **Sell junk + vendor items** button sells grey items and the stacks marked to vendor (bought below vendor price, or `vendor` plan steps), never a stack bigger than what was marked. These buttons are not AH actions, so one press may do many.

**Gold:** `& "$q\gold.ps1" [-Days 7]` shows gold now, earned / spent per day, by kind (snipe / disenchant / vendor-flip / plan buys, AH deposits, mail = AH sales, merchants, other), and what the queue bought but hasn't sold yet (with average price paid). The ledger is in game since addon 1.6.0 and reaches disk on Reload.

Settings (CraftAdvisorDB.settings, defaults in Core.lua): `minProfit` 50s, `vendorMinProfit` 2s, `snipePct` 70, `maxBuyUnit` 0 (no cap), `maxDeals` 100, `budgetPct` 90 (or `budget` copper) for deals per AH visit; deals are taken by profit per gold spent, best first, `postDuration` 2 (24 h).

## Never
- Never present the sales estimate as exact counts: it is "≈ N sold" (only `certain` is exact, for commodities).
- Never add AH automation (auto-buy, auto-post, several actions per press, actions from timers or events): that is a ToS and ban risk. One user press = one action is the rule the trade queue follows.
- `items.json` `buy` is not a vendor price (see reference.md).
