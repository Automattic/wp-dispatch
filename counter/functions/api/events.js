import { allowed } from "../_events.js";
import {
  MAX_BATCH_TOTAL, MAX_BODY, MAX_ENTRIES, MAX_N, NEW_INSTALLS_PER_DAY, PER_INSTALL_PER_DAY, VERSION,
  addTo, day, empty, ensureSchema, json, settings, sha256, tables,
} from "../_lib.js";

// POST /api/events — a batch of anonymous usage counts from Dispatch.
//
//   { install: <64 hex: the app's SHA-256 of its random install ID>,
//     app: "0.8.0", os: 15,
//     events: [{ name: "section_viewed", label: "browse", n: 3 }, …] }
//
// The install value is hashed again with INSTALL_SALT before it's stored. Entries whose name or label
// isn't on the list (_events.js) are dropped. Answers 204 when the batch was taken (or quietly
// ignored: past an install's daily cap, or with COUNTS_OFF), 400/413/422 for a bad batch, 429 when
// the day's budget of new installs is used up, 503 when the service isn't set up. The app ignores
// the answer either way.
export async function POST(request, { env = {} } = {}) {
  const cfg = settings(env);
  if (cfg.off) return empty(204);
  if (!cfg.salt) return json({ error: "Not set up." }, 503);

  // Bytes, not characters: refuse a declared size over the limit before reading, then check what came.
  if (Number(request.headers.get("content-length") || 0) > MAX_BODY) return json({ error: "Too big." }, 413);
  const bytes = await request.arrayBuffer();
  if (bytes.byteLength > MAX_BODY) return json({ error: "Too big." }, 413);
  const text = new TextDecoder().decode(bytes);
  let input;
  try {
    input = JSON.parse(text);
  } catch {
    return json({ error: "Not JSON." }, 400);
  }
  if (!input || typeof input !== "object") return json({ error: "Not a batch." }, 400);

  const install = String(input.install || "");
  const app = String(input.app || "");
  const os = input.os;
  if (!/^[0-9a-f]{64}$/.test(install)) return json({ error: "Bad install." }, 422);
  if (!VERSION.test(app)) return json({ error: "Bad app version." }, 422);
  if (!Number.isInteger(os) || os < 11 || os > 40) return json({ error: "Bad macOS version." }, 422);
  if (!Array.isArray(input.events) || input.events.length === 0 || input.events.length > MAX_ENTRIES) {
    return json({ error: "Bad events." }, 422);
  }

  // Add up by name and label; drop anything not on the list.
  const counts = new Map();
  for (const e of input.events) {
    if (!e || typeof e !== "object") continue;
    const name = String(e.name || "");
    const label = e.label == null ? "" : String(e.label);
    const n = e.n;
    if (!allowed(name, label) || !Number.isInteger(n) || n < 1 || n > MAX_N) continue;
    const key = `${name}\u0000${label}`;
    counts.set(key, (counts.get(key) || 0) + n);
  }
  if (counts.size === 0) return json({ error: "Nothing on the list." }, 422);
  const total = [...counts.values()].reduce((a, b) => a + b, 0);
  if (total > MAX_BATCH_TOTAL) return json({ error: "Too many." }, 422);

  try {
    await ensureSchema(env);
    const DB = env.DB;
    const t = tables(env);
    const today = day();
    const id = await sha256(`${cfg.salt}:${install}`);

    // The caps are checked before the writes, not inside them (the live database has no conditional
    // upsert across tables). Batches racing each other can each pass: an install can go over its cap by
    // one batch (2,000) for each batch in flight at once, and the first batches of one install racing
    // each other can each add one to the new-install budget. Both are guards against abuse, not counts
    // anyone reads, so going over by what's in flight is fine; the counts themselves stay exact.
    const seen = await DB.prepare(`SELECT n FROM ${t.installs} WHERE day = ? AND install = ?`).bind(today, id).first();
    if (Number(seen?.n || 0) + total > PER_INSTALL_PER_DAY) return empty(204);
    if (!seen) {
      const budget = await DB.prepare(`SELECT n FROM ${t.budget} WHERE day = ?`).bind(today).first();
      if (budget && Number(budget.n) >= NEW_INSTALLS_PER_DAY) return json({ error: "Try tomorrow." }, 429);
    }

    // One batch: either every count in it is added, or none is.
    const writes = [addTo(env, t.installs, { day: today, install: id }, total, { app_version: app, os_major: os })];
    if (!seen) writes.push(addTo(env, t.budget, { day: today }, 1));
    for (const [key, n] of counts) {
      const [event, label] = key.split("\u0000");
      writes.push(addTo(env, t.events, { day: today, event, label, app_version: app }, n));
    }
    await DB.batch(writes);
    return empty(204);
  } catch (e) {
    console.error("batch not counted", String(e && e.message || e).slice(0, 200));
    return json({ error: "Not counted." }, 500);
  }
}
