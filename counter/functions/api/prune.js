import { KEEP_DAYS, daysAgo, empty, ensureSchema, tables } from "../_lib.js";

// GET /api/prune — deletes install rows (and the new-install budget) older than 90 days.
// Called once a day by the Space's cron (sf.jsonc). Public, because it only deletes what's past its
// date and returns nothing, so anyone calling it early changes nothing.
export async function GET(request, { env = {} } = {}) {
  try {
    await ensureSchema(env);
    const t = tables(env);
    const cutoff = daysAgo(KEEP_DAYS);
    await env.DB.batch([
      env.DB.prepare(`DELETE FROM ${t.installs} WHERE day < ?`).bind(cutoff),
      env.DB.prepare(`DELETE FROM ${t.budget} WHERE day < ?`).bind(cutoff),
    ]);
    return empty(204);
  } catch (e) {
    console.error("prune failed", String(e && e.message || e).slice(0, 200));
    return empty(500);
  }
}
