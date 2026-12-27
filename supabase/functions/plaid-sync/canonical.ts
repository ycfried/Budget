// Shared ingestion helpers for OnBudget Edge Functions (S3 workstream).
// CANONICAL DEFINITION — plaid-sync and ingest-amex-alert import this
// file. Do NOT duplicate these functions elsewhere with different logic;
// if a bundler ever cannot resolve this import, copy this file verbatim
// and leave a comment pointing back here.
//
// Canonical dedupe hash (audit P1-4):
//   sha256_hex( normalizedMerchant + '|' + date + '|' + signedAmountCents
//              + '|' + cardSuffix )
//   normalizedMerchant = merchant.toUpperCase(), trimmed, internal
//   whitespace collapsed to single spaces.
//   date = YYYY-MM-DD. signedAmountCents = integer cents, charges
//   positive, inflows negative. cardSuffix = last 4 digits, '0000' if
//   unknown.
// The hash is for MATCHING ONLY. It is never the sole uniqueness
// constraint (see supabase/dedupe-fix.sql): upsert order is
// external_id first, then plaid_pending_transaction_id, then hash
// match. Two identical real purchases coexist by row/external identity,
// not by hash.

// --- Readable merchant names (owner, Dec 20, 2026 — APLPAY) -------
// Bank descriptors glue a payment-method prefix onto the merchant
// ("APLPAY CHARIDY JEWISLOS ANGELES", "APLPAY 360K FOR
// YALDBROOKLYN" — both live in the owner's household) and glue a
// place/org word onto a truncated name with no space
// (YALDBROOKLYN, JEWISLOS). The stored merchant, the dedupe hash,
// rule matching and the app display all read the CLEANED name, so
// the bank row and its email alert hash identically whether or not
// either carried the prefix. Cleaning is conservative:
//   * only known payment prefixes strip (APLPAY / APPLE PAY and
//     the processor prefixes SQ * / TST* / PYMT* the icon lookup
//     already strips);
//   * a P2P wrapper strips to the PERSON (owner, Dec 20, 2026):
//     "CASH APP*MOTTI BROOK" reads MOTTI BROOK, likewise
//     "PAYPAL *PERSON", "VENMO *PERSON" and "ZELLE TO/FROM
//     PERSON". The method is not lost: it is stamped on the row
//     (transactions.p2p_method, detected from the RAW name before
//     cleaning — plaid-sync, and applyMerchantRuleToMerchant's
//     fallback for the email paths) and the icon keys off that
//     marker. A BARE method name ("CASH APP", "VENMO") never
//     strips — with no person after the *, the method IS the
//     merchant, and bare CASH APP stays a different merchant
//     from CASH APP*PERSON (owner ruling, Dec 5, 2026);
//   * a concatenated token splits only when it ends in a known
//     place/org word with a real name left in front (YALD +
//     BROOKLYN, JEWIS + LOS before ANGELES), or starts with a
//     known charity-platform/org word (CHARIDY + ...). Spelling is
//     never invented: JEWIS stays JEWIS, it does not become
//     JEWISH — an uncertain name stays uncertain, just readable;
//   * cleaning never reclassifies: CHARIDY is a charity HINT for
//     the app to surface (charityHintForMerchant), not a kind.
//     CHARITY_PATTERN below is unchanged, so no row's kind moves
//     because of this cleaning.
// Mirrored in the app (OnBudgetKit MerchantNameCleaning), in
// resolve-merchant-domain's cleanMerchantName, in
// refundSuggestions.mjs, and for the prefix half in SQL
// merchant_rule_key (supabase/merchant-aplpay-readable-names.sql)
// — keep every copy in step.
const PAYMENT_PREFIX_PATTERN =
  /^(?:APLPAY|APL\s+PAY|APPLE\s*PAY|SQ\s*\*|TST\s*\*|PYMT\s*\*)[\s*:\-]*/i;

// P2P wrappers: method + * + person (Cash App / PayPal / Venmo),
// or ZELLE TO/FROM + person. The person part must be non-empty.
const P2P_WRAPPER_PATTERN =
  /^(?:CASH\s*APP|PAYPAL|VENMO)\s*\*\s*/i;
// TD Bank abbreviates to "ZEL TO/FROM PERSON" and its app reads
// "Zelle Payment To ..." (owner, Dec 26, 2026 — $1,261 FAMILY
// INVESTMENT TRUST LLC row carried no Zelle marker at all).
const ZELLE_WRAPPER_PATTERN = /^(?:ZELLE(?:\s+PAYMENT)?|ZEL)\s+(?:TO|FROM)\s+/i;

// Place/org words a truncated descriptor glues onto the name.
// Longest first so BROOKLYN wins over YORK-style shorter tails.
const CONCATENATED_SUFFIX_WORDS = [
  'FOUNDATION', 'UNIVERSITY', 'SYNAGOGUE', 'MANHATTAN', 'BROOKLYN',
  'HOSPITAL', 'INSTITUTE', 'RESTAURANT', 'PHARMACY', 'ACADEMY',
  'COLLEGE', 'YESHIVA', 'CHARITY', 'JEWISH', 'SCHOOL', 'CENTER',
  'CENTRE', 'TEMPLE', 'CHURCH', 'MOSQUE', 'MARKET', 'BAKERY',
  'CHABAD', 'TORAH', 'QUEENS', 'BRONX', 'ANGELES', 'COFFEE',
  'PIZZA', 'YORK',
];

// Org/platform words a descriptor glues onto what follows.
const CONCATENATED_PREFIX_WORDS = ['CHARIDY', 'JEWISH', 'YESHIVA', 'CHABAD'];

function splitConcatenatedToken(token: string, nextToken: string | undefined): string {
  if (!/^[A-Z]+$/.test(token) || token.length < 7) return token;
  // "JEWISLOS ANGELES": the city is LOS ANGELES, glued to the
  // truncated name in front of it. Only with ANGELES following —
  // a bare LOS tail is too ambiguous to split on its own.
  if (nextToken === 'ANGELES' && token.endsWith('LOS') && token.length - 3 >= 3) {
    return `${token.slice(0, -3)} LOS`;
  }
  for (const suffix of CONCATENATED_SUFFIX_WORDS) {
    if (token.endsWith(suffix) && token.length - suffix.length >= 3) {
      const head = splitConcatenatedToken(token.slice(0, -suffix.length), undefined);
      return `${head} ${suffix}`;
    }
  }
  for (const prefix of CONCATENATED_PREFIX_WORDS) {
    if (token.startsWith(prefix) && token.length - prefix.length >= 3) {
      return `${prefix} ${splitConcatenatedToken(token.slice(prefix.length), nextToken)}`;
    }
  }
  return token;
}

/// The readable form of a bank merchant name: payment prefix
/// stripped, concatenated place/org words split, upper-cased with
/// whitespace collapsed. A name that is ONLY a prefix ("APLPAY")
/// keeps the prefix — cleaning never empties a name.
export function readableMerchantName(merchant: string): string {
  let name = String(merchant ?? '').toUpperCase().trim().replace(/\s+/g, ' ');
  const stripped = name
    .replace(PAYMENT_PREFIX_PATTERN, '')
    .replace(P2P_WRAPPER_PATTERN, '')
    .replace(ZELLE_WRAPPER_PATTERN, '')
    .trim();
  if (stripped) name = stripped;
  const tokens = name.split(' ');
  return tokens
    .map((token, i) => splitConcatenatedToken(token, tokens[i + 1]))
    .join(' ');
}

/// A charity hint for the app to surface — never a classification.
/// CHARIDY is a charity-fundraising platform, so a money-out row
/// through it is very likely a gift, but the owner decides: the
/// hint only labels the Tzedaka action in the app. Returns the
/// hint word, or null. Uncertain names (a truncated org name, a
/// place) hint nothing.
export function charityHintForMerchant(merchant: string): string | null {
  return /\bCHARIDY\b/.test(readableMerchantName(merchant)) ? 'CHARIDY' : null;
}

export function normalizeMerchant(merchant: string): string {
  return readableMerchantName(merchant);
}

