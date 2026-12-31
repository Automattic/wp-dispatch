// The counts page: reads /api/counts every 15 seconds and draws it. First-time and update downloads
// stay separate everywhere; they're never added together.
const $ = (id) => document.getElementById(id);
const fmt = (n) => Number(n || 0).toLocaleString("en-US");
const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

function table(el, head, rows, empty = "Nothing yet") {
  el.innerHTML = `<tr>${head.map((h, i) => `<th class="${i ? "num" : ""}">${h}</th>`).join("")}</tr>`
    + (rows.length ? rows.map((r) => `<tr>${r.map((c, i) => `<td class="${i ? "num" : ""}">${i ? fmt(c) : esc(c)}</td>`).join("")}</tr>`).join("")
      : `<tr><td class="meta" colspan="${head.length}">${empty}</td></tr>`);
}

function stat(label, n, sub) {
  return `<div class="stat"><div class="k">${label}</div><div class="n">${fmt(n)}</div><div class="meta">${sub}</div></div>`;
}

function chart(daily) {
  const days = [];
  for (let i = 29; i >= 0; i--) days.push(new Date(Date.now() - i * 86400_000).toISOString().slice(0, 10));
  const by = {};
  for (const r of daily) (by[r.day] ||= { first: 0, update: 0 })[r.kind] = r.n;
  const max = Math.max(1, ...days.map((d) => (by[d]?.first || 0) + (by[d]?.update || 0)));
  $("chart").innerHTML = days.map((d) => {
    const v = by[d] || { first: 0, update: 0 };
    const h = (n) => `${(n / max) * 100}%`;
    return `<div class="day" title="${d}: ${fmt(v.first)} first-time, ${fmt(v.update)} updates">`
      + `<span class="update" style="height:${h(v.update)}"></span><span class="first" style="height:${h(v.first)}"></span></div>`;
  }).join("");
}

async function load() {
  try {
    const res = await fetch("api/counts", { cache: "no-store" });
    if (!res.ok) throw new Error(`The counts didn't load (${res.status}).`);
    const c = await res.json();
    const d = c.downloads;
    $("big").innerHTML =
      stat("First-time downloads", d.first.today, `today · ${fmt(d.first.total)} all time`)
      + stat("Update downloads", d.update.today, `today · ${fmt(d.update.total)} all time`)
      + stat("Active installs", c.installs.today, `today · ${fmt(c.installs.last7)} in 7 days · ${fmt(c.installs.last30)} in 30`)
      + stat("Not counted above", d.bot.today + d.updateOther.today,
        `today: ${fmt(d.bot.today)} bots, ${fmt(d.updateOther.today)} update links opened outside Sparkle`);
    chart(d.daily);
    table($("paths"), ["From → to", "Today", "All time"],
      d.updatePaths.map((p) => [`${p.from || "unknown"} → ${p.to}`, p.today, p.total]));
    table($("firsts"), ["Version", "All time"], d.firstByVersion.map((v) => [v.version, v.n]));
    table($("versions"), ["Dispatch", "Installs, last 7 days"], c.installs.versions.map((v) => [v.value, v.n]));
    table($("macos"), ["macOS", "Installs, last 7 days"], c.installs.macOS.map((v) => [v.value, v.n]));
    table($("events"), ["Event", "Today", "7 days", "30 days"],
      c.events.map((e) => [e.label ? `${e.event} · ${e.label}` : e.event, e.today, e.last7, e.last30]));
    $("asof").className = "meta";
    $("asof").textContent = `Updated ${new Date(c.asOf).toLocaleTimeString()} · days are UTC`;
  } catch (e) {
    $("asof").className = "meta error";
    $("asof").textContent = e.message || "The counts didn't load.";
  }
}

load();
setInterval(load, 15_000);
