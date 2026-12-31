// node --test counter/test
import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { GET as download, HEAD as downloadHead } from "../functions/download.js";
import { GET as update, HEAD as updateHead } from "../functions/update/[file].js";
import { POST as events } from "../functions/api/events.js";
import { GET as prune } from "../functions/api/prune.js";
import { GET as countsRoute, counts } from "../functions/api/counts.js";
import { EVENTS } from "../functions/_events.js";
import { FEED_TIMEOUT, NEW_INSTALLS_PER_DAY, PER_INSTALL_PER_DAY, daysAgo, ensureSchema, latestVersion, resetFeedCache, sha256, tables } from "../functions/_lib.js";
import { get, post, testDB, testEnv } from "./db.mjs";

const SPARKLE = "Dispatch/0.7.0 Sparkle/2.10.0";
const INSTALL = "a".repeat(64);

beforeEach(() => resetFeedCache());

const all = (env, sql, ...args) => env.DB.sqlite.prepare(sql).all(...args).map((r) => ({ ...r }));
const downloads = (env) => all(env, `SELECT kind, version, from_version, n FROM ${tables(env).downloads} ORDER BY kind, version`);

function batch(over = {}) {
  return { install: INSTALL, app: "0.8.0", os: 15, events: [{ name: "app_opened", n: 1 }], ...over };
}

// ---------- the event list ----------

test("the service's event list is counter/events.json", () => {
  const canonical = JSON.parse(fs.readFileSync(new URL("../events.json", import.meta.url), "utf8"));
  assert.deepEqual(EVENTS, canonical);
});

// ---------- first-time downloads ----------

test("/download counts a first-time download of the newest version and redirects to the stable latest route", async () => {
  const env = testEnv();
  const res = await download(get("/download"), { env });
  assert.equal(res.status, 302);
  assert.equal(res.headers.get("location"), "https://dispatchapp.space.fast/get/latest.zip");
  assert.equal(res.headers.get("cache-control"), "no-store");
  assert.deepEqual(downloads(env), [{ kind: "first", version: "0.8.0", from_version: "", n: 1 }]);
  await download(get("/download"), { env });
  assert.equal(downloads(env)[0].n, 2);
});

test("/download from a crawler or curl counts as bot, and HEAD isn't counted", async () => {
  const env = testEnv();
  await download(get("/download", "Slackbot-LinkExpanding 1.0"), { env });
  await download(get("/download", "curl/8.7.1"), { env });
  await download(get("/download", ""), { env });
  const head = await downloadHead(get("/download", undefined, "HEAD"), { env });
  assert.equal(head.status, 302);
  assert.deepEqual(downloads(env), [{ kind: "bot", version: "0.8.0", from_version: "", n: 3 }]);
});

test("/download still redirects when the feed can't be read, labelled unknown", async () => {
  const env = testEnv({ fetch: async () => { throw new Error("offline"); } });
  const res = await download(get("/download"), { env });
  assert.equal(res.status, 302);
  assert.equal(res.headers.get("location"), "https://dispatchapp.space.fast/get/latest.zip");
  assert.equal(downloads(env)[0].version, "unknown");
});

test("/download still redirects when the database write fails", async () => {
  const env = testEnv({ DB: testDB({ failWrites: true }) });
  const res = await download(get("/download"), { env });
  assert.equal(res.status, 302);
  assert.equal(res.headers.get("location"), "https://dispatchapp.space.fast/get/latest.zip");
});

test("/download with no database at all still redirects", async () => {
  const env = testEnv({ DB: undefined });
  const res = await download(get("/download"), { env });
  assert.equal(res.status, 302);
});

test("the feed is read at most every 5 minutes", async () => {
  let reads = 0;
  const env = testEnv({ fetch: async () => { reads++; return new Response("<sparkle:shortVersionString>0.8.0</sparkle:shortVersionString>"); } });
  await download(get("/download"), { env });
  await download(get("/download"), { env });
  assert.equal(reads, 1);
});

// ---------- update downloads ----------

