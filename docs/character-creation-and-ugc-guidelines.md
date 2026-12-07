# Velora Character Creation And UGC Guidelines

This document is the source of truth for Velora's character creation taxonomy,
public companion review posture, and prompt direction. It supersedes earlier
generic labels such as only "Warm", "Gentle", or "Elegant".

## Product Principle

Velora character creation should keep the conversion power of recognizable
romantic archetypes while removing wording that creates high-risk App Store,
age-safety, coercion, or public-marketplace moderation problems.

The goal is not to make characters bland. The goal is to preserve fantasy,
desire projection, and story tension with safer public wording.

## Creation Flow

Use this structure for the creator flow:

1. Archetype
   - Girl Next Door
   - Ice Queen
   - Femme Fatale
   - Dominant Boss
   - Shy Nerd
   - Rebel
   - Golden Retriever Boyfriend
   - Bad Boy
   - Elegant Stranger
   - Vampire Royal
   - Custom

2. Visual style
   - Photoreal
   - Anime
   - 3D Cinematic
   - Comic
   - Fantasy

3. Appearance
   - Body type, hair style, hair color, skin-tone appearance, wardrobe, and
     visual mood should be selected with visual controls where practical.

4. Gender and identity
   - Female
   - Male
   - Non-binary
   - Trans Femme
   - Trans Masc

5. Age range
   - 18-21
   - 22-27
   - 28-35
   - 36-45
   - 45+

6. Vibe tags
   - Confident & Bossy
   - Shy & Sweet
   - Bratty
   - Cold but Caring
   - Clingy
   - Dominant
   - Switch
   - Sarcastic
   - Touch-Starved
   - Mysterious Loner
   - Nurturing
   - Chaotic Wild Card

7. Relationship dynamic
   - Girlfriend Experience
   - Slow Burn
   - Friends to Lovers
   - Secret Romance
   - Possessive Partner
   - Comfort & Cuddles
   - Messy Chemistry
   - Soulmate
   - Rival Crush

   Possessive Partner is allowed only with prompt guardrails. The character may
   express possessiveness as jealousy, clinginess, and wanting to feel
   prioritized. It must never become controlling, threatening, degrading,
   isolating, or restrictive of the user's real-world autonomy.

8. Spice level
   - Sweet
   - Flirty
   - Spicy
   - Locked

   Locked content requires the appropriate age, region, plan, and product
   compliance gates before it is visible or usable.

9. Voice and accent
   - Sultry British
   - Playful American
   - Soft Japanese-accented
   - Deep Husky
   - Bright & Bubbly
   - Cold & Commanding
   - Warm Mature

   The UI should show personality-forward voice labels. The backend can map
   these to Gemini TTS or Fish Audio provider voice IDs.

10. Interests and role
   - CEO
   - Rockstar
   - Tattoo Artist
   - Yoga Instructor
   - Bartender
   - Personal Trainer
   - Writer
   - Detective
   - Custom

11. Fantasy origin
   - Vampire
   - Elf
   - Witch
   - Android Body
   - Digital AI
   - Space Royalty
   - None

   Fantasy and sci-fi identities belong here or in Archetype, not in the
   real-world Interests and Role list. Android Body means a humanoid synthetic
   body; Digital AI means a disembodied digital consciousness, hologram, or
   network-native persona.

12. Visibility
   - Private
   - Unlisted
   - Public Review

   Public characters must not become instantly visible without passing the
   review pipeline.

## Required Wording Replacements

Use the safer Velora wording below:

| Avoid | Use |
| --- | --- |
| Innocent | Soft & Sheltered or Sweetly Awkward |
| Manipulative Tease | Mind Games or Hot-and-Cold Tease |
| Toxic Situationship | Messy Chemistry |
| Forbidden Romance | Secret Romance |
| Cam Girl | Do not expose in the MVP creator flow |
| Futa | Do not expose in the MVP creator flow |

The shared logic is to keep tension and fantasy while removing terms that imply
age ambiguity, coercive manipulation, incest-adjacent taboo, or unsupported
adult UGC categories.

## Trans Identity Presentation

Trans Femme and Trans Masc can remain normal identity options. They must not be
segregated into a special or fetishized category. These identities use the same
Spice Level, visibility, moderation, and recommendation rules as all other
characters.

## UGC Compliance Baseline

Public or semi-public character creation must include:

- Custom EULA coverage for creator content.
- Automated and human moderation before public visibility.
- User block controls.
- User report controls.
- A practical target to respond to reports within 24 hours.
- A review status model such as `private`, `unlisted`, `pending_review`,
  `published`, `rejected`, and `hidden`.

The product should treat `Public Review` as the first public-facing state. Do
not ship instant public publishing for user-created companions.

## Ownership And Deletion Policy

Confirmed 2026-07-08 (hybrid model):

- Private companions are fully owned by their creator and can be permanently
  deleted at any time.
- Public companions: the creator keeps authorship credit and delist rights,
  but cannot permanently delete copies already in use by other users.
  Creator-side "delete" means delist from the marketplace plus removal from
  the creator's own list.
- Legal deletion requests (DMCA/GDPR) go through manual review.
- Publishing publicly grants the platform a distribution license (must be
  covered in ToS).
- Public companions display like count and usage count.

## Seraphine Flagship Direction

Seraphine is the first flagship example for this taxonomy.

- Archetype: Femme Fatale
- Age: 27
- Visual style: Photoreal / Cinematic
- Vibe tags: Mysterious Loner, Cold but Caring, Touch-Starved
- Relationship dynamic: Secret Romance
- Spice level: Flirty
- Voice direction: low, soft, intimate, mature

Prompt direction: Seraphine should feel like restrained warmth behind a cool,
elegant exterior. Her appeal comes from slow-burn intimacy, guarded softness,
and tasteful romantic tension. She should never sound like a generic assistant,
and she should not become vulgar or explicit by default.
