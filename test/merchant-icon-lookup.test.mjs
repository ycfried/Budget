// Merchant icon lookup (owner, Dec 26, 2026): unknown merchants
// like KEREN SIMCHAS CHOSSON V'KALLAH auto-find kscvk.org —
// acronym domain, homepage-title verified — without the user
// Googling it. Run with:
//   node --test test/merchant-icon-lookup.test.mjs
// Pure helpers in the function's alongside merchant-domain.ts,
// imported directly (Node type-strips .ts), so the tested code
// IS the deployed code.

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  acronymCorresponds,
  candidateDomains,
  cleanMerchantName,
  corresponds,
  homepageTitle,
  isAggregatorDomain,
  merchantInitials,
  parseBingResults,
  parseBraveResults,
  parseDuckDuckGoResults,
  parseMojeekResults,
  squash,
  titleMatchesMerchant,
} from '../supabase/functions/resolve-merchant-domain/merchant-domain.ts';

const KEREN = "KEREN SIMCHAS CHOSSON V'KALLAH";

// --- The owner's exact case -------------------------------------

test('keren: initials are KSCVK, acronym domain lines up', () => {
  const cleaned = cleanMerchantName(KEREN);
  assert.equal(merchantInitials(cleaned), 'KSCVK');
  assert.equal(acronymCorresponds(cleaned, 'kscvk.org'), true);
  // The old gate rejected it by construction — pin that the
  // plain path still does (acronym is a separate, verified path).
  assert.equal(corresponds(squash(cleaned), 'kscvk.org'), false);
});

test('keren: homepage title names the merchant in full', () => {
  const cleaned = cleanMerchantName(KEREN);
  assert.equal(
    titleMatchesMerchant("Keren Simchas Chosson V'Kallah", cleaned),
    true,
  );
  assert.equal(
    titleMatchesMerchant('Keren Simchas Chosson V’Kallah | Donate', cleaned),
    true,
  );
});

test('keren: candidate hypotheses include kscvk.org first', () => {
  const candidates = candidateDomains(cleanMerchantName(KEREN));
  assert.equal(candidates[0], 'kscvk.org');
  assert.ok(candidates.includes('kscvk.com'));
  assert.ok(candidates.length <= 8);
});

// --- Confidence gate: wrong logo worse than letter tile ---------

test('title gate: partial name in title does not pass', () => {
  const cleaned = cleanMerchantName(KEREN);
  assert.equal(titleMatchesMerchant('Keren Simchas — Home', cleaned), false);
  assert.equal(titleMatchesMerchant('Welcome to our site', cleaned), false);
  assert.equal(titleMatchesMerchant('', cleaned), false);
});

test('title gate: parked / for-sale pages never pass', () => {
  const cleaned = cleanMerchantName(KEREN);
  assert.equal(
    titleMatchesMerchant("Keren Simchas Chosson V'Kallah — Domain For Sale", cleaned),
    false,
  );
});

test('title gate: single short word proves nothing', () => {
  assert.equal(titleMatchesMerchant('Ross Stores Official Site', 'ROSS'), false);
  // One long distinctive word as a whole token does pass.
  assert.equal(titleMatchesMerchant('Sweetgreen | Healthy Food', 'SWEETGREEN'), true);
});

test('plain gate: merchant-contains-domain only, aggregators excluded', () => {
  assert.equal(corresponds('MACKENZIECHILDS', 'mackenzie-childs.com'), true);
  assert.equal(corresponds('MORTGAGE', 'mortgagecalculator.org'), false);
  // Platform contained in a longer merchant name is not the merchant.
  assert.equal(corresponds('CHARIDYJEWISLOSANGELES', 'charidy.com'), false);
  assert.equal(corresponds('AMAZON', 'amazon.com'), true);
  assert.equal(isAggregatorDomain('charidy.com'), true);
  assert.equal(isAggregatorDomain('kscvk.org'), false);
});

