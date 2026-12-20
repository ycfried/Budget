// resolve-merchant-domain — internet lookup for a merchant's official
// website domain, for the merchant-icon feature (Dec 1, 2026).
//
// Contract: POST { "merchant": "<bank name, e.g. MACKENZIE CHILDS>" }
//   -> 200 { "domain": "<domain>" | null,
//             "status": "found" | "not_found",
//             "cached": true | false }
//   -> 400 { "error": "merchant is required" } (missing / blank merchant)
//   -> 401 { "error": "unauthorized" } (no valid user JWT)
//   -> 500 { "error": "could not resolve merchant domain" } (no service
//      key, or the cache read/write failed)
//
// Steps:
//   1. Squash the merchant name into merchant_key (UPPER + strip every
//      non-alphanumeric — the same squash the app uses for merchant
//      comparison, mirrored in merchant_rule_squash).
//   2. Read merchant_domain_lookups for the key; a row whose expires_at
//      is null or in the future is returned with cached:true.
//   3. Else search the internet for the merchant's official website:
//      DuckDuckGo HTML first (keyless, no API key anywhere), falling
//      back to Bing HTML when DuckDuckGo yields nothing — DuckDuckGo
//      answers datacenter egress (including the Supabase edge runtime)
//      with a 202 challenge page that carries no results, so a single
//      source would poison the cache with false not_founds. Parse the
//      top result domains from whichever source answered.
//   4. CONFIDENCE GATE — a wrong logo is worse than a letter tile:
//      strip common bank-name prefixes/noise from the merchant name
//      first (SQ *, TST*, AMZN MKTP, PYMT, "THE ", store numbers like
//      #1234); squash both the cleaned merchant name and each candidate
//      domain (strip www. and the TLD); accept a candidate ONLY when
//      the squashed merchant core CONTAINS the squashed domain core
//      (merchant-contains-domain only, Dec 3, 2026 — the old
//      two-way test also accepted domain-contains-merchant, which let
//      a generic word like MORTGAGE match mortgagecalculator.org). Reject
//      aggregator / marketplace / search domains (amazon.com, ebay.com,
//      walmart.com, yelp.com, tripadvisor.com, wikipedia.org,
//      facebook.com, linkedin.com, ...) UNLESS the merchant itself IS
//      that company. NEVER guess a domain from the name alone (no
//      stripping spaces + ".com") without a search result backing it.
//   5. Liveness check: fetch https://<candidate>/favicon.ico and
//      require HTTP 200; if it fails, try the next candidate; if none
//      passes, not_found. (Liveness detail: a candidate whose
//      /favicon.ico is missing but whose homepage declares a rel=icon
//      that itself fetches 200 also passes — mackenzie-childs.com,
//      sephora.com and lidl.com all keep their real icon off the root
//      path, and the seed verification counts those as verified. A
//      host with no reachable icon at all still fails.)
//   6. Upsert the cache row (found with domain, or not_found with the
//      expiry rule) and return the result with cached:false.
//   7. If the search itself fails (non-200, blocked, empty) return
//      not_found WITHOUT a 90-day cache — cache it with a 1-day expiry
//      so a transient block doesn't poison the cache.
//
// Auth: the signed-in user's JWT (verify_jwt = true in config.toml).
// No household scoping — the lookup is global. Cache writes are
// service-role only (merchant_domain_lookups has no insert/update
// policy for authenticated), so the service client does the upsert.
//
// DEPLOY NOTE: set the service-role key in the Edge Function secrets
// as SERVICE_ROLE_SECRET, falling back to the legacy
// SUPABASE_SERVICE_ROLE_KEY (same as register-push-token). The key
// NEVER reaches the client.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL') ?? '';
const SUPABASE_ANON_KEY = Deno.env.get('SUPABASE_ANON_KEY') ?? '';
const SERVICE_KEY = Deno.env.get('SERVICE_ROLE_SECRET') ?? Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

const BROWSER_UA =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

// Domains that are never an answer on their own: aggregators,
// marketplaces, search engines and social sites. A candidate whose
// core is on this list is accepted ONLY when the merchant itself is
// that company (i.e. the merchant name already matches the core).
const AGGREGATOR_CORES = new Set([
  'AMAZON', 'EBAY', 'WALMART', 'TARGET', 'YELP', 'TRIPADVISOR',
  'WIKIPEDIA', 'FACEBOOK', 'LINKEDIN', 'INSTAGRAM', 'TWITTER', 'X',
  'GOOGLE', 'BING', 'YAHOO', 'REDDIT', 'PINTEREST', 'TIKTOK',
  'ALIBABA', 'ALIEXPRESS', 'ETSY', 'SHOPIFY', 'GROUPON', 'CRAIGSLIST',
  'MAPQUEST', 'YELLOWPAGES', 'BBB', 'TRUSTPILOT', 'GLASSDOOR',
  'INDEED', 'MONSTER', 'ZILLOW', 'REALTOR', 'HOMES',
]);

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

