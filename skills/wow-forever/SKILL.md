---
name: wow-forever
description: Context for World of Warcraft Forever (WoW Forever, "WoW") — the user's install, characters, addons, the CraftAdvisor addon and AH tools, and how addons can and cannot work. Use whenever the user talks about WoW / WoW Forever, their characters, addons, the game client, or anything in-game — including trade, professions, crafting, auction house, prices, gold making, "plan", "what to craft", "analyze", or setting up these tools ("set up", "update the addon").
---

# WoW Forever

Shareable skill: no personal data here. Reply in the user's language.

1. **Read `%USERPROFILE%\wow-forever-ah\profile.md`** (game folder, characters, faction, AH house, notes). Missing → tools not set up: read `docs\setup.md`. Lasting facts about the user go into profile.md, not this skill.
2. **Read the one sub-skill you need:**

| File | When |
|---|---|
| `docs\trade.md` | crafting, professions, AH, prices, inventory, gold, trade plans, "what to craft", "analyze". **Always before answering these** |
| `docs\reference.md` | details behind trade.md (CraftAdvisorDB schema, cloud AH data, sellers, item index, recipe catalog), only when needed |
| `docs\setup.md` | setup, reinstall/update, missing requirements |
| `docs\dev.md` | editing the addon or scripts (file map is there) |
| `docs\game.md` | facts about the game; "why can't you connect to the game directly" |

3. **Run scripts** as `powershell -NoProfile -ExecutionPolicy Bypass -File "<skill>\scripts\<group>\<name>.ps1" ...` (groups: `setup`, `data`, `query`, `lib`; docs name scripts by bare name).
   - `analyze.ps1` prints an `ADDON ACTION:` line when the addon is off: do what it says (`setup.ps1 -AddonOnly -NonInteractive` is safe to run, then the user does `/reload`).
   - Data looks off / "is everything set up?" → `scripts\query\status.ps1` (read-only, one `OK`/`ACTION:` line per part).
   - `CATALOG:` is the recipe catalog (built by the scripts themselves, no addon needed). An `ERROR: catalog: ...` line or `OLD:` in it: tell the user that skill-up colours, `-Learn`, WORTH LEARNING and TIP may be stale, and see `docs\dev.md` "Other addons and data sources". A `NOTE: ... newer than the scripts were checked against`: tell the user.

**"plan" / "make my plan" / the Desktop "WoW AH Plan" launcher** = the auction house trade plan: read `docs\trade.md` and follow its plan workflow (`plan.ps1 -Draft`, then `-Steps`) without asking the user anything.

Always:
- The game is newer than your training data: check game facts on the web (see `docs\game.md`), never from memory.
- Never suggest or build memory reading, code injection or any gameplay/AH automation (ban risk). The trade queue is allowed because every AH action needs its own press by the user.