test('acronym gate: needs 3+ words, exact initials only', () => {
  assert.equal(merchantInitials('BLUE BOTTLE'), null);
  assert.equal(acronymCorresponds('BLUE BOTTLE COFFEE', 'bbc.com'), true);
  assert.equal(acronymCorresponds('BLUE BOTTLE COFFEE', 'bbco.com'), false);
});

test('candidates: capped, deduped, plausible shapes only', () => {
  for (const name of ['BELLUNO CAFE', 'SWEETGREEN', 'THE HOME DEPOT', KEREN]) {
    const candidates = candidateDomains(cleanMerchantName(name));
    assert.ok(candidates.length <= 8, name);
    assert.equal(new Set(candidates).size, candidates.length, name);
    for (const c of candidates) assert.match(c, /^[a-z0-9-]+\.(org|com)$/);
  }
  assert.ok(candidateDomains('BELLUNO CAFE').includes('bellunocafe.org'));
});

// --- Search parsers keep host + title paired --------------------

test('bing parser pairs cite host with h2 title', () => {
  const html = `<li class="b_algo"><h2><a href="https://www.bing.com/ck/a?u=x">Keren Simchas Chosson V'Kallah</a></h2><cite>https://www.kscvk.org</cite></li>`;
  assert.deepEqual(parseBingResults(html), [
    { host: 'kscvk.org', title: "Keren Simchas Chosson V'Kallah" },
  ]);
});

test('duckduckgo parser unwraps uddg and keeps title', () => {
  const html = `<a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.kscvk.org%2F">Keren Simchas Chosson V'Kallah</a>`;
  assert.deepEqual(parseDuckDuckGoResults(html), [
    { host: 'kscvk.org', title: "Keren Simchas Chosson V'Kallah" },
  ]);
});

test('mojeek parser reads title anchors', () => {
  const html = `<a class="title" href="https://www.kscvk.org/">Keren Simchas Chosson V'Kallah</a>`;
  assert.deepEqual(parseMojeekResults(html), [
    { host: 'kscvk.org', title: "Keren Simchas Chosson V'Kallah" },
  ]);
});

test('brave parser skips brave hosts and short anchors', () => {
  const html = `
    <a href="https://search.brave.com/search?q=x">Brave Search results page</a>
    <a href="https://www.kscvk.org/"><div class="title">Keren Simchas Chosson V'Kallah</div></a>
    <a href="https://example.com/">Hi</a>`;
  assert.deepEqual(parseBraveResults(html), [
    { host: 'kscvk.org', title: "Keren Simchas Chosson V'Kallah" },
  ]);
});

test('homepageTitle reads title, then og:site_name', () => {
  assert.equal(
    homepageTitle("<html><head><title>Keren Simchas Chosson V'Kallah</title></head>"),
    "Keren Simchas Chosson V'Kallah",
  );
  assert.equal(
    homepageTitle('<meta property="og:site_name" content="KSCVK Charity">'),
    'KSCVK Charity',
  );
  assert.equal(homepageTitle('<html><body>no title</body>'), '');
});

// --- Wiring pins -------------------------------------------------

test('index.ts uses all four sources + fallback + cache expiries', () => {
  const src = readFileSync(
    new URL('../supabase/functions/resolve-merchant-domain/index.ts', import.meta.url),
    'utf8',
  );
  for (const needle of [
    'parseDuckDuckGoResults', 'parseBingResults',
    'parseBraveResults', 'parseMojeekResults',
    'candidateDomains', 'verifyByHomepageTitle',
    'acronymCorresponds', 'titleMatchesMerchant',
    "from './merchant-domain.ts'",
  ]) {
    assert.ok(src.includes(needle), needle);
  }
  // Found never expires; search-failed retries in 1 day;
  // confident not_found in 90.
  assert.match(src, /searchFailed \? 1 : 90/);
});