test("/update/<v>.zip from Sparkle counts an update with its from-version and redirects to that zip", async () => {
  const env = testEnv();
  const res = await update(get("/update/0.8.0.zip", SPARKLE), { env, params: { file: "0.8.0.zip" } });
  assert.equal(res.status, 302);
  assert.equal(res.headers.get("location"), "https://dispatchapp.space.fast/releases/Dispatch-0.8.0.zip");
  assert.deepEqual(downloads(env), [{ kind: "update", version: "0.8.0", from_version: "0.7.0", n: 1 }]);
});

test("/update from a browser counts as update-other, and from curl as bot, never as an update", async () => {
  const env = testEnv();
  await update(get("/update/0.8.0.zip"), { env, params: { file: "0.8.0.zip" } });
  await update(get("/update/0.8.0.zip", "curl/8.7.1"), { env, params: { file: "0.8.0.zip" } });
  assert.deepEqual(downloads(env), [
    { kind: "bot", version: "0.8.0", from_version: "", n: 1 },
    { kind: "update-other", version: "0.8.0", from_version: "", n: 1 },
  ]);
});

test("Sparkle without a Dispatch version still counts as an update", async () => {
  const env = testEnv();
  await update(get("/update/0.8.0.zip", "Sparkle/2.10.0"), { env, params: { file: "0.8.0.zip" } });
  assert.deepEqual(downloads(env), [{ kind: "update", version: "0.8.0", from_version: "", n: 1 }]);
});

test("first-time and update downloads never share a row", async () => {
  const env = testEnv();
  await download(get("/download"), { env });
  await update(get("/update/0.8.0.zip", SPARKLE), { env, params: { file: "0.8.0.zip" } });
  const c = await counts(env);
  assert.deepEqual(c.downloads.first, { today: 1, total: 1 });
  assert.deepEqual(c.downloads.update, { today: 1, total: 1 });
  assert.deepEqual(c.downloads.updatePaths, [{ from: "0.7.0", to: "0.8.0", today: 1, total: 1 }]);
});

test("/update refuses anything but <version>.zip, and HEAD isn't counted", async () => {
  const env = testEnv();
  for (const file of ["latest.zip", "0.8.0", "../x.zip", "0.8.0.zip.exe"]) {
    const res = await update(get(`/update/${file}`, SPARKLE), { env, params: { file } });
    assert.equal(res.status, 404, file);
  }
  const head = await updateHead(get("/update/0.8.0.zip", SPARKLE, "HEAD"), { env, params: { file: "0.8.0.zip" } });
  assert.equal(head.status, 302);
  await ensureSchema(env);
  assert.deepEqual(downloads(env), []);
});

test("/update still redirects when the database write fails", async () => {
  const env = testEnv({ DB: testDB({ failWrites: true }) });
  const res = await update(get("/update/0.8.0.zip", SPARKLE), { env, params: { file: "0.8.0.zip" } });
  assert.equal(res.status, 302);
  assert.equal(res.headers.get("location"), "https://dispatchapp.space.fast/releases/Dispatch-0.8.0.zip");
});

// A database whose every call never finishes.
function stalledDB() {
  const never = () => new Promise(() => {});
  const stmt = { bind: () => stmt, run: never, first: never, all: never };
  return { prepare: () => stmt, batch: never };
}

// A feed that answers, then never finishes its body.
const stalledFeed = async (url, { signal } = {}) => new Response(new ReadableStream({
  start(c) {
    c.enqueue(new TextEncoder().encode("<rss>"));
    signal?.addEventListener("abort", () => c.error(new Error("aborted")));
  },
}));

test("/download and /update still redirect when the database never answers", async () => {
  const env = testEnv({ DB: stalledDB(), COUNT_DEADLINE_MS: "100" });
  const t0 = Date.now();
  const res = await download(get("/download"), { env });
  assert.equal(res.status, 302);
  assert.equal(res.headers.get("location"), "https://dispatchapp.space.fast/get/latest.zip");
  const up = await update(get("/update/0.8.0.zip", SPARKLE), { env, params: { file: "0.8.0.zip" } });
  assert.equal(up.status, 302);
  assert.equal(up.headers.get("location"), "https://dispatchapp.space.fast/releases/Dispatch-0.8.0.zip");
  assert.ok(Date.now() - t0 < 1000, "both redirected within their deadlines");
});

