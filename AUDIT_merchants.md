# Audit — Merchants + Merchant Editor + Rules + Scoping + Icons

- **Branch:** `audit/merchants` (worktree `~/workspace/ios-clone-b41-audit-merchants`), base `582b601` (live TestFlight build 136)
- **Auditor area files:** `ios-clone/OnBudget/Settings/MerchantEditorView.swift`, `MerchantListView.swift`, `MerchantEntries.swift`, `ios-clone/OnBudget/Transactions/TransactionIconView.swift`, `TransactionIconLookup.swift`
- **Server side (READ-ONLY audit — nothing applied live):** `merchant_rules` + `scope_suffixes`, rule-matching functions, `curated_merchant_domains` + `merchant_domain_lookups`, `resolve-merchant-domain` edge function, icon precedence.
- **Test household:** Proof Household 2, `3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55`. All test rows/rules created there were deleted afterwards (verified: 0 leftover `AUDIT%` rows/rules). Live household `647d1f23-…` was **read-only**; nothing was written there.
- **Date:** Dec 1–2, 2026.

## Method

Read all five app files plus the client mirror (`MerchantDisplayName.swift`, `MerchantRule` model, `RPCs.swift` merchant section, `PostgrestClient.swift` merchant reads, `P2PMethodChoice.swift`), the live function definitions (`pg_get_functiondef`), the live table/constraints, the four byte-identical `canonical.ts` copies, the server branches for the scope PR and PR #126 (curated icons — **not** ancestors of this branch; see F-16), and the `resolve-merchant-domain` source. Verified server behavior empirically in Proof Household 2 with inserted test rows/rules + direct `apply_merchant_rule_to_rows` / `merchant_rule_match` calls, then cleaned up.

## Severity key

- **HIGH** — data wrong, a save silently loses what the owner taught, or a live save path throws.
- **MEDIUM** — wrong icon / wrong scope shown, or a save refused in a case the owner would hit.
- **LOW** — polish, edge case, or code hygiene.

---

## Findings

### F-1 (HIGH, server — proposed SQL only, NOT applied): `apply_merchant_rule_to_rows` no longer matches `includes` rules — backwards-apply is broken for every Includes rule

**Where:** live `public.apply_merchant_rule_to_rows(uuid, uuid)` — matched predicate.

**What:** the live body matches rows by key-equality, `match_type = 'prefix'` (the match type retired in build 34, Nov 15) plus squash-equality. It has **no `includes` branch**. `merchant_rule_match` (the ingestion lookup) *does* handle `includes`. So a rule's *matcher* says it matches, but the *re-apply* that create / update / rename all run renames 0 rows for it.

**Proof (Proof Household 2):**
- Inserted row `AUDIT INCLUDES MARKETPLACE` (··1111) + Includes rule pattern `AUDIT INCLUDES` → `AUDIT INCLUDES NAME`.
- `merchant_rule_match(household, 'AUDIT INCLUDES MARKETPLACE', '1111')` → returns the rule (tier 1).
- `apply_merchant_rule_to_rows(household, rule)` → **0 renamed**; row still `AUDIT INCLUDES MARKETPLACE`.
- Consequence in the editor: renaming from a transaction with an Includes pattern answers "Nothing matched" (red toast) even though the matcher agrees — and creating/updating an Includes rule silently fails to rename old rows, breaking the standing "rules apply backwards" rule.

**Live instance (read-only):** the live household still has a row wearing `GOODYEAR TIRERUBBER` (1 row) despite the seed Includes rule `GOODYEAR → GOODYEAR`. New rows get renamed at ingestion; old rows can never be fixed by re-apply.

**Root cause:** the scope PR (`server/merchant-rule-scope`, `supabase/merchant-rule-scope.sql` line ~161) copied the pre-build-34 `apply` body (its header comment even claims "live 'includes' body + scope filter", but the body says `'prefix'`). Applying it live clobbered the includes body. The later expense work copied the same broken body forward (it now also carries the `expense` kind handling). The repo's `supabase/merchant-rules-includes-squash.sql` still has the correct includes body — the live function diverged from it.

**Fix (proposed SQL, §Proposed server SQL, fix 1):** restore the `includes` strpos branch in `apply_merchant_rule_to_rows`, keeping the scope filter, the P2P stamp (with the F-3 `not_p2p` normalization), and the expense block. Also re-check the expense branch's copy of this function before it is applied again — any SQL file that re-defines `apply_merchant_rule_to_rows` must start from the live includes body.

### F-2 (HIGH, server — proposed SQL only, NOT applied): ingestion ignores rule scope — a scoped rule renames new rows on ALL cards

**Where:** `supabase/functions/_shared/canonical.ts` (all four copies byte-identical, md5 `6296b830…`) — `loadMerchantRules` / `matchMerchantRule` / `applyMerchantRuleToMerchant`; callers in `plaid-sync/index.ts:647,1005`, `gmail-poll/index.ts:376`, `ingest-amex-alert/index.ts:205`.

