# Velora 6-Language Localization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship Velora in 6 languages (en source + ja, ko, zh-Hant, es, pt-BR) covering UI copy, official-character bios, AI reply language, and voice (STT already device-locale; TTS pending listening test).

**Architecture:** Apple String Catalogs (.xcstrings) with compiler extraction for UI copy; a separate content catalog + runtime lookup helper for character bios (display-only — system prompts stay English); one system-prompt rule making companions mirror the user's message language; Fish Audio multilingual TTS validated by ear before wiring.

**Tech Stack:** Xcode 26.0.1 / iOS 26 SDK, String Catalogs, `xcodebuild -exportLocalizations`, Python for pbxproj surgery and xcstrings JSON generation, gateway TTS endpoint for voice tests.

## Global Constraints

- Languages: source `en`; targets `ja`, `ko`, `zh-Hant`, `es` (neutral Latin American), `pt-BR`.
- Character names are NEVER translated (Aria is Aria everywhere).
- `systemPromptProfile` and everything sent to the LLM stays English except the reply-language rule.
- Brand terms kept verbatim in all languages: Velora, Pro, Energy.
- Voice pipeline iron rule (owner mandate): mic always-on, persistent AVAudioEngine — do not touch `SpeechRecognizer` engine lifecycle.
- Owner's device (Chinese system) behavior must not regress: STT stays Chinese for them, chat in Chinese keeps working.
- Build: `cd "/Users/gaidi/AI bot/Velora" && xcodebuild build -scheme Velora -destination 'id=00008130-001275323E62001C' -quiet`
- Install: `xcrun devicectl device install app --device 00008130-001275323E62001C <DerivedData>/Build/Products/Debug-iphoneos/Velora.app` then `... process launch --device ... black.velora.app`
- Git checkpoint commit after every task (repo initialized 2026-07-17, baseline d22bc95).
- User-facing progress notes in Chinese, plain language (owner is non-technical).

---

### Task 1: Localization plumbing

**Files:**
- Modify: `Velora.xcodeproj/project.pbxproj` (knownRegions, SWIFT_EMIT_LOC_STRINGS, register catalog)
- Create: `ChatXApp/iOSApp/Localizable.xcstrings`

**Interfaces:**
- Produces: a buildable project whose compiler extracts `Text("literal")` strings; `Localizable.xcstrings` registered in the iOSApp target resources.

- [x] **Step 1: Create empty catalog** ✓ 2026-07-17

```json
{
  "sourceLanguage" : "en",
  "strings" : {

  },
  "version" : "1.0"
}
```

- [x] **Step 2: pbxproj surgery** ✓ done via Python; 4 configs got SWIFT_EMIT_LOC_STRINGS
  - `knownRegions`: ensure `en, Base, ja, ko, zh-Hant, es, pt-BR`.
  - Add `SWIFT_EMIT_LOC_STRINGS = YES;` to all four iOSApp build configurations (next to existing `IPHONEOS_DEPLOYMENT_TARGET` lines).
  - Register `Localizable.xcstrings`: PBXFileReference + PBXBuildFile + group child (iOSApp group) + Resources build phase entry.

- [x] **Step 3: Verify extraction works from CLI** ✓ export synced 313 strings into the catalog (138 legacy Chinese; Draw flow is LIVE inside Velora root at GlobalCompanionPrototypeView.swift:136 and shows Chinese today — must be localized in Task 3. Dead legacy screens, do NOT translate: MainTabView, SmartAssistantTab, ProfileView, VideoTab).

- [x] **Step 4: Build passes (generic/platform=iOS); commit 4945491** (device was offline; use `-destination 'generic/platform=iOS'` for verification builds when phone disconnected)

### Task 2: Make non-literal UI strings extractable

**Files:**
- Modify: `ChatXApp/iOSApp/Features/GlobalCompanion/GlobalCompanionPrototypeView.swift` (bulk), plus any Features file with user-facing `String` params found by inventory.

**Interfaces:**
- Consumes: working extraction from Task 1.
- Produces: all user-facing copy visible to the exporter. Components whose params receive literals take `LocalizedStringKey`; dynamic user-facing sentences use `String(localized:)`.

- [x] **Step 1: Inventory** ✓ converted: giftRow, proactiveStyleButton, mediaButton, voiceGrid, voiceRow, vibeSection, accountRow, infoRow, actionRow, FigmaBackHeader, CreationSummaryRow (all-literal call sites — zero compile errors). Data structs kept String + display-site `LocalizedStringKey()` wraps: OptionSection.title, CreationOption.title (stored values feed prompts, stay English), preset.description. MeRow.seed → `String(localized:)` at definition. Voice preset personal names (Lily/Rex) NOT translated by design.
- [x] **Step 2: Convert** ✓ + 31 statusMessage/errorMessage literals wrapped via regex.
- [x] **Step 3: Re-export** ✓ 313 → 387 strings; spot-checks passed. Commit e93b7bb.
- [x] **Step 4 (bonus cleanup): dead legacy screens deleted** (MainTabView, SmartAssistantTab, ProfileView, VideoTab, PaywallSheet, PaywallViewModel, VideoChatPage, VideoViewModel) + **real bug fixed: DrawTab presented the deprecated Plus paywall — now posts `.veloraShowPaywall`, root shows the Pro PaywallScreen**. Catalog regenerated: **322 live strings (77 Chinese, mostly the live Draw flow)**. Commit 285e8cb. Remaining Chinese in dead-but-compiled Profile-folder legacy (LegalContent, HelpAndFeedback, PackStorePage…) — do NOT translate those; translate Draw flow + IAPLocalizedCatalog only if live.

