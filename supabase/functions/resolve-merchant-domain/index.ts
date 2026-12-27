// resolve-merchant-domain — internet lookup for a merchant's official
// website domain, for the merchant-icon feature (Dec 1, 2026;
// acronym/title/fallback paths Dec 26, 2026 — KEREN SIMCHAS
// CHOSSON V'KALLAH -> kscvk.org, which the owner had to Google
// himself because the old lookup missed it twice over: both
// search sources returned nothing from the edge runtime that
// night, and the gate rejected acronym domains by construction).
//
// Contract: POST { "merchant": "<bank name, e.g. MACKENZIE CHILDS>" }
//   -> 200 { "domain": "<domain>" | null,
//            "status": "found" | "not_found",
//            "cached": true | false }
//   -> 400 { "error": "merchant is required" } (missing / blank merchant)
//   -> 401 { "error": "unauthorized" } (no valid user JWT)
//   -> 500 { "error": "could not resolve merchant domain" } (no service
//      key, or the cache read/write failed)
//
// Steps:
//   1. Squash the merchant name into merchant_key; read the cache
//      (merchant_domain_lookups). A live row is the answer — a
//      merchant is searched ONCE, ever (found never expires,
//      confident not_found 90 days, search-failed 1 day).
//   2. Search the internet (keyless, no API key, no per-lookup
//      cost): DuckDuckGo, Bing, Brave, Mojeek HTML in order,
//      first source with results wins. Datacenter egress gets
//      challenged/blocked by some of these some of the time, so
//      no single source is trusted to be up.
//   3. CONFIDENCE GATE — a wrong logo is worse than a letter
//      tile. A search candidate is accepted only via one of:
//        a. plain correspondence: merchant core contains domain
//           core (aggregator cores excluded unless the merchant
//           IS that company);
//        b. acronym + title: domain core = merchant initials
//           (KSCVK) AND the result title names the merchant in
//           full, confirmed by the homepage title;
//        c. title match: result title names the merchant in
//           full AND homepage title confirms it (aggregator
//           hosts excluded — their pages name merchants too).
//      Every accepted candidate must also have a resolving
//      favicon (root /favicon.ico, or a declared rel=icon).
//   4. Search-independent fallback, when search yields nothing
//      acceptable: generate a capped hypothesis set (initials /
//      squashed / hyphenated name on .org/.com) and accept one
//      ONLY when its homepage title names the merchant in full
//      and its favicon resolves. This is verification, not
//      guessing — an existing-but-unrelated domain fails the
//      title gate. This path is what finds kscvk.org on a night
//      when every search engine blocks the edge runtime.
//   5. Upsert the cache row and return.
//
// Cost bounds: cache-first; the client calls at most once per
// merchant per session and only for rows with no icon from any
// other source (suppressed/removed icons never call); search
// stops at the first answering source; fallback verification is
// capped at 8 candidates fetched in parallel with short
// timeouts. No paid API anywhere.
//
// Auth: the signed-in user's JWT (verify_jwt = true). No
// household scoping — the lookup is global. Cache writes are
// service-role only.
//
// DEPLOY NOTE: pure helpers live in ./merchant-domain.ts
// alongside this file (same pattern as gmail-poll's alongside
// copies); paste/deploy both. Service-role key in Edge Function
// secrets as SERVICE_ROLE_SECRET, falling back to the legacy
// SUPABASE_SERVICE_ROLE_KEY. The key NEVER reaches the client.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import {
  acronymCorresponds,
  candidateDomains,
  cleanMerchantName,
  corresponds,
  homepageTitle,
  isAggregatorDomain,
  parseBingResults,
  parseBraveResults,
  parseDuckDuckGoResults,
  parseMojeekResults,
  squash,
  titleMatchesMerchant,
  type SearchCandidate,
} from './merchant-domain.ts';

const SUPABASE_URL = Deno.env.get('SUPABASE_URL') ?? '';
const SUPABASE_ANON_KEY = Deno.env.get('SUPABASE_ANON_KEY') ?? '';
const SERVICE_KEY = Deno.env.get('SERVICE_ROLE_SECRET') ?? Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

const BROWSER_UA =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