**What:** `loadMerchantRules` selects only `pattern_key, pattern_squash, match_type, display_name, fixed_kind, created_at` — no `scope_suffixes`, no `p2p_method`. `matchMerchantRule(rules, merchant)` takes no card suffix. `plaid-sync` calls `applyMerchantRuleToMerchant(merchantRules, arrivalMerchant, arrivalSigned)` with no suffix. So **every new row is renamed by a scoped rule, whatever card it is on**. The re-apply path (`apply_merchant_rule_to_rows`) *does* filter by scope, so a scoped rename looks correct for old rows and silently wrong for every new row after it.

**Proof:** code-level (the select list + the call sites). Not proven with a live Plaid sync — no sync was triggered during this audit, and the test household has no live Plaid feed to observe. The SQL-side half is proven (F-5's scoped test: `merchant_rule_match` with suffix `2222`/`0000` returns no rule, `1111` returns it; `apply` renamed only `1111`).

**Masking interaction:** because ingestion leaks scope, the Merchants list and the transaction rows look consistent today — the leak hides the scope-blind client matcher (F-14) and the list-grouping question. Fixing ingestion without fixing the client matcher will surface those; fix together.

**Fix (proposed, §Proposed server SQL, fix 4):** select `scope_suffixes` in `loadMerchantRules`, thread the row's `card_suffix` through `matchMerchantRule`/`applyMerchantRuleToMerchant` in all four copies (keep them byte-identical), skip rules whose non-empty scope does not contain the suffix. Same treatment for `p2p_method` if rule stamping at ingestion is wanted (see F-4 note).

### F-3 (HIGH, server — proposed SQL only, NOT applied): a rule with `p2p_method = 'not_p2p'` makes every future re-apply of that rule throw a CHECK violation

**Where:** live `apply_merchant_rule_to_rows` — `p2p_method = coalesce(v_rule.p2p_method, t.p2p_method)`.

**What:** `merchant_rules.p2p_method` allows `'not_p2p'` (its CHECK lists it), but `transactions.p2p_method` forbids it (`transactions_p2p_method_check` allows only zelle/paypal/venmo/cash_app/NULL). When a rule carries `'not_p2p'`, the re-apply tries to stamp `'not_p2p'` onto every matching row whose marker differs — the whole UPDATE fails with `23514 new row for relation "transactions" violates check constraint "transactions_p2p_method_check"`, and **nothing in that save applies** (no rename, no kind change).

**Proof (Proof Household 2):** scoped rule `AUDIT SCOPE TEST → AUDIT SCOPED NAME` (··1111) with `p2p_method='not_p2p'` + a fresh row `AUDIT SCOPE TEST` (··1111, marker NULL) → `apply_merchant_rule_to_rows` → HTTP 400, ERROR 23514, row left unrenamed. `resolve_p2p_review_item` does NOT have this bug — it only stamps real methods — so the bomb is specific to `apply`.

**Live exposure (read-only):** the live household's `TOIREMORG` rule has `p2p_method='not_p2p'`, and at least six `TOIREMORG` rows (Nov 4, 5, 6, 30) have `p2p_method` NULL and match the rule. The next edit of the TOIREMORG rule in the editor (or a household-wide re-apply) will fail with an error toast and save nothing. This was NOT triggered live — read-only evidence + test-household proof only.

**Fix (proposed SQL, fix 1):** normalize at the top of `apply_merchant_rule_to_rows`: `v_p2p := nullif(v_rule.p2p_method, 'not_p2p')` and use `v_p2p` in both the SET (`p2p_method = coalesce(v_p2p, t.p2p_method)`) and the WHERE distinct-check. `'not_p2p'` then means "leave the row's marker alone", exactly as `resolve_p2p_review_item` treats it.

### F-4 (HIGH, server — proposed SQL only, NOT applied): changing a rule's P2P method never reaches already-renamed rows

**Where:** live `update_merchant_rule` 6-arg overload — it calls the 5-arg (which re-applies with the rule's **old** method) **first**, then sets the new method.

**What:** `apply` stamps `coalesce(v_rule.p2p_method, t.p2p_method)` using the value on the rule *at apply time*. The 6-arg overload's order is: re-apply (old method) → set new method. So:
- Setting a method where there was none: rows keep NULL.
- Clearing a method: rows keep the old marker.
- Changing zelle → venmo: rows keep zelle.
The 7/8-arg overloads delegate down to the 6-arg, so the same applies to every editor save of an existing rule. The editor's `verifySaved` only re-reads the *rule* row, so the save toasts "Saved." while the rows still wear the old tag. The rename path has the same shape (rule created method-less → follow-up update applies with old NULL → sets method).

**Proof (Proof Household 2, simulating the 6-arg order exactly):** rule `AUDIT SCOPED NAME`, row `AUDIT SCOPED NAME` (··1111, marker NULL). Re-apply with rule method NULL, then set rule method `venmo` → rule says `venmo`, row still NULL. Reverse: row + rule stamped `zelle`; re-apply with rule `zelle`, then clear rule to NULL → rule NULL, row still `zelle`.

**Fix (proposed SQL, fix 2):** in the 6-arg overload, set `p2p_method` **before** delegating to the 5-arg (mirror how the 7/8-arg overloads already set scope/icon before delegating). Then the re-apply stamps the new value. Note the rename path in the app is fixed separately (F-6) so the follow-up carries the new value in one update call.

### F-5 (HIGH, app — FIXED on this branch): rename-from-transaction silently drops the P2P method, scope, and icon

**Where:** `MerchantEditorView.swift` — `save()`, rename path (`fromTransaction`, no rule yet).

**What:** the rename RPC carries no method/scope/icon, so they ride a follow-up `updateMerchantRule` on "the rule the rename just taught". The old code found that rule via `await load()` + `entry?.backingRule` — but `load()` matches entries by the **old** bank name, and after a full rename **no row wears the old name any more**, so `matches` is empty, the entry falls back to a rule-less placeholder, `backingRule` is nil, and the follow-up is skipped silently — while the success toast ("Renamed N transactions.") still fires.

**Proof:** trace + empirical post-rename state (Proof Household 2): row `AUDIT RENAME2` + exact rule → `AUDIT RENAMED2`; `apply` renamed 1 row; afterwards the only `AUDIT RENAME%` merchant is `AUDIT RENAMED2`, and `merchant_rule_key('AUDIT RENAMED2') = merchant_rule_key('AUDIT RENAME2')` is **false** — the client's entry-match predicate cannot find the entry. (Scoped renames are the exception: out-of-scope rows keep the old name, so the entry *is* found — but see F-6 for what the follow-up then did with the scope.)

**Fix (this branch):** the rename path now finds the taught rule by **pattern** — re-reads `merchantRules` and matches `key(patternText) == key(includes ? words : bankName) && matchType == matchType` — then runs the follow-up update on that id with the captured display/method/scope/icon. If the rule cannot be found or the follow-up throws, it shows the red toast "Name saved, but the payment method, scope or icon didn't stick. Try again." and keeps the form open (name already saved). `verifySaved` now takes the taught rule's id instead of matching by display+scope.

### F-6 (HIGH, app — FIXED on this branch): a scoped rename-from-transaction silently lost the scope even when the follow-up ran

**Where:** `MerchantEditorView.swift` — `save()`, same rename path.

**What:** the old follow-up read the live `scopeSuffixes` property **after** `await load()`, and `load()` → `resetFormFromEntry()` resets `scopeSuffixes` from the just-created rule — which has no scope yet. So the follow-up passed `scope = nil` and the rule stayed unscoped, while `verifySaved` compared against the same wiped nil and passed. The user picked "··1005", saved, got "Renamed N transactions." — and the rule applies to all accounts.

**Fix (this branch):** `scopeValue` is captured at the top of `save()` (before the favicon await) and is used by the follow-up update, all three `verifySaved` calls, and both no-change checks. The same capture also closes a mid-save race: the scope buttons stay live during the favicon check, so the live property could change under the save.

### F-7 (MEDIUM, app — FIXED on this branch): the Storage key (`logoDomain`) was wrong for Plaid-logo and curated-override rows — the wrong image rendered and poisoned the disk cache

**Where:** `TransactionIconView.swift` — `logoDomain`.

**What:** the old code returned `resolvedDomain(...)` whenever *any* icon URL resolved. But `FaviconImageLoader.load(url, domain:)` fetches Storage `<domain>.png` **before** the URL itself. So:
- Row with a Plaid logo + a mapped merchant: the loader fetched the rule/curated domain's Storage file and rendered **that** for the Plaid URL — the Plaid logo never showed, and the wrong bytes were saved to disk under the Plaid URL's hash.
- `HomeGoods` (curated Wikimedia wordmark override): the loader fetched `homegoods.com.png` from Storage instead of the override URL — the override never rendered while the bucket held the domain file. (The old comment claimed the Storage layer is skipped for overrides; it was not.)

**Fix (this branch):** `logoDomain` returns the domain only when the resolved URL **is** that domain's Google favicon URL (`url == faviconURL(forDomain: domain)`). Plaid-logo and override rows now return nil (disk cache keyed by URL still works; Storage is skipped). Custom upload slugs still return their key — their URL *is* the Google favicon URL for the slug, so the Storage layer is exactly how the upload resolves. Marker favicons and curated favicons are unchanged (their URLs are the domain's favicon URL).

### F-8 (MEDIUM, app — FIXED on this branch): scoped rule icons were ignored everywhere except the Transactions list row

**Where:** `MerchantListView.swift` (row), `MerchantEditorView.swift` (header + icon section + `iconLabel`/`hasIcon`/`hasRemovableIcon`/`beginIconUpload`/`removeIcon`), `MerchantEntries.swift` (`hasIcon`).

**What:** `ruleIconDomain(for:merchant, cardSuffix:)` and `iconURL(..., cardSuffix:)` exist and are scope-aware, but **no call site passed a suffix except `TransactionRowView`** (grep over `TransactionIconView(` call sites). So a scoped entry's row in the Merchants list, the editor's icon preview, and the `hasIcon` behind the No Icon filter all resolved as if the rule were unscoped — showing the unscoped rule's icon, the curated icon, or "No icon yet" for a scoped entry whose rows do wear an icon.

**Fix (this branch):** the list row passes `cardSuffix: entry.scopeSuffixes?.first`; the editor has `iconCardSuffix` (`transactionCardSuffix ?? scopeSuffixes?.first`, live — it follows scope-picker taps) and passes it to both `TransactionIconView`s and all `merchantDomain`/`iconURL` calls in the view model; `MerchantEntry.hasIcon` resolves with the entry's own first scope suffix. Not changed (other auditors' files, listed for the coordinator): Home rows, Actions-sheet icons, Expenses rows — same missing `cardSuffix`.

