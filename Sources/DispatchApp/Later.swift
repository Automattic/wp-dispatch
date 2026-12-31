import SwiftUI

// MARK: - Later

/// The Later tab. Its badge counts reminders that are due.
struct LaterTab: View {
    @EnvironmentObject var c: PanelController
    @ObservedObject private var reminders = Reminders.shared

    var body: some View {
        // Due ones re-count each minute.
        TimelineView(.everyMinute) { context in
            SectionTab("Later", badge: reminders.all.filter { $0.due <= context.date }.count, on: c.section == .later) {
                c.switchSection(.later)
            }
        }
    }
}

struct LaterFilters: View {
    @ObservedObject private var reminders = Reminders.shared

    var body: some View {
        HStack {
            Text(reminders.all.isEmpty ? "No reminders" : reminders.all.count == 1 ? "1 reminder, soonest first" : "\(reminders.all.count) reminders, soonest first")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            Spacer()
        }
    }
}

/// Every reminder, notifications and posts together, soonest first. Clicking opens the item where
/// it lives; it stays here until you mark it done.
struct LaterList: View {
    @EnvironmentObject var c: PanelController
    @ObservedObject private var reminders = Reminders.shared
    @Namespace private var selection

    var body: some View {
        if reminders.all.isEmpty {
            EmptyState(symbol: "alarm", title: "Nothing for later",
                       detail: "Use the alarm in the reader, or right-click any notification or post, to be reminded about it.")
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ListTop()
                    LazyVStack(spacing: 2) {
                        ForEach(Array(reminders.all.enumerated()), id: \.element.id) { i, r in
                            LaterRow(reminder: r, selection: selection).driftScope("row.\(i)")
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 6)
                    .padding(.bottom, c.mode == .attached ? 18 : 6)
                }
            }
        }
    }
}

struct LaterRow: View {
    @EnvironmentObject var c: PanelController
    @EnvironmentObject var reader: ReaderStore
    let reminder: Reminder
    let selection: Namespace.ID

    var body: some View {
        let note = reminder.noteID.flatMap { id in c.store.notes.first { $0.id == id } }
        SelectableRow(selected: c.laterHighlight == reminder.id, selection: selection, action: { c.open(reminder, clear: false) }) {
            HStack(alignment: .top, spacing: 11) {
                Group {
                    if let note {
                        Avatar(url: note.icon, kind: note.kind)
                    } else if let post = reminder.post {
                        SiteIcon(url: reader.icon(for: post), name: post.site_name ?? reader.siteName(post.site_ID), size: 34)
                    } else {
                        Image(systemName: "alarm").font(.system(size: ts(15))).foregroundStyle(.secondary)
                            .frame(width: 34, height: 34).background(Circle().fill(Color.primary.opacity(0.06)))
                    }
                }
                .driftTag("icon")

                VStack(alignment: .leading, spacing: 2) {
                    TimelineView(.everyMinute) { context in
                        let due = reminder.due <= context.date
                        HStack(spacing: 4) {
                            Image(systemName: "alarm.fill").font(.system(size: ts(9.5)))
                            Text(due ? "Due · \(Reminders.describe(reminder.due))" : Reminders.describe(reminder.due))
                        }
                        .font(.system(size: ts(11), weight: due ? .semibold : .medium))
                        .foregroundStyle(due ? Color.accentColor : .secondary)
                    }
                    .driftTag("when")
                    Text(reminder.title).font(.system(size: ts(13), weight: .semibold)).lineLimit(2).driftTag("title")
                    if let subtitle = reminder.subtitle {
                        Text(subtitle.plainText).font(.system(size: ts(12))).foregroundStyle(.secondary).lineLimit(2).driftTag("excerpt")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)

                IconButton("checkmark.circle", help: "Done") { Reminders.shared.cancel(reminder.id) }
                    .driftTag("done")
            }
        }
        .contextMenu {
            Button("Open") { c.open(reminder, clear: false) }
            RemindItems(id: reminder.id) { Reminders.shared.snooze(reminder.id, until: $0) }
            Divider()
            Button("Done") { Reminders.shared.cancel(reminder.id) }
        }
    }
}

/// "Remind Me" in the reader's toolbar: pick a time, or see and cancel the one that's set.
struct RemindMenu: View {
    let id: String
    let remind: (Date) -> Void
    @ObservedObject private var reminders = Reminders.shared
    @State private var hovering = false

    var body: some View {
        let set = reminders.reminder(id)
        Menu {
            if let set { Text("Reminding you \(Reminders.describe(set.due))") }
            RemindItems(id: id, remind: remind, flat: true)
        } label: {
            Image(systemName: set == nil ? "alarm" : "alarm.fill")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(set == nil ? Color.secondary : Color.accentColor)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(set.map { "Reminder: \(Reminders.describe($0.due))" } ?? "Remind me about this later")
        .accessibilityLabel(set.map { "Reminder: \(Reminders.describe($0.due))" } ?? "Remind me later")
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
        .driftTag("detail.remind")
    }
}

/// The reminder times, as menu items: under a "Remind Me" submenu, or `flat` in a menu of their own.
struct RemindItems: View {
    let id: String
    let remind: (Date) -> Void
    var flat = false
    @ObservedObject private var reminders = Reminders.shared

    var body: some View {
        if flat { items } else { Menu("Remind Me") { items } }
    }

    @ViewBuilder private var items: some View {
        ForEach(Reminders.choices()) { choice in
            Button("\(choice.title) — \(Reminders.describe(choice.due))") { remind(choice.due) }
        }
        if reminders.reminder(id) != nil {
            Divider()
            Button("Cancel Reminder") { reminders.cancel(id) }
        }
    }
}

/// A small clock beside a row's time while it has a reminder.
struct ReminderClock: View {
    let id: String
    @ObservedObject private var reminders = Reminders.shared

    var body: some View {
        if let r = reminders.reminder(id) {
            Image(systemName: "alarm.fill")
                .font(.system(size: 9.5))
                .foregroundStyle(Color.accentColor)
                .help("Reminder: \(Reminders.describe(r.due))")
        }
    }
}
