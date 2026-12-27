// merchant-domain — pure helpers for resolve-merchant-domain
// (owner, Dec 26, 2026 — unknown merchants like KEREN SIMCHAS
// CHOSSON V'KALLAH must auto-find kscvk.org without the user
// Googling it).
//
// Why the old lookup missed it, twice over:
//   1. Both keyless search sources (DuckDuckGo, Bing) returned
//      no candidates from the edge runtime that night, so the
//      row cached not_found (1-day expiry — the search-failed
//      path) and no icon ever landed.
//   2. Even with results, the confidence gate only accepted a
//      domain whose core is CONTAINED in the merchant name.
//      "kscvk" is the initials of Keren Simchas Chosson
//      V'Kallah — contained nowhere — so the right answer was
//      rejected by construction.
//
// The gate now has three confidence paths, all verified, never
// a bare guess (a wrong logo is still worse than a letter tile):
//   a. Plain correspondence (unchanged): merchant core contains
//      domain core.
//   b. Acronym + title: domain core equals the merchant's
//      initials AND a search-result title (or the homepage
//      title) names the merchant in full.
//   c. Title match: a search-result title names the merchant in
//      full and the homepage title confirms it — the domain
//      itself may share no letters with the name.
// Plus a search-independent fallback for when every search
// source is blocked/empty: generate a small capped set of
// plausible domains (initials, squashed name, hyphenated name
// on .org/.com) and accept one ONLY when its homepage title
// names the merchant in full and its favicon resolves. The
// candidate list is a hypothesis set, not an answer — the
// title check is the gate, so a parked or unrelated domain
// that happens to exist never passes.
//
// Cost bounds live in index.ts: cache-first (found = forever,
// confident not_found = 90 days, search-failed = 1 day), at
// most one lookup per merchant per session on the client, and
// the candidate verification below is capped and parallel.

// Domains that are never an answer on their own: aggregators,
// marketplaces, search engines and social sites. A candidate
// whose core is on this list is accepted ONLY when the merchant
// itself is that company (plain correspondence with the core
// as the whole merchant, e.g. merchant "AMAZON").
export const AGGREGATOR_CORES = new Set([
  'AMAZON', 'EBAY', 'WALMART', 'TARGET', 'YELP', 'TRIPADVISOR',
  'WIKIPEDIA', 'FACEBOOK', 'LINKEDIN', 'INSTAGRAM', 'TWITTER', 'X',
  'GOOGLE', 'BING', 'YAHOO', 'REDDIT', 'PINTEREST', 'TIKTOK',
  'ALIBABA', 'ALIEXPRESS', 'ETSY', 'SHOPIFY', 'GROUPON', 'CRAIGSLIST',
  'MAPQUEST', 'YELLOWPAGES', 'BBB', 'TRUSTPILOT', 'GLASSDOOR',
  'INDEED', 'MONSTER', 'ZILLOW', 'REALTOR', 'HOMES',
  'CHARIDY', 'GOFUNDME', 'DONORBOX', 'CLASSY', 'PAYPAL', 'VENMO',
  'CASHAPP', 'ZELLE', 'SQUARE', 'STRIPE',
]);

// UPPER + strip every non-alphanumeric (same squash as
// merchant_rule_squash in SQL and the app's merchant comparison).
export function squash(name: string): string {
  return name.toUpperCase().replace(/[^A-Z0-9]/g, '');
}