// UPPER + strip every non-alphanumeric (same squash as
// merchant_rule_squash in SQL and the app's merchant comparison).
function squash(name: string): string {
  return name.toUpperCase().replace(/[^A-Z0-9]/g, '');
}

// Strip the bank-name noise a merchant name usually carries, so the
// confidence gate compares the merchant itself, not its prefix:
// "SQ *BLUE BOTTLE", "TST*SWEETGREEN", "AMZN MKTP US*AMAZON",
// "PYMT*NETFLIX", "THE HOME DEPOT", "STARBUCKS #1234".
function cleanMerchantName(raw: string): string {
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

// Hostname -> squashed domain core: strip www., drop the TLD (and any
// further public suffix parts are kept simple: last label only).
// "www.mackenzie-childs.com" -> "MACKENZIECHILDS".
function domainCore(host: string): string {
  let h = host.toLowerCase().trim();
  h = h.replace(/^www\./, '');
  const labels = h.split('.').filter(Boolean);
  if (labels.length > 1) labels.pop(); // TLD
  return squash(labels.join(''));
}

// Plain-correspondence gate + aggregator blocklist. Returns true only
// when the merchant core CONTAINS the domain core (merchant-contains-
// domain only, Dec 3, 2026 — the old two-way test also accepted
// domain-contains-merchant, which let a generic word like MORTGAGE
// match mortgagecalculator.org).
function corresponds(merchantCore: string, domain: string): boolean {
  const dCore = domainCore(domain);
  if (!dCore || merchantCore.length < 4 || dCore.length < 4) return false;
  const plain = merchantCore.includes(dCore);
  if (!plain) return false;
  if (AGGREGATOR_CORES.has(dCore) && !merchantCore.includes(dCore)) return false;
  return true;
}

// Pull candidate hostnames out of a Bing HTML results page, in result
// order. Each organic result carries a <cite> with its display URL
// (e.g. <cite>https://www.mackenzie-childs.com), which is the
// result's real host — unlike the <a> hrefs, which route through
// Bing's /ck/a redirector.
function parseBingResults(html: string): string[] {
  const hosts: string[] = [];
  const seen = new Set<string>();
  const citeRe = /<cite>(https?:\/\/[^<\s]+)/gi;
  let m: RegExpExecArray | null;
  while ((m = citeRe.exec(html)) !== null) {
    let host = '';
    try {
      host = new URL(m[1]).hostname;
    } catch {
      continue;
    }
    host = host.toLowerCase().replace(/^www\./, '');
    if (!host || seen.has(host)) continue;
    seen.add(host);
    hosts.push(host);
  }
  return hosts;
}

// Search both keyless sources, in order. Returns the first source's
// candidates when it yields any, else the second's. Throws only when
// a fetch itself fails; an HTTP non-200 or an empty result page just
// yields no candidates for that source.
async function searchCandidates(cleaned: string): Promise<string[]> {
  const query = encodeURIComponent(`${cleaned} official website`);
  const sources: Array<{ url: string; parse: (html: string) => string[] }> = [
    { url: `https://html.duckduckgo.com/html/?q=${query}`, parse: parseDuckDuckGoResults },
    { url: `https://www.bing.com/search?q=${query}`, parse: parseBingResults },
  ];
  for (const source of sources) {
    try {
      const res = await fetch(source.url, {
        headers: {
          'User-Agent': BROWSER_UA,
          Accept: 'text/html,application/xhtml+xml',
        },
        redirect: 'follow',
        signal: AbortSignal.timeout(15000),
      });
      if (!res.ok) continue;
      const candidates = source.parse(await res.text());
      if (candidates.length > 0) return candidates;
    } catch (e) {
      console.error('resolve-merchant-domain search source failed:', source.url, (e as Error)?.message ?? e);
    }
  }
  return [];
}
function parseDuckDuckGoResults(html: string): string[] {
  const hosts: string[] = [];
  const seen = new Set<string>();
  const anchorRe = /<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>/gi;
  let m: RegExpExecArray | null;
  while ((m = anchorRe.exec(html)) !== null) {
    let href = m[1];
    try {
      const uddg = href.match(/[?&]uddg=([^&]+)/);
      if (uddg) href = decodeURIComponent(uddg[1]);
    } catch {
      continue;
    }
    let host = '';
    try {
      host = new URL(href.startsWith('//') ? `https:${href}` : href).hostname;
    } catch {
      continue;
    }
    host = host.toLowerCase().replace(/^www\./, '');
    if (!host || seen.has(host)) continue;
    // Skip DuckDuckGo's own links and ad / tracking hosts.
    if (host.endsWith('duckduckgo.com')) continue;
    seen.add(host);
    hosts.push(host);
  }
  return hosts;
}

async function faviconResolves(host: string): Promise<boolean> {
  try {
    const res = await fetch(`https://${host}/favicon.ico`, {
      headers: { 'User-Agent': BROWSER_UA, Accept: 'image/*,*/*' },
      redirect: 'follow',
      signal: AbortSignal.timeout(10000),
    });
    if (res.status === 200) return true;
  } catch {
    // Fall through to the rel=icon check below.
  }
  // Some real sites keep no /favicon.ico but declare their icon in the
  // homepage HTML (mackenzie-childs.com's icon is a CDN png,
  // sephora.com's is /img/ufe/favicon.ico, lidl.com's is an SVG logo).
  // The seed verification counts those as verified, so the liveness
  // check does too: a declared icon that itself fetches 200 passes.
  // A host with no reachable icon at all still fails.
  try {
    const page = await fetch(`https://${host}/`, {
      headers: { 'User-Agent': BROWSER_UA, Accept: 'text/html,application/xhtml+xml' },
      redirect: 'follow',
      signal: AbortSignal.timeout(10000),
    });
    if (!page.ok) return false;
    const html = await page.text();
    const link = html.match(/<link[^>]*rel=["'](?:shortcut\s+)?icon["'][^>]*href=["']([^"']+)["']/i)
      ?? html.match(/<link[^>]*href=["']([^"']+)["'][^>]*rel=["'](?:shortcut\s+)?icon["']/i);
    if (!link) return false;
    const iconUrl = new URL(link[1], `https://${host}/`).toString();
    const icon = await fetch(iconUrl, {
      headers: { 'User-Agent': BROWSER_UA, Accept: 'image/*,*/*' },
      redirect: 'follow',
      signal: AbortSignal.timeout(10000),
    });
    return icon.status === 200;
  } catch {
    return false;
  }
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const auth = req.headers.get('Authorization') ?? '';
    if (!auth.startsWith('Bearer ')) return json({ error: 'missing authorization' }, 401);
    if (!SUPABASE_URL || !SUPABASE_ANON_KEY || !SERVICE_KEY) {
      return json({ error: 'could not resolve merchant domain' }, 500);
    }

    const userClient = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
      global: { headers: { Authorization: auth } },
    });
    const { data: { user }, error: userErr } = await userClient.auth.getUser();
    if (userErr || !user) return json({ error: 'unauthorized' }, 401);

    const body = await req.json().catch(() => ({}));
    const merchant = String(body.merchant ?? '').trim();
    if (!merchant) return json({ error: 'merchant is required' }, 400);

    const admin = createClient(SUPABASE_URL, SERVICE_KEY);
    const merchantKey = squash(merchant);
    if (!merchantKey) return json({ error: 'merchant is required' }, 400);

    // 1. Cache read: a live row (no expiry, or expiry in the future)
    //    is the answer — the merchant is looked up ONCE.
    const { data: cached, error: cacheErr } = await admin
      .from('merchant_domain_lookups')
      .select('domain, status, expires_at')
      .eq('merchant_key', merchantKey)
      .maybeSingle();
    if (cacheErr) {
      console.error('resolve-merchant-domain cache read failed:', cacheErr.message);
      return json({ error: 'could not resolve merchant domain' }, 500);
    }
    if (cached && (!cached.expires_at || new Date(cached.expires_at) > new Date())) {
      return json({
        domain: cached.status === 'found' ? cached.domain : null,
        status: cached.status,
        cached: true,
      });
    }

    const cleaned = cleanMerchantName(merchant);
    const merchantCore = squash(cleaned);
    const now = new Date();
    let domain: string | null = null;
    let searchFailed = false;

    // 2. Internet search (keyless, two sources) + confidence gate
    //    + favicon liveness, first passing candidate wins. No
    //    candidate from either source = the search failed (transient),
    //    not a confident not_found.
    try {
      const candidates = await searchCandidates(cleaned);
      if (candidates.length === 0) searchFailed = true;
      for (const candidate of candidates) {
        if (!corresponds(merchantCore, candidate)) continue;
        if (await faviconResolves(candidate)) {
          domain = candidate;
          break;
        }
      }
    } catch (e) {
      console.error('resolve-merchant-domain search failed:', (e as Error)?.message ?? e);
      searchFailed = true;
    }

    // 3. Cache the outcome. Found entries never expire; a confident
    //    not_found (search worked, nothing passed) expires in 90 days;
    //    a search failure (transient) expires in 1 day so a block
    //    never poisons the cache.
    const found = domain !== null;
    const expiresAt = found
      ? null
      : new Date(now.getTime() + (searchFailed ? 1 : 90) * 24 * 60 * 60 * 1000).toISOString();
    const { error: upsertErr } = await admin
      .from('merchant_domain_lookups')
      .upsert(
        {
          merchant_key: merchantKey,
          domain,
          status: found ? 'found' : 'not_found',
          looked_up_at: now.toISOString(),
          expires_at: expiresAt,
        },
        { onConflict: 'merchant_key' },
      );
    if (upsertErr) {
      console.error('resolve-merchant-domain cache write failed:', upsertErr.message);
      return json({ error: 'could not resolve merchant domain' }, 500);
    }
    return json({ domain, status: found ? 'found' : 'not_found', cached: false });
  } catch (e) {
    console.error('resolve-merchant-domain failed:', (e as Error)?.message ?? e);
    return json({ error: 'could not resolve merchant domain' }, 500);
  }
});
