# WoW Forever AH — gold-making assistant for Claude Code

A private [Claude Code](https://claude.com/claude-code) plugin plus the in-game addon **CraftAdvisor**. Claude reads your TradeSkillMaster prices, your bags and the market scans, decides what is most profitable, and writes a plan. In game you only press buttons: **Next** at the auction house, **Collect all** at the mailbox, **Sell junk + vendor items** at a merchant.

## What you need

- Windows with WoW Forever installed
- [Claude Code](https://claude.com/claude-code) on your PC (the command-line tool, `claude` in PowerShell)
- the **TradeSkillMaster** addon (Auctionator also works as a fallback)

## Install the addon (no Claude needed)

1. On this GitHub page click **Code → Download ZIP** and unzip it anywhere (for example your Desktop).
2. Close WoW.
3. Open the unzipped folder and double-click **`install-addon.cmd`**. It finds your `_forever_` game folder (or asks for it) and copies CraftAdvisor into `Interface\AddOns`.
4. Start WoW. A round CraftAdvisor button appears by the minimap (`/ca` opens the same window).

To update the addon later: download the ZIP again and double-click `install-addon.cmd` again, then restart WoW.

## Install the plugin (so Claude can plan for you)

In PowerShell:
```
claude plugin marketplace add tyriekfv/Wow-forever-AH
claude plugin install wow-forever@wow-forever
```
Then start `claude` and say **"set up wow-forever"**: it runs the full setup (settings, profile, addon) and asks for the game folder only if it can't find it.

To update the plugin: `claude plugin marketplace update wow-forever`, then `claude plugin update wow-forever@wow-forever`, then ask Claude to **"update the addon"** and restart WoW.

## The loop

1. In game at the auction house: run a **TSM scan**, then press **Scan market** in CraftAdvisor's auction house window (it opens in place of the game's; **TSM** and **WoW UI** at the top switch windows), wait for it to finish, then press **Save + Reload** there.
2. Double-click **WoW AH Plan** on your Desktop (put there by `install-addon.cmd`). Claude decides everything — what to post, what to buy out, snipes, green gear with a good ending ("of the Bear") listed cheap, disenchant buys, what to sell to a merchant — and writes the plan into the addon.
3. In game: `/reload`, open the auction house and press **Next** (or your bound key) once per action. All buys come first, then posts of what is already in your bags.
4. When the window says so, go to the mailbox and press **Collect all** (the bought items arrive there), then go back to the AH and keep pressing Next to post them.
5. At any merchant press **Sell junk + vendor items**.

Bind a key for Next: Game Menu → Options → Key Bindings → AddOns → CraftAdvisor.

## Trading rules the addon follows

- **One press = one auction house action** (buy, post or cancel). WoW allows nothing else; the addon never acts by itself, from timers or events.
- **Nothing is ever undercut.** Items are posted at the market price. If others list below market, they are bought out first when reselling them at market pays and fits your gold; otherwise your items go up at market anyway.
- **Plans always fit your gold**, so they can be completed in full.
- **Merchant sales always make money:** only grey junk and items Claude marked because a merchant pays more than the AH.
- Every press checks the live listing against the step's price limit first.

## Where prices come from

**TradeSkillMaster** in game: market value, historical value, minimum buyout and disenchant value. CraftAdvisor saves them on every Save + Reload. Depth and every price tier come from CraftAdvisor's **Scan market**.

## Gold tracking

Gold earned and spent is tracked in game. `/ca gold` shows today; ask Claude for **"my gold report"** for days, kinds (sales, buys, deposits, merchant) and what was bought but not sold yet.

## Settings

`%USERPROFILE%\wow-forever-ah\settings.json` (created by setup):

| Setting | What it does |
|---|---|
| `wowPath` | the `_forever_` game folder |
| `keepItems` | item ids Claude's plans never sell, post or vendor (things you use yourself) |
| `faction` | `H` or `A` (optional) |

In-game settings are in the CraftAdvisor window (minimap button or `/ca`).

## Crafting (later)

When there is gold for it, Claude can also tell you what to craft, how to level a profession cheaply, and which recipes to buy: just ask (for example "what should I craft?").

## Files

- `install-addon.cmd` — installs or updates the addon only
- `skills/wow-forever/addon/CraftAdvisor/` — the addon itself
- `skills/wow-forever/setup.cmd` — the full setup (settings, profile, addon)
- your settings and data live in `%USERPROFILE%\wow-forever-ah\`, so updates never touch them
