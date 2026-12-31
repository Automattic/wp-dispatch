// The usage events Dispatch may send, and each one's labels. An empty list means the event has no label.
// A copy of counter/events.json, which is the one list: the app's Telemetry.Event and this must match it,
// and tests check both (counter/test/events.test.mjs and Tests/DispatchAppTests/TelemetryTests.swift).
// Workers can't import JSON here, hence the copy.

export const EVENTS = {
  app_opened: [],
  app_active: [],
  panel_shown: ["menubar", "window"],
  section_viewed: ["notifications", "reader", "browse", "saved", "later"],
  post_opened: ["notifications", "reader", "browse", "saved", "later", "banner"],
  site_previewed: [],
  post_liked: [],
  post_saved: [],
  reminder_set: ["in_1_hour", "in_3_hours", "this_evening", "tomorrow_morning", "next_week"],
  comment_sent: ["reader", "banner"],
  site_followed: ["browse", "site_page", "following_list"],
  site_unfollowed: ["browse", "site_page", "following_list"],
  window_detached: [],
  window_attached: [],
  setting_changed: [
    "open_at_login.on", "open_at_login.off",
    "open_as_window.on", "open_as_window.off",
    "show_in_dock.on", "show_in_dock.off",
    "menu_bar_count.all", "menu_bar_count.conversations", "menu_bar_count.none",
    "comments_place.below", "comments_place.right",
    "subs_style.list", "subs_style.sites", "subs_style.palette",
    "alert.mention.on", "alert.mention.off",
    "alert.comment.on", "alert.comment.off",
    "alert.like.on", "alert.like.off",
    "alert.follow.on", "alert.follow.off",
  ],
  feedback_sent: ["bug", "idea"],
  signed_in: [],
  signed_out: [],
};

/// True when `name` is a known event and `label` is one of its labels ("" for an event without labels).
export function allowed(name, label) {
  if (!Object.prototype.hasOwnProperty.call(EVENTS, name)) return false;
  const labels = EVENTS[name];
  return labels.length === 0 ? label === "" : labels.includes(label);
}