### F-9 (MEDIUM, app — FIXED on this branch): the Website favicon check refused to save known icons when offline

**Where:** `MerchantEditorView.swift` — `save()` → `websiteHasFavicon`.

**What:** the liveness check cannot tell "no favicon" from "no network" (`try?` → false on any failure, up to ~30s of awaits). A picked icon from Choose (e.g. Amazon) or a kept curated domain therefore failed the save offline with "That site has no icon we can use." — even though the domain was verified when it entered the map.

**Fix (this branch):** new `TransactionIconLookup.isKnownIconDomain(_:)` (built-in merchant/bank maps, P2P brand domains, server-curated list). The save skips the liveness check for known domains; unknown pasted domains still need the live check. A domain already on the rule still skips it, as before.

### F-10 (LOW, app — FIXED on this branch): the "Applies to" picker showed for single-account merchants, against its own comment

**Where:** `MerchantEditorView.swift` — `scopeSection`.

**What:** the gate was `!availableSuffixes.isEmpty`, so a merchant carried by one account still showed "All accounts / ··1111" — noise for the common case, contradicting the section's own comment ("Hidden entirely when the merchant has only one account").

**Fix (this branch):** show when `availableSuffixes.count > 1 || scopeSuffixes != nil`. The `|| scopeSuffixes != nil` half matters: a scoped rule on a single-account merchant must keep the picker visible or it could never be un-scoped back to All accounts.

