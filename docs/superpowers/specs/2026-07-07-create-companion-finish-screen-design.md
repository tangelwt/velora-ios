# Create Companion — Finish Screen Redesign

Status: Approved (validated via interactive browser mockups on 2026-07-07). No git repo
exists in this project, so this spec is not committed — kept as a plain file for reference.

## Problem

The last step of the character-creation flow (`CreateCompanionScreen`, `.profile` step in
`GlobalCompanionPrototypeView.swift`) showed fake gradient-placeholder avatars in a 2x2 grid,
a large "Finish" H1 title, a full name-suggestion block, an untouched Advanced accordion, five
redundant summary rows (Archetype/Visual/Dynamic/Vibe/Visibility — already chosen in earlier
steps), and a full-width bottom "Create Companion" button. Now that avatar/name generation
calls the real Gateway API, the fake-placeholder look and the busy layout no longer fit the
"calm, intimate, cinematic" product direction (`docs/product-positioning.md`).

## Agreed Design

**Top bar** (`topControls`): unchanged back (‹) and close (✕) circular buttons, but the
`.profile` step gets a third element centered between them — a pink pill "Finish" button
(same enabling rule as today's bottom CTA: disabled while `name` is blank). This replaces the
full-width bottom "Create Companion" button and the big H1 "Finish" title for this step only;
other steps keep their existing title + bottom "Next" flow unchanged.

**Avatar area**: reduce candidates from 4 to 2. Display as a tilted, overlapping two-card
stack (back card rotated ~-9°, offset up-left; front card rotated ~+5°, offset down-right),
taking up the majority of the screen's vertical space. Tapping the back card animates a swap
(spring transition) bringing it to front — the front card is the selected avatar. A small
circular regenerate (↻) button sits near the stack; tapping it re-runs generation for both
cards and plays a reveal transition (blur+dim → sharp+full opacity cross-fade, ~850ms) instead
of today's gray boxes with spinners.

**Name area**: keep the same generation/refresh behavior, but compress to roughly half the
current vertical footprint — a single row: "Name" label, the suggestion chips, and a small
refresh icon, no separate header/subtitle line.

**Advanced**: unchanged, stays a collapsed accordion by default.

**Removed**: the five `CreationSummaryRow` rows (Archetype/Visual/Dynamic/Vibe/Visibility).

## Out of scope / follow-ups

- Reducing avatar candidates 4→2 also lowers real per-regenerate BFL cost and monthly-image
  quota consumption (flagged earlier: avatar generation currently defaults to the same
  `standard_image_monthly` cost bucket as the Draw feature — no separate "free during
  creation" policy exists yet). Not changing that policy here.
- No other steps' layout changes.
