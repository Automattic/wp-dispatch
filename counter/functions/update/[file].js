import { countDownload, empty, isBot, redirect, settings, sparkleFrom, withDeadline } from "../_lib.js";

// GET /update/<version>.zip — the enclosure URL in the website's appcast (release.sh writes it), so
// every copy of Dispatch that updates through Sparkle comes through here, 0.7.0 included: its feed URL
// is fixed, but the feed it reads names this URL.
//
// Counts one update download of <version> (with the version it's updating from, when Sparkle's user
// agent says), then sends Sparkle to that version's zip on the website. The redirect names the exact
// version because Sparkle checks the zip against that version's signature.
//
// Only requests from Sparkle count as "update". Anyone else opening the URL counts as "update-other"
// (or "bot"), so the update number is only real updates.
function target(params, env) {
  const m = /^(\d{1,3}\.\d{1,3}(?:\.\d{1,3})?)\.zip$/.exec(String(params?.file || ""));
  return m ? { version: m[1], url: `${settings(env).site}/releases/Dispatch-${m[1]}.zip` } : null;
}

export async function GET(request, { env = {}, params = {} } = {}) {
  const t = target(params, env);
  if (!t) return empty(404);
  const ua = request.headers.get("user-agent") || "";
  const sparkle = sparkleFrom(ua);
  const counting = sparkle
    ? countDownload(env, "update", t.version, sparkle.from)
    : countDownload(env, isBot(ua) ? "bot" : "update-other", t.version);
  // A stalled database never holds up the update.
  await withDeadline(counting, settings(env).deadline, false);
  return redirect(t.url);
}

export async function HEAD(request, { env = {}, params = {} } = {}) {
  const t = target(params, env);
  return t ? redirect(t.url) : empty(404);
}