### F-11 (LOW, app — FIXED on this branch): the editor could start a second load while the Actions-sheet prefetch was still in flight

**Where:** `MerchantEditorView.swift` — `.task { if viewModel.entry == nil { await viewModel.load() } }`.

**What:** during an in-flight prefetch `entry` is still nil, so the editor's own task started a second concurrent `load()`. Two loads reset the form twice and can flash the skeleton over content. `isLoading` cannot gate it (it starts `true`).

**Fix (this branch):** `loadStarted` flag (`private(set)`), set at the top of `load()`; the `.task` gates on `entry == nil && !loadStarted`. Retries (Try Again, `removeSpelling`) call `load()` directly and are unaffected; a failed prefetch still surfaces the error + Try Again.

### F-12 (LOW, app — FIXED on this branch): the Website favicon scan only found `rel` before `href`

**Where:** `MerchantEditorView.swift` — `websiteHasFavicon`.

**What:** the scan looked for `rel=` then `href=` after it, so `<link href="…" rel="icon">` was missed and the save refused — while the server's `resolve-merchant-domain` tries both orders. Sephora and Lidl keep their icons off the root path this way.

**Fix (this branch):** the scan now iterates each `<link …>` tag and parses its `rel` **value** (either quote style, either order) and its `href`. The rel value — not the whole tag — must contain "icon", so a stylesheet whose href merely contains the word cannot false-positive.

### F-13 (LOW, app — FIXED on this branch): a trailing-dot website saved a dotted domain

**Where:** `MerchantEditorView.swift` — `domainFromWebsite`.

**What:** `example.com.` passed through as `example.com.`, which never matches the curated map or a later typed address.

**Fix (this branch):** strip one trailing `.` from the bare host.

### F-14 (MEDIUM, client + server — finding, NOT fixed): the client-side matcher ignores scope everywhere it renders names

**Where:** `MerchantDisplayName.matchingRule(for:rules:)` / `displayName(for:rules:)` (OnBudgetKit — outside my five files, but the Merchants list depends on it).

**What:** the matcher has no suffix parameter, so Activity feeds, the Merchants list grouping (`MerchantEntries.build` → `displayName(for:)`), and the editor's entry lookup all resolve scoped rules for **all** accounts. Today the ingestion leak (F-2) masks it — every row wears the scoped display name, so the grouping looks right. Once F-2 is fixed, old rows on the out-of-scope card will group under the scoped entry (its display name) instead of standing as their own merchant.

**Fix (proposed, not applied):** after the server ingestion fix, thread the card suffix through the client matcher (new `matchingRule(for:rules:cardSuffix:)` overload, call sites pass the row's suffix; list grouping resolves each merchant's display per account). Sequencing matters — do not ship the client change before the server one, or the list will disagree with the stored names.

### F-15 (MEDIUM, server — proposed SQL only, NOT applied): the lookup confidence gate accepted a wrong logo — `MORTGAGE` → `mortgagecalculator.org`, cached as found forever

**Where:** `resolve-merchant-domain` — `corresponds()` (server branch `server/curated-merchant-icons`, `supabase/functions/resolve-merchant-domain/index.ts`).

