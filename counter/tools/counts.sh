#!/bin/zsh
# Prints the live counts from the deployed counter. Needs the read-only machine token for /api/counts,
# made at deploy and kept in ~/.config/dispatch-counts/token (0600). Never print the token.
set -e
URL=${1:-https://dispatch-counts.space.fast}
TOKEN_FILE=~/.config/dispatch-counts/token
[[ -r $TOKEN_FILE ]] || { print "No token in $TOKEN_FILE" >&2; exit 1; }
# Spacefast reads a machine token from X-SF-Authorization. Passed on stdin so it never shows in ps.
print -r -- "X-SF-Authorization: Bearer $(<$TOKEN_FILE)" | curl -fsS -H @- "$URL/api/counts" | node -e '
let s = ""; process.stdin.on("data", (d) => s += d).on("end", () => {
  const c = JSON.parse(s), d = c.downloads, f = (n) => Number(n).toLocaleString("en-US");
  console.log(`First-time downloads  ${f(d.first.today)} today, ${f(d.first.total)} all time`);
  console.log(`Update downloads      ${f(d.update.today)} today, ${f(d.update.total)} all time`);
  console.log(`Not counted above     ${f(d.bot.today)} bots, ${f(d.updateOther.today)} update links opened outside Sparkle (today)`);
  console.log(`Active installs       ${f(c.installs.today)} today, ${f(c.installs.last7)} in 7 days, ${f(c.installs.last30)} in 30`);
  for (const p of d.updatePaths) console.log(`  update ${p.from || "?"} → ${p.to}: ${f(p.today)} today, ${f(p.total)} all time`);
  console.log("First-time downloads by version: " + d.firstByVersion.map((v) => `${v.version} ${f(v.n)}`).join(", "));
  console.log("Versions in use (7 days): " + c.installs.versions.map((v) => `${v.value} ${v.n}`).join(", "));
  console.log("macOS in use (7 days): " + c.installs.macOS.map((v) => `${v.value} ${v.n}`).join(", "));
  const days = {};
  for (const r of d.daily) (days[r.day] ||= { first: 0, update: 0 })[r.kind] = r.n;
  console.log("Downloads by day (30 days, first-time / update):");
  for (const [k, v] of Object.entries(days)) console.log(`  ${k}  ${f(v.first)} / ${f(v.update)}`);
  for (const e of c.events) console.log(`  ${e.event}${e.label ? " · " + e.label : ""}: ${e.today} today, ${e.last7} 7d, ${e.last30} 30d`);
});'
