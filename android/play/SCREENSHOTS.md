# Screenshots and listing graphics — checklist

Capture from the **final release build** on a real device or emulator
at native resolution. No mockups, no iOS screenshots, no fabricated
UI. Use the **seeded demo household** — check every frame for real
amounts, merchant names, member names, emails, and card digits before
uploading. (On iOS the owner chose real-data shots; for Play, demo
data is the default here unless he directs otherwise.)

## Required assets

- [ ] **App icon:** 512 × 512 px, 32-bit PNG (with alpha), ≤ 1 MB.
      Same S logo as iOS; no text badges, no "free"/promo wording.
- [ ] **Feature graphic:** 1024 × 500 px, JPG or 24-bit PNG (no
      alpha). S.T.A.G.E. name/logo on brand blue/white; keep key
      content centred (edges get cropped on some surfaces); no
      screenshots-of-text, no pricing claims.
- [ ] **Phone screenshots:** minimum 2, upload 4–6. PNG/JPG,
      16:9 or 9:16, each side 320–3840 px. Portrait, matching how
      the app is used.
- [ ] **Tablet screenshots (7" and 10"):** required only if the app
      declares tablet support; if it does, capture the same set at
      tablet sizes — do not stretch phone shots. If tablets are not
      supported, confirm the manifest/device targeting says so
      deliberately rather than by accident.
- [ ] **Promo video:** optional — skip for v1 unless the owner asks.

## Shot list (in listing order)

1. **Home** — weekly Spending + Tzedaka cards, amounts visible.
2. **Transactions** — populated list with recognisable demo merchants.
3. **Funds** — Spending / Tzedaka / savings / debt at a glance.
4. **Review** (if in the Android build) — needs-review state.
5. **Add purchase** — the manual-entry sheet, half-filled with demo data.
6. **Settings / household** — members + invite code area, demo names only.

## Quality checks per shot

- [ ] Final build, final branding (S.T.A.G.E.), light/dark mode
      consistent across the set.
- [ ] Status bar clean: no personal notifications, sensible time,
      battery not near-empty; no other app's content visible.
- [ ] No real household data, no email addresses, no invite or
      invitation codes readable in any frame.
- [ ] Text legible at thumbnail size; nothing cut off at the edges.
- [ ] Alt text written for each screenshot in Play Console.
- [ ] Files named and kept with the release records
      (e.g. `play-phone-01-home.png`) so the next release can refresh
      the same set.

## Captured Dec 31, 2026 (emulator, demo data only)
`android/play/assets/`: 01-sign-in.png, 02-tour-home.png,
03-tour-transactions.png, 04-tour-funds.png (1080x2400, seeded demo
walkthrough — no real data), feature-graphic-1024x500.png,
play-icon-512.png. CI: workflow_dispatch android-build.yml
emulator-proof job (debug-only tour_step intent). Recapture from the
final signed build before submission if UI changes.
