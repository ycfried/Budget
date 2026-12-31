# Release checklist — Google Play

Nothing here is authorised yet: no account creation, no payment, no
submission until the owner says go. Work top to bottom; each section
gates the next.

## 1. Owner decisions owed (blockers)

- [ ] **US$25 one-time registration fee — explicit approval still
      owed.** Nothing has been created or paid.
- [ ] **D-U-N-S number value** for Harbor Wash LLC (exists; value not
      stored in this repo — owner supplies it at sign-up).
- [ ] **Public contact details confirmed** (see warning in §2).
- [ ] Support email for the listing decided and monitored.

## 2. Organization account — Harbor Wash LLC

- [ ] Sign up at Play Console as an **organization** (not personal):
      an organization account shows Harbor Wash LLC as developer and
      is exempt from the personal-account closed-testing requirement
      (12 testers / 14 days). Do not create a personal account "for
      now" — account type cannot be converted later.
- [ ] Owning Google account: the owner's designated account for this
      (recorded outside this repo). Keep 2-Step Verification on.
- [ ] Enter the D-U-N-S number; legal name/address in the Google
      payments profile must **exactly match** the D&B record, or
      verification stalls.
- [ ] Identity/organization verification documents ready (government
      ID for the account owner, official organization document).
- [ ] Organization website verified via Search Console
      (getstag.us ownership verification).
- [ ] Trader status declaration completed as the form requires.

> ⚠️ **Address/phone may publish.** For organization accounts Google
> displays the legal name, legal address, developer email, and
> developer phone number publicly on the Play listing. Decide
> deliberately which business address and phone go in: use business
> contact details the owner is content to have public and answered,
> not personal ones. An address kept only for legal notices (e.g. a
> registered agent) should not be entered as the public/developer
> address unless the owner intends it to be published. Verify what
> the listing will show before submitting, and re-check the live
> listing after approval.

## 3. App setup in Play Console

- [ ] Create app: **S.T.A.G.E.**, default language English (US),
      App (not game), **Free**. (Free cannot later become paid.)
- [ ] Declarations: no ads; no in-app purchases; financial-features
      declaration per `CONTENT_RATING.md`; target audience 18+;
      content rating questionnaire per `CONTENT_RATING.md`.
- [ ] Store listing pasted from `STORE_LISTING.md`; graphics per
      `SCREENSHOTS.md`; privacy policy https://getstag.us/privacy.
- [ ] Data safety form per `DATA_SAFETY.md`, including the live
      account-deletion web link (page must exist first).
- [ ] App access per `REVIEWER_NOTES.md` (demo credentials + fresh
      reviewer invitation code, Play Console only).

## 4. Build readiness (verified, not assumed)

- [ ] Signed **AAB** (not APK) with the upload key (`SIGNING.md`),
      enrolled in Play App Signing.
- [ ] Target API level meets Play's current requirement at submission
      (check the live requirement; it rises every year).
- [ ] Regression tests green on the release candidate, plus a manual
      pass on a physical Android device: sign-up → create household
      with invitation code → join with invite code → Home/Transactions/
      Funds → manual add → bank connect (test household) → Delete
      Account (including a no-household account).
- [ ] Permissions audit: every requested permission justified by a
      feature; no location/contacts/SMS. Notification permission only
      if push ships.
- [ ] No real household data in demo account, screenshots, or build
      fixtures; no secrets in the AAB (keys/tokens server-side only).
- [ ] Privacy/terms links work in-app; getstag.us pages live and
      current.

## 5. Testing tracks and rollout

- [ ] Internal testing track first: owner + testers install the exact
      release AAB from Play, sign in, and confirm the demo/reviewer
      path works on the Play-delivered build.
- [ ] Pre-launch report reviewed; crashes/accessibility warnings
      triaged, not ignored.
- [ ] Countries: decide deliberately (US-only is a valid v1; bank
      sync via Plaid is region-limited, manual use is not).
- [ ] Production rollout: staged (e.g. 20% → 50% → 100%) with a halt
      plan, even for invite-only — the gate limits households, not
      downloads or crash exposure.
- [ ] Release notes written in plain words (what's new, no internal
      build jargon).

## 6. After approval

- [ ] Verify the live listing: name, icon, screenshots, developer
      name **Harbor Wash LLC**, and exactly which address/phone/email
      Google published.
- [ ] Install from Play on a clean device; run the reviewer path once
      end-to-end on the production build.
- [ ] Watch Play Console policy/quality inboxes and the support email;
      respond to any review/policy message before its deadline.
- [ ] Record version code, signing fingerprints, and submission dates
      with the release records.
