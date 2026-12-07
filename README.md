# Velora

Velora is the international iOS companion app prototype rebuilt from the
Western V2 product direction and the Velora visual reference.

## Project

- Open `Velora.xcodeproj`.
- Use the `Velora` scheme.
- Bundle id: `black.velora.app`.

## Product Direction

Velora is positioned as a mature, Western-facing, high-aesthetic romantic AI
companion app for adults, with curated characters and private character
creation. The development guardrails are documented in
[`docs/product-positioning.md`](docs/product-positioning.md).

The first usable app scope is documented in
[`docs/mvp-scope.md`](docs/mvp-scope.md).

The first curated Discover companion profiles are documented in
[`docs/companion-seed-profiles.md`](docs/companion-seed-profiles.md).

## Notes

The app shell and visible product branding are Velora. The lower-level Swift
packages still keep their original `ChatX*` names for now because they are
reused service modules: networking, storage, audio, IAP, compliance, markdown,
SSE, and character rendering.

The original `ChatX-Global` folder remains a source/reference project. This
folder is the clean Velora working copy.