test("/download still redirects when the feed's body never finishes", async () => {
  const env = testEnv({ fetch: stalledFeed, COUNT_DEADLINE_MS: "100" });
  const t0 = Date.now();
  const res = await download(get("/download"), { env });
  assert.equal(res.status, 302);
  assert.ok(Date.now() - t0 < 1000);
});

test("reading the feed gives up on a stalled body after its own timeout", async () => {
  const env = testEnv({ fetch: stalledFeed });
  const t0 = Date.now();
  assert.equal(await latestVersion(env), "unknown");
  const took = Date.now() - t0;
  assert.ok(took >= FEED_TIMEOUT - 50 && took < FEED_TIMEOUT + 1000, `took ${took} ms`);
});

test("COUNTS_OFF stops counting downloads but they still redirect", async () => {
  const env = testEnv({ COUNTS_OFF: "1" });
  assert.equal((await download(get("/download"), { env })).status, 302);
  assert.equal((await update(get("/update/0.8.0.zip", SPARKLE), { env, params: { file: "0.8.0.zip" } })).status, 302);
  await ensureSchema(env);
  assert.deepEqual(downloads(env), []);
});

// ---------- usage counts ----------

test("a batch is counted, with the install ID hashed again before it's stored", async () => {
  const env = testEnv();
  const res = await events(post("/api/events", batch({ events: [
    { name: "app_opened", n: 1 },
    { name: "section_viewed", label: "browse", n: 3 },
    { name: "section_viewed", label: "browse", n: 2 },
  ] })), { env });
  assert.equal(res.status, 204);
  const t = tables(env);
  const installs = all(env, `SELECT * FROM ${t.installs}`);
  assert.equal(installs.length, 1);
  assert.notEqual(installs[0].install, INSTALL);
  assert.equal(installs[0].install, await sha256(`test-salt:${INSTALL}`));
  assert.equal(installs[0].n, 6);
  assert.equal(installs[0].app_version, "0.8.0");
  assert.equal(installs[0].os_major, 15);
  assert.deepEqual(all(env, `SELECT event, label, app_version, n FROM ${t.events} ORDER BY event`), [
    { event: "app_opened", label: "", app_version: "0.8.0", n: 1 },
    { event: "section_viewed", label: "browse", app_version: "0.8.0", n: 5 },
  ]);
});

test("the events table has no install ID and no macOS version", async () => {
  const env = testEnv();
  await ensureSchema(env);
  const cols = all(env, `PRAGMA table_info(${tables(env).events})`).map((c) => c.name);
  assert.deepEqual(cols, ["day", "event", "label", "app_version", "n"]);
  const dcols = all(env, `PRAGMA table_info(${tables(env).downloads})`).map((c) => c.name);
  assert.deepEqual(dcols, ["day", "kind", "version", "from_version", "n"]);
});

test("unknown events and labels are dropped, and a batch of only those is refused", async () => {
  const env = testEnv();
  const res = await events(post("/api/events", batch({ events: [
    { name: "app_opened", n: 1 },
    { name: "search", label: "hello", n: 1 },
    { name: "section_viewed", label: "settings", n: 1 },
    { name: "app_opened", label: "extra", n: 1 },
  ] })), { env });
  assert.equal(res.status, 204);
  assert.deepEqual(all(env, `SELECT event, label FROM ${tables(env).events}`), [{ event: "app_opened", label: "" }]);
  const none = await events(post("/api/events", batch({ events: [{ name: "search", label: "x", n: 1 }] })), { env });
  assert.equal(none.status, 422);
});

test("bad batches are refused", async () => {
  const env = testEnv();
  const cases = [
    [batch({ install: "not-hex" }), 422],
    [batch({ install: "A".repeat(64) }), 422],
    [batch({ app: "0.8.0-beta" }), 422],
    [batch({ app: "<script>" }), 422],
    [batch({ os: "15" }), 422],
    [batch({ os: 9 }), 422],
    [batch({ events: [] }), 422],
    [batch({ events: Array.from({ length: 51 }, () => ({ name: "app_opened", n: 1 })) }), 422],
    [batch({ events: [{ name: "app_opened", n: 501 }] }), 422],
    [batch({ events: [{ name: "app_opened", n: 0 }] }), 422],
    [batch({ events: Array.from({ length: 5 }, () => ({ name: "app_opened", n: 500 })) }), 422], // 2,500 in one batch
    [batch({ events: [{ name: "app_opened", n: 1.5 }] }), 422],
    ["not json", 400],
    [JSON.stringify(batch()) + " ".repeat(9000), 413],
  ];
  for (const [body, status] of cases) {
    const res = await events(post("/api/events", body), { env });
    assert.equal(res.status, status, typeof body === "string" ? body.slice(0, 30) : JSON.stringify(body).slice(0, 80));
  }
});