// Strip the bank-name noise a merchant name usually carries, so
// the confidence gate compares the merchant itself, not its
// prefix: "SQ *BLUE BOTTLE", "TST*SWEETGREEN", "AMZN MKTP
// US*AMAZON", "PYMT*NETFLIX", "THE HOME DEPOT", "STARBUCKS #1234".
export function cleanMerchantName(raw: string): string {
  let name = raw.toUpperCase().trim();
  // Payment prefixes + P2P wrappers (Dec 20, 2026 — APLPAY /
  // CASH APP*PERSON): the icon lookup searches the cleaned name,
  // so "APLPAY CHARIDY JEWISLOS ANGELES" searches CHARIDY, never
  // APLPAY. Mirrors readableMerchantName in _shared/canonical.ts.
  name = name.replace(/^(APLPAY|APL\s+PAY|APPLE\s*PAY)[\s*:\-]*/i, '');
  name = name.replace(/^(CASH\s*APP|PAYPAL|VENMO)\s*\*\s*/i, '');
  name = name.replace(/^ZELLE\s+(TO|FROM)\s+/i, '');
  name = name.replace(/^(SQ\s*\*|TST\*|PYMT\*|AMZN\s+MKTP(\s+US)?\*?|AMAZON\s+MKTP\*?)\s*/i, '');
  // Concatenated place tail glued to a truncated name
  // (YALDBROOKLYN, JEWISLOS ANGELES) — split the known tails so
  // the search query reads as words. Same conservative list as
  // canonical.ts; spelling is never invented.
  name = name.replace(/\b([A-Z]{3,})LOS(\s+ANGELES\b)/g, '$1 LOS$2');
  name = name.replace(/\b([A-Z]{3,})(BROOKLYN|MANHATTAN|QUEENS|BRONX|ANGELES|JEWISH|YESHIVA|CHABAD|CHARITY|FOUNDATION|SCHOOL|CENTER|CENTRE|TEMPLE|CHURCH|SYNAGOGUE|HOSPITAL|UNIVERSITY|COLLEGE|ACADEMY|INSTITUTE|MARKET|BAKERY|PHARMACY|RESTAURANT|COFFEE|PIZZA|TORAH|YORK)\b/g, '$1 $2');
  name = name.replace(/^THE\s+/i, '');
  // Trailing store / reference numbers: " #1234", " 1234", "*1234".
  name = name.replace(/[#*]?\s*\d{3,}\s*$/, '');
  name = name.replace(/\s+/g, ' ').trim();
  return name;
}

// Hostname -> squashed domain core: strip www., drop the TLD.
// "www.mackenzie-childs.com" -> "MACKENZIECHILDS".
export function domainCore(host: string): string {
  let h = host.toLowerCase().trim();
  h = h.replace(/^www\./, '');
  const labels = h.split('.').filter(Boolean);
  if (labels.length > 1) labels.pop(); // TLD
  return squash(labels.join(''));
}

// Words of a cleaned merchant name, split on any non-alphanumeric
// ("V'KALLAH" -> ["V", "KALLAH"], "MACKENZIE-CHILDS" -> two words).
export function merchantWords(cleaned: string): string[] {
  return cleaned.toUpperCase().split(/[^A-Z0-9]+/).filter(Boolean);
}

// The merchant's initials: "KEREN SIMCHAS CHOSSON V KALLAH" ->
// "KSCVK". Single-letter words count (the V in V'Kallah is a
// real initial in the acronym). Null when there are too few
// words for an acronym to mean anything (<3) or it runs long
// (>8 — no real domain acronym is that long, and the false-
// positive surface grows).
export function merchantInitials(cleaned: string): string | null {
  const words = merchantWords(cleaned);
  if (words.length < 3 || words.length > 8) return null;
  const initials = words.map((w) => w[0]).join('');
  return initials.length >= 3 ? initials : null;
}

// Words that carry no identity: a title containing only these
// proves nothing, and they are not required in a title match.
const GENERIC_WORDS = new Set([
  'THE', 'AND', 'FOR', 'OF', 'LLC', 'INC', 'CORP', 'CO', 'COMPANY',
  'STORE', 'STORES', 'SHOP', 'MARKET', 'CENTER', 'CENTRE', 'GROUP',
  'USA', 'US', 'ONLINE', 'OFFICIAL', 'WEBSITE', 'HOME', 'PAGE',
]);

// The identity-carrying words of the merchant name (length >= 3,
// not generic). "KEREN SIMCHAS CHOSSON V KALLAH" -> the four
// long words; the lone V is dropped here (it still counts in
// the initials).
export function significantWords(cleaned: string): string[] {
  return merchantWords(cleaned).filter((w) => w.length >= 3 && !GENERIC_WORDS.has(w));
}

// Does this page/result title name the merchant in full? Strict:
// either the squashed title contains the whole squashed merchant
// core, or EVERY significant word appears in the title as a
// whole token. Requires at least two significant words, or one
// long (>= 8) word matched as a whole token — a single short
// generic-ish word ("ROSS") in a title proves nothing. Parked /
// for-sale pages never match.
export function titleMatchesMerchant(title: string, cleaned: string): boolean {
  if (!title) return false;
  const lower = title.toLowerCase();
  if (/domain (is )?for sale|parked domain|buy this domain|domain parking/.test(lower)) {
    return false;
  }
  const core = squash(cleaned);
  if (core.length < 4) return false;
  const words = significantWords(cleaned);
  // Squashed containment is only proof for a long/multi-word
  // name — "ROSS" inside "ROSSSTORES" proves nothing.
  if ((words.length >= 2 || core.length >= 8) && squash(title).includes(core)) return true;
  if (words.length === 0) return false;
  const titleTokens = new Set(merchantWords(title));
  if (words.length === 1) {
    return words[0].length >= 8 && titleTokens.has(words[0]);
  }
  return words.every((w) => titleTokens.has(w));
}

// Plain correspondence (the original gate): merchant core
// CONTAINS domain core. Merchant-contains-domain only — the
// reverse let a generic word like MORTGAGE match
// mortgagecalculator.org.
export function corresponds(merchantCore: string, domain: string): boolean {
  const dCore = domainCore(domain);
  if (!dCore || merchantCore.length < 4 || dCore.length < 4) return false;
  if (!merchantCore.includes(dCore)) return false;
  // An aggregator core contained in a longer merchant name is
  // the platform, not the merchant ("CHARIDY ..." gifts must
  // never wear Charidy's icon unless the merchant IS Charidy).
  if (AGGREGATOR_CORES.has(dCore) && merchantCore !== dCore) return false;
  return true;
}

// Acronym correspondence: the domain core IS the merchant's
// initials. On its own this is not enough (KSCVK could be any
// five words) — callers must ALSO title-verify. This predicate
// only says the acronym lines up.
export function acronymCorresponds(cleaned: string, domain: string): boolean {
  const initials = merchantInitials(cleaned);
  if (!initials) return false;
  return domainCore(domain) === initials;
}

// True when the host is an aggregator/platform that must never
// be accepted via the title paths (a Yelp/Charidy page title
// names the merchant in full — that is exactly the trap).
export function isAggregatorDomain(domain: string): boolean {
  return AGGREGATOR_CORES.has(domainCore(domain));
}

// Plausible-domain hypotheses for the search-independent
// fallback, most-likely first, capped. Every entry is verified
// by homepage title + favicon before acceptance (index.ts), so
// this list can be generous without being a guess: a domain
// that exists but belongs to someone else fails the title gate.
// Charities/nonprofits lean .org, businesses .com — both are
// tried; order only affects which verified hit wins when two
// genuinely name the merchant (rare, and either is the org).
export function candidateDomains(cleaned: string): string[] {
  const words = merchantWords(cleaned);
  const core = squash(cleaned).toLowerCase();
  const initials = merchantInitials(cleaned)?.toLowerCase() ?? null;
  const hyphen = words.join('-').toLowerCase();
  const out: string[] = [];
  const push = (d: string | null) => {
    if (d && !out.includes(d)) out.push(d);
  };
  // Acronym first for long names (KSCVK): the squashed full name
  // is rarely the domain when the name is long.
  if (initials && words.length >= 4) {
    push(`${initials}.org`);
    push(`${initials}.com`);
  }
  if (core.length >= 5 && core.length <= 30) {
    push(`${core}.org`);
    push(`${core}.com`);
  }
  if (words.length >= 2 && words.length <= 5 && hyphen.length <= 40) {
    push(`${hyphen}.org`);
    push(`${hyphen}.com`);
  }
  if (initials && words.length < 4) {
    push(`${initials}.org`);
    push(`${initials}.com`);
  }
  // First-two-words squash for long names ("KEREN SIMCHAS" ->
  // kerensimchas.org) — some orgs shorten that way. Title gate
  // still decides.
  if (words.length >= 3) {
    const two = (words[0] + words[1]).toLowerCase();
    if (two.length >= 6) {
      push(`${two}.org`);
      push(`${two}.com`);
    }
  }
  return out.slice(0, 8);
}

export interface SearchCandidate {
  host: string;
  title: string;
}

function hostOf(url: string): string {
  try {
    return new URL(url.startsWith('//') ? `https:${url}` : url)
      .hostname.toLowerCase().replace(/^www\./, '');
  } catch {
    return '';
  }
}

function stripTags(html: string): string {
  return html
    .replace(/<[^>]+>/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&#0?39;|&apos;/g, "'")
    .replace(/&quot;/g, '"')
    .replace(/\s+/g, ' ')
    .trim();
}

// DuckDuckGo HTML results: <a class="result__a" href="...">Title</a>,
// hrefs route through /l/?uddg=<encoded real url>.
export function parseDuckDuckGoResults(html: string): SearchCandidate[] {
  const out: SearchCandidate[] = [];
  const seen = new Set<string>();
  const re = /<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
  let m: RegExpExecArray | null;
  while ((m = re.exec(html)) !== null) {
    let href = m[1];
    try {
      const uddg = href.match(/[?&]uddg=([^&]+)/);
      if (uddg) href = decodeURIComponent(uddg[1]);
    } catch {
      continue;
    }
    const host = hostOf(href);
    if (!host || seen.has(host) || host.endsWith('duckduckgo.com')) continue;
    seen.add(host);
    out.push({ host, title: stripTags(m[2]) });
  }
  return out;
}

// Bing HTML results: each organic result is an <li class="b_algo">
// with an <h2><a href="...">Title</a></h2> and a <cite> carrying
// the display URL (the real host — hrefs route through /ck/a).
// Parse per-result blocks so title and host stay paired; fall
// back to bare <cite> hosts (title empty) if the block shape
// changes.
export function parseBingResults(html: string): SearchCandidate[] {
  const out: SearchCandidate[] = [];
  const seen = new Set<string>();
  const blockRe = /<li[^>]*class="b_algo"[^>]*>([\s\S]*?)<\/li>/gi;
  let b: RegExpExecArray | null;
  while ((b = blockRe.exec(html)) !== null) {
    const block = b[1];
    const cite = block.match(/<cite>(https?:\/\/[^<\s]+)/i);
    const heading = block.match(/<h2[^>]*>\s*<a[^>]*>([\s\S]*?)<\/a>/i);
    if (!cite) continue;
    const host = hostOf(cite[1]);
    if (!host || seen.has(host)) continue;
    seen.add(host);
    out.push({ host, title: heading ? stripTags(heading[1]) : '' });
  }
  if (out.length > 0) return out;
  const citeRe = /<cite>(https?:\/\/[^<\s]+)/gi;
  let m: RegExpExecArray | null;
  while ((m = citeRe.exec(html)) !== null) {
    const host = hostOf(m[1]);
    if (!host || seen.has(host)) continue;
    seen.add(host);
    out.push({ host, title: '' });
  }
  return out;
}

// Brave Search HTML: result titles are
// <a ... class="... result-header ..." href="https://host/...">
//   <div class="title ...">Title</div> ... </a> — shapes drift,
// so match anchors carrying a title-ish class, and any anchor
// whose inner text is long enough to be a result title while
// pointing off brave.com. Host+title pairing is what matters.
export function parseBraveResults(html: string): SearchCandidate[] {
  const out: SearchCandidate[] = [];
  const seen = new Set<string>();
  const re = /<a[^>]*href="(https?:\/\/[^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
  let m: RegExpExecArray | null;
  while ((m = re.exec(html)) !== null) {
    const host = hostOf(m[1]);
    if (!host || seen.has(host)) continue;
    if (host.endsWith('brave.com') || host.endsWith('bravesoftware.com')) continue;
    const title = stripTags(m[2]);
    if (title.length < 8) continue;
    seen.add(host);
    out.push({ host, title });
    if (out.length >= 10) break;
  }
  return out;
}

// Mojeek HTML: <a class="title" href="https://host/...">Title</a>
// inside result lists. Keyless and datacenter-tolerant.
export function parseMojeekResults(html: string): SearchCandidate[] {
  const out: SearchCandidate[] = [];
  const seen = new Set<string>();
  const re = /<a[^>]*class="title"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
  let m: RegExpExecArray | null;
  while ((m = re.exec(html)) !== null) {
    const host = hostOf(m[1]);
    if (!host || seen.has(host) || host.endsWith('mojeek.com')) continue;
    seen.add(host);
    out.push({ host, title: stripTags(m[2]) });
  }
  return out;
}

// The identifying title of a homepage: <title>, else
// og:site_name / og:title. Empty when the page declares none.
export function homepageTitle(html: string): string {
  const title = html.match(/<title[^>]*>([\s\S]*?)<\/title>/i);
  if (title && stripTags(title[1])) return stripTags(title[1]);
  const og = html.match(/<meta[^>]*property=["']og:(?:site_name|title)["'][^>]*content=["']([^"']+)["']/i)
    ?? html.match(/<meta[^>]*content=["']([^"']+)["'][^>]*property=["']og:(?:site_name|title)["']/i);
  return og ? stripTags(og[1]) : '';
}