**What:** the gate accepts when either squash contains the other. `MORTGAGE` (8 chars) is contained in `MORTGAGECALCULATOR`, so the generic word "mortgage" resolved to MortgageCalculator.org. The cache row is `found` with **no expiry** — the $3,000 mortgage row now wears that site's favicon indefinitely. This is the exact failure the owner ruled out ("a wrong logo is worse than a letter tile"). The lookup runs for any icon-less merchant on the loaded page (max 10/load, `TransactionsViewModel.refreshRuleIcons`), including generic words and person names, so the gate is the only defense — and it is too loose for short/generic cores.

**Live evidence (read-only):** `merchant_domain_lookups` has `MORTGAGE → mortgagecalculator.org`, status `found`, `looked_up_at 2026-12-02 00:14:16`. (Also good: `PARISERSBAKERY → parisersbakery.com` found; `SIONSBAKERY`, `TOIREMORG`, `MONTHLYINTEREST` correctly `not_found`.)

**Fix (proposed, fix 5):** tighten `corresponds()` to merchant-contains-domain only (the domain core must be contained in the merchant core — the brand's site is never *longer* than the brand name by a generic word), plus delete the bad cached row (proposed DELETE in §Proposed server SQL — **not run**). Curated mappings remain the path for real shortenings (e.g. `sbux.com`).

### F-16 (INFO, repo drift — finding): the server SQL for scope + curated icons is not in this branch's history

**Where:** repo history.

**What:** `supabase/curated-merchant-icons.sql` and `supabase/functions/resolve-merchant-domain/` exist only on `server/curated-merchant-icons` (PR #126, merged to `main`, **not** an ancestor of `ios-clone-testflight` @ 582b601). The scope SQL lives on `server/merchant-rule-scope`. The repo's `supabase/merchant-rules.sql` is stale — it still says `'prefix'` and has none of the p2p/scope/icon/expense overloads (its own header warns not to re-apply it as-is). The live DB has all of it (columns + overloads verified via `information_schema` / `pg_proc`), so the live state is ahead of this branch's record.

**Fix (proposed, coordinator call):** merge the server SQL files into the audit branch's history (or a shared server record) so the next person to touch `apply_merchant_rule_to_rows` starts from the live body. Do **not** re-apply `supabase/merchant-rules.sql` as-is — it would clobber the live 5-arg overloads and the includes body.

### F-17 (LOW, app — finding): `verifySaved` does not check fixed kind, match type, or pattern

**Where:** `MerchantEditorView.swift` — `verifySaved`.

**What:** the post-save re-read confirms display name, method, scope, and icon — but not `fixedKind`, `matchType`, or `pattern`. The update is a single RPC, so a partial write is unlikely; but the toast's claim ("the whole save persisted") is only verified for four of the seven fields. The rename-path fallback (no rule id) also matches by display+scope, which could match a *different* rule with the same display name. Low: the rename path now passes the taught rule's id (F-5 fix), so the weak match only remains for the no-follow-up case.

### F-18 (LOW, app — finding): no save-in-progress feedback during the favicon check

**Where:** `MerchantEditorView.swift` — `save()`.

**What:** `websiteHasFavicon` can await up to ~30s (favicon.ico 10s + homepage 10s + icon target 10s) while Save sits disabled with no spinner or progress. The standing rule bans spinners for *page loading*; a save is not page loading, but 30s of a dead-looking Save button will read as a freeze. Proposed: show the button's busy state (or cap the check's total time) — visual treatment, listed for the owner's pick rather than applied.

### F-19 (LOW, app — finding, owner question): clearing the Website field silently drops a picked icon

**Where:** `MerchantEditorView.swift` — `effectiveIconDomain`.

**What:** a picked domain rides the Website field (`chooseIcon` sets both). If the user then clears the Website field, `effectiveIconDomain` returns nil (a dotted `iconDomain` is skipped when the website is empty) and the save clears the rule's icon — while the header still shows it (per-device pick) until the next rename. The error text ("clear it to save without an icon") documents clear-to-remove as intended, so this is ambiguous rather than a clear bug: **owner question** — should Website be the icon's carrier (clear = remove), or display-only with Remove Icon as the only removal? Not changed.

### F-20 (LOW, overlap — ordering agent): an `expense` fixed kind shows as "Purchase" in the Merchants list

**Where:** `MerchantEntries.swift` — `kindLabel(for:)` / `fixedKindOptions` (no `'expense'` entry).

**What:** a rule with `fixed_kind='expense'` falls through to "Purchase" in the list's detail line. Counts-as/expense ordering belongs to the ordering agent — listed here as an overlap, not fixed.

### F-21 (LOW, app — finding): "Included spellings" Title Case

**Where:** `MerchantEditorView.swift` — section label. **FIXED on this branch** → "Included Spellings". (Other labels already comply: "Show as", "Counts as", "Applies to" keep their minor words lower.)

### F-22 (INFO — verified OK): icon precedence matches the brief

Traced `TransactionIconView` → `TransactionIconLookup.iconURL(for:marker:logoURL:)` against the brief's order (P2P marker > removed suppression > user custom icon > Plaid logo > rule domain > server-curated > built-in map > internet lookup > monogram): all steps match, and the order is pinned by unit tests (`testPlaidLogoBeforeCuratedFavicon`, `testMarkerWinsOverNameMatch`, `testRemovedDomainSuppressesMarkerIcon`, `testRemovedDomainSuppressesIcon`). Bundled Zelle/Cash App tiles render before the favicon path (marker wins); PayPal/Venmo ride the marker favicon. The white letterbox behind wide logos is the owner's Nov 22 decision (full logo visible, never cropped — pinned by `testFittedSizeKeepsWideLogoWhole`), not a white-border violation. User-supplied URLs stay on the household's rule only — no code path writes them to `curated_merchant_domains` (writes are seed-SQL only; the lookup cache is global by design, see F-15).

### F-23 (INFO — verified OK): blank-editor fix in build 136 is sound, with one race (fixed, F-11)

The Actions-sheet prefetch (`TransactionActionsSheet.swift` — Transactions auditor's file, findings only) starts `load()` on open; the editor reuses the view model and only fetches when `entry == nil`. A failed prefetch still surfaces the editor's error + Try Again. The one hole was the double-load race (F-11), fixed in the editor's own `.task` gate on this branch. No change to `TransactionActionsSheet.swift`.

### F-24 (INFO — verified OK): scoped re-apply (existing rows) works; `0000` never matches a scoped rule

**Proof (Proof Household 2):** scoped exact rule `AUDIT SCOPE TEST → AUDIT SCOPED NAME`, scope `['1111']`: `merchant_rule_match` returns the rule for suffix `1111`, nothing for `2222` or `0000`; `apply_merchant_rule_to_rows` renamed **1** row (··1111 → `AUDIT SCOPED NAME`, `dedupe_hash` recomputed) and left ··2222 untouched. Scoped entries in the list show their suffix (`··1005` etc.) and never look like duplicates — verified in code (`scopeLabel`, group key `(display, scope)`).

---

## Fixes made on this branch

All in the five owned files, `audit/merchants`:

| # | File | Fix |
|---|------|-----|
| F-5 | `MerchantEditorView.swift` | Rename path finds the taught rule by pattern; follow-up update can no longer be silently skipped; red toast + form stays open if it cannot run. |
| F-6 | `MerchantEditorView.swift` | `scopeValue` captured at the top of `save()`; used by follow-up update, all `verifySaved` calls, both no-change checks. |
| F-7 | `TransactionIconView.swift` | `logoDomain` returns the domain only when the resolved URL is that domain's Google favicon (Plaid-logo and override rows now skip the Storage layer). |
| F-8 | `MerchantEditorView.swift`, `MerchantListView.swift`, `MerchantEntries.swift` | `cardSuffix` passed to icon resolution: list row (`scopeSuffixes?.first`), editor (`iconCardSuffix` = transaction suffix or first scope suffix), `MerchantEntry.hasIcon`. |
| F-9 | `MerchantEditorView.swift`, `TransactionIconLookup.swift` | `isKnownIconDomain(_:)`; favicon check skipped for known domains. |
| F-10 | `MerchantEditorView.swift` | Scope picker shows when `availableSuffixes.count > 1 \|\| scopeSuffixes != nil`. |
| F-11 | `MerchantEditorView.swift` | `loadStarted` flag gates the editor's `.task` against a concurrent prefetch load. |
| F-12 | `MerchantEditorView.swift` | `<link>`-tag scan accepts `rel`/`href` in either order; rel value (not the tag) must name an icon. |
| F-13 | `MerchantEditorView.swift` | `domainFromWebsite` strips a trailing dot. |
| F-21 | `MerchantEditorView.swift` | "Included spellings" → "Included Spellings". |

No changes to `TransactionActionsSheet.swift`, the web app, the site, App Store Connect, or any other agent's files. No compile workflow triggered (coordinator runs compile checks sequentially). Not merged to `ios-clone-testflight`. Nothing pushed to TestFlight.

## Proposed server SQL (READ-ONLY — NOT applied live)

Proposed fixes for F-1/F-3/F-4/F-2/F-14/F-15. These are **proposals for the coordinator/owner to approve and apply**; the audit did not run them.

### Fix 1 — `apply_merchant_rule_to_rows`: restore `includes`, normalize `not_p2p` (F-1, F-3)

```sql
-- Start from the LIVE body (pg_get_functiondef, Dec 1, 2026): keep the
-- scope filter, the dedupe_hash recompute, the sign guard, the P2P
-- stamp and the expense block. Change ONLY the matched predicate
-- ('prefix' -> 'includes') and the P2P value ('not_p2p' -> NULL).
create or replace function public.apply_merchant_rule_to_rows(
  p_household_id uuid, p_rule_id uuid)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_rule public.merchant_rules%rowtype;
  v_p2p text;
  v_count integer := 0;
begin
  select * into v_rule from public.merchant_rules where id = p_rule_id;
  if not found then raise exception 'merchant rule not found'; end if;
  if v_rule.household_id <> p_household_id then
    raise exception 'merchant rule belongs to another household';
  end if;
  -- 'not_p2p' is a rule-level answer ("never flag this merchant"),
  -- never a row value: transactions.p2p_method forbids it (CHECK),
  -- so normalize to NULL before stamping or comparing.
  v_p2p := nullif(v_rule.p2p_method, 'not_p2p');
  with matched as (
    select t.id
      from public.transactions t
     where t.household_id = p_household_id
       and (v_rule.scope_suffixes is null
            or coalesce(cardinality(v_rule.scope_suffixes), 0) = 0
            or btrim(t.card_suffix::text) = any(v_rule.scope_suffixes))
       and (public.merchant_rule_key(t.merchant) = v_rule.pattern_key
         or (v_rule.match_type = 'includes'
             and strpos(public.merchant_rule_squash(t.merchant), v_rule.pattern_squash) > 0)
         or public.merchant_rule_squash(t.merchant) = v_rule.pattern_squash)
  )
  update public.transactions t
     set merchant = v_rule.display_name,
         dedupe_hash = encode(
           extensions.digest(v_rule.display_name || '|' || t.date::text || '|' ||
                  t.amount_cents::text || '|' || t.card_suffix, 'sha256'), 'hex'),
         kind = case
           when v_rule.fixed_kind is null then t.kind
           when v_rule.fixed_kind in ('charge', 'charity', 'fund_charge', 'expense')
             and t.amount_cents <= 0 then t.kind
           when v_rule.fixed_kind in ('refund', 'payment', 'cashback', 'income')
             and t.amount_cents >= 0 then t.kind
           else v_rule.fixed_kind end,
         p2p_method = coalesce(v_p2p, t.p2p_method)
    from matched m
   where t.id = m.id
     and (t.merchant <> v_rule.display_name
       or (v_rule.fixed_kind is not null and t.kind <> v_rule.fixed_kind
           and not (v_rule.fixed_kind in ('charge', 'charity', 'fund_charge', 'expense') and t.amount_cents <= 0)
           and not (v_rule.fixed_kind in ('refund', 'payment', 'cashback', 'income') and t.amount_cents >= 0))
       or (v_p2p is not null and t.p2p_method is distinct from v_p2p));
  get diagnostics v_count = row_count;
  -- ... keep the live expense-record block unchanged (it already
  -- repeats the scope filter; give it the same 'includes' predicate
  -- as the matched CTE above) ...
  return v_count;
end;
$$;
-- Grants unchanged by CREATE OR REPLACE (service_role only).
-- Verify after apply (test household first):
--   1. Includes re-apply: the AUDIT INCLUDES test from this audit
--      must rename 1 row.
--   2. 'not_p2p' re-apply: the live TOIREMORG rule must re-apply
--      without a 23514, and its rows must keep p2p_method NULL.
--   3. Live GOODYEAR TIRERUBBER row: re-applying the GOODYEAR
--      Includes rule renames it to GOODYEAR (confirm with the
--      owner first — it is a visible live rename).
```

### Fix 2 — `update_merchant_rule` 6-arg: set the method BEFORE the re-apply (F-4)

```sql
-- Live 6-arg body, reordered: the p2p_method update moves above the
-- delegation to the 5-arg, so the re-apply stamps the NEW method
-- (today it re-applies first with the OLD method, then sets the new
-- one, and existing rows never follow). Scope/icon overloads already
-- set-then-delegate; only p2p was set-after.
create or replace function public.update_merchant_rule(
  p_rule_id uuid, p_display_name text, p_fixed_kind text, p_match_type text,
  p_pattern text, p_p2p_method text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_p2p_method is not null and p_p2p_method not in
    ('zelle', 'paypal', 'venmo', 'cash_app', 'not_p2p') then
    raise exception 'invalid p2p method: %', p_p2p_method;
  end if;
  update public.merchant_rules
     set p2p_method = p_p2p_method, updated_at = now()
   where id = p_rule_id;
  perform public.update_merchant_rule(
    p_rule_id, p_display_name, p_fixed_kind, p_match_type, p_pattern);
end;
$$;
-- Grants unchanged (authenticated, as live). Verify in the test
-- household: set a method on a rule with renamed rows, then check
-- the rows carry it; clear it, then check the rows are NULL again.
```

### Fix 3 — `merchant_rule_match`: prefer a scoped rule on its own accounts (F-14, server half)

```sql
-- In the 3-arg implementation, add a scope tier-break AFTER the
-- match-type tier and BEFORE pattern length: within the same tier,
-- a rule whose scope contains p_card_suffix beats an unscoped rule.
-- (The unique (household_id, pattern_key, match_type) constraint
-- already prevents same-pattern scoped+unscoped conflicts, so this
-- only matters across different patterns.)
--   order by <match-type tier>,
--            case when r.scope_suffixes is not null
--                  and coalesce(cardinality(r.scope_suffixes), 0) > 0
--                 then 0 else 1 end,
--            length(public.merchant_rule_key(r.pattern_text)) desc,
--            r.created_at asc
```

### Fix 4 — ingestion scope (F-2): `canonical.ts`, all four copies, keep byte-identical

```ts
// loadMerchantRules: add scope_suffixes (and p2p_method) to the select.
// MerchantRule type: add scope_suffixes?: string[] | null.
// matchMerchantRule(rules, merchant, cardSuffix?: string | null):
//   skip a rule when its scope is non-empty and
//   (cardSuffix == null || !scope.map(btrim).includes(btrim(cardSuffix))).
// applyMerchantRuleToMerchant(rules, merchant, amountCents, cardSuffix?):
//   pass the suffix through. Call sites: plaid-sync (arrival card
//   suffix — the arrival already carries it), gmail-poll /
//   ingest-amex-alert (the bank row's suffix; email rows have none —
//   a scoped rule must not rename an email row whose bank twin is
//   out of scope, or the pair will hash differently and never merge).
// Redeploy plaid-sync, gmail-poll, ingest-amex-alert together.
```

### Fix 5 — lookup confidence gate + bad cached row (F-15)

```ts
// resolve-merchant-domain corresponds(): accept only when the DOMAIN
// core is contained in the merchant core (never the reverse — a
// longer domain core built from the merchant word plus a generic
// word is not the merchant's site). MORTGAGE then rejects
// MORTGAGECALCULATOR; PARISERSBAKERY / MACKENZIECHILDS still pass.
// Real shortenings (sbux.com) stay the curated list's job.
```

```sql
-- Delete the wrong cached row (proposal — NOT run during this audit):
delete from public.merchant_domain_lookups where merchant_key = 'MORTGAGE';
-- After the gate fix, the next lookup for MORTGAGE re-searches and
-- should land not_found (90-day cache) instead of re-finding the
-- calculator site.
```

## Overlaps (other auditors' areas — findings only, not touched)

- **Ordering agent:** F-20 (`expense` kind label "Purchase"); the `expense_frequency` column and 9-arg overloads are untouched by the editor (it calls the 8-arg; the 9-arg leaves the column alone on update).
- **Transactions auditor:** `TransactionActionsSheet.swift` prefetch (F-23, sound); Home rows and Actions-sheet icons do not pass `cardSuffix` (F-8's remaining call sites); `TransactionRowView` is the one site that does.
- **Funds agent:** `P2PMethodChips` lives in `ReviewView.swift` (read for this audit — one-line stacked labels, no wrap issue found); Funds 15s load / "Correct" box / Separate freeze not touched.
- **Alignment agent:** Transactions list scroll glitch not touched.

## What was verified and how

| Check | Result |
|---|---|
| Scoped rule, existing rows (`apply`) | ✅ Only ··1111 renamed, ··2222 untouched, `0000` never matches (test household, then cleaned up) |
| Includes re-apply | ❌ 0 renamed while matcher matches (F-1) |
| Includes seed rule, live data | ❌ `GOODYEAR TIRERUBBER` still unrenamed (read-only) |
| P2P method set/clear propagation | ❌ Neither direction reaches rows (F-4) |
| `not_p2p` re-apply | ❌ 23514 CHECK violation (F-3); live TOIREMORG rule is armed (read-only) |
| Rename path method/scope/icon | ❌ Silently dropped (F-5/F-6) — fixed on branch |
| Icon precedence (brief's order) | ✅ Matches; unit-test pinned |
| Curated list (29 rows live) + lookup cache (3 found / 11 not_found) | ✅ Present; one wrong `found` row (F-15) |
| Edge function deployed | ✅ Implied by live cache rows dated Dec 1–2 (deploy state itself not directly verified — no management-API access from this agent) |
| Blank-editor fix (136) | ✅ Sound; one race fixed (F-11) |
| One entry per merchant; scoped suffix shown; bank name always shown; "From the bank:" line | ✅ Code-verified in `MerchantEntries.build` / list row / editor header |
| No "budget" in user-facing text in the five files; Title Case headlines | ✅ Except F-21, fixed |
| Toasts top / one line / red on failure-or-no-op | ✅ Editor uses the shared top toast; no-op and 0-row saves are red toasts; form stays open on failure |
| Save toast only when the whole save persisted | ⚠️ Only 4 of 7 fields verified (F-17) |
| Three-button rule (Choose/Upload/Remove Icon) | ✅ Three distinct treatments; Save (primary) vs Remove Rule (destructive) distinct |
| No greyed-out buttons | ✅ Except transient `.disabled` during an in-flight save/upload (standard, not dead buttons) |
| Skeletons mirror loaded content; no spinners / "Loading..." | ✅ Editor + list skeletons mirror layout; no spinner text in these files |

## Honest limits (what this audit could NOT verify)

- **No device.** All app behavior is from code reading, not from tapping build 136. The editor fixes (F-5/F-6/F-7/F-8) are code-correct by trace but need the owner's device confirmation, as does every visual claim (sheet sizing, one-line truncation, icon rendering).
- **No compile run.** The compile workflow has a shared concurrency group and the coordinator runs checks sequentially — this branch was **not** compiled here. Swift syntax was reviewed by hand; there is no Swift toolchain on this VM.
- **No live Plaid sync.** F-2 (ingestion scope leak) is proven at the code level (select list + call sites), not by observing a sync rename a row on the wrong card.
- **Edge-function deploy state** inferred from live cache rows, not confirmed via the Supabase dashboard/API.
- **Server SQL was not applied.** All server fixes are proposals in this document. The live `TOIREMORG` (`not_p2p`) and `GOODYEAR TIRERUBBER` rows were left exactly as found.
- **Test-household cleanup verified:** all `AUDIT%` rows/rules created by this audit were deleted (0 remaining); the three `AUDIT SPLIT TEST` / `AUDIT FUNDS TEST` rows still present belong to other agents and were left alone.
