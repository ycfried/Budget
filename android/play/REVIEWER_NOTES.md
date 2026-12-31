# Reviewer notes — app access declaration

Play Console → App content → App access. All functionality sits
behind sign-in and the invite-only gate, so declare: **"All or some
functionality is restricted"** and provide the credentials/instructions
below in Play Console only.

⚠️ **Never commit the demo password or a live invitation code to this
repo.** Generate/fill them at submission time, in Play Console only.
The demo household is seeded with sample data and has **no bank
connection** — reviewers must never be pointed at a real household.

## Paste into Play Console (fill placeholders there, not here)

> S.T.A.G.E. is a free, invite-only household budgeting app. Creating
> a household requires an invitation code; joining an existing
> household is free with an invite code from the household owner.
> There are no in-app purchases, subscriptions, or ads.
>
> **Demo account** (already a member of a seeded demo household with
> sample transactions and funds — sign in to see the full app):
> Email: [DEMO EMAIL — fill in Play Console]
> Password: [DEMO PASSWORD — fill in Play Console only]
>
> 1. Sign in with the demo account. Home shows the weekly Spending
>    and Tzedaka (charity) cards.
> 2. Transactions shows the transaction list; tap any row for detail.
> 3. Funds shows Spending, Tzedaka, savings/Extra Spending, and debt.
> 4. Add a purchase manually with the Add button.
>
> **To test household creation:** create a new account, choose
> Create Household, and enter this single-use reviewer invitation
> code: [GENERATE AT SUBMISSION — Play Console only]. Bank connection
> (Plaid, read-only) is optional; the app is fully reviewable without
> connecting a bank, and the demo household already has data.
>
> **To test joining:** on the household screen choose Join a
> Household and enter an invite code from a household owner
> (owners find their code in Settings). Joining is free and needs no
> invitation code.
>
> **Account deletion:** Settings → Profile → Delete Account, confirm
> twice; the app returns to the sign-in screen. Please test deletion
> on a throwaway account you create, not on the demo account.
> Deletion can also be requested on the web at
> https://getstag.us/delete-account
>
> Privacy policy: https://getstag.us/privacy
> Terms: https://getstag.us/terms

## Internal checklist before submitting

- [ ] Demo account signs in on the **release build** and lands in the
      seeded demo household (test it; a broken demo login is the most
      common invite-only rejection).
- [ ] Demo data looks real but contains no real household's amounts,
      merchants, names, or card digits; demo has no Plaid connection.
- [ ] Fresh single-use reviewer invitation code generated; not tied to
      a different email than the reviewer will use (or issued unbound);
      expiry comfortably beyond the review window.
- [ ] Create vs Join are clearly labelled in the build (Invitation
      Code from STAGE vs Invite Code from Household Owner) — the
      confusion found on iOS Dec 30, 2026 must not recur on Android.
- [ ] Delete Account works from Profile **and** for a no-household
      account; web deletion page is live (see `DATA_SAFETY.md`).
- [ ] If review reports the code used/expired/invalid, issue a fresh
      one immediately via the Play Console reply — do not argue.
