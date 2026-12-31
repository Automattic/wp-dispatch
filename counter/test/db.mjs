// A D1-shaped stand-in for the Space's database, on node:sqlite, for the tests.
// The live database is MySQL; the handlers' only dialect difference (the upsert) is switched by
// DB_DIALECT=sqlite. smoke.sh checks the MySQL side against a real Space before traffic goes there.
import { DatabaseSync } from "node:sqlite";

export function testDB({ failWrites = false } = {}) {
  const sqlite = new DatabaseSync(":memory:");
  class Stmt {
    constructor(sql, args = []) { this.sql = sql; this.args = args; }
    bind(...args) { return new Stmt(this.sql, args); }
    check() { if (failWrites && /^\s*(INSERT|UPDATE|DELETE)/i.test(this.sql)) throw new Error("write failed (test)"); }
    async run() { this.check(); const r = sqlite.prepare(this.sql).run(...this.args); return { success: true, meta: { changes: r.changes } }; }
    async first() { return sqlite.prepare(this.sql).get(...this.args) ?? null; }
    async all() { return { success: true, results: sqlite.prepare(this.sql).all(...this.args) }; }
  }
  return {
    sqlite,
    prepare: (sql) => new Stmt(sql),
    // All or nothing, as env.DB.batch() is on Spacefast.
    async batch(stmts) {
      sqlite.exec("BEGIN");
      try {
        const out = [];
        for (const s of stmts) { s.check(); out.push(sqlite.prepare(s.sql).run(...s.args)); }
        sqlite.exec("COMMIT");
        return out;
      } catch (e) {
        sqlite.exec("ROLLBACK");
        throw e;
      }
    },
  };
}

export const FEED = `<?xml version="1.0"?><rss><channel><item><title>Version 0.8.0</title>
<sparkle:version>9</sparkle:version><sparkle:shortVersionString>0.8.0</sparkle:shortVersionString>
<enclosure url="https://dispatch-counts.space.fast/update/0.8.0.zip"/></item></channel></rss>`;

export function testEnv(over = {}) {
  return {
    DB: testDB(),
    DB_DIALECT: "sqlite",
    INSTALL_SALT: "test-salt",
    fetch: async () => new Response(FEED, { status: 200 }),
    ...over,
  };
}

export function get(path, ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15", method = "GET") {
  return new Request(`https://dispatch-counts.space.fast${path}`, { method, headers: { "user-agent": ua } });
}

export function post(path, body) {
  return new Request(`https://dispatch-counts.space.fast${path}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}
