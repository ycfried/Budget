# Repo-private checklist — ready to flip, not flipped

**The repo stays public until the Android clone is done.** This file
is the ready-to-flip checklist for when the owner gives the go; it
authorises nothing by itself. Prepared Dec 31, 2026.

Context already established: getstag.us no longer depends on GitHub
Pages (migrated to a Cloudflare Worker and verified live; repo files
Pages used to serve now 404), so flipping private does not take the
site down — but re-verify that at flip time, do not trust this note.
A secrets audit was clean at last check; re-run it before flipping.

## Low-usage CI cost estimate (private repo)

Public repos get standard GitHub-hosted runners free; private repos
are metered. Rates used below (verify against GitHub's current
pricing page at flip time — they change): standard Linux
**$0.006/min**, standard macOS **$0.062/min**, with included monthly
compute of **$12 on GitHub Free** / $18 on Pro (confirm the account's
actual plan). Android builds run on Linux and are cheap; iOS macOS
minutes dominate any bill.

| Scenario (per month) | Linux min | macOS min | Gross | After $12 included |
|---|---:|---:|---:|---:|
| Android only, light (20 builds × 15 min) | 300 | 0 | $1.80 | **$0** |
| Mixed, low (Android as above + 4 iOS builds × 30 min) | 300 | 120 | $9.24 | **$0** |
| Mixed, moderate (heavy Android + weekly iOS) | 1,000 | 300 | $24.60 | **~$12.60** |
| December 2026 volume (anchor, ~3,944 macOS min) | — | 3,944 | $244.53 | **~$233** |

Read: at low usage the private repo costs **$0/month in CI overage**;
the ~$233/month figure only appears at December's burst volume of
macOS builds. The alternative already priced is Xcode Cloud via the
Apple account at $49.99/month — only worth it if macOS volume stays
high. Owner's CI-route choice is still owed before flipping.

Cost controls to set **before** flipping (so a burst cannot surprise):

- [ ] GitHub billing spending limit / budget alert set to an amount
      the owner approves (a $0 limit stops jobs when included compute
      runs out instead of billing).
- [ ] Workflows: path filters so docs-only pushes don't build;
      concurrency groups cancel superseded runs; job timeouts set.
- [ ] Expensive macOS workflows (simulator, video) manual-trigger or
      label-trigger only, not on every push.
- [ ] Artifact retention short (days, not the 90-day default) to stay
      inside included storage.

## Pre-flip checks

- [ ] Android clone done and owner has said flip (the gate above).
- [ ] CI route chosen (GitHub pay-as-you-go with limit, or Xcode
      Cloud) and spending limit set.
- [ ] Secrets audit re-run over full history; anything ever committed
      is rotated, not just deleted — private does not un-publish
      clones, forks, or caches made while public.
- [ ] Inventory what public visibility currently feeds: forks/stars/
      watchers (lost on flip), public raw-file URLs, badges, any
      external service fetching from the repo (deploy hooks, Plaid/
      Supabase redirect URLs are unaffected, but verify), GitHub
      Pages confirmed off/unused, release assets anyone links to.
- [ ] Collaborators/access list reviewed; branch protection and
      required checks still available on the account's plan for a
      private repo (some features are plan-gated when private).
- [ ] Actions secrets/variables inventoried; workflows that assumed
      public-repo free minutes re-checked against the estimate above.
- [ ] getstag.us independence re-verified live (home, /privacy,
      /terms, /reset, demo, recordings) immediately before flipping.

## Flip

- [ ] Repo Settings → Danger Zone → Change visibility → Private;
      confirm the warnings (stars/watchers removed, forks detached).
- [ ] Immediately after: getstag.us still live; one Android CI run
      and one iOS compile run succeed as private; a fresh clone with
      owner credentials works; anonymous access is refused.
- [ ] TestFlight/upload path still works end-to-end on the next build
      (do not discover a broken upload path during a fix burst).
- [ ] Billing page checked after the first week private: actual
      minutes vs the estimate above; adjust triggers/limit if needed.

## Rollback

- Visibility can be flipped back to public in the same settings page,
  but stars/watchers/fork links lost in the first flip do not come
  back. Treat the flip as one-way for those, reversible for access.
