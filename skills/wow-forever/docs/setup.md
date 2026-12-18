# WoW Forever: setup and requirements (sub-skill of wow-forever)

Read this only when a user needs first-time setup, a re-install or update of the tools, or when a requirement check fails.

## Setting up a new user (when you, the agent, do it)

1. Run `powershell -NoProfile -ExecutionPolicy Bypass -File "<skill>\scripts\setup\setup.ps1" -NonInteractive`. It never prompts. Read the **`SETUP SUMMARY`** `key=value` block at the end.
   - Exit `2` / `wowPath=NOT_FOUND`: ask the user where the `_forever_` folder is, then rerun with `-WowPath "<path>"`.
   - `priceAddon=missing (TSM or Auctionator)`: tell the user to install TradeSkillMaster (or Auctionator) from CurseForge (one of them is required). Mastercraft is no longer used (since 2.1.0); the user may uninstall it.
   - `catalog=ERROR: ...`: the recipe catalog could not be built (needs wago.tools and GitHub once); rerun `scripts\data\catalog.ps1` later.
   - `addon=installed-new`: the user must **restart the game client**; for `updated`, a `/reload` is enough.
2. Data: run `scripts\data\sync.ps1` once (a few seconds). It downloads the hourly AH data for EU auction house 113 from the cloud collector (`ahData` in the summary); there is no API key and nothing runs in the background. After that `analyze -Refresh` keeps it current.
3. Fill in `profile.md`: faction/ruleset (ask the user) and anything learned.

After a plugin update run `setup.ps1 -AddonOnly -NonInteractive`: it redeploys the addon and removes the `ah-watch.cmd` launcher that versions before 2.0.0 wrote.

Other setup switch: `-AddonOnly` redeploys the addon (and removes files it no longer ships). Users who ask about their own API key or another auction house: local collection was removed in 2.0.0; another house needs a fork of the data repo (reference.md "AH data"). The human-facing guide is `README.md` (Ukrainian).

## Requirements

| # | Requirement | What it gives | How to check | If it's missing |
|---|---|---|---|---|
| 1 | Setup done | settings, profile and the installed addon | `%USERPROFILE%\wow-forever-ah\settings.json` and `profile.md` exist; `wowPath` is set | run setup (above) |
| 2 | **CraftAdvisor** data | characters, recipes, skill, bags, bank, gold, in-game prices | `<wowPath>\WTF\Account\*\SavedVariables\CraftAdvisor.lua` has `chars.<Name>.professions.*.scanned` | in game: CraftAdvisor window (minimap icon or `/ca`) → "Scan professions" / "Scan market" (at the AH), then Reload |
| 3 | **TradeSkillMaster** (or **Auctionator**) addon | fallback / vendor prices; CraftAdvisor reads them through `TSM_API` (preferred) or `Auctionator.API.v1` | `<wowPath>\Interface\AddOns\TradeSkillMaster\` or `...\Auctionator\` exists | install TSM (or Auctionator) from CurseForge |
| 4 | **Recipe catalog** (built by `scripts\data\catalog.ps1` from wago.tools client tables, CraftLib, Recipe Registry and QuestieDB; no addon) | every recipe of the installed build: skill to learn, source, skill-up colours, pattern vendors | `dataDir\catalog\<build>\recipes.json` exists for the build in `<game>\..\.build.info` | run `catalog.ps1` (internet once, a few seconds); `analyze` / `status` / setup do it themselves |
| 5 | **AH data** (cloud) | hourly AH prices, history and sales estimate without logging in | `dataDir\latest.json` is < 2 h old after `scripts\data\sync.ps1` | run `sync.ps1`; if the cloud is stale, the collector of `wow-forever-data` is not running (its Actions page, the cron-job.org trigger) |
| 6 | PowerShell 5.1 | runs the scripts | always present on Windows | — |

`scripts\query\status.ps1` checks rows 1-5 in one run (`OK` / `ACTION:` lines; no network calls, except building the recipe catalog when the game build has none).

Say which requirements are missing or stale (an unscanned character, an old scan) and work with what is available.
