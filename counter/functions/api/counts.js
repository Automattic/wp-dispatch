import { daysAgo, day, ensureSchema, json, rows, tables } from "../_lib.js";

// GET /api/counts — every number on the counts page. Private to the Space's team (and the read-only
// machine token), enforced by Spacefast before a request gets here.
//
// First-time and update downloads are separate numbers and are never added together.
export async function GET(request, { env = {} } = {}) {
  try {
    await ensureSchema(env);
    return json(await counts(env));
  } catch (e) {
    console.error("counts failed", String(e && e.message || e).slice(0, 200));
    return json({ error: "Couldn't read the counts." }, 500);
  }
}

export async function counts(env, now = new Date()) {
  const DB = env.DB;
  const t = tables(env);
  const today = day(now);
  const d7 = daysAgo(6, now);
  const d30 = daysAgo(29, now);

  const byKind = await rows(DB.prepare(
    `SELECT kind, SUM(CASE WHEN day = ? THEN n ELSE 0 END) AS today, SUM(n) AS total FROM ${t.downloads} GROUP BY kind`
  ).bind(today));
  const kinds = Object.fromEntries(["first", "update", "update-other", "bot"].map((k) => [k, { today: 0, total: 0 }]));
  for (const r of byKind) kinds[r.kind] = { today: Number(r.today) || 0, total: Number(r.total) || 0 };

  const daily = await rows(DB.prepare(
    `SELECT day, kind, SUM(n) AS n FROM ${t.downloads} WHERE day >= ? AND kind IN ('first', 'update') GROUP BY day, kind ORDER BY day`
  ).bind(d30));

  const firstByVersion = await rows(DB.prepare(
    `SELECT version, SUM(n) AS n FROM ${t.downloads} WHERE kind = 'first' GROUP BY version ORDER BY version DESC`
  ));
  const updatePaths = await rows(DB.prepare(
    `SELECT from_version, version, SUM(CASE WHEN day = ? THEN n ELSE 0 END) AS today, SUM(n) AS total
     FROM ${t.downloads} WHERE kind = 'update' GROUP BY from_version, version ORDER BY version DESC, from_version DESC`
  ).bind(today));

  const active = await DB.prepare(
    `SELECT COUNT(DISTINCT CASE WHEN day = ? THEN install END) AS today,
            COUNT(DISTINCT CASE WHEN day >= ? THEN install END) AS d7,
            COUNT(DISTINCT install) AS d30
     FROM ${t.installs} WHERE day >= ?`
  ).bind(today, d7, d30).first();

  // Versions and macOS versions in use: each install's newest row in the last 7 days.
  const recent = await rows(DB.prepare(
    `SELECT install, day, app_version, os_major FROM ${t.installs} WHERE day >= ? ORDER BY day`
  ).bind(d7));
  const newest = new Map();
  for (const r of recent) newest.set(r.install, r);
  const tally = (key) => {
    const m = new Map();
    for (const r of newest.values()) m.set(String(r[key]), (m.get(String(r[key])) || 0) + 1);
    return [...m].map(([value, n]) => ({ value, n })).sort((a, b) => b.n - a.n);
  };

  const events = await rows(DB.prepare(
    `SELECT event, label,
            SUM(CASE WHEN day = ? THEN n ELSE 0 END) AS today,
            SUM(CASE WHEN day >= ? THEN n ELSE 0 END) AS d7,
            SUM(n) AS d30
     FROM ${t.events} WHERE day >= ? GROUP BY event, label ORDER BY event, label`
  ).bind(today, d7, d30));

  const num = (v) => Number(v) || 0;
  return {
    asOf: now.toISOString(),
    downloads: {
      first: kinds.first,
      update: kinds.update,
      updateOther: kinds["update-other"],
      bot: kinds.bot,
      daily: daily.map((r) => ({ day: r.day, kind: r.kind, n: num(r.n) })),
      firstByVersion: firstByVersion.map((r) => ({ version: r.version, n: num(r.n) })),
      updatePaths: updatePaths.map((r) => ({ from: r.from_version || null, to: r.version, today: num(r.today), total: num(r.total) })),
    },
    installs: {
      today: num(active && active.today),
      last7: num(active && active.d7),
      last30: num(active && active.d30),
      versions: tally("app_version"),
      macOS: tally("os_major"),
    },
    events: events.map((r) => ({ event: r.event, label: r.label || null, today: num(r.today), last7: num(r.d7), last30: num(r.d30) })),
  };
}