export async function sha256Hex(text: string): Promise<string> {
  const buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

export async function canonicalHash(
  merchant: string,
  date: string,
  amountCents: number,
  cardSuffix: string,
): Promise<string> {
  return sha256Hex(
    `${normalizeMerchant(merchant)}|${date}|${amountCents}|${String(cardSuffix ?? '0000').slice(-4)}`,
  );
}

// --- Transaction kind classification (audit P0-10, owner P0-10b) ---
// Card payments are NOT refunds. Cash-back statement credits are NOT
// refunds either (spec FINAL A7: excluded from the budget by default).
// Patterns below are matched against the merchant/name string as Plaid
// or the alert supplies it (matching is case-insensitive).
//
// EXACT PATTERNS (do not widen silently — widening reclassifies money):
// Transfers between the household's own accounts are NOT spending and
// NOT refunds (delta3): an internal transfer out to savings must not
// count toward weekly spending, and one in must not net as a refund.
// The signal is the merchant text; it is checked FIRST, before the
// payment/cashback/category rules, so it applies to both classifyKind
// and classifyMerchantOnly. Only INTERNAL transfers match — a transfer
// to another person keeps its charge/refund kind (admin reclassify
// covers those cases individually).
export const TRANSFER_PATTERN = /INTERNAL TRANSFER/i;
// Refund-classification fix (Nov 5, 2026): checking-account inflows
// were labelled 'refund' by the sign fallback. A check deposit is
// income, and a payment credit (EPAYMENT / PAYMENT: CREDIT / / PAYMENT)
// is a card payment — neither is a refund.
export const DEPOSIT_PATTERN = /CHECK DEPOSIT|MOBILE DEPOSIT|\bDEPOSIT\b/i;
export const PAYMENT_PATTERN = /MOBILE PAYMENT|PAYMENT - THANK YOU|CARD PAYMENT|PAYMENT\s*:\s*CREDIT|PAYMENT CREDIT|\/ ?PAYMENT|EPAYMENT|E-PAYMENT|ACH PAYMENT/i;
export const CASHBACK_PATTERN = /CASH BACK|CASHBACK|REWARD/i;
// Charity auto-detect (Nov 8, 2026, P1-NEW1 — owner-reported gap: no
// donation was ever picked up automatically, and no Action could mark
// one). CONSERVATIVE list, owner confirmation pending before launch:
// explicit charity words plus the household's own known charity
// merchants (KEREN HATZEDAKA, TOIREMORG CHARITY, COLEL CHABAD). Only
// money-OUT rows (positive amounts) match — a negative charity-named
// row is a refund of a gift and keeps the sign fallback. Classifying a
// row as 'charity' only moves it out of weekly spending (it counts as
// Given); it does NOT accrue charity — only admin-called
// record_charity_income accrues (R13). Do NOT widen this list silently.
export const CHARITY_PATTERN = /\b(CHARITY|DONATION|DONATE|TZEDAKA|TZEDAKAH|KEREN|CHABAD|TOIREMORG|COLEL)\b/i;

// Plaid personal_finance_category values observed for card payments.
// These are fields Plaid already returns on each /transactions/sync
// entry (personal_finance_category.primary / .detailed, and the legacy
// category[] array); no new Plaid field is invented here. If Plaid does
// not populate them for a given transaction, the merchant-name fallback
// below governs.
function plaidCategoryIndicatesCardPayment(tx: Record<string, unknown>): boolean {
  const pfc = tx.personal_finance_category as
    | { primary?: unknown; detailed?: unknown }
    | undefined;
  const primary = String(pfc?.primary ?? '').toUpperCase();
  const detailed = String(pfc?.detailed ?? '').toUpperCase();
  if (detailed.includes('CREDIT_CARD_PAYMENT')) return true;
  if (primary === 'LOAN_PAYMENTS' && detailed.includes('CREDIT_CARD')) return true;
  const legacy = tx.category;
  if (Array.isArray(legacy)) {
    const joined = legacy.map((c) => String(c)).join(' ').toUpperCase();
    if (joined.includes('CREDIT CARD PAYMENT')) return true;
  }
  return false;
}

export type TxKind = 'charge' | 'refund' | 'payment' | 'cashback' | 'fund_charge' | 'transfer' | 'income' | 'charity' | 'expense';

// Classification order matters: the internal-transfer check comes FIRST,
// then payment and cashback are checked BEFORE the sign-based refund
// fallback, because both surface as negative Plaid amounts. A real
// refund (e.g. an Amazon return) matches none of these patterns and
// keeps kind='refund'.
export function classifyKind(
  tx: Record<string, unknown>,
  merchantName: string,
  signedAmountCents: number,
  accountType?: string,
): TxKind {
  const name = String(merchantName ?? '');
  if (TRANSFER_PATTERN.test(name)) return 'transfer';
  // Deposit and payment phrases are checked BEFORE the sign-based
  // refund fallback, and only for negative amounts (a positive
  // DEPOSIT, e.g. a security-deposit charge, must not become income).
  if (signedAmountCents < 0 && DEPOSIT_PATTERN.test(name)) return 'income';
  if (plaidCategoryIndicatesCardPayment(tx)) return 'payment';
  if (PAYMENT_PATTERN.test(name)) return 'payment';
  if (CASHBACK_PATTERN.test(name)) return 'cashback';
  // P1-NEW1 (Nov 8, 2026): charity auto-detect, money-out only, after
  // payment/cashback so a "PAYMENT - THANK YOU" from a charity-named
  // merchant still counts as a payment, not a gift.
  if (signedAmountCents > 0 && CHARITY_PATTERN.test(name)) return 'charity';
  // A depository-account inflow with no refund signal is money
  // received, not a purchase refund. A genuine debit-card return is
  // the exception: the admin reclassifies that one row to 'refund'
  // in the UI (reclassify_transaction). accountType is Plaid's
  // acc.type ('depository' | 'credit' | ...); undefined keeps the
  // old behaviour for callers that carry no account (Gmail/CSV).
  if (signedAmountCents < 0 && accountType === 'depository') return 'income';
  return signedAmountCents < 0 ? 'refund' : 'charge';
}

// Merchant-name-only classification, for sources (e.g. Gmail alerts)
// that carry no Plaid category object.
export function classifyMerchantOnly(merchantName: string, signedAmountCents: number, accountType?: string): TxKind {
  return classifyKind({}, merchantName, signedAmountCents, accountType);
}

// --- Plaid payee resolution (Dec 2, 2026 — Tidewater $160) -------------
// Some transfers arrive from Plaid with only a generic description
// ("ONLINE TRANSFER / PAYMENT: DEBIT", merchant_name null) — the payee
// is invisible in the name, so the row cannot be ruled or classified
// by who it is. Plaid carries payee information on OTHER fields of
// the same payload; this resolver reads them, ONLY when the derived
// merchant name is generic, and ONLY when a field actually names
// someone. No-guess rules (owner: a wrong payee is worse than a
// generic name):
//   * no payee anywhere -> null (today's generic handling, unchanged);
//   * a low/medium-confidence counterparty -> ignored;
//   * two counterparties disagreeing at equal confidence -> null;
//   * a counterparty whose own name is generic -> ignored.
// Resolution order (first hit wins):
//   0. the OTHER name field — merchant_name is preferred today, but
//      when it is generic and tx.name is specific, the name wins
//      (it is Plaid's raw bank description, often more specific);
//   a. payment_meta.payee (inter-bank transfers; null otherwise);
//   b. top counterparty by confidence (VERY_HIGH > HIGH), preferring
//      type merchant / financial_institution on ties;
//   c. a payee token in original_description after "PL*" (the bank's
//      own paid-to marker, e.g. "PL*TidewaterProp"). Only requested
//      when the sync asks for it (options.include_original_description).
// The resolver never runs on a non-generic name, so ordinary merchants
// are untouched. P2P detection is unaffected: it reads the RAW
// name/merchant_name before this runs (plaid-sync), and a person-like
// resolved name still reaches the Layer-2 review queue via
// plaidCategoryIndicatesTransfer + isPersonLikeMerchant.
// Settled Dec 2, 2026 by a read-only re-fetch of the Tidewater row:
// NO Plaid field carries its payee (name = merchant_name = the
// generic string, counterparties [], payment_meta all null,
// original_description identical to name) — that row stays generic.
// The resolver exists so the NEXT such transfer resolves when Plaid
// does carry the payee.
export type PayeeSource = 'name' | 'payment_meta.payee' | 'counterparty' | 'original_description';
export type PayeeResolution = { name: string; source: PayeeSource } | null;

// Words that make up a generic transfer description and nothing else.
// A name is generic only when it carries a transfer word AND every
// word in it is one of these — "TIDEWATER PROPERTY MANAGEMENT" keeps
// its words, "INTERNAL TRANSFER CREDIT: SAVINGS" keeps SAVINGS, and
// "PAYMENT - THANK YOU" keeps THANK YOU.
const GENERIC_TRANSFER_WORD = /\b(TRANSFER|TRANSFERS|XFER|PAYMENT|PAYMENTS|ACH|WIRE|EFT)\b/i;
const GENERIC_TRANSFER_STOPWORDS = new Set([
  'ONLINE', 'TRANSFER', 'TRANSFERS', 'XFER', 'PAYMENT', 'PAYMENTS',
  'DEBIT', 'CREDIT', 'ACH', 'ELECTRONIC', 'EFT', 'WIRE', 'FEE',
  'DOMESTIC', 'OUTGOING', 'INCOMING', 'INTERNAL', 'EXTERNAL', 'MOBILE',
  'FROM', 'TO', 'THE', 'A', 'AN', 'OF', 'FOR', 'AND', 'ON', 'BY',
]);

export function isGenericTransferName(name: string): boolean {
  const upper = normalizeMerchant(name);
  if (!upper) return false;
  if (!GENERIC_TRANSFER_WORD.test(upper)) return false;
  const words = upper.split(/[^A-Z0-9]+/).filter(Boolean);
  if (!words.length) return false;
  return words.every((w) => GENERIC_TRANSFER_STOPWORDS.has(w));
}

const COUNTERPARTY_CONFIDENCE: Record<string, number> = {
  VERY_HIGH: 3,
  HIGH: 2,
  MEDIUM: 1,
  LOW: 0,
};

function counterpartyTypeRank(type: unknown): number {
  const t = String(type ?? '').toLowerCase();
  return t === 'merchant' || t === 'financial_institution' ? 1 : 0;
}

function cleanPayeeName(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const name = value.trim().replace(/\s+/g, ' ');
  return name ? name : null;
}

export function resolvePlaidPayeeName(tx: Record<string, unknown>): PayeeResolution {
  const merchantName = cleanPayeeName(tx.merchant_name);
  const rawName = cleanPayeeName(tx.name);
  const primary = merchantName ?? rawName ?? '';
  if (!primary || !isGenericTransferName(primary)) return null;

  // (0) The other name field, when it is specific.
  const other = merchantName ? rawName : null;
  if (other && !isGenericTransferName(other)) return { name: other, source: 'name' };

  // (a) payment_meta.payee — inter-bank transfers only.
  const pm = tx.payment_meta as { payee?: unknown } | undefined;
  const metaPayee = cleanPayeeName(pm?.payee);
  if (metaPayee && !isGenericTransferName(metaPayee)) {
    return { name: metaPayee, source: 'payment_meta.payee' };
  }

  // (b) Top counterparty: highest confidence, merchant /
  // financial_institution preferred on ties; HIGH or VERY_HIGH only.
  // Equal-confidence disagreement (two different names) -> null.
  const counterparties = Array.isArray(tx.counterparties) ? tx.counterparties : [];
  const candidates = counterparties
    .map((c) => {
      const rec = c as { name?: unknown; type?: unknown; confidence_level?: unknown };
      return {
        name: cleanPayeeName(rec?.name),
        confidence: COUNTERPARTY_CONFIDENCE[String(rec?.confidence_level ?? '').toUpperCase()] ?? 0,
        typeRank: counterpartyTypeRank(rec?.type),
      };
    })
    .filter((c) => c.name && !isGenericTransferName(c.name));
  if (candidates.length) {
    candidates.sort((a, b) => (b.confidence - a.confidence) || (b.typeRank - a.typeRank));
    const best = candidates[0];
    if (best.confidence >= 2) {
      const disagree = candidates.some(
        (c) => c.confidence === best.confidence
          && normalizeMerchant(c.name!) !== normalizeMerchant(best.name!),
      );
      if (!disagree) return { name: best.name!, source: 'counterparty' };
    }
  }

  // (c) A payee token in the bank's raw description after "PL*".
  // Single compressed token, no spaces ("PL*TidewaterProp") — a
  // trailing reference number is never swallowed into the name.
  const original = typeof tx.original_description === 'string' ? tx.original_description : '';
  const plMatch = original.match(/\bPL\*\s*([A-Za-z0-9][A-Za-z0-9&'’\-]{0,40})/);
  if (plMatch) {
    const token = plMatch[1].replace(/[.,;:\-]+$/, '').trim();
    if (token && !isGenericTransferName(token)) {
      return { name: token, source: 'original_description' };
    }
  }

  return null;
}

// --- P2P payment-method detection (owner, Nov 29, 2026) ---
// A P2P payment is tagged by its payment METHOD (Zelle / PayPal /
// Venmo / Cash App), detected from the RAW bank description at
// ingestion — Plaid's tx.name (the raw description) and
// tx.merchant_name — BEFORE the merchant name is cleaned by rules.
// The raw description is the only place the method survives:
// Plaid's merchant_name is already clean ("CHONI MARASOW" carries
// no Zelle marker) and the raw description is not stored anywhere
// else, so a name-only match (what the app does, commit 58ae360)
// misses clean-name P2P rows. The detected slug is stored in
// transactions.p2p_method (supabase/add-p2p-method-column.sql).
// The tag is independent of kind: a P2P payment keeps its method
// when reclassified (charge / income / excluded), so the icon and
// the P2P filter key off the method, never off the kind.
// Matching mirrors the app-side MerchantKeywordMatch (Swift):
// word-boundary, case-insensitive, longest keyword wins. A keyword
// matches only when the character before it (if any) and after it
// (if any) is not a letter or digit — so "zelle" does NOT match
// "HAZELLE BAKERY". 'cash app' and 'cashapp' both map to the
// 'cash_app' slug (spaced and one-word spellings in bank
// descriptions). Only methods that really show up in bank
// descriptions are here — no detector is invented for a method
// that does not appear that way.
export type P2PMethod = 'zelle' | 'paypal' | 'venmo' | 'cash_app';

const P2P_KEYWORDS: Array<{ keyword: string; method: P2PMethod }> = [
  { keyword: 'zelle', method: 'zelle' },
  // TD Bank's abbreviation (Dec 26, 2026): "ZEL TO CHAI FRIEDMAN"
  // sat undetected on 48 live rows. TO/FROM required — a bare
  // "zel" is a name, not a method.
  { keyword: 'zel to', method: 'zelle' },
  { keyword: 'zel from', method: 'zelle' },
  { keyword: 'paypal', method: 'paypal' },
  { keyword: 'venmo', method: 'venmo' },
  { keyword: 'cash app', method: 'cash_app' },
  { keyword: 'cashapp', method: 'cash_app' },
];

function p2pKeywordMatches(keyword: string, lowerText: string): boolean {
  const key = keyword.toLowerCase();
  if (!key) return false;
  const isWordChar = (ch: string): boolean =>
    (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9');
  let from = 0;
  while (true) {
    const idx = lowerText.indexOf(key, from);
    if (idx < 0) return false;
    const before = idx === 0 ? '' : lowerText[idx - 1];
    const afterIdx = idx + key.length;
    const after = afterIdx >= lowerText.length ? '' : lowerText[afterIdx];
    if ((!before || !isWordChar(before)) && (!after || !isWordChar(after))) return true;
    from = idx + 1;
  }
}

export function detectP2PMethod(rawText: string | null | undefined): P2PMethod | null {
  const text = String(rawText ?? '').toLowerCase();
  if (!text) return null;
  let best: { keyword: string; method: P2PMethod } | null = null;
  for (const entry of P2P_KEYWORDS) {
    if (!p2pKeywordMatches(entry.keyword, text)) continue;
    if (!best || entry.keyword.length > best.keyword.length) best = entry;
  }
  return best ? best.method : null;
}

// Detect the method from EVERY raw Plaid field that can carry it
// (owner, Dec 26, 2026): tx.name / merchant_name are often
// already clean ("FAMILY INVESTMENT TRUST LLC") while the bank's
// own description — "Zelle Payment To Abba ..." in the TD Bank
// app — survives only in original_description (requested via
// include_original_description) or payment_meta / counterparties.
// Scanning only name+merchant_name missed that row entirely.
// Keyword detection only; no field here can invent a method.
export function detectP2PMethodFromPlaidTx(
  tx: Record<string, unknown>,
): P2PMethod | null {
  const parts: string[] = [
    String(tx.name ?? ''),
    String(tx.merchant_name ?? ''),
    String(tx.original_description ?? ''),
  ];
  const meta = tx.payment_meta as Record<string, unknown> | null | undefined;
  if (meta && typeof meta === 'object') {
    for (const key of ['payee', 'payer', 'by_order_of', 'payment_method', 'reference_number']) {
      const value = meta[key];
      if (typeof value === 'string') parts.push(value);
    }
  }
  const counterparties = Array.isArray(tx.counterparties) ? tx.counterparties : [];
  for (const entry of counterparties) {
    const rec = entry as Record<string, unknown> | null;
    if (rec && typeof rec.name === 'string') parts.push(rec.name);
  }
  return detectP2PMethod(parts.join(' '));
}

// The raw bank descriptor to preserve on the row
// (transactions.plaid_raw_name, provenance): original_description
// is the bank's own words ("Zelle Payment To Abba ...") and is
// the only place the method survives when tx.name /
// merchant_name arrive clean — discarding it made the Dec 26
// Family Investment row untraceable. Prefer it; fall back to
// tx.name. Display merchant stays the clean name; this is
// provenance only, never shown as the merchant.
export function rawDescriptorForPlaidTx(
  tx: Record<string, unknown>,
): string | null {
  const original = String(tx.original_description ?? '').trim();
  if (original) return original.slice(0, 200);
  const name = String(tx.name ?? '').trim();
  return name ? name.slice(0, 200) : null;
}

// --- P2P review queue (owner, Nov 30, 2026 — layer 2) ---
// A payment gets flagged for a human tap only when the bank's raw
// name carries no P2P word AND no rule teaches one. Two signals,
// both required:
//   * Plaid's personal_finance_category says TRANSFER_OUT — a
//     transfer, not a purchase. This is the primary gate: "ROYAL
//     FARMS" is two words and a business, but its category is a
//     purchase, so it is never flagged. (Plaid's taxonomy puts
//     person-to-person payments under TRANSFER_OUT; the category is
//     read at ingest, where the full Plaid record is in hand.)
//   * The merchant name is person-like (isPersonLikeMerchant).
// Either signal alone is not enough, and the flag NEVER auto-tags:
// a business named like a person ("HAZELLE BAKERY") is answered
// "Not P2P" once and never asked again. The human's tap is the
// truth; the queue only narrows what the human has to look at.
export function plaidCategoryIndicatesTransfer(tx: Record<string, unknown>): boolean {
  const pfc = tx.personal_finance_category as
    | { primary?: unknown; detailed?: unknown }
    | undefined;
  const primary = String(pfc?.primary ?? '').toUpperCase();
  const detailed = String(pfc?.detailed ?? '').toUpperCase();
  if (primary === 'TRANSFER_OUT' || detailed.includes('TRANSFER_OUT')) return true;
  const legacy = tx.category;
  if (Array.isArray(legacy)) {
    for (const c of legacy) {
      const s = String(c).toUpperCase();
      if (s === 'TRANSFER' || s.includes('PERSON TO PERSON')) return true;
    }
  }
  return false;
}

// Words that mark a name as a business, not a person. Deliberately
// a modest list — the transfer category above is the real filter;
// this only keeps obvious businesses out of the queue's wording.
const PERSON_BUSINESS_WORDS = new Set([
  'THE', 'A', 'AN', 'LLC', 'INC', 'CORP', 'CO', 'LTD', 'COMPANY',
  'MARKET', 'STORE', 'SHOP', 'CAFE', 'BAKERY', 'RESTAURANT', 'PIZZA',
  'FOODS', 'FOOD', 'PHARMACY', 'BANK', 'PLUMBING', 'ELECTRIC',
  'FARMS', 'RACK', 'KIDSWEAR', 'TIMEPIECE', 'JEWELERS', 'SALON',
  'BARBER', 'CLEANERS', 'MOTORS', 'AUTO', 'REALTY', 'DENTAL',
  'MEDICAL', 'GROUP', 'HOLDINGS', 'SERVICES', 'SUPPLY', 'OUTLET',
  'MALL', 'HOTEL', 'MOTEL', 'INN', 'STUDIO', 'FITNESS', 'GYM',
  'SCHOOL', 'CHURCH', 'SYNAGOGUE', 'CENTER', 'CENTRE', 'CLUB',
]);

export function isPersonLikeMerchant(name: string): boolean {
  const key = merchantRuleKey(name);
  if (!key) return false;
  if (CHARITY_PATTERN.test(key) || isToiremorgMerchant(name)) return false;
  const words = key.split(' ');
  if (words.length < 2 || words.length > 3) return false;
  for (const w of words) {
    if (w.length < 2) return false;
    if (!/^[A-Z][A-Z'’\-]*$/.test(w)) return false;
    if (PERSON_BUSINESS_WORDS.has(w)) return false;
  }
  return true;
}

// Insert one open P2P review item (best-effort; never throws). The
// partial unique index keeps one open item per transaction, so
// re-deliveries are no-ops, and a missing table (SQL not yet
// applied) fails silently instead of failing the sync.
export async function flagP2PReviewItem(
  supabaseAdmin: SupaAdmin,
  householdId: string,
  transactionId: string,
): Promise<void> {
  try {
    await supabaseAdmin.from('p2p_review_items').insert({
      household_id: householdId,
      transaction_id: transactionId,
    });
  } catch {
    // Best-effort: never fails the sync.
  }
}

// Constant-time byte comparison: no early exit, no .every() shortcut.
// Returns false on length mismatch after still scanning the longer input
// length worth of work is NOT possible without both buffers, so length
// mismatch returns false immediately — lengths of HMAC hex strings are
// not secret (both are fixed 64 hex chars for SHA-256 when well-formed);
// the timing-critical path is the byte loop below.
export function timingSafeEqualHex(aHex: string, bHex: string): boolean {
  if (aHex.length !== bHex.length) return false;
  let diff = 0;
  for (let i = 0; i < aHex.length; i++) {
    diff |= aHex.charCodeAt(i) ^ bHex.charCodeAt(i);
  }
  return diff === 0;
}

export async function hmacSha256Hex(secret: string, message: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const mac = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(message));
  return [...new Uint8Array(mac)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

// --- Merchant rules (build 30, Nov 15, 2026) ---
// Household-scoped teachable renames: `merchant_rules` maps a
// normalized pattern to a clean display name plus an optional fixed
// kind. Rules apply at ingestion (before the hash is computed, so a
// bank row and its email alert hash identically) and via the
// rename/apply RPCs in supabase/merchant-rules.sql (which recompute
// dedupe_hash for renamed rows). Matching is deliberately strict —
// normalized exact / includes / squashed-exact only, never fuzzy:
// (Build 34: 'prefix' became 'includes' — the name must CONTAIN
// the pattern anywhere, not only start with it.)
// (Build 39: Includes squashes BOTH sides before the substring
// check — case- and whitespace-insensitive, letters in order.)
// a rule must never rename a merchant it was not taught.
//   key    = UPPER, trimmed, whitespace collapsed, leading
//            non-alphanumeric bank artifacts stripped ('=TENYAD...'
//            -> 'TENYAD...').
//   squash = key with ALL non-alphanumerics removed, so
//            'TENYADKALLAHGEMACH' matches 'TENYAD KALLAH GEMACH'.
// Priority: exact-key match beats includes, which beats squash-exact;
// within a tier a scoped rule (non-empty scope_suffixes matching this
// card) beats an unscoped rule (M-P13, Dec 3, 2026 — same rule as
// supabase/merchant-rule-scope.sql and the app's client matcher:
// match tier, then scope tier, then pattern length, then earliest
// rule); within a tier and scope the longest pattern wins, then the
// earliest rule. Display names are stored UPPER, like every
// transactions.merchant value; clients title-case on render (as
// they already do).
// Fixed kinds: a rule's fixed kind auto-applies to matching NEW
// transactions (and to rows a rename applies to) — EXCEPT the sign
// guard below: a money-out kind (charge/charity/fund_charge/
// expense) never overrides a money-in (negative) row, and a
// money-in kind (refund/payment/cashback/income) never overrides
// a money-out row. A refund of a gift keeps the classifier's
// kind. 'transfer' applies to either sign.

export function merchantRuleKey(name: string): string {
  // Readable-name cleaning first (Dec 20, 2026): a rule taught on
  // "CASH APP*MOTTI BROOK" or "APLPAY CHARIDY ..." and a row
  // stored cleaned (MOTTI BROOK / CHARIDY ...) key identically,
  // and vice versa. SQL merchant_rule_key mirrors the prefix
  // half (supabase/merchant-aplpay-readable-names.sql); the app
  // mirror is MerchantDisplayName.key.
  return readableMerchantName(name).replace(/^[^A-Z0-9]+/, '');
}

export function merchantRuleSquash(name: string): string {
  return merchantRuleKey(name).replace(/[^A-Z0-9]/g, '');
}

export type MerchantRule = {
  pattern_key: string;
  pattern_squash: string;
  // 'prefix' is the pre-migration value (build 34) — read as
  // 'includes' below until the migration lands.
  match_type: 'exact' | 'includes' | 'prefix';
  display_name: string;
  fixed_kind?: string | null;
  // P2P method the merchant is always paid by (owner, Nov 30, 2026):
  // the fallback when the bank's raw name carries no P2P word —
  // Plaid strips the marker from some descriptions (Amex checking
  // Zelle arrives as just "ELLA SELLEI"), so the rule is the only
  // memory. Null = no taught method.
  p2p_method?: string | null;
  // Per-account scope (Dec 1, 2026): null/empty = applies to all
  // accounts (today's behaviour); otherwise only transactions
  // whose card suffix is in the list.
  scope_suffixes?: string[] | null;
  // Expense frequency (Dec 1, 2026): the frequency a Counts-as ->
  // Expense rule stamps on its RecurringExpense; null = monthly
  // backstop. Only meaningful when fixed_kind is 'expense'.
  expense_frequency?: string | null;
  created_at?: string;
};

const MONEY_OUT_KINDS = new Set(['charge', 'charity', 'fund_charge', 'expense']);
const MONEY_IN_KINDS = new Set(['refund', 'payment', 'cashback', 'income']);

export function fixedKindApplies(fixedKind: string | null | undefined, amountCents: number): boolean {
  if (!fixedKind) return false;
  if (amountCents > 0 && MONEY_IN_KINDS.has(fixedKind)) return false;
  if (amountCents < 0 && MONEY_OUT_KINDS.has(fixedKind)) return false;
  return true;
}

// Per-account scope (Dec 1, 2026): an unscoped rule (null or empty
// scope_suffixes) applies to every account. A scoped rule applies
// only when the transaction's card suffix is in the list — an
// unknown suffix ('0000', or no suffix supplied) never matches a
// scoped rule, so a scoped rule can never rename a transaction on
// a card it was not taught for. Mirrors the scope filter in
// supabase/merchant-rule-scope.sql — keep the two in step.
export function ruleScopeApplies(rule: MerchantRule, cardSuffix?: string | null): boolean {
  const scope = rule.scope_suffixes;
  if (!scope || scope.length === 0) return true;
  const suffix = String(cardSuffix ?? '0000').slice(-4);
  return scope.some((s) => String(s).slice(-4) === suffix);
}

export function matchMerchantRule(
  rules: MerchantRule[],
  merchant: string,
  cardSuffix?: string | null,
): MerchantRule | null {
  const key = merchantRuleKey(merchant);
  const squash = merchantRuleSquash(merchant);
  if (!key) return null;
  let best: MerchantRule | null = null;
  let bestTier = 99;
  let bestScoped = false;
  let bestLen = -1;
  for (const r of rules ?? []) {
    if (!ruleScopeApplies(r, cardSuffix)) continue;
    const pk = merchantRuleKey(r.pattern_key);
    if (!pk) continue;
    let tier = -1;
    if (pk === key) tier = 0;
    else if ((r.match_type === 'includes' || r.match_type === 'prefix') && squash.includes(merchantRuleSquash(pk))) tier = 1;
    else if (r.pattern_squash && merchantRuleSquash(r.pattern_key) === squash) tier = 2;
    else if (merchantRuleSquash(r.pattern_key) === squash) tier = 2;
    if (tier < 0) continue;
    // M-P13 (Dec 3, 2026): scoped beats unscoped within a tier.
    // ruleScopeApplies above already guarantees a scoped rule here
    // matches this card, so `scoped` only distinguishes scoped vs
    // unscoped — it never lets a scoped rule win on another card.
    // Length still breaks ties within the same tier + scope; a
    // length tie keeps the earliest rule (callers load created_at
    // ascending), matching the SQL created_at asc tie-break.
    const scoped = !!(r.scope_suffixes && r.scope_suffixes.length > 0);
    if (
      tier < bestTier ||
      (tier === bestTier && scoped && !bestScoped) ||
      (tier === bestTier && scoped === bestScoped && pk.length > bestLen)
    ) {
      best = r;
      bestTier = tier;
      bestScoped = scoped;
      bestLen = pk.length;
    }
  }
  return best;
}

// Apply the best matching rule to a merchant name. Returns the
// display merchant (normalized UPPER), a kind override (null
// when the rule has no fixed kind or the sign guard blocks it),
// a P2P method override (null when the rule teaches none —
// the method has no sign guard: a Zelle payment can be a charge
// or income, and the tag is a payment-method field, not a kind),
// and p2pTaught (true when the rule teaches ANY P2P answer,
// including 'not_p2p'). 'not_p2p' is a taught answer, not a
// method: it means "never a P2P payment — stop flagging". It is
// never stored on a transaction (their CHECK allows only the 4
// slugs), so it maps to null here while p2pTaught stays true.
// expenseFrequency (Dec 1, 2026): the rule's expense_frequency,
// returned only when the kind override actually stamps 'expense'
// (never on a sign-guard block); the ingest caller passes it to
// ensure_rule_expense_for_transaction so the single
// RecurringExpense for the merchant carries the picked frequency.
export function applyMerchantRuleToMerchant(
  rules: MerchantRule[],
  merchant: string,
  amountCents: number,
  cardSuffix?: string | null,
): { merchant: string; kindOverride: string | null; p2pMethod: string | null; p2pTaught: boolean; expenseFrequency: string | null } {
  const rule = matchMerchantRule(rules, merchant, cardSuffix);
  // No rule: the merchant is stored cleaned (readableMerchantName
  // strips APLPAY / P2P wrappers), so the method must be detected
  // from the name as it arrived, before cleaning — otherwise a
  // "CASH APP*MOTTI BROOK" email row would store MOTTI BROOK with
  // no Cash App marker and lose its method/icon. Plaid already
  // detects from the raw description; this covers gmail-poll /
  // ingest-amex-alert, which only had the rule fallback.
  if (!rule) return { merchant: normalizeMerchant(merchant), kindOverride: null, p2pMethod: detectP2PMethod(merchant), p2pTaught: false, expenseFrequency: null };
  const kindOverride = fixedKindApplies(rule.fixed_kind ?? null, amountCents)
    ? String(rule.fixed_kind)
    : null;
  const taughtMethod = rule.p2p_method ?? null;
  return {
    merchant: normalizeMerchant(rule.display_name),
    kindOverride,
    // A taught method (or taught 'not_p2p') always wins; with no
    // taught answer, detect from the arriving name as above.
    p2pMethod: taughtMethod === 'not_p2p' ? null : (taughtMethod ?? detectP2PMethod(merchant)),
    p2pTaught: taughtMethod !== null,
    expenseFrequency: kindOverride === 'expense' ? (rule.expense_frequency ?? null) : null,
  };
}

// Best-effort rule load for one household (ingestion path). Never
// throws: on any error the caller proceeds with no rules, i.e. the
// pre-rules behaviour.
export async function loadMerchantRules(
  supabaseAdmin: SupaAdmin,
  householdId: string,
): Promise<MerchantRule[]> {
  try {
    const { data, error } = await supabaseAdmin.from('merchant_rules')
      .select('pattern_key, pattern_squash, match_type, display_name, fixed_kind, p2p_method, scope_suffixes, expense_frequency, created_at')
      .eq('household_id', householdId)
      .order('created_at', { ascending: true });
    if (error || !data) return [];
    return data as MerchantRule[];
  } catch {
    return [];
  }
}

// --- Email source set (build 44, item 4; multi-bank Nov 26, 2026) ---
// The merge paths below used to hardcode source 'amex_alert'. The
// set is the single place that knows which transaction sources are
// email alerts; adding a bank means adding its source here (and a
// parser in gmail-parse.ts) — no other merge code changes.
// Amex (Large Purchase alerts) plus the nine banks parsed by
// parseBankAlertText in gmail-parse.ts. Verification status lives
// with the parser: Chase / BofA / Capital One / Citi bodies were
// verified live; Wells Fargo / US Bank / Discover rest on
// user-posted screenshots; PNC / TD have NO confirmed purchase
// template and rely on the generic rules only. Adding a bank's
// source here makes its rows claimable by the Plaid hash match and
// eligible for the bank+email auto-merge, exactly like Amex rows.
export const EMAIL_SOURCES = ['amex_alert', 'chase_alert', 'bofa_alert', 'wellsfargo_alert', 'citi_alert', 'capitalone_alert', 'discover_alert', 'usbank_alert', 'pnc_alert', 'td_alert'] as const;
export function isEmailSource(source: string): boolean {
  return (EMAIL_SOURCES as readonly string[]).includes(source);
}

// --- Bank+Email auto-merge eligibility (build 30, task I) ---
// The approved provisional-merge take: a bank row and an email row
// for the SAME purchase merge automatically — bank row kept, email
// row merged away, no manual review. Conservative by design: ALL
// of these must hold, or the pair stays for manual review.
//   * bank source 'plaid', email source in EMAIL_SOURCES (NEVER two
//     bank rows, NEVER two email rows);
//   * same household, same signed amount, same kind;
//   * dates within 2 days (either direction);
//   * card suffix equal, or either side '0000' (unknown, not a
//     different card — the same rule as plaid-sync step 3b);
//   * neither row already excluded;
//   * merchant names related: identical, one contains the other,
//     a confirmed alias pair, or both map to the same rule display
//     name (the merchant-string gap that used to defeat the hash);
//   * NEVER a TOIREMORG pair (owner ruling Nov 3: the $2 bank
//     "TOIREMORG" and $2 email "TOIREMORG CHARITY" rows are TWO
//     real gifts, not a duplicate) — checked on both spellings.
// `resolvedPair` is true when a duplicate_candidates row already
// links the pair in ANY status: a pair the owner already resolved
// as Separate is never auto-merged, and an already-merged pair is
// never merged twice.

export function isToiremorgMerchant(merchant: string): boolean {
  return normalizeMerchant(merchant).includes('TOIREMORG');
}

export type MergeRow = {
  id: string;
  household_id?: string;
  merchant: string;
  source: string;
  date: string;
  amount_cents: number;
  card_suffix: string;
  kind?: string;
  excluded?: boolean | null;
  state?: string | null;
};

export function daysBetweenDates(a: string, b: string): number | null {
  const ta = Date.parse(`${a}T00:00:00Z`);
  const tb = Date.parse(`${b}T00:00:00Z`);
  if (!Number.isFinite(ta) || !Number.isFinite(tb)) return null;
  return Math.abs(Math.round((ta - tb) / 86400000));
}

export function addDaysToDate(dateStr: string, days: number): string {
  const t = Date.parse(`${dateStr}T00:00:00Z`);
  if (!Number.isFinite(t)) return dateStr;
  return new Date(t + days * 86400000).toISOString().slice(0, 10);
}

export function autoMergeEligible(
  bankRow: MergeRow,
  emailRow: MergeRow,
  opts: {
    aliases?: Array<{ name_a: string; name_b: string }>;
    rules?: MerchantRule[];
    resolvedPair?: boolean;
  } = {},
): { eligible: boolean; reason: string } {
  if (bankRow.source !== 'plaid') return { eligible: false, reason: 'bank row is not plaid' };
  if (!isEmailSource(emailRow.source)) return { eligible: false, reason: 'email row is not an email source' };
  if (opts.resolvedPair) return { eligible: false, reason: 'pair already resolved' };
  if (bankRow.household_id && emailRow.household_id && bankRow.household_id !== emailRow.household_id) {
    return { eligible: false, reason: 'different households' };
  }
  if (bankRow.amount_cents !== emailRow.amount_cents) return { eligible: false, reason: 'amount differs' };
  if (bankRow.kind && emailRow.kind && bankRow.kind !== emailRow.kind) {
    return { eligible: false, reason: 'kind differs' };
  }
  const gap = daysBetweenDates(bankRow.date, emailRow.date);
  if (gap === null) return { eligible: false, reason: 'bad date' };
  if (gap > 2) return { eligible: false, reason: 'dates more than 2 days apart' };
  const bs = String(bankRow.card_suffix ?? '0000');
  const es = String(emailRow.card_suffix ?? '0000');
  if (bs !== es && bs !== '0000' && es !== '0000') {
    return { eligible: false, reason: 'card suffix differs' };
  }
  if (bankRow.excluded === true || bankRow.state === 'excluded') {
    return { eligible: false, reason: 'bank row excluded' };
  }
  if (emailRow.excluded === true || emailRow.state === 'excluded') {
    return { eligible: false, reason: 'email row excluded' };
  }
  if (isToiremorgMerchant(bankRow.merchant) || isToiremorgMerchant(emailRow.merchant)) {
    return { eligible: false, reason: 'toiremorg pair never auto-merges' };
  }
  const nb = merchantRuleSquash(bankRow.merchant);
  const ne = merchantRuleSquash(emailRow.merchant);
  let related = nb === ne || merchantsRelated(bankRow.merchant, emailRow.merchant);
  if (!related) {
    for (const a of opts.aliases ?? []) {
      const x = merchantRuleSquash(a.name_a);
      const y = merchantRuleSquash(a.name_b);
      if ((x === nb && y === ne) || (x === ne && y === nb)) { related = true; break; }
    }
  }
  if (!related && opts.rules) {
    const rb = matchMerchantRule(opts.rules, bankRow.merchant, bankRow.card_suffix);
    const re = matchMerchantRule(opts.rules, emailRow.merchant, emailRow.card_suffix);
    if (rb && re && normalizeMerchant(rb.display_name) === normalizeMerchant(re.display_name)) related = true;
  }
  if (!related) return { eligible: false, reason: 'merchants not related' };
  return { eligible: true, reason: 'ok' };
}

// Bank-first guard, widened (build 30): when an email alert
// arrives, skip the insert when a Plaid row already covers the
// purchase — same amount + same card (or unknown suffix) + date
// within 2 days + merchant-related (exact hash is the special case
// where all of those are equalities). Returns the covering bank row
// or null. Pure-DB-query half lives here so the callers
// (gmail-poll, ingest-amex-alert) share it; the TOIREMORG and
// kind checks run through autoMergeEligible, so a TOIREMORG alert
// is never swallowed by this guard.
export async function findCoveringBankRow(
  supabaseAdmin: SupaAdmin,
  householdId: string,
  alert: { merchant: string; date: string; amount_cents: number; card_suffix: string; kind?: string },
  opts: {
    aliases?: Array<{ name_a: string; name_b: string }>;
    rules?: MerchantRule[];
  } = {},
): Promise<MergeRow | null> {
  try {
    const { data: rows } = await supabaseAdmin.from('transactions')
      .select('id, household_id, merchant, source, date, amount_cents, card_suffix, kind, excluded, state')
      .eq('household_id', householdId)
      .eq('source', 'plaid')
      .eq('amount_cents', alert.amount_cents)
      .gte('date', addDaysToDate(alert.date, -2))
      .lte('date', addDaysToDate(alert.date, 2))
      .limit(20);
    const emailLike: MergeRow = {
      id: '', household_id: householdId, merchant: alert.merchant,
      source: EMAIL_SOURCES[0], date: alert.date, amount_cents: alert.amount_cents,
      card_suffix: alert.card_suffix, kind: alert.kind,
    };
    for (const row of rows ?? []) {
      const bank = row as MergeRow;
      if (autoMergeEligible(bank, emailLike, opts).eligible) return bank;
    }
    // Refund safety net (Dec 15, 2026 — AMAZON bank refund vs
    // AMERICANEXPRESS.COM email refund, same -$148.28/card/date):
    // merchant names can be entirely dissimilar when an issuer
    // alert names itself or a marketplace differently. A refund
    // alert is covered ONLY when exactly one live bank refund
    // matches exact amount + exact known card + kind refund +
    // date within 2 days. Ambiguity returns null: the email row
    // inserts and flagLookalikes pass 5 flags Review instead of
    // guessing which bank refund it duplicates.
    if (alert.kind === 'refund' && alert.amount_cents < 0 && alert.card_suffix !== '0000') {
      const candidates = (rows ?? []).filter((row) => {
        const bank = row as MergeRow;
        return bank.kind === 'refund' && bank.card_suffix === alert.card_suffix &&
          bank.excluded !== true && bank.state !== 'excluded' && bank.state !== 'reversed' &&
          !isToiremorgMerchant(bank.merchant) && !isToiremorgMerchant(alert.merchant);
      });
      if (candidates.length === 1) return candidates[0] as MergeRow;
    }
    return null;
  } catch {
    return null;
  }
}

// --- Same-source duplicate guard (build 58, owner Nov 22, 2026) ---
// The same alert ingested twice (two Gmail message ids, one
// purchase — the $44.96 Nov 22 and $10.59 Nov 21 Amazon pairs, both
// amex_alert, identical dedupe_hash, no bank row) used to insert a
// second row, because the only ingestion guards were the message-id
// dedupe (different message ids) and the bank-first guard (no bank
// row). A live row with this dedupe_hash already exists, so the
// alert adds nothing. Live = not excluded, not reversed. Fail-open:
// any error returns null (the insert proceeds; the backstop /
// cleanup catches it later) — a guard must never fail the poll.
// NOTE (trade-off, owner-decided): two genuinely identical
// purchases on the same day/card share a hash, so the second one's
// alert is also suppressed here. Its Plaid row still arrives via
// plaid-sync (bank rows are never blocked by this guard), so the
// money is still counted — only the email's early visibility is
// lost. TOIREMORG is unaffected: the bank and email gifts have
// different merchants, hence different hashes.
export async function findExistingSameHash(
  supabaseAdmin: SupaAdmin,
  householdId: string,
  dedupeHash: string,
): Promise<string | null> {
  try {
    const { data } = await supabaseAdmin.from('transactions')
      .select('id')
      .eq('household_id', householdId)
      .eq('dedupe_hash', dedupeHash)
      .eq('excluded', false)
      .neq('state', 'reversed')
      .neq('state', 'excluded')
      .limit(1);
    const rows = (data ?? []) as Array<{ id: string }>;
    return rows.length > 0 ? rows[0].id : null;
  } catch {
    return null;
  }
}

// --- Charity auto-accrual (build 44, item 5) ---
// Best-effort hook shared by plaid-sync, gmail-poll and
// ingest-amex-alert: after an income row lands, accrue charity at
// the household default rate via the service-role-only
// accrue_charity_for_transaction RPC
// (supabase/charity-auto-accrue.sql). Build 58 (owner, Nov 22,
// 2026): a provisional (pending) income row accrues IMMEDIATELY —
// pending transactions count toward the totals, so the numbers are
// accurate to the minute; charity no longer waits for the row to
// post. The pre-check below makes this safe: an active accrual
// already linked to this transaction returns early, so the
// pending→posted transition (which calls this again) never
// double-accrues. If the pending income later disappears (excluded
// or reclassified away), the charity trigger
// (supabase/reclassify-income-accrual.sql) reverses the accrual —
// the auto-reverse. Never fails the caller: a missing SQL apply, a
// race, or a non-income kind is logged, not thrown. The RPC itself
// is idempotent (unique index on (household_id, transaction_id)
// WHERE status='active'); the pre-check here just avoids the call
// when the link already exists. Transfers, refunds, payments and
// cashback never reach this helper with kind='income'
// (classifyKind), and the RPC refuses them too.
export async function accrueCharityForIncomeTx(
  supabaseAdmin: SupaAdmin,
  householdId: string,
  transactionId: string,
  kind: string | undefined,
  state: string,
): Promise<void> {
  if (kind !== 'income' || (state !== 'verified' && state !== 'provisional')) return;
  try {
    const { data: already } = await supabaseAdmin.from('charity_income')
      .select('id').eq('household_id', householdId).eq('transaction_id', transactionId)
      .eq('status', 'active').maybeSingle();
    if (already) return;
    const { error } = await supabaseAdmin.rpc('accrue_charity_for_transaction', { p_transaction_id: transactionId });
    if (error) console.error('charity auto-accrual failed (best-effort):', (error as { message?: unknown })?.message ?? error);
  } catch (e) {
    console.error('charity auto-accrual failed (best-effort):', (e as Error)?.message ?? e);
  }
}

// --- Lookalike detection (Nov 3 Amazon case) ---
// Exact-hash and provider-ID merges already ran before this is used.
// A lookalike is same household + date + signed amount + card suffix
// + merchant names that are related (one contains the other, or a
// confirmed alias exists). Lookalikes NEVER auto-merge: they create
// a duplicate_candidates row for admin review. A pair that already
// has a candidate row (any status) is never flagged again.
// deno-lint-ignore no-explicit-any
type SupaAdmin = { from: (table: string) => any };

// STANDING RULE (owner, Nov 16, 2026 — build 40): same date +
// same amount + similar merchant + one Email + one Bank = the SAME
// transaction and must auto-merge (bank row kept). Slight spelling
// differences — punctuation (apostrophe), case, whitespace, minor
// variation — must NOT prevent the merge. So the comparison uses
// the SQUASH (UPPER + strip every non-alphanumeric), not the
// normalizeMerchant key (which keeps internal punctuation:
// "Cocoaccino's" never matched "Cocoaccinos" by key, so the $3.13
// Bank+Email pair never merged). No fuzzy matching: squash
// equality / substring only. TOIREMORG never merges and ambiguity
// refuses — those safeguards are separate and unchanged.
export function merchantsRelated(a: string, b: string): boolean {
  const na = merchantRuleSquash(a);
  const nb = merchantRuleSquash(b);
  if (!na || !nb || na === nb) return false;
  if (na.length < 4 || nb.length < 4) return false;
  return na.includes(nb) || nb.includes(na);
}

// --- Similar-name review rule (build 65, Nov 23, 2026 — Yaldel case) ---
// Two $54.00 donation rows ("Yaldel Shluchei Harebbe" vs "Yaldei
// Shluchei Harebbe Special Needs", same date, same amount, both
// pending) were the SAME donation, but the auto-merge AND the Review
// possible-duplicate flag both missed them: the merchant names hash
// differently, and merchantsRelated() needs one squash to CONTAIN
// the other — "YALDELSHLUCHEIHAREBBE" contains neither "YALDEI
// SHLUCHEIHAREBBE..." nor vice versa (the spellings differ in the
// middle: YALDEL vs YALDEI). This rule catches that class for
// REVIEW ONLY — never auto-merge (standing no-fuzzy-matching rule
// for auto-merge). Two names are "similar" when their squashes
// (UPPER + strip every non-alphanumeric) share a common substring
// of 8+ characters OR share 2+ whole words (length 3+) OR one
// contains the other. The Yaldel pair qualifies twice over: shared
// substring "SHLUCHEIHAREBBE" (16 chars) and shared words SHLUCHEI
// + HAREBBE. Identical names return false here on purpose: they are
// handled by the existing identical-Bank+Email branch in
// flagLookalikes, and two identical same-source rows are two real
// identical purchases that must never be flagged.
export function longestCommonSubstringLength(a: string, b: string): number {
  const m = a.length;
  const n = b.length;
  let best = 0;
  let prev = new Array<number>(n + 1).fill(0);
  for (let i = 1; i <= m; i++) {
    const cur = new Array<number>(n + 1).fill(0);
    for (let j = 1; j <= n; j++) {
      if (a[i - 1] === b[j - 1]) {
        cur[j] = prev[j - 1] + 1;
        if (cur[j] > best) best = cur[j];
      }
    }
    prev = cur;
  }
  return best;
}

export function sharedWholeWords(a: string, b: string): number {
  const words = (s: string): Set<string> => new Set(
    normalizeMerchant(s).split(' ').filter((w) => w.length >= 3),
  );
  const wa = words(a);
  let shared = 0;
  for (const w of words(b)) if (wa.has(w)) shared++;
  return shared;
}

export function merchantsSimilarForReview(a: string, b: string): boolean {
  const sa = merchantRuleSquash(a);
  const sb = merchantRuleSquash(b);
  if (!sa || !sb || sa === sb) return false;
  if (sa.length < 4 || sb.length < 4) return false;
  if (sa.includes(sb) || sb.includes(sa)) return true;
  if (sharedWholeWords(a, b) >= 2) return true;
  return longestCommonSubstringLength(sa, sb) >= 8;
}

// --- Pending→posted amount-changed match (Dec 6, 2026 — MacKenzie-Childs) ---
// Review-only similarity for a posted charge whose amount CHANGED when it
// posted. The bank may also shorten the merchant name ("MACKENZIE-CHILDS"
// → "MC KENZIE"), so the standard similar-name bar (longest common
// substring ≥ 8, or 2+ shared words) misses it — "CKENZIE" is only
// 7 chars and the names share no whole word. For a REVIEW-ONLY flag
// (a human decides; a false positive costs a tap, never a wrong merge)
// a shared substring of 6+ chars is enough, combined with the same
// card + 7-day window + different amount that Pass 4 already requires.
// Identical squashed names are the strongest signal (same merchant,
// amount changed). Never used for auto-merge.
export function merchantsAmountChangedPendingPostedMatch(a: string, b: string): boolean {
  const sa = merchantRuleSquash(a);
  const sb = merchantRuleSquash(b);
  if (!sa || !sb) return false;
  if (sa.length < 4 || sb.length < 4) return false;
  // A "*" suffix names a person (Cash App "CASH APP*MOTTI BROOK") —
  // two rows naming different people are never the same purchase, so
  // they must not be flagged even though the shared "CASHAPP" prefix
  // (and the two shared words CASH/APP) clear the similarity bars.
  const starSuffix = (s: string): string | null => {
    const i = s.indexOf('*');
    return i >= 0 ? merchantRuleSquash(s.slice(i + 1)) : null;
  };
  const pa = starSuffix(a);
  const pb = starSuffix(b);
  if (pa && pb && pa !== pb) return false;
  if (sa === sb) return true;
  if (merchantsSimilarForReview(a, b)) return true;
  return longestCommonSubstringLength(sa, sb) >= 6;
}

// Amount plausibility for the pending→posted amount-changed flag
// (owner, Dec 14, 2026 — the WALMART spray). A charge whose amount
// genuinely changed between authorization and capture (tip added,
// partial capture, MacKenzie-Childs $233.69 → $182.50) stays within
// roughly 2x of the pending amount. A posted $6.86 against pending
// $1.00 / $21.32 / $22.14 / $33.79 / $61.70 rows is not one charge
// changing amount — those are clearly different purchases, and the
// owner ruled they must not be flagged as duplicates. Same sign is
// required too: a charge never "changes amount" into a credit.
export function amountChangedPlausible(postedCents: number, pendingCents: number): boolean {
  if (!postedCents || !pendingCents) return false;
  if (Math.sign(postedCents) !== Math.sign(pendingCents)) return false;
  const hi = Math.max(Math.abs(postedCents), Math.abs(pendingCents));
  const lo = Math.min(Math.abs(postedCents), Math.abs(pendingCents));
  return lo * 2 >= hi;
}

// --- Pending→posted date preservation (build 65, Nov 23, 2026) ---
// The Nordstrom $158.97 purchase was made Nov 19 as pending and
// counted in that week; when it posted Nov 22, plaid-sync
// overwrote its date to Nov 22 and it jumped into the next week's
// spending. A pending→posted re-delivery must NOT overwrite the
// date: the pending date is when the purchase was made, the posted
// date is only when the bank processed it. Verified→verified
// re-deliveries still overwrite the date (genuine Plaid
// corrections), and so do provisional→provisional ones.
export function shouldPreserveDate(
  existingState: string | null | undefined,
  incomingState: string | null | undefined,
): boolean {
  return existingState === 'provisional' && incomingState === 'verified';
}

// --- Plaid-over-email (owner, Nov 29, 2026) ---
// When a bank (Plaid) transaction claims an earlier email-alert row
// (plaid-sync step 3 hash match / 3b suffix-0000 fallback), the
// surviving record becomes the BANK record: source flips to 'plaid'
// with the bank's external_id / plaid_transaction_id. Emails aren't
// trackable (no stable provider id); Plaid transactions are
// (transaction_id). Always fold emails INTO bank transactions,
// never bank into email. The email alert still creates its row
// immediately for same-day visibility; the conversion happens when
// the bank tx arrives (upsertPlaidTx's update path).
//
// Preserved, exactly like the pre-existing update path:
//   * the row id (the caller updates by id);
//   * the purchase date when the claimed row is an email row — the
//     alert date is when the purchase was made; the bank's posted
//     date is only when the bank processed it (same rule as the
//     Nov 23 Nordstrom pending→posted preservation above). The
//     dedupe_hash is recomputed from the preserved date so the hash
//     still matches the stored row;
//   * kind — set at insert only, never overwritten (merged-audit
//     A14); this helper never puts kind in the update;
//   * Trash state — a re-delivery never overwrites state='excluded'
//     / excluded=true (merged-audit A14); state is only set on a
//     live row.
// A hash match only ever claims EMAIL_SOURCES rows (step 3/3b), and
// two identical real purchases still coexist — distinct external_ids
// (merged-audit A15/B6). This helper is the single place that
// decides the conversion, so the main update path and the 23505
// race-retry path in plaid-sync cannot drift apart.
export type BankClaimExisting = {
  source?: string | null;
  state?: string | null;
  excluded?: boolean | null;
  date?: string | null;
  // The row's live Plaid id (external_id). Needed only for the
  // pending→posted link below: when a provisional Plaid row is
  // claimed by its posted version, this IS the pending Plaid id.
  external_id?: string | null;
};

export type BankClaimIncoming = {
  merchant: string;
  amountCents: number;
  cardSuffix: string;
  txId: string | null;
  pendingTxId: string | null;
  date: string;
  state: string;
  hash: string;
  // P2P method slug from detectP2PMethod (null = no method
  // derived). Set on the claimed row only when non-null, so a
  // manually set marker is never blanked by a re-delivery whose
  // raw name carries no P2P signal.
  p2pMethod?: string | null;
  // Plaid merchant logo URL (owner, Dec 1, 2026): the raw logo_url
  // Plaid sends with the transaction, stored verbatim — never
  // downloaded or re-hosted. Set on the claimed row only when
  // present, so a re-delivery that carries no logo never blanks a
  // stored one.
  logoUrl?: string | null;
};

export async function buildBankClaimUpdate(
  existing: BankClaimExisting,
  incoming: BankClaimIncoming,
): Promise<Record<string, unknown>> {
  const trashed = existing.excluded === true || existing.state === 'excluded';
  const isEmailRow = isEmailSource(existing.source ?? '');
  // An email row's date is its purchase date — never move it to the
  // bank's posting date. A non-email row keeps the existing
  // pending→posted preservation rule.
  const keepDate =
    (shouldPreserveDate(existing.state ?? null, incoming.state) || isEmailRow) &&
    !!existing.date;
  const storedHash = keepDate
    ? await canonicalHash(incoming.merchant, existing.date as string, incoming.amountCents, incoming.cardSuffix)
    : incoming.hash;
  // Pending→posted link persistence (Dec 1, 2026 — Croustille):
  // Plaid does not always send pending_transaction_id on the
  // posted tx (Amex sent none for either Croustille charge), so a
  // hash/window claim used to leave plaid_pending_transaction_id
  // NULL — the link was unauditable and the next removed[] entry
  // for the pending id could not be tied to the posted row. When
  // the incoming tx carries no pending link AND the claimed row is
  // a live provisional Plaid row being posted, the claimed row's
  // own external_id IS the pending Plaid id — store it. Never on
  // an email row (its external_id is an alert id, not a Plaid id)
  // and never on a verified row (its external_id is its own posted
  // id, not a pending id). The key is set only when a link exists;
  // a re-delivery that carries no link leaves the stored value
  // alone instead of blanking it to NULL.
  const claimedPendingId =
    !incoming.pendingTxId &&
    existing.source === 'plaid' &&
    existing.state === 'provisional' &&
    incoming.state === 'verified'
      ? (existing.external_id ?? null)
      : null;
  const storedPendingId = incoming.pendingTxId ?? claimedPendingId;
  const update: Record<string, unknown> = {
    merchant: incoming.merchant,
    amount_cents: incoming.amountCents,
    card_suffix: incoming.cardSuffix,
    external_id: incoming.txId,
    dedupe_hash: storedHash,
    plaid_transaction_id: incoming.txId,
  };
  if (storedPendingId) update.plaid_pending_transaction_id = storedPendingId;
  if (isEmailRow) update.source = 'plaid';
  if (!keepDate) update.date = incoming.date;
  if (!trashed) update.state = incoming.state;
  // P2P marker (owner, Nov 29, 2026): a re-delivery refreshes the
  // marker from the bank's raw name, exactly like merchant/amount.
  // Only when a method is derived — a null derivation leaves the
  // stored value alone, so a manually set marker (e.g. a clean-name
  // Zelle row corrected by hand) is never blanked by a re-delivery
  // whose raw name carries no P2P signal.
  if (incoming.p2pMethod) update.p2p_method = incoming.p2pMethod;
  // Plaid logo (owner, Dec 1, 2026): a re-delivery refreshes the
  // logo from the transaction, exactly like merchant/amount. Only
  // when Plaid sent one — a null logo leaves the stored value
  // alone, so a logo is never blanked by a re-delivery that
  // carries none.
  if (incoming.logoUrl) update.logo_url = incoming.logoUrl;
  return update;
}

export type LookalikeRow = {
  id: string;
  merchant: string;
  source: string;
  created_at?: string;
};

// Prefer the Plaid row as canonical: it receives posted updates.
// Otherwise the earlier-created row is canonical.
export function pickCanonicalPair(
  existing: LookalikeRow,
  incoming: LookalikeRow,
): [LookalikeRow, LookalikeRow] {
  if (incoming.source === 'plaid' && existing.source !== 'plaid') return [incoming, existing];
  if (existing.source === 'plaid' && incoming.source !== 'plaid') return [existing, incoming];
  const e = existing.created_at ?? '';
  const i = incoming.created_at ?? '';
  return e <= i ? [existing, incoming] : [incoming, existing];
}

// Best-effort lookalike flagging. Never throws and never fails the
// sync: if the review tables do not exist yet (SQL not applied),
// the queries fail inside try/catch and the sync continues.
//
// Pass 1 (unchanged, Nov 3 Amazon case): same date + amount +
// card suffix + related merchant names (one contains the other, a
// confirmed alias, or a shared rule display name) — plus identical
// Bank+Email merchants (Royal Farms, Nov 20).
//
// Pass 2 — similar-name rule (build 65, Yaldel case): same date +
// same amount + similar merchant names (merchantsSimilarForReview)
// flag for Review, never auto-merge. Unlike pass 1 this does NOT
// require the same card suffix: the Yaldel pair was a Plaid row
// (real suffix) and an email alert (suffix '0000', unknown), so
// the suffix filter hid it. Two rows on DIFFERENT known cards are
// still two real purchases and never flag.
//
// TOIREMORG (owner ruling Nov 3): the $2 bank "TOIREMORG" and $2
// email "TOIREMORG CHARITY" rows are TWO real gifts — never merge,
// never flag. Guarded up front and on every candidate row, in
// BOTH passes: the names qualify as similar on their own
// ("TOIREMORG" is contained in "TOIREMORGCHARITY"), so without
// this guard the new rule would flag the ruled-separate pair.
//
// DISMISSED PAIRS (the dismissed-pairs mechanism): a pair is never
// flagged twice — the detector skips any pair that already has a
// duplicate_candidates row in ANY status, either direction. Tapping
// "Separate" in Review sets status='separate' (resolve_duplicate_
// candidate), so a dismissed pair is never re-flagged by either
// pass or by the SQL backstop (backstop_similar_name_duplicates
// consults the same table). Reopen is the undo: reopen_duplicate_
// candidate moves a 'separate' row back to 'pending'.
export async function flagLookalikes(
  supabaseAdmin: SupaAdmin,
  householdId: string,
  newRow: LookalikeRow & { date: string; amount_cents: number; card_suffix: string; state?: string | null; kind?: string | null },
): Promise<number> {
  try {
    if (isToiremorgMerchant(newRow.merchant)) return 0;
    const { data: rows } = await supabaseAdmin.from('transactions')
      .select('id, merchant, source, created_at, excluded, state, card_suffix')
      .eq('household_id', householdId)
      .eq('date', newRow.date)
      .eq('amount_cents', newRow.amount_cents)
      .eq('card_suffix', newRow.card_suffix)
      .neq('id', newRow.id)
      .limit(20);
    let aliases: Array<{ name_a: string; name_b: string }> = [];
    try {
      const { data } = await supabaseAdmin.from('merchant_aliases')
        .select('name_a, name_b').eq('household_id', householdId);
      aliases = data ?? [];
    } catch {
      aliases = [];
    }
    // Build 30: merchant rules are also relatedness evidence — two
    // spellings the household taught to one display name are the
    // same merchant for review, same as a confirmed alias pair.
    let rules: MerchantRule[] = [];
    try {
      rules = await loadMerchantRules(supabaseAdmin, householdId);
    } catch {
      rules = [];
    }
    const aliasSet = new Set<string>();
    for (const a of aliases) {
      const x = merchantRuleSquash(a.name_a);
      const y = merchantRuleSquash(a.name_b);
      aliasSet.add(`${x}|${y}`);
      aliasSet.add(`${y}|${x}`);
    }
    // A rule is relatedness evidence only when it applies to the
    // row's own card (scope_suffixes, Dec 1, 2026) — a rule scoped
    // to another card must not link two rows on this one.
    const related = (m1: string, s1: string | undefined, m2: string, s2: string | undefined): boolean => {
      if (merchantsRelated(m1, m2)) return true;
      if (aliasSet.has(`${merchantRuleSquash(m1)}|${merchantRuleSquash(m2)}`)) return true;
      const r1 = matchMerchantRule(rules, m1, s1);
      const r2 = matchMerchantRule(rules, m2, s2);
      return !!r1 && !!r2 && normalizeMerchant(r1.display_name) === normalizeMerchant(r2.display_name);
    };
    // A pair with a candidate row in ANY status (pending, merged,
    // separate) is never flagged again — this is the dismissed-pairs
    // flag. Fail CLOSED on error: an unreadable review table skips
    // the flag rather than risking a re-flag of a dismissed pair.
    const alreadyHasCandidate = async (canonicalId: string, duplicateId: string): Promise<boolean> => {
      try {
        const { data: prior } = await supabaseAdmin.from('duplicate_candidates')
          .select('id').eq('household_id', householdId)
          .or(`and(canonical_transaction_id.eq.${canonicalId},duplicate_transaction_id.eq.${duplicateId}),and(canonical_transaction_id.eq.${duplicateId},duplicate_transaction_id.eq.${canonicalId})`)
          .limit(1).maybeSingle();
        return !!prior;
      } catch {
        return true;
      }
    };
    const insertCandidate = async (
      canonical: LookalikeRow,
      duplicate: LookalikeRow,
      reason: string,
    ): Promise<boolean> => {
      try {
        const { error } = await supabaseAdmin.from('duplicate_candidates').insert({
          household_id: householdId,
          canonical_transaction_id: canonical.id,
          duplicate_transaction_id: duplicate.id,
          reason,
          merchant_a: normalizeMerchant(canonical.merchant),
          merchant_b: normalizeMerchant(duplicate.merchant),
        });
        return !error;
      } catch {
        return false;
      }
    };
    // Learned Separate (owner, Dec 18, 2026): same-day identical
    // merchant+amount+card is suppressed only with an established
    // cadence (>=3 prior Separate decisions); otherwise it flags.
    let learnedSeparate: number | null = null;
    const learnedCount = async (): Promise<number> => {
      if (learnedSeparate !== null) return learnedSeparate;
      try {
        const { data } = await supabaseAdmin.rpc('separate_learned_count', {
          p_household_id: householdId,
          p_merchant: newRow.merchant,
          p_amount_cents: newRow.amount_cents,
          p_card_suffix: newRow.card_suffix,
        });
        learnedSeparate = typeof data === 'number' ? data : 0;
      } catch {
        learnedSeparate = 0;
      }
      return learnedSeparate;
    };
    let flagged = 0;
    for (const r of rows ?? []) {
      if (flagged >= 5) break;
      if (r.excluded === true || r.state === 'excluded') continue;
      if (merchantRuleSquash(newRow.merchant) === merchantRuleSquash(r.merchant)
          && (await learnedCount()) >= 3) continue;
      if (isToiremorgMerchant(r.merchant)) continue;
      // Royal Farms (Nov 20, 2026): identical merchant names are the
      // strongest duplicate signal — but only across sources
      // (Bank+Email). merchantsRelated() deliberately returns false
      // for identical names (they are "not lookalikes"; the hash /
      // guard is supposed to catch them), so without this check an
      // identical-spelling Bank+Email pair the guard missed is
      // invisible: no merge AND no candidate. Same-source identical
      // rows are two real identical purchases and stay unflagged.
      const identicalBankEmail =
        merchantRuleSquash(newRow.merchant) === merchantRuleSquash(r.merchant) &&
        ((newRow.source === 'plaid' && isEmailSource(r.source)) ||
          (r.source === 'plaid' && isEmailSource(newRow.source)));
      if (!identicalBankEmail && !related(newRow.merchant, newRow.card_suffix, r.merchant, r.card_suffix)) continue;
      const [canonical, duplicate] = pickCanonicalPair(
        { id: r.id, merchant: r.merchant, source: r.source, created_at: r.created_at },
        newRow,
      );
      if (await alreadyHasCandidate(canonical.id, duplicate.id)) continue;
      if (await insertCandidate(canonical, duplicate, 'lookalike')) flagged += 1;
    }
    // Pass 2 — similar-name rule (build 65, Yaldel case). Same date
    // + same amount, NO suffix requirement (the alert side carries
    // '0000' when the card ending is unknown), similar names only.
    // Different known suffixes still refuse: two rows on different
    // cards are two real purchases.
    if (flagged < 5) {
      const { data: sameDayRows } = await supabaseAdmin.from('transactions')
        .select('id, merchant, source, created_at, excluded, state, card_suffix')
        .eq('household_id', householdId)
        .eq('date', newRow.date)
        .eq('amount_cents', newRow.amount_cents)
        .neq('id', newRow.id)
        .limit(20);
      for (const r of sameDayRows ?? []) {
        if (flagged >= 5) break;
        if (r.excluded === true || r.state === 'excluded') continue;
        if (isToiremorgMerchant(r.merchant)) continue;
        const newSuffix = String(newRow.card_suffix ?? '0000');
        const oldSuffix = String((r as { card_suffix?: string | null }).card_suffix ?? '0000');
        if (newSuffix !== '0000' && oldSuffix !== '0000' && newSuffix !== oldSuffix) continue;
        const identicalBankEmail =
          merchantRuleSquash(newRow.merchant) === merchantRuleSquash(r.merchant) &&
          ((newRow.source === 'plaid' && isEmailSource(r.source)) ||
            (r.source === 'plaid' && isEmailSource(newRow.source)));
        if (!identicalBankEmail && !merchantsSimilarForReview(newRow.merchant, r.merchant)) continue;
        const [canonical, duplicate] = pickCanonicalPair(
          { id: r.id, merchant: r.merchant, source: r.source, created_at: r.created_at },
          newRow,
        );
        if (await alreadyHasCandidate(canonical.id, duplicate.id)) continue;
        if (await insertCandidate(canonical, duplicate, 'similar-name')) flagged += 1;
      }
    }
    // Pass 3 — identical-charge rule (owner, Nov 29, 2026): two
    // identical charges (same merchant, same amount, same card) are
    // flagged for review even when they are the SAME source on
    // DIFFERENT days — e.g. the two AMAZON $5.30 email alerts (Nov 23
    // + Nov 24), or two identical Plaid purchases (the Nov 26 $9.53
    // pair). Flagging is for review only; nothing auto-merges and
    // nothing auto-resolves (the Nov 29 plaid rule). Same guards as
    // the other passes: TOIREMORG never flags, dismissed pairs never
    // re-flag, different known cards never flag. Window: 30 days
    // either side of the new row's date, so a re-report a few days
    // out is caught without scanning the whole history. Same-date
    // identical pairs are caught here too — passes 1–2 only flag
    // identical merchants across sources (Bank+Email).
    // Window narrowed 30d -> 2d (Dec 18, 2026): this pass never
    // got the Dec 16 2-day rule (that landed in the SQL backstop
    // only), so weekly recurring charges (Avraham $1,000 Zelle
    // Nov 29 / Dec 4 / Dec 14 / Dec 18) kept flagging against
    // each other. Learned Separate also applies here: a
    // different-day pair with >=1 prior Separate never re-flags;
    // same-day needs >=3 (established cadence).
    if (flagged < 5) {
      const shiftDays = (iso: string, days: number): string => {
        const d = new Date(`${iso}T00:00:00Z`);
        d.setUTCDate(d.getUTCDate() + days);
        return d.toISOString().slice(0, 10);
      };
      const { data: sameChargeRows } = await supabaseAdmin.from('transactions')
        .select('id, merchant, source, created_at, excluded, state, card_suffix, date')
        .eq('household_id', householdId)
        .eq('amount_cents', newRow.amount_cents)
        .gte('date', shiftDays(newRow.date, -2))
        .lte('date', shiftDays(newRow.date, 2))
        .neq('id', newRow.id)
        .limit(50);
      for (const r of sameChargeRows ?? []) {
        if (flagged >= 5) break;
        if (r.excluded === true || r.state === 'excluded') continue;
        if (isToiremorgMerchant(r.merchant)) continue;
        if (merchantRuleSquash(newRow.merchant) !== merchantRuleSquash(r.merchant)) continue;
        const learned = await learnedCount();
        if (r.date !== newRow.date && learned >= 1) continue;
        if (r.date === newRow.date && learned >= 3) continue;
        const newSuffix = String(newRow.card_suffix ?? '0000');
        const oldSuffix = String((r as { card_suffix?: string | null }).card_suffix ?? '0000');
        if (newSuffix !== '0000' && oldSuffix !== '0000' && newSuffix !== oldSuffix) continue;
        const [canonical, duplicate] = pickCanonicalPair(
          { id: r.id, merchant: r.merchant, source: r.source, created_at: r.created_at },
          newRow,
        );
        if (await alreadyHasCandidate(canonical.id, duplicate.id)) continue;
        if (await insertCandidate(canonical, duplicate, 'identical-charge')) flagged += 1;
      }
    }
    // Pass 4 — pending→posted amount-changed (Dec 6, 2026 — MacKenzie-Childs):
    // a posted charge whose amount CHANGED when it posted (Apple Pay
    // authorization $233.69 → final capture $182.50) never matches its
    // pending predecessor on any amount-carrying path (hash, window,
    // lookalike passes 1–3 all require the amount), and Plaid sent no
    // pending_transaction_id link. The merchant name changed too
    // ("MACKENZIE-CHILDS" → "MC KENZIE"), so even the similar-name
    // check misses it. The pair is counted twice until a human spots
    // it. This pass flags it for REVIEW ONLY — never auto-merge
    // (standing no-fuzzy-matching rule). Same card, pending dated no
    // more than 7 days before the posted date, similar merchant by
    // the looser 6-char shared-substring bar, different amount. A
    // genuinely new charge with no provisional predecessor still
    // inserts its own row; two different purchases at the same
    // merchant stay separate unless the human says otherwise.
    // Gated on a verified Plaid arrival: a pending row must not
    // consume a provisional predecessor.
    // ORIENTATION (deliberate, do NOT use pickCanonicalPair here):
    // the posted row is canonical (it survives a merge — it is the
    // final verified charge) and the pending row is the duplicate
    // (it is excluded on merge, and carry_merge_state moves its
    // user-applied state — fund tag, P2P marker, logo — onto the
    // posted row). pickCanonicalPair would orient it the wrong way
    // (earlier-created provisional row as canonical), so a merge
    // would keep the $233.69 pending and exclude the $182.50 posted.
    // NARROWED (owner, Dec 14, 2026 — the WALMART spray): as first
    // built, this pass flagged a posted WALMART $6.86 against EVERY
    // provisional WALMART row in the window ($1.00, $21.32, $22.14,
    // $33.79, $61.70 — five candidates, all clearly different
    // purchases; the owner had to tap Separate five times). Two
    // guards now apply, and BOTH must hold:
    //   1. Amount plausibility (amountChangedPlausible): the pending
    //      amount must be within 2x of the posted amount, same sign.
    //      Different-amount bank rows far apart are different
    //      charges, never duplicate candidates.
    //   2. Unambiguity: exactly ONE plausible provisional
    //      predecessor may exist. If several same-merchant pending
    //      rows could be the predecessor, they are a run of real
    //      purchases at that merchant — flagging all of them is the
    //      spray the owner rejected, and guessing one is worse.
    //      Flag none; each pending row still posts/claims on its
    //      own path.
    //   3. Sole activity (owner, Dec 20, 2026 — WALMART again):
    //      guard 2 alone still flagged a posted WALMART $11.15
    //      (Dec 19) against the one plausible provisional WALMART
    //      $12.65 (Dec 17) on card 1636, because the other WALMART
    //      purchases fell outside the 7-day predecessor window or
    //      were already verified/excluded. Different-amount bank
    //      rows are different purchases unless the predecessor is
    //      genuinely the only explanation, so the predecessor must
    //      be the SOLE same-merchant bank activity on that card in
    //      the 30 days up to the posted date (besides the posted
    //      row itself). WALMART had five other live bank rows on
    //      1636 in that window (Dec 3–10) — a merchant in regular
    //      use, where a new different-amount charge is just the
    //      next purchase and the pending row posts on its own.
    //      MacKenzie-Childs had none — a one-off merchant whose
    //      orphaned pending row is the only explanation for the
    //      posted charge. Any other live (provisional/verified,
    //      unexcluded) Plaid row matching the merchant by the same
    //      Pass-4 name bar suppresses the flag.
    if (flagged < 5 && newRow.source === 'plaid' && newRow.state === 'verified' && newRow.card_suffix !== '0000') {
      const { data: pendingRows } = await supabaseAdmin.from('transactions')
        .select('id, merchant, source, created_at, excluded, state, card_suffix, amount_cents')
        .eq('household_id', householdId)
        .eq('source', 'plaid').eq('state', 'provisional').eq('excluded', false)
        .eq('card_suffix', newRow.card_suffix)
        .neq('amount_cents', newRow.amount_cents)
        .gte('date', addDaysToDate(newRow.date, -PLAID_PENDING_POST_WINDOW_DAYS))
        .lte('date', newRow.date)
        .order('created_at', { ascending: true })
        .limit(20);
      const plausible = (pendingRows ?? []).filter((r) =>
        r.excluded !== true && r.state !== 'excluded' &&
        !isToiremorgMerchant(r.merchant) &&
        merchantsAmountChangedPendingPostedMatch(newRow.merchant, r.merchant) &&
        amountChangedPlausible(newRow.amount_cents, r.amount_cents));
      if (plausible.length === 1) {
        const r = plausible[0];
        // Guard 3 (sole activity, Dec 20, 2026): only queried once
        // a unique plausible predecessor exists, so the extra read
        // is rare. A failed read returns no rows and the flag
        // proceeds as before — this guard only ever suppresses.
        const { data: activityRows } = await supabaseAdmin.from('transactions')
          .select('id, merchant, source, state, excluded, date')
          .eq('household_id', householdId)
          .eq('source', 'plaid').eq('excluded', false)
          .eq('card_suffix', newRow.card_suffix)
          .gte('date', addDaysToDate(newRow.date, -30))
          .lte('date', newRow.date)
          .neq('id', newRow.id)
          .order('date', { ascending: false })
          .limit(200);
        const otherActivity = (activityRows ?? []).filter((a) =>
          a.id !== r.id &&
          a.excluded !== true &&
          (a.state === 'provisional' || a.state === 'verified') &&
          !isToiremorgMerchant(a.merchant) &&
          merchantsAmountChangedPendingPostedMatch(newRow.merchant, a.merchant));
        if (otherActivity.length === 0 && !(await alreadyHasCandidate(newRow.id, r.id))) {
          if (await insertCandidate(newRow, { id: r.id, merchant: r.merchant, source: r.source, created_at: r.created_at }, 'pending-posted-amount-changed')) flagged += 1;
        }
      }
    }
    // Pass 5 — refund names-differ ambiguity (Dec 15, 2026).
    // Exact amount + exact known card + kind refund + date within
    // 2 days, one bank + one email, merchants dissimilar. The
    // unique case merges via findCoveringBankRow / the SQL
    // try_auto_merge_* refund branch and never reaches here as a
    // live pair; what reaches here is ambiguity (or a path that
    // inserted anyway), so flag Review, never auto-merge.
    if (flagged < 5 && newRow.kind === 'refund' && newRow.amount_cents < 0 && newRow.card_suffix !== '0000') {
      const { data: refundRows } = await supabaseAdmin.from('transactions')
        .select('id, merchant, source, created_at, excluded, state, card_suffix, date, kind')
        .eq('household_id', householdId)
        .eq('amount_cents', newRow.amount_cents)
        .eq('card_suffix', newRow.card_suffix)
        .eq('kind', 'refund')
        .gte('date', addDaysToDate(newRow.date, -2))
        .lte('date', addDaysToDate(newRow.date, 2))
        .neq('id', newRow.id)
        .limit(20);
      for (const r of refundRows ?? []) {
        if (flagged >= 5) break;
        if (r.excluded === true || r.state === 'excluded' || r.state === 'reversed') continue;
        if (isToiremorgMerchant(r.merchant)) continue;
        const bankEmail = (newRow.source === 'plaid' && isEmailSource(r.source)) ||
          (r.source === 'plaid' && isEmailSource(newRow.source));
        if (!bankEmail) continue;
        if (merchantsRelated(newRow.merchant, r.merchant) ||
            merchantRuleSquash(newRow.merchant) === merchantRuleSquash(r.merchant)) continue;
        const [canonical, duplicate] = pickCanonicalPair(
          { id: r.id, merchant: r.merchant, source: r.source, created_at: r.created_at },
          newRow,
        );
        if (await alreadyHasCandidate(canonical.id, duplicate.id)) continue;
        if (await insertCandidate(canonical, duplicate, 'refund-names-differ')) flagged += 1;
      }
    }
    return flagged;
  } catch {
    return 0;
  }
}

// --- removed[] handling (build 44, change 1, Nov 18, 2026) ---
// A pending transaction disappearing from the bank feed is NORMAL:
// it posted under a new transaction ID, so Plaid reports the pending
// id in removed[] and the posted version in added[] (usually with a
// pending_transaction_id link back to it). The old code treated every
// removed[] entry as a genuine bank reversal and marked the row
// state='reversed' + excluded=true — which is how the $3,500 Mobile
// Check Deposit (Nov 17, Amex Rewards Checking) was wrongly excluded:
// its pending version vanished, the posted version never landed as
// its own row, and the pending row was excluded instead. (A $75 Mobile
// Check Deposit, Nov 12, is in the same state.) Rules, decided by
// decideRemovedRow — the caller only ever UPDATEs on 'exclude':
//   * provisional row in removed[] -> LEAVE it ONLY when a
//     replacement / re-issue signal exists in this sync (it posted
//     under a new id). Build 58 (owner, Nov 22, 2026): when NO
//     signal exists — no replacement arrival, no pending link, and
//     the caller finds no replacement in the recent window either —
//     the pending transaction truly disappeared (it will never
//     post), so the row is EXCLUDED (auto-reverse: its effect
//     leaves the totals, and the charity trigger reverses any
//     accrual from it). This keeps the Nov 17 safeguard — a
//     provisional row is never excluded without first checking
//     for a matching new arrival — while no longer leaving a
//     cancelled pending transaction counted forever. Only a
//     VERIFIED row with no replacement anywhere is a genuine
//     reversal, same as before.
//   * verified row + a same-merchant + same-amount + same-date
//     arrival in the SAME sync -> LEAVE it: a re-issue, not a
//     reversal; the new row is the live one.
//   * a pending_transaction_id link from an arrival in the same sync
//     to the removed row is the same re-issue signal, used when it
//     aligns on amount + date (the merchant string may legitimately
//     differ between the pending and posted versions). The link is
//     matched ONLY against the row's LIVE ids (external_id /
//     plaid_transaction_id) — never against
//     plaid_pending_transaction_id, which still holds the OLD pending
//     id after a pending→posted link, so a later removed[] entry for
//     that old id must never match the live posted row.
//   * EXPANSION (Nov 18, ~11:16): before a verified row is excluded,
//     the caller searches for a REPLACEMENT — same merchant + amount
//     + date + card_suffix — in this sync's arrivals and, failing
//     that, in a recent window of the household's transactions. A
//     replacement is the same money under a new id: the row is
//     LINKED to it (updated to the new id / state, kind kept), not
//     trashed, and the duplicate arrival row is excluded. Only when
//     no replacement exists is the row excluded as a reversal.
// Append-only: this decision never deletes anything.
export type RemovedRowLike = {
  state?: string | null;
  excluded?: boolean | null;
  merchant: string;
  date: string;
  amount_cents: number;
  card_suffix?: string | null;
  external_id?: string | null;
  plaid_transaction_id?: string | null;
  plaid_pending_transaction_id?: string | null;
};

export type SyncArrivalLike = {
  // Display merchant in stored (normalized UPPER) form, signed cents
  // in the same convention as the row, date YYYY-MM-DD — i.e. the
  // same triple upsertPlaidTx stores for an added/modified tx.
  merchant: string;
  date: string;
  amount_cents: number;
  // Card suffix, derived from the account mask exactly as
  // upsertPlaidTx derives it. Required for the replacement match:
  // an arrival without a known suffix can never be a confirmed
  // replacement, only a re-issue signal.
  card_suffix?: string | null;
  // The arrival's own live transaction id (its new external_id).
  external_id?: string | null;
  // 'verified' for a posted arrival, 'provisional' for a pending
  // one. Only a posted arrival can be a replacement link target.
  state?: 'provisional' | 'verified';
  // The upserted row id of this arrival, when the caller knows it.
  rowId?: string | null;
  pending_transaction_id?: string | null;
  // Plaid's authorization (purchase) date, YYYY-MM-DD, when the
  // institution provides it. A posted transaction's `date` is its
  // POSTING date, which is days after the purchase — the row's
  // stored date is its purchase date (build 65), so the
  // replacement / re-issue checks below compare against the
  // purchase date: authorized_date when present, else `date`.
  // (Dec 1, 2026 — Croustille: the posted tx dated Nov 22 never
  // matched its Nov 17 pending row on `date` alone.)
  authorized_date?: string | null;
};

export type RemovedReplacement = {
  external_id: string;
  plaid_transaction_id: string;
  pending_transaction_id: string | null;
  state: 'verified';
  // The upserted row id of the replacement, when the caller knows
  // it — the caller excludes that row as the duplicate of the
  // linked row. Null for a replacement found only as a sync
  // arrival the caller could not resolve to a row.
  rowId: string | null;
};

export type RemovedDecision = {
  action: 'leave' | 'exclude' | 'link';
  reason: string;
  replacement?: RemovedReplacement;
};

export function decideRemovedRow(
  row: RemovedRowLike,
  arrivals: SyncArrivalLike[],
): RemovedDecision {
  if (row.excluded === true || row.state === 'excluded' || row.state === 'reversed') {
    return { action: 'leave', reason: 'already-excluded' };
  }
  // Build 58 (owner, Nov 22, 2026): a provisional row is no longer
  // left unconditionally. It goes through the same arrival checks
  // as a verified row below: a replacement / re-issue signal means
  // it posted under a new id (leave / link as before). Only when no
  // signal exists does it fall through to 'exclude' — the pending
  // transaction truly disappeared, so it auto-reverses. (The caller
  // still checks the recent window for a replacement before
  // excluding, so this only fires when no replacement exists
  // anywhere — the Nov 17 safeguard, kept.)
  if (row.state !== 'verified' && row.state !== 'provisional') {
    return { action: 'leave', reason: 'not-verified' };
  }
  // LIVE ids only. plaid_pending_transaction_id is deliberately NOT
  // in this set: after a pending→posted link it still holds the old
  // pending id, and a removed[] entry for that old id must not match
  // the live posted row (fix 1).
  const rowIds = new Set(
    [row.external_id, row.plaid_transaction_id]
      .filter((v): v is string => typeof v === 'string' && v.length > 0),
  );
  const merchant = normalizeMerchant(row.merchant);
  // The arrival's PURCHASE date: Plaid's authorized_date when the
  // institution provides it, else the arrival's `date`. The row's
  // stored date is its purchase date (build 65), so a posted
  // arrival dated days after its purchase still matches its
  // pending row. Without an authorized_date this is exactly the
  // old behaviour (posted date == purchase date).
  const purchaseDateOf = (tx: SyncArrivalLike): string => {
    const auth = typeof tx.authorized_date === 'string' ? tx.authorized_date.slice(0, 10) : '';
    return /^\d{4}-\d{2}-\d{2}$/.test(auth) ? auth : tx.date;
  };
  for (const tx of arrivals) {
    const txPurchaseDate = purchaseDateOf(tx);
    // Replacement link (fix 2): a POSTED arrival under a new id with
    // the same merchant + amount + date + card is the same money,
    // not a reversal — link the row to it. The arrival must carry a
    // new id (not the row's own id: a re-delivered row is a re-issue,
    // not a replacement) and a known card suffix.
    if (
      tx.state === 'verified' &&
      tx.external_id &&
      !rowIds.has(tx.external_id) &&
      row.card_suffix &&
      tx.card_suffix &&
      tx.card_suffix === row.card_suffix &&
      normalizeMerchant(tx.merchant) === merchant &&
      txPurchaseDate === row.date &&
      tx.amount_cents === row.amount_cents
    ) {
      return {
        action: 'link',
        reason: 'replacement-same-merchant-amount-date-card',
        replacement: {
          external_id: tx.external_id,
          plaid_transaction_id: tx.external_id,
          pending_transaction_id: tx.pending_transaction_id ?? null,
          state: 'verified',
          rowId: tx.rowId ?? null,
        },
      };
    }
    if (
      normalizeMerchant(tx.merchant) === merchant &&
      txPurchaseDate === row.date &&
      tx.amount_cents === row.amount_cents
    ) {
      return { action: 'leave', reason: 'reissue-same-merchant-amount-date' };
    }
    if (
      tx.pending_transaction_id &&
      rowIds.has(tx.pending_transaction_id) &&
      txPurchaseDate === row.date &&
      tx.amount_cents === row.amount_cents
    ) {
      return { action: 'leave', reason: 'reissue-pending-link' };
    }
  }
  // No replacement / re-issue signal in this sync. A verified row
  // is a genuine reversal; a provisional row is a pending
  // transaction that will never post — exclude it (auto-reverse).
  // The caller checks the recent window first, so this only lands
  // when no replacement exists anywhere.
  if (row.state === 'provisional') {
    return { action: 'exclude', reason: 'provisional-disappeared' };
  }
  return { action: 'exclude', reason: 'verified-reversal' };
}

// --- Plaid hash-fallback claim (build 44, change 1 expansion, fix 3) ---
// When a posted Plaid tx arrives with NO pending_transaction_id, the
// pending→posted lookup misses, and the canonical-hash match (step 3
// in upsertPlaidTx) only claims EMAIL_SOURCES rows — so the posted tx
// used to insert a second row next to its own provisional predecessor.
// The fallback claims the EARLIEST matching provisional PLAID row by
// dedupe_hash. Guards: only a provisional row may be claimed, never
// a verified one (two identical real purchases still coexist — a
// verified row is never merged away); an excluded row is never
// claimed. `rows` must be in created_at order, earliest first; the
// first claimable row wins and the rest are untouched.
export type HashClaimCandidate = {
  id: string;
  source?: string | null;
  state?: string | null;
  excluded?: boolean | null;
};

export function pickPlaidHashClaim(
  rows: HashClaimCandidate[],
): HashClaimCandidate | null {
  for (const row of rows) {
    if (row.source !== 'plaid') continue;
    if (row.state !== 'provisional') continue;
    if (row.excluded === true) continue;
    return row;
  }
  return null;
}

// --- Plaid pending→posted window claim (Dec 1, 2026 — Croustille) ---
// Why the hash fallback alone is not enough: the dedupe_hash
// carries the DATE, and a posted transaction's `date` is its
// POSTING date — days after the purchase. The pending row was
// stored with the purchase date (Nov 17) while the posted tx
// arrives dated Nov 22, so the hashes never match and the posted
// tx inserts a second row. Plaid does not always link them either:
// for these Amex rows it sent NO pending_transaction_id and never
// reported the pending ids in removed[]. The only signal left is
// same merchant + same amount + same card, with the pending row
// dated shortly before the posted date.
// The window claim is the last-resort matcher for exactly that
// case: the EARLIEST provisional Plaid row with the same merchant
// + amount + card suffix, dated on or before the posted date and
// no more than PLAID_PENDING_POST_WINDOW_DAYS earlier. Same guards
// as the hash claim (provisional only, never a verified row — two
// identical real purchases still coexist — never an excluded row),
// plus the date window: a pending row dated AFTER the posted tx
// is a later purchase, never a predecessor, and a row older than
// the window is a stale pending, not this posting. `rows` must be
// in created_at order, earliest first; the first claimable row
// wins and the rest are untouched. A genuinely new charge with no
// provisional predecessor in the window still inserts its own row.
export const PLAID_PENDING_POST_WINDOW_DAYS = 7;

export type WindowClaimCandidate = {
  id: string;
  source?: string | null;
  state?: string | null;
  excluded?: boolean | null;
  date?: string | null;
};

export function pickPlaidWindowClaim(
  rows: WindowClaimCandidate[],
  postedDate: string,
  windowDays: number = PLAID_PENDING_POST_WINDOW_DAYS,
): WindowClaimCandidate | null {
  const posted = Date.parse(`${postedDate}T00:00:00Z`);
  if (!Number.isFinite(posted)) return null;
  for (const row of rows) {
    if (row.source !== 'plaid') continue;
    if (row.state !== 'provisional') continue;
    if (row.excluded === true) continue;
    const d = Date.parse(`${row.date ?? ''}T00:00:00Z`);
    if (!Number.isFinite(d)) continue;
    const gapDays = Math.round((posted - d) / 86400000);
    if (gapDays < 0 || gapDays > windowDays) continue;
    return row;
  }
  return null;
}