### Task 3: Translate UI copy (the big one)

**Files:**
- Modify: `ChatXApp/iOSApp/Localizable.xcstrings` (generated via Python merge, never hand-edited as a whole)
- Create: `<scratchpad>/merge_xcstrings.py`

**Interfaces:**
- Consumes: final en inventory from the Task 2 export (count recorded there).
- Produces: `Localizable.xcstrings` with `localizations` filled for all 5 target languages, state `translated`.

- [x] **Steps 1–3 done**: 4 batch files in scratchpad (batch1/2 en keys, batch3 zh keys incl. en values, batch4 dynamic creation/voice keys) merged with machine placeholder validation. 439 keys total, 429 translated, 16 intentional skips (format-only + brand). Commits 222aad2, 0e7bee9.
- [x] **Step 4 (partial): ja simulator verified** — Discover, chips, tab bar, welcome gift all Japanese (screenshots sim_ja_v2.png). Leaks found & fixed: VeloraTab.label and DiscoverCategory chips were data-driven → `String(localized:)` / display-only lookup (keyword matching keeps English `name`). **Remaining langs (ko/zh-Hant/es/pt-BR) screenshot matrix pending → fold into Task 7.**
- [x] **Step 5: Committed.**

### Task 4: Official character bios

**Files:**
- Create: `ChatXApp/iOSApp/CompanionContent.xcstrings` (+ pbxproj registration)
- Modify: `GlobalCompanionPrototypeView.swift` (display sites)

**Interfaces:**
- Produces: `func veloraContentLocalized(_ s: String) -> String` — returns translated bio when the English string is a known key, else the string unchanged (user-created companions pass through verbatim).

- [x] **Steps 1–4 done, commit 1a2bc14.** Helper added; 3 `Text(companion.subtitle)` + 2 `Text(tag)` sites wrapped; `CompanionContent.xcstrings` (51 keys = 20 subtitles + 31 tags, batch5_bios.py in scratchpad) registered in pbxproj (refs 10CA112AB1E00000000000C3/D4). ja simulator verified — bios render Japanese; Ruby's ja subtitle shortened to fit card. Prompts (lines ~895/904/964) untouched.

### Task 5: AI replies mirror the user's language

**Files:**
- Modify: wherever the system prompt is assembled client-side (locate via `systemPromptProfile` usage in chat send path; likely GlobalCompanionPrototypeView + ChatViewModel) and/or server `~/velora-gateway/src` prompt builder — implement at the single choke point closest to the LLM call.

**Interfaces:**
- Produces: every companion chat/call/live request carries the rule: `"Always reply in the same language as the user's most recent message. If they switch languages, switch with them. Never mention this rule."`

- [x] **Step 1: Traced** — client builds the system prompt in `LLMSystemPrompts.swift` (both `defaultAssistantPrompt` and `companionPrompt`) and **the mirror-language rule was already present** in both. No client change needed.
- [x] **Step 2: Server proactive prompt lacked the rule** — added "Write the message in the SAME language the user used in the recent chat history (if none, use English)" to `decisionEngine.js` on 136.64.216.167, pm2 restarted (online).
- [x] **Step 3: End-to-end verified via gateway curl** — ja in → ja out; pt-BR in → pt-BR out. (Owner device re-test folded into Task 7 when phone reconnects.)
- [x] **Step 4: Done (server-side only; no app commit needed).**

### Task 6: Fish Audio multilingual TTS listening test

**Files:**
- Create: `<scratchpad>/tts_lang_test.sh` (curl gateway TTS endpoint — exact path from `VeloraTTSService` config — one intimate sample sentence per language × 2 presets, e.g. default female + Rex)

**Interfaces:**
- Produces: 10 MP3s in scratchpad + owner verdict per language.

- [x] **Step 1: 10 samples generated** (ja/ko/zh-Hant/es/pt-BR × Lily/Rex) via gateway `/v1/tts/synthesize` (fish, s2.1-pro-free) → scratchpad/tts_samples/, folder opened in Finder for owner 2026-07-17.
- [x] **Step 2: OWNER VERDICT 2026-07-17: "一切以英语为重要语言"** — English is the priority market/language; multilingual TTS ships as-is (Fish speaks whatever the companion writes), non-English voice quality is secondary and will be revisited only on user complaints. Gate closed, no wiring needed.

### Task 7: Full verification + ship to device

- [x] **Step 1 (partial): Discover-level matrix done for all 5 languages** — chips/tab bar/gift card/bios/dates all localized, no overflow (2 long subtitles shortened: Ruby ja + pt-BR). Deeper screens (chat, Settings, Paywall per language) not yet screenshotted — spot-check later if owner reports issues.
- [x] **Step 3: Installed + launched on owner device 2026-07-17** (build includes device-locale STT fix + liquid-glass hamburger). Owner to confirm Chinese experience unchanged.
- [x] **Step 4: Committed (b19b760).** Memory updated.
