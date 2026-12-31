// Runs the counter on this Mac, for trying the counts page and smoke.sh before a deploy.
// Spacefast's `sf dev` doesn't run Workers Spaces, so this stands in: it serves index.html and
// counts.js, routes the same paths to functions/, and gives them a SQLite env.DB in memory.
//
//   node counter/dev/server.mjs            (PORT=8789 by default)
//   node counter/dev/server.mjs --sample   (with made-up counts, to look at the page)
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { testDB } from "../test/db.mjs";
import * as download from "../functions/download.js";
import * as update from "../functions/update/[file].js";
import * as events from "../functions/api/events.js";
import * as prune from "../functions/api/prune.js";
import * as counts from "../functions/api/counts.js";
import { addTo, daysAgo, ensureSchema, tables } from "../functions/_lib.js";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const PORT = Number(process.env.PORT) || 8789;
const env = { DB: testDB(), DB_DIALECT: "sqlite", INSTALL_SALT: "dev-salt", COUNTS_OFF: process.env.COUNTS_OFF || "" };

const routes = [
  [/^\/download$/, download, {}],
  [/^\/update\/([^/]+)$/, update, (m) => ({ file: m[1] })],
  [/^\/api\/events$/, events, {}],
  [/^\/api\/prune$/, prune, {}],
  [/^\/api\/counts$/, counts, {}],
];

if (process.argv.includes("--sample")) await sample();

http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host}`);
  for (const [re, mod, p] of routes) {
    const m = re.exec(url.pathname);
    if (!m) continue;
    const handler = mod[req.method];
    if (!handler) { res.writeHead(405); return res.end(); }
    const body = ["POST", "PATCH", "PUT"].includes(req.method) ? await new Promise((ok) => { let b = ""; req.on("data", (c) => b += c); req.on("end", () => ok(b)); }) : undefined;
    const request = new Request(url, { method: req.method, headers: req.headers, body });
    const out = await handler(request, { env, params: typeof p === "function" ? p(m) : p });
    res.writeHead(out.status, Object.fromEntries(out.headers));
    return res.end(Buffer.from(await out.arrayBuffer()));
  }
  const file = url.pathname === "/" ? "index.html" : url.pathname.slice(1);
  if (["index.html", "counts.js"].includes(file)) {
    res.writeHead(200, { "content-type": file.endsWith(".js") ? "text/javascript" : "text/html" });
    return res.end(fs.readFileSync(path.join(ROOT, file)));
  }
  res.writeHead(404); res.end();
}).listen(PORT, () => console.log(`counter on port ${PORT}`));

// Made-up numbers for 30 days, so the page has something to show.
async function sample() {
  await ensureSchema(env);
  const t = tables(env);
  const w = [];
  for (let i = 29; i >= 0; i--) {
    const d = daysAgo(i);
    const launch = i === 6 ? 5 : 1;
    w.push(addTo(env, t.downloads, { day: d, kind: "first", version: i > 6 ? "0.7.0" : "0.8.0", from_version: "" }, Math.round((8 + 6 * Math.sin(i)) * launch)));
    if (i <= 6) w.push(addTo(env, t.downloads, { day: d, kind: "update", version: "0.8.0", from_version: "0.7.0" }, Math.round(40 / (7 - i + 1) + 3)));
    w.push(addTo(env, t.downloads, { day: d, kind: "bot", version: "0.8.0", from_version: "" }, 2));
    for (let k = 0; k < 30 + (i % 5); k++) {
      w.push(addTo(env, t.installs, { day: d, install: String(k).padStart(64, "0") }, 20, { app_version: k % 4 ? "0.8.0" : "0.7.0", os_major: k % 3 ? 15 : 14 }));
    }
    for (const [event, label, n] of [["app_opened", "", 30], ["section_viewed", "reader", 120], ["section_viewed", "browse", 45], ["post_opened", "notifications", 210], ["comment_sent", "reader", 6]]) {
      w.push(addTo(env, t.events, { day: d, event, label, app_version: "0.8.0" }, n));
    }
  }
  for (const s of w) await s.run();
}
