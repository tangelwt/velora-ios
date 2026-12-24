# Memory layers

This is the only prefix contract for relationship memory. Chat injection, proactive messages, and the return path all read these prefixes. Do not invent another prefix in a client or in the gateway.

Relationship stage is not stored as a memory. The relationship engine computes it and injects it into the reply rules.

## Scope

Layered extraction and injection apply to the flagship three and the account's deepest companion:

- `vivienne`, `pub-vivienne`
- `sua`, `pub-sua`
- `odette`, `pub-odette`
- `ugc-78501ac1-8827-4525-9f75-54c48fbde564`, `pub-ugc-78501ac1-8827-4525-9f75-54c48fbde564`
- the deepest companion id returned by `GET /v2/return-path`

Other companions keep the previous recent-memory behavior.

## Stored text

The v1 memory `text` field stays a string. The layer is the prefix.

| Layer | Stored form | Meaning |
| --- | --- | --- |
| Fixed fact | unprefixed text, or `[Fact] <text>` | Stable identity: name, birthday, work, family, a stated boundary |
| Preference | `[Preference] <text>` | Likes, address, pace, a correction he already made |
| Shared event, unfinished | `[Shared event] open → <text>` | Where the two of them left off, or what is still unfinished |
| Shared event, finished | `[Shared event] done → <text>` | A completed thing they did together |

`[Fact] ` is required only when the fact text itself starts with `[Fact] `, `[Preference] `, `[Shared event] `, `[Shared signal] `, `[Shared choice] `, or `[Shared date] `.

These story prefixes are reserved for flagship story records. They are not relationship layers, and layered injection skips them:

- `[Shared signal] `
- `[Shared choice] `
- `[Shared date] `

The separator is ` → ` (space, arrow, space). Subject is exactly `open` or `done`.

## Injection quotas

Select by layer. Do not fill an empty layer with recent chat.

- Fixed facts: at most 8. User-edited rows first, then older `created_at` first.
- Preferences: at most 8. User-edited rows first, then newer `updated_at` first.
- Shared events: the unfinished `open` row, plus the newest finished `done` row.
- Relationship stage: injected from the relationship engine, never from this table.

Prompt order is facts, preferences, unfinished event, finished event.

## Extraction

Each extracted item has a layer. A shared scene, promise, or unfinished thread is a shared event. It is not a fixed fact.

If a new item matches an existing row in the same layer, update that row. Do not insert a second copy.

A user-edited row is not overwritten by automatic extraction.

A deleted memory stays deleted. Extraction must not write the same normalized text back. Adding that text again by hand clears the deletion.

Normalization for matching and deletion: trim, lowercase, collapse whitespace, and drop a leading `用户` or `user `.
