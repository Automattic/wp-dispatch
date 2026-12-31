import { countDownload, isBot, latestVersion, redirect, settings, withDeadline } from "./_lib.js";

// GET /download — the website's Download button (site/_redirects sends /download here).
// Counts one first-time download of the newest version (or a "bot" one), then sends the person to the
// website's stable /get/latest.zip, which release.sh points at the current zip. The counter never
// names a zip itself, so a release can't leave it pointing at a file that's gone.
export async function GET(request, { env = {} } = {}) {
  const kind = isBot(request.headers.get("user-agent")) ? "bot" : "first";
  // Reading the feed and writing the count get a deadline together: a stall never holds up the download.
  await withDeadline((async () => countDownload(env, kind, await latestVersion(env)))(), settings(env).deadline, false);
  return redirect(settings(env).latest);
}

// HEAD: link checkers and previews. Same answer, not counted.
export async function HEAD(request, { env = {} } = {}) {
  return redirect(settings(env).latest);
}
