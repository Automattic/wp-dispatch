// Shared code for Dispatch's counter: download counts and anonymous usage counts.
// Files starting with "_" are never routed. How it all works: counter/README.md.
//
// Nothing here stores an IP address, a user agent, a referrer, an account or a time finer than the day.

// ---------- settings (Space variables, with defaults) ----------

export const SITE = "https://dispatchapp.space.fast";

export function settings(env = {}) {
  return {
    site: env.SITE_URL || SITE,
    feed: env.FEED_URL || `${env.SITE_URL || SITE}/appcast.xml`,
    // A stable route on the website that release.sh points at the newest zip.
    latest: env.LATEST_URL || `${env.SITE_URL || SITE}/get/latest.zip`,
    prefix: env.TABLE_PREFIX || "wp_dc_",
    dialect: env.DB_DIALECT === "sqlite" ? "sqlite" : "mysql",
    off: env.COUNTS_OFF === "1" || env.COUNTS_OFF === "true",
    salt: env.INSTALL_SALT || "",
    // How long a download waits on counting before it redirects anyway (shorter in the tests).
    deadline: Number(env.COUNT_DEADLINE_MS) > 0 ? Number(env.COUNT_DEADLINE_MS) : COUNT_DEADLINE,
  };
}

// Limits on what /api/events takes.
export const MAX_BODY = 8 * 1024;
export const MAX_ENTRIES = 50;
export const MAX_N = 500;
// All of a batch's counts together. The app sends every 10 minutes, so a real batch is far below this.
export const MAX_BATCH_TOTAL = 2000;
export const PER_INSTALL_PER_DAY = 5000;
export const NEW_INSTALLS_PER_DAY = 20000;
export const KEEP_DAYS = 90;

// ---------- small helpers ----------

export function day(date = new Date()) {
  return date.toISOString().slice(0, 10);
}

export function daysAgo(n, date = new Date()) {
  return day(new Date(date.getTime() - n * 86400_000));
}

export const VERSION = /^\d{1,3}\.\d{1,3}(\.\d{1,3})?$/;

export function noStore(headers = {}) {
  return { "cache-control": "no-store", ...headers };
}

export function redirect(location) {
  return new Response(null, { status: 302, headers: noStore({ location }) });
}

export function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: noStore({ "content-type": "application/json; charset=utf-8" }),
  });
}

export function empty(status = 204) {
  return new Response(null, { status, headers: noStore() });
}

// Crawlers, link previewers, uptime checkers and command-line tools. Their downloads count as "bot".
const BOTS = /bot|crawl|spider|slurp|preview|slack|facebookexternalhit|whatsapp|telegram|discord|curl|wget|python|go-http|httpclient|okhttp|axios|node-fetch|undici|headless|lighthouse|monitor|uptime|pingdom|scan/i;

export function isBot(userAgent) {
  return !userAgent || BOTS.test(userAgent);
}

