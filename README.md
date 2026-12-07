# DifficultBulletinBoard (DBB2)

A World of Warcraft 1.12 / Turtle WoW addon that scans world chat and organizes LFG, profession, and hardcore messages into a filterable bulletin board UI.

## Client Mods & Optional Addons Used

| Mod / Addon | Purpose in this addon | Required? |
|---|---|---|
| **[ClassicAPI](https://github.com/brues-code/ClassicAPI)** | Calls `GetCurrentChatGUID`, `GetPlayerInfoByGUID`, and `C_PlayerCache.GetPlayerInfoByName` for cross-faction class colors (`RAID_CLASS_COLORS`); `FlashClientIcon` to flash the taskbar on watched-category alerts while alt-tabbed; and `C_StringUtil.StripHyperlinks` for fast C++ hyperlink stripping. Falls back cleanly when absent. | Optional |
| **[UnitXP SP3](https://codeberg.org/konaka/UnitXP_SP3)** | Calls `UnitXP("notify", "taskbarIcon")` (5s cooldown) when a watched-category notification fires while alt-tabbed. | Optional |
| **[WoWTranslate](https://github.com/mycoursehqazsedc00-boop/WoWTranslate)** (Hub v3 fork) | Delegates CJK translation directly to Hub v3 (`WoWTranslate_LookupSync`, `WoWTranslate_ResolveOrQueue`, `WoWTranslate_ReconstructMessage`, and `ON_TRANSLATED` push updates) so DBB2 reuses WoWTranslate's `O(textLen)` Prefix Bucket glossary (`1,894` terms) + `5,834`-item index with zero duplicate DLL calls. Falls back to DBB2's built-in CN dictionaries when absent. | Optional |
| **[Meeting](https://github.com/mycoursehqazsedc00-boop/Meeting)** | Shared Blacklist / Block Words synergy (`Meeting.CheckBlockWords`) and `Alt+Click` Quick-Apply bridge (`Meeting.QuickApply`) with hover tooltip when a sender has an active Meeting room. | Optional |

No other client DLL mods (SuperWoW, Nampower, VanillaHelpers, WeirdUtils) are called by this addon. Runs on strict Vanilla **Lua 5.0** (`## Interface: 11200`).

---

## Features

- **Group Logs** — tracks and filters all group-related messages in one consolidated view
- **Group Finder** — locate groups for specific dungeons and raids with recommended level ranges and lockout indicators
- **Profession Search** — quickly find players offering or seeking crafting services
- **Hardcore Messages** — stay updated on hardcore deaths and level-ups
- **Blacklist & Wildcard Filtering** — hide spam matching user-defined plain or wildcard patterns
- **Expiration & Deduplication** — auto-expire old messages and replace stale entries from the same sender
- **Notifications** — chat and raid-warning alerts with sound and optional taskbar flash for watched categories
- **CJK Translation & Font Support** — translates Chinese LFG messages into English (or active WoWTranslate target language) with bundled CJK font support (`WarSansTT-Bliz-500.ttf`)
- **Minimap Button & Slash Commands** — `/dbb`

---

## What Was Added / Improved

### Searching, Matching & Lua 5.0 Performance Overhaul
- **`O(textLen)` Tag Prefix Bucket Prefilter (`api/categories.lua`):** Replaced linear scanning across all 56 categories (~208 tags) per message with a first-byte prefix bucket index (`BuildTagBucketIndex` + `FindCandidateCategories` with `nextByte`/`lastByte`/`minLen` prefiltering and word-start skip). Only candidate categories whose plain tag actually appears in the message (plus any wildcard categories) run full boundary and exclusion checks.
- **Eliminated double categorization (`api/messages.lua`):** When optional Filter Tags are disabled (default), `AddMessage` reuses `fullCategories` as `baseCategories` instead of categorizing every incoming message twice (`-50%` categorization work).
- **Precomputed tag metadata & byte-level boundaries:** `EnsureTagsPrecomputed` and `UpdateCategoryTags` precompute `_tagsLower`, `_tagsLen`, `_tagsIsWildcard`, and `_tagsCount` once (replacing repeated `ipairs` length loops and per-tag regex checks). `MatchMessageToCategory` uses integer `string.byte` ASCII boundary checks instead of allocating 1-char substrings.
- **Fast-path exclusions, blacklists, wildcards & chat filter:**
  - `env/tag_exclusions.lua`: Short-circuits backwards `|h[...]|h` hyperlink scanning when a message contains no `|h`.
  - `api/blacklist.lua` & `api/wildcards.lua`: Early-returns on the first matching blacklist keyword, avoids allocating empty result tables, validates wildcard Lua patterns once at compile time (zero hot-path `pcall`), and avoids redundant `string.lower` calls.
  - `api/chat_filter.lua`: Skips `ChatFrame2` (Combat Log) completely, preserves the 6th `holdTime` argument in `AddMessage` hooks, and skips `|c`/`|H` `gsub` stripping when no `|` is present.
  - `api/utils.lua`: Localized `string.len`/`string.byte` inside `ContainsCJK`.
- **Coalesced `0.15s` GUI refresh & `5s` expiry throttle:** Added `DBB2.api.ScheduleGUIRefresh()` on a single reusable hidden frame so World chat bursts and `ON_TRANSLATED` waves coalesce cleanly instead of rebuilding the UI 10–30 times/sec; throttled `RemoveExpiredMessages()` to once every 5 seconds.

### WoWTranslate Hub v3 & Meeting Synergy
- **Single-pass Hub v3 delegation (`api/translate_cn.lua`):** When `WoWTranslate` is installed, `TranslateCN` and `RequestAsyncTranslation` delegate directly to `WoWTranslate_LookupSync` and `WoWTranslate_ResolveOrQueue` — skipping DBB2's redundant 245-`gsub` `apply_phrases` and 1,127-entry `apply_misc` passes (kept as offline fallback when WoWTranslate is not installed).
- **Multi-language target safety:** `TranslateCN` always resolves English for DBB2's English category tags even when `WoWTranslateDB.incomingToLang` is `"ko"` or `"es"` (preventing dropped messages), while `_translateMemo` automatically resets when `incomingToLang` changes and respects `TRANSLATE_MEMO_MAX`.
- **Bucketed `O(1)` `ON_TRANSLATED` push updates:** `DBB2._messagesByRaw[rawText]` stores a bucket of matching message objects so duplicate World spam from multiple senders all upgrade cleanly in `O(1)`, skipping unrelated chat before running `WoWTranslate_ReconstructMessage`. Removed redundant per-row `UpgradeMessageTranslation` loops from `modules/gui.lua`.
- **Zero wasted queue rejections:** Removed the pre-call `GetPendingCount() >= 3` gate so `WoWTranslate_ResolveOrQueue` can attach via `dedup_attached` (0 DLL slots), and only marks `_wtRequested = true` once actually queued or attached.
- **Shared Blacklist & `Alt+Click` Quick-Apply Bridge:** Shared block-word filtering with `Meeting` and direct `Alt+Click` application to active `Meeting` groups.

### Earlier Stability & UI Fixes (Retained)
- Fixed the ~5s open/refresh freeze via coalesced `OnShow`/`SwitchTab` updates and cached `TruncateMessage` font layout, pooled channel checkboxes (no Frame leaks), cross-faction ClassicAPI class colors, UnitXP SP3 taskbar alerts, and `/dbb trace` / `/dbb perf` / `/dbb log` diagnostics.

---

## Usage

- `/dbb` — Toggle the bulletin board window
- `/dbb trace` — Toggle live debug tracing in chat
- `/dbb perf` — Print GUI rebuild, categorization cache, truncation cache, and WoWTranslate hit counters
- `/dbb log` — Print the last 20 trace log entries
- `/dbb help` — List available commands

## Credits & License

- Original addon: `akzkak`, `DeterminedPanda`, `Zae` (Capyed)
- Chinese dictionary rules ported from `TranslateCN` by `Gangasrotogati`
- License: Same as original addon.