async function fetchText(url: string, timeoutMs: number): Promise<Response | null> {
  try {
    return await fetch(url, {
      headers: { 'User-Agent': BROWSER_UA, Accept: 'text/html,application/xhtml+xml' },
      redirect: 'follow',
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch {
    return null;
  }
}

// Search the keyless sources in order; first with candidates
// wins. Empty array = every source blocked/empty (transient),
// which the caller treats as search-failed for cache expiry —
// the generated-candidate fallback still runs either way.
async function searchCandidates(cleaned: string): Promise<SearchCandidate[]> {
  const query = encodeURIComponent(`${cleaned} official website`);
  const sources: Array<{ url: string; parse: (html: string) => SearchCandidate[] }> = [
    { url: `https://html.duckduckgo.com/html/?q=${query}`, parse: parseDuckDuckGoResults },
    { url: `https://www.bing.com/search?q=${query}`, parse: parseBingResults },
    { url: `https://search.brave.com/search?q=${query}`, parse: parseBraveResults },
    { url: `https://www.mojeek.com/search?q=${query}`, parse: parseMojeekResults },
  ];
  for (const source of sources) {
    const res = await fetchText(source.url, 12000);
    if (!res || !res.ok) continue;
    const candidates = source.parse(await res.text().catch(() => ''));
    if (candidates.length > 0) return candidates.slice(0, 10);
  }
  return [];
}

interface Homepage {
  // Final host after redirects (www. stripped) — the domain to
  // cache when the homepage verifies, so a redirecting alias
  // caches the real site.
  host: string;
  title: string;
  html: string;
}

async function fetchHomepage(host: string): Promise<Homepage | null> {
  const res = await fetchText(`https://${host}/`, 8000);
  if (!res || !res.ok) return null;
  const html = (await res.text().catch(() => '')).slice(0, 200_000);
  if (!html) return null;
  let finalHost = host;
  try {
    finalHost = new URL(res.url).hostname.toLowerCase().replace(/^www\./, '') || host;
  } catch { /* keep the asked host */ }
  return { host: finalHost, title: homepageTitle(html), html };
}

// Favicon liveness: root /favicon.ico 200, or a declared
// rel=icon that fetches 200 (mackenzie-childs.com, sephora.com,
// lidl.com keep their real icon off the root path). Reuses the
// already-fetched homepage HTML when the caller has it.
async function faviconResolves(host: string, homepageHtml?: string): Promise<boolean> {
  try {
    const res = await fetch(`https://${host}/favicon.ico`, {
      headers: { 'User-Agent': BROWSER_UA, Accept: 'image/*,*/*' },
      redirect: 'follow',
      signal: AbortSignal.timeout(8000),
    });
    if (res.status === 200) return true;
  } catch { /* fall through to rel=icon */ }
  const html = homepageHtml ?? (await fetchHomepage(host))?.html;
  if (!html) return false;
  const link = html.match(/<link[^>]*rel=["'](?:shortcut\s+)?icon["'][^>]*href=["']([^"']+)["']/i)
    ?? html.match(/<link[^>]*href=["']([^"']+)["'][^>]*rel=["'](?:shortcut\s+)?icon["']/i);
  if (!link) return false;
  try {
    const iconUrl = new URL(link[1], `https://${host}/`).toString();
    const icon = await fetch(iconUrl, {
      headers: { 'User-Agent': BROWSER_UA, Accept: 'image/*,*/*' },
      redirect: 'follow',
      signal: AbortSignal.timeout(8000),
    });
    return icon.status === 200;
  } catch {
    return false;
  }
}

// Verify one host by homepage title + favicon. Returns the
// final host when both pass, else null. Used by the acronym /
// title search paths and by every generated candidate.
async function verifyByHomepageTitle(host: string, cleaned: string): Promise<string | null> {
  if (isAggregatorDomain(host)) return null;
  const home = await fetchHomepage(host);
  if (!home || isAggregatorDomain(home.host)) return null;
  if (!titleMatchesMerchant(home.title, cleaned)) return null;
  if (!await faviconResolves(home.host, home.html)) return null;
  return home.host;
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

    // 1. Cache read: a live row is the answer.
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

    // 2. Internet search + confidence gate, first passing
    //    candidate wins.
    const candidates = await searchCandidates(cleaned).catch(() => [] as SearchCandidate[]);
    if (candidates.length === 0) searchFailed = true;
    for (const candidate of candidates) {
      if (domain) break;
      // (a) Plain correspondence + favicon.
      if (corresponds(merchantCore, candidate.host)) {
        if (await faviconResolves(candidate.host)) domain = candidate.host;
        continue;
      }
      if (isAggregatorDomain(candidate.host)) continue;
      // (b) Acronym + result title, homepage-confirmed.
      // (c) Result title names the merchant, homepage-confirmed.
      if (titleMatchesMerchant(candidate.title, cleaned)
        || acronymCorresponds(cleaned, candidate.host)) {
        domain = await verifyByHomepageTitle(candidate.host, cleaned);
      }
    }

    // 3. Generated-candidate fallback: search blocked/empty, or
    //    nothing it returned passed the gate. Parallel verify,
    //    capped list, title+favicon or nothing.
    if (!domain) {
      const hypotheses = candidateDomains(cleaned)
        .filter((d) => !candidates.some((c) => c.host === d));
      const verified = await Promise.all(
        hypotheses.map((d) => verifyByHomepageTitle(d, cleaned)),
      );
      domain = verified.find((d) => d !== null) ?? null;
      // The fallback ran a real verification either way, so a
      // miss here is a confident not_found even when search was
      // blocked — unless every hypothesis fetch failed at the
      // network level, which verifyByHomepageTitle cannot
      // distinguish from a title miss. Keep the 1-day expiry
      // when search failed AND nothing verified: retrying
      // tomorrow costs one lookup, poisoning for 90 days costs
      // the icon.
    }

    // 4. Cache the outcome.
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