test("without INSTALL_SALT nothing is stored", async () => {
  const env = testEnv({ INSTALL_SALT: "" });
  const res = await events(post("/api/events", batch()), { env });
  assert.equal(res.status, 503);
});

test("COUNTS_OFF takes the batch and stores nothing", async () => {
  const env = testEnv({ COUNTS_OFF: "1" });
  const res = await events(post("/api/events", batch()), { env });
  assert.equal(res.status, 204);
  await ensureSchema(env);
  assert.deepEqual(all(env, `SELECT * FROM ${tables(env).installs}`), []);
});

test("an install's counts past the daily cap are ignored", async () => {
  const env = testEnv();
  const big = { events: Array.from({ length: 4 }, () => ({ name: "app_opened", n: 500 })) };
  for (let i = 0; i < 2; i++) await events(post("/api/events", batch(big)), { env }); // 4,000
  const over = await events(post("/api/events", batch(big)), { env }); // would be 6,000
  assert.equal(over.status, 204);
  await events(post("/api/events", batch()), { env }); // 4,001: still under
  assert.equal(all(env, `SELECT n FROM ${tables(env).events}`)[0].n, 4001);
  assert.ok(all(env, `SELECT n FROM ${tables(env).installs}`)[0].n <= PER_INSTALL_PER_DAY);
});

test("the body limit is in bytes", async () => {
  const env = testEnv();
  // Under 8,192 characters but over 8,192 bytes.
  const res = await events(post("/api/events", JSON.stringify(batch()) + " ".repeat(10) + "é".repeat(4100)), { env });
  assert.equal(res.status, 413);
});

test("new installs past the day's budget are refused, known ones still count", async () => {
  const env = testEnv();
  await events(post("/api/events", batch()), { env });
  env.DB.sqlite.prepare(`UPDATE ${tables(env).budget} SET n = ?`).run(NEW_INSTALLS_PER_DAY);
  const known = await events(post("/api/events", batch()), { env });
  assert.equal(known.status, 204);
  const fresh = await events(post("/api/events", batch({ install: "b".repeat(64) })), { env });
  assert.equal(fresh.status, 429);
  assert.equal(all(env, `SELECT COUNT(*) AS c FROM ${tables(env).installs}`)[0].c, 1);
});

test("a batch is all or nothing when a write fails", async () => {
  const env = testEnv({ DB: testDB({ failWrites: true }) });
  const res = await events(post("/api/events", batch()), { env });
  assert.equal(res.status, 500);
  assert.deepEqual(all(env, `SELECT * FROM ${tables(env).events}`), []);
});

test("two batches at once both count", async () => {
  const env = testEnv();
  await Promise.all([
    events(post("/api/events", batch({ events: [{ name: "post_liked", n: 2 }] })), { env }),
    events(post("/api/events", batch({ events: [{ name: "post_liked", n: 3 }] })), { env }),
  ]);
  assert.equal(all(env, `SELECT n FROM ${tables(env).events} WHERE event = 'post_liked'`)[0].n, 5);
  assert.equal(all(env, `SELECT n FROM ${tables(env).installs}`)[0].n, 5);
  assert.equal(all(env, `SELECT n FROM ${tables(env).budget}`)[0].n, 1);
});

test("an install's row keeps its newest app version", async () => {
  const env = testEnv();
  await events(post("/api/events", batch({ app: "0.7.9" })), { env });
  await events(post("/api/events", batch({ app: "0.8.0" })), { env });
  const rows = all(env, `SELECT app_version, n FROM ${tables(env).installs}`);
  assert.deepEqual(rows, [{ app_version: "0.8.0", n: 2 }]);
});

// ---------- cleanup and the counts ----------

