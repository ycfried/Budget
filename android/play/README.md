# STAGE — Google Play readiness

Docs only. Nothing here creates a Play account, pays a fee, generates a
signing key, or submits anything. Prepared Dec 31, 2026, to match the
live iOS listing (S.T.A.G.E., Finance, free, invite-only).

## Blockers still owed by the owner

- [ ] Explicit approval to pay the one-time **US$25** Play registration fee.
- [ ] **D-U-N-S number value** for Harbor Wash LLC at sign-up (a D-U-N-S
      exists; the value is deliberately not stored in this repo).
- [ ] Confirmation of which business address/phone may be **published**
      on the Play listing (see warning in `RELEASE_CHECKLIST.md`).
- [ ] Demo-account password and a fresh reviewer invitation code, entered
      **only in Play Console** at submission — never in this repo.

## Files

| File | Use |
|---|---|
| `STORE_LISTING.md` | Paste-ready title, descriptions, category, URLs |
| `DATA_SAFETY.md` | Data Safety form answers + account-deletion requirement |
| `CONTENT_RATING.md` | IARC questionnaire + target-audience answers |
| `REVIEWER_NOTES.md` | App-access declaration + reviewer instructions |
| `RELEASE_CHECKLIST.md` | End-to-end release checklist (org account → rollout) |
| `SIGNING.md` | Upload-key generation and storage instructions |
| `SCREENSHOTS.md` | Icon, feature graphic, screenshot checklist |
| `REPO_PRIVATE_CHECKLIST.md` | Ready-to-flip private-repo checklist + CI cost estimate. **Repo stays public until the Android clone is done.** |

## Standing facts these docs assume — re-verify at submission

- App: **S.T.A.G.E.** — Spend, Track & Give Easily. Free, no ads, no
  in-app purchases, no subscription.
- Invite-only: creating a household needs an owner-issued invitation
  code; joining an existing household is free with the household
  owner's invite code. No payment either way.
- Developer (Play organization): **Harbor Wash LLC**.
- Privacy: https://getstag.us/privacy · Terms: https://getstag.us/terms
  · Support: https://getstag.us/
- Backend: Supabase. Bank connection: Plaid (read-only, optional).
  Gmail transaction alerts: optional, only if the Android build ships
  that feature (see the decision gate in `DATA_SAFETY.md`).
- No analytics, advertising, or crash-reporting SDKs. If any SDK is
  added to the Android build (including push via FCM), redo
  `DATA_SAFETY.md` against the final dependency list before submitting.
