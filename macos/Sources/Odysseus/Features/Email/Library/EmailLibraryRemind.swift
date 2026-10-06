import OdysseusKit
import SwiftUI

/// "Remind to reply" (`_showLibRemindSubmenu`): presets live in the menu; the
/// custom date and the free-text note open this sheet.
struct EmailLibRemindTarget: Identifiable {
    enum Mode { case date, note }
    let id = UUID()
    let message: EmailLibrary.Message
    let mode: Mode

    /// Later today (18:00, or +3h when that's under an hour away), tomorrow 8:00, next Monday 8:00.
    static func presets(now: Date = Date(), calendar: Calendar = .current) -> [(label: String, sub: String, date: Date)] {
        let sixPM = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now) ?? now
        let later = sixPM.timeIntervalSince(now) < 3600 ? now.addingTimeInterval(3 * 3600) : sixPM
        let tomorrow = calendar.date(bySettingHour: 8, minute: 0, second: 0,
                                     of: calendar.date(byAdding: .day, value: 1, to: now) ?? now) ?? now
        let weekday = calendar.component(.weekday, from: now) // 1 = Sunday
        let daysUntilMonday = (9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7
        let nextWeek = calendar.date(bySettingHour: 8, minute: 0, second: 0,
                                     of: calendar.date(byAdding: .day, value: daysUntilMonday, to: now) ?? now) ?? now
        let time = Date.FormatStyle().hour().minute()
        return [
            ("Later today", later.formatted(time), later),
            ("Tomorrow", tomorrow.formatted(time), tomorrow),
            ("Next week", nextWeek.formatted(.dateTime.weekday(.abbreviated).hour().minute()), nextWeek),
        ]
    }
}

struct EmailLibRemindSheet: View {
    let store: EmailLibraryStore
    let target: EmailLibRemindTarget
    @Environment(ThemeStore.self) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var date = EmailLibRemindTarget.presets()[1].date
    @State private var note = ""

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 12) {
            Text(target.mode == .note ? "Note about \(target.message.subject.emailLibNonEmpty ?? "(no subject)")" : "Remind me to reply")
                .font(.ody(12, .semibold)).foregroundStyle(p.fg).lineLimit(2)
            if target.mode == .date {
                DatePicker("When", selection: $date, in: Date()...).font(.ody(12)).datePickerStyle(.graphical)
            } else {
                OdyTextArea("Write your note…", text: $note)
            }
            HStack {
                Spacer()
                OdyButton("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                OdyButton("Save", prominent: true) {
                    let m = target.message
                    let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
                    if target.mode == .note, text.isEmpty { return }
                    Task { await store.remind(m, due: target.mode == .date ? date : nil, note: text) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380)
        .background(p.bg)
    }
}