test("/api/prune deletes install and budget rows older than 90 days, and keeps totals", async () => {
  const env = testEnv();
  await events(post("/api/events", batch()), { env });
  await download(get("/download"), { env });
  const t = tables(env);
  const old = daysAgo(91);
  env.DB.sqlite.prepare(`INSERT INTO ${t.installs} (day, install, app_version, os_major, n) VALUES (?, ?, '0.7.0', 14, 3)`).run(old, "c".repeat(64));
  env.DB.sqlite.prepare(`INSERT INTO ${t.budget} (day, n) VALUES (?, 1)`).run(old);
  env.DB.sqlite.prepare(`INSERT INTO ${t.events} (day, event, label, app_version, n) VALUES (?, 'app_opened', '', '0.7.0', 3)`).run(old);
  env.DB.sqlite.prepare(`INSERT INTO ${t.downloads} (day, kind, version, from_version, n) VALUES (?, 'first', '0.7.0', '', 7)`).run(old);
  const res = await prune(get("/api/prune"), { env });
  assert.equal(res.status, 204);
  assert.equal(all(env, `SELECT COUNT(*) AS c FROM ${t.installs} WHERE day < ?`, daysAgo(90))[0].c, 0);
  assert.equal(all(env, `SELECT COUNT(*) AS c FROM ${t.budget} WHERE day < ?`, daysAgo(90))[0].c, 0);
  assert.equal(all(env, `SELECT COUNT(*) AS c FROM ${t.installs}`)[0].c, 1);
  assert.equal(all(env, `SELECT COUNT(*) AS c FROM ${t.events} WHERE day = ?`, old)[0].c, 1);
  assert.equal(all(env, `SELECT COUNT(*) AS c FROM ${t.downloads} WHERE day = ?`, old)[0].c, 1);
});

test("/api/prune keeps an install row for 90 full days after its day, and deletes it on the 91st", async () => {
  const env = testEnv();
  await ensureSchema(env);
  const t = tables(env);
  for (const n of [0, 89, 90, 91, 92]) {
    env.DB.sqlite.prepare(`INSERT INTO ${t.installs} (day, install, app_version, os_major, n) VALUES (?, ?, '0.7.0', 14, 1)`).run(daysAgo(n), String(n).padStart(64, "0"));
    env.DB.sqlite.prepare(`INSERT INTO ${t.budget} (day, n) VALUES (?, 1)`).run(daysAgo(n));
  }
  assert.equal((await prune(get("/api/prune"), { env })).status, 204);
  const kept = all(env, `SELECT day FROM ${t.installs} ORDER BY day DESC`).map((r) => r.day);
  assert.deepEqual(kept, [daysAgo(0), daysAgo(89), daysAgo(90)]);
  assert.deepEqual(all(env, `SELECT day FROM ${t.budget} ORDER BY day DESC`).map((r) => r.day), kept);
});

test("/api/counts gives active installs, versions and event totals", async () => {
  const env = testEnv();
  await events(post("/api/events", batch({ events: [{ name: "section_viewed", label: "browse", n: 2 }] })), { env });
  await events(post("/api/events", batch({ install: "b".repeat(64), app: "0.7.0", os: 14 })), { env });
  const t = tables(env);
  env.DB.sqlite.prepare(`INSERT INTO ${t.installs} (day, install, app_version, os_major, n) VALUES (?, ?, '0.7.0', 14, 1)`).run(daysAgo(10), "d".repeat(64));
  const res = await countsRoute(get("/api/counts"), { env });
  assert.equal(res.status, 200);
  const c = await res.json();
  assert.deepEqual([c.installs.today, c.installs.last7, c.installs.last30], [2, 2, 3]);
  const byValue = (a, b) => a.value.localeCompare(b.value);
  assert.deepEqual([...c.installs.versions].sort(byValue), [{ value: "0.7.0", n: 1 }, { value: "0.8.0", n: 1 }]);
  assert.deepEqual([...c.installs.macOS].sort(byValue), [{ value: "14", n: 1 }, { value: "15", n: 1 }]);
  assert.ok(c.events.some((e) => e.event === "section_viewed" && e.label === "browse" && e.today === 2 && e.last30 === 2));
  assert.deepEqual(c.downloads.first, { today: 0, total: 0 });
});
