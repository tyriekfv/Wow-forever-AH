# WoW Forever — the game and how addons work (sub-skill of wow-forever)

Read this for questions about the game itself, or "why can't you connect to the game directly".

## The game

**World of Warcraft: Forever** is Blizzard's official "Classic+" branch of WoW:
- announced at BlizzCon on 2026-09-12 and released on 2026-11-04. It needs a normal WoW subscription or game time;
- set in the first year of the original timeline: Vanilla-style rules, level cap 60, no flying, with new zones, races and systems added;
- uses **rulesets** (PvE, PvP, RP, RP-PvP, Hardcore) instead of classic realms;
- the client is "classic-like" (`## Interface: 16001`), but **the profession window and the auction house are the modern ones** (`C_TradeSkillUI`, `AuctionHouseFrame`, `C_AuctionHouse`);
- `GetRealmName()` returns an **empty string**, so characters are keyed by name only;
- install folder: `...\World of Warcraft\_forever_`. The Battle.net product code is `wowf`.

The game is newer than most training data. **Do not answer game facts from memory.** Check them on the web: Wowhead (`wowhead.com/forever`), warcraft.wiki.gg, Icy Veins (`icy-veins.com/wow-forever`) or CurseForge. Say so when a fact is unverified, because fan sites often contradict each other.

## How addons work (explain this when asked "why can't you connect directly")

- Addon Lua runs in a **sandbox**: no network, no file I/O, no OS calls. This is deliberate, both for security (stopping account theft) and against bots.
- Reading game memory or injecting code counts as cheating, and the anticheat (Warden) bans for it. **Never suggest or build this**, and never build anything that automates gameplay or AH actions (auto-buy, auto-post, scan loops without a click). Buying, posting and cancelling are protected: one hardware event (click / key press) allows one such call, which is how CraftAdvisor's trade queue works (Next = one action).
- The only legitimate channel from the game to Claude is **SavedVariables**, which the game writes to disk on `/reload`, logout or character switch.
- The Battle.net Game Data API serves Forever auctions (public data only: no characters, bags, gold or sales). Account data comes only from CraftAdvisor.