/// Sparkle sends "<CFBundleName><suffix>/<CFBundleShortVersionString> Sparkle/<version>" when it downloads
/// an update (SPUUserAgent+Private.m), so "Dispatch/0.7.0 Sparkle/2.10.0". Only the parsed version is
/// kept, never the user agent.
export function sparkleFrom(userAgent) {
  if (!/\bSparkle\//.test(userAgent || "")) return null;
  const m = /\bDispatch[^/]{0,20}\/(\d{1,3}\.\d{1,3}(?:\.\d{1,3})?)\b/.exec(userAgent);
  return { from: m ? m[1] : "" };
}

/// `promise`'s answer, or `fallback` once `ms` have passed, whichever is first. Never throws: a
/// rejection also gives `fallback`.
export function withDeadline(promise, ms, fallback) {
  let timer;
  const late = new Promise((resolve) => { timer = setTimeout(() => resolve(fallback), ms); });
  return Promise.race([Promise.resolve(promise).catch(() => fallback), late]).finally(() => clearTimeout(timer));
}

// The longest a download waits on counting (the feed and the database together) before it redirects anyway.
export const COUNT_DEADLINE = 4000;

export async function sha256(text) {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// ---------- the newest version, from the website's update feed ----------
// Read at most every 5 minutes. Only used to label first-time downloads: the redirect itself goes to
// the website's stable /get/latest.zip, so a stale answer never sends anyone to a missing file.

let feedCache = { version: null, at: 0 };
const FEED_TTL = 5 * 60_000;
export const FEED_TIMEOUT = 3000;

export function resetFeedCache() {
  feedCache = { version: null, at: 0 };
}

export async function latestVersion(env) {
  const now = Date.now();
  if (feedCache.version && now - feedCache.at < FEED_TTL) return feedCache.version;
  const ctl = new AbortController();
  const t = setTimeout(() => ctl.abort(), FEED_TIMEOUT);
  try {
    // The timeout covers the body too: a feed that answers and then stalls can't hold anyone up.
    const read = (async () => {
      const res = await (env.fetch || fetch)(settings(env).feed, { signal: ctl.signal });
      return res.ok ? await res.text() : "";
    })();
    const text = await withDeadline(read, FEED_TIMEOUT, "");
    const m = /<sparkle:shortVersionString>\s*([^<\s]+)\s*</.exec(text || "");
    if (m && VERSION.test(m[1])) {
      feedCache = { version: m[1], at: now };
      return m[1];
    }
  } catch {
  } finally {
    clearTimeout(t);
    ctl.abort();
  }
  // Keep the last answer for another try later; "unknown" when there never was one.
  return feedCache.version || "unknown";
}

// ---------- database ----------
// env.DB is D1-shaped: MySQL on Spacefast (live), SQLite in the tests (DB_DIALECT=sqlite). Only the
// upsert differs between the two. Every count is added with one atomic statement.

export function tables(env) {
  const p = settings(env).prefix;
  return { downloads: `${p}downloads`, events: `${p}events`, installs: `${p}installs`, budget: `${p}budget` };
}

// Once per database binding (a worker keeps one; each test makes its own).
const schemaReady = new WeakMap();

export async function ensureSchema(env) {
  const DB = env.DB;
  if (!DB) throw new Error("No database binding (env.DB) on this worker.");
  if (schemaReady.has(DB)) return schemaReady.get(DB);
  const t = tables(env);
  const ready = (async () => {
    await DB.prepare(`CREATE TABLE IF NOT EXISTS ${t.downloads} (
      day CHAR(10) NOT NULL,
      kind VARCHAR(16) NOT NULL,
      version VARCHAR(16) NOT NULL,
      from_version VARCHAR(16) NOT NULL,
      n INTEGER NOT NULL,
      PRIMARY KEY (day, kind, version, from_version))`).run();
    await DB.prepare(`CREATE TABLE IF NOT EXISTS ${t.events} (
      day CHAR(10) NOT NULL,
      event VARCHAR(32) NOT NULL,
      label VARCHAR(40) NOT NULL,
      app_version VARCHAR(16) NOT NULL,
      n INTEGER NOT NULL,
      PRIMARY KEY (day, event, label, app_version))`).run();
    await DB.prepare(`CREATE TABLE IF NOT EXISTS ${t.installs} (
      day CHAR(10) NOT NULL,
      install CHAR(64) NOT NULL,
      app_version VARCHAR(16) NOT NULL,
      os_major INTEGER NOT NULL,
      n INTEGER NOT NULL,
      PRIMARY KEY (day, install))`).run();
    await DB.prepare(`CREATE TABLE IF NOT EXISTS ${t.budget} (
      day CHAR(10) NOT NULL PRIMARY KEY,
      n INTEGER NOT NULL)`).run();
  })();
  schemaReady.set(DB, ready);
  try {
    await ready;
  } catch (e) {
    schemaReady.delete(DB);
    throw e;
  }
  return ready;
}

/// One statement that adds `add` to `n` in the row with these key values, making the row if it's new.
/// `also` sets other columns to the new values on an existing row (an install's newest app version).
export function addTo(env, table, keys, add, also = {}) {
  const cols = [...Object.keys(keys), ...Object.keys(also), "n"];
  const vals = [...Object.values(keys), ...Object.values(also), add];
  const marks = cols.map(() => "?").join(", ");
  const sets = Object.keys(also);
  let sql;
  if (settings(env).dialect === "sqlite") {
    const extra = sets.map((c) => `, ${c} = excluded.${c}`).join("");
    sql = `INSERT INTO ${table} (${cols.join(", ")}) VALUES (${marks}) ON CONFLICT (${Object.keys(keys).join(", ")}) DO UPDATE SET n = n + ?${extra}`;
  } else {
    const extra = sets.map((c) => `, ${c} = VALUES(${c})`).join("");
    sql = `INSERT INTO ${table} (${cols.join(", ")}) VALUES (${marks}) ON DUPLICATE KEY UPDATE n = n + ?${extra}`;
  }
  return env.DB.prepare(sql).bind(...vals, add);
}

export async function rows(stmt) {
  const r = await stmt.all();
  return (r && r.results) || [];
}

/// Adds one download. Never throws: a lost count must never cost anyone their download.
export async function countDownload(env, kind, version, from = "") {
  if (settings(env).off) return false;
  try {
    await ensureSchema(env);
    await addTo(env, tables(env).downloads, { day: day(), kind, version, from_version: from }, 1).run();
    return true;
  } catch (e) {
    console.error("download not counted", String(e && e.message || e).slice(0, 200));
    return false;
  }
}
