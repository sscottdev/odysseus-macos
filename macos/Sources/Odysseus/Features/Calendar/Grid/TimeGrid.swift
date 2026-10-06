import OdysseusKit
import SwiftUI

/// Week and day views (web _renderWeek, .cal-wk-*): hour rail, day columns
/// with an all-day strip, timed blocks placed by start/end, a now-line on
/// today, and zoomable hour height.
struct TimeGrid: View {
    @Environment(ThemeStore.self) private var theme
    let cal: CalendarGridModel
    let days: [String]
    @Binding var hourHeight: Double
    let open: (CalendarEvent) -> Void
    let create: (Date) -> Void
    /// Drag results: new start (nil = unchanged) and end, plus an undo label.
    var retime: (CalendarEvent, Date?, Date, String) -> Void = { _, _, _, _ in }
    var createRange: (Date, Date) -> Void = { _, _ in }
    var delete: (CalendarEvent) -> Void = { _ in }

    /// A block being dragged (move) or stretched (resize), or a range being swept.
    private struct Drag: Equatable { var uid: String; var offset: CGSize; var resize: Bool }
    private struct Sweep: Equatable { var day: String; var y0: CGFloat; var y1: CGFloat }
    @State private var drag: Drag?
    @State private var sweep: Sweep?
    @State private var columnWidth: CGFloat = 100

    static let zoomRange = 28.0...120.0
    private let rail: CGFloat = 56

    var body: some View {
        let p = theme.palette
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        HStack(alignment: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                ForEach(0..<24, id: \.self) { h in
                                    Text(hourLabel(h))
                                        .font(.ody(11)).foregroundStyle(p.muted)
                                        .padding(.top, 4).padding(.trailing, 8)
                                        .frame(maxWidth: .infinity, alignment: .topTrailing)
                                        .frame(height: hourHeight, alignment: .top)
                                        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(5)).frame(height: 1) }
                                        .id(h)
                                }
                            }
                            .frame(width: rail)
                            .background(Color.mix(p.fg, p.bg, 0.02))
                            ForEach(days, id: \.self) { day in
                                Rectangle().fill(p.border).frame(width: 1)
                                column(day)
                                    .zIndex(drag.map { d in cal.events(on: day).contains { $0.uid == d.uid } } == true ? 1 : 0)
                            }
                        }
                    } header: {
                        // Pinned like the web's sticky column heads, so it shares the body's width.
                        VStack(spacing: 0) {
                            HStack(spacing: 0) {
                                HStack(spacing: 4) {
                                    zoomButton("minus", "Zoom out", -12)
                                    zoomButton("plus", "Zoom in", 12)
                                }
                                .frame(width: rail, height: 56)
                                .background(Color.mix(p.fg, p.bg, 0.02))
                                ForEach(days, id: \.self) { day in
                                    Rectangle().fill(p.border).frame(width: 1)
                                    header(day)
                                }
                            }
                            .frame(height: 56)
                            Rectangle().fill(p.border).frame(height: 1)
                        }
                        .background(p.bg)
                    }
                }
            }
            .onAppear { proxy.scrollTo(6, anchor: .top) }  // 7 AM lands just under the pinned header
        }
        .background(p.bg)
        .clipShape(.rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border))
    }

    private func zoomButton(_ symbol: String, _ label: String, _ delta: Double) -> some View {
        OdyIconButton(symbol: symbol, label: label) {
            hourHeight = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, hourHeight + delta))
        }
    }

    private func isRestDay(_ day: String) -> Bool {
        cal.cal.component(.weekday, from: cal.date(day)) == 1 && cal.cal.firstWeekday != 1
    }

    private func header(_ day: String) -> some View {
        let p = theme.palette
        let isToday = day == cal.today
        let d = cal.date(day)
        let allDay = cal.events(on: day).filter(\.allDay)
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(d.formatted(.dateTime.weekday(.abbreviated))).fontWeight(.semibold).opacity(isToday ? 1 : 0.6)
                Text(d.formatted(.dateTime.day())).monospacedDigit().opacity(isToday ? 1 : 0.5)
                Spacer(minLength: 0)
            }
            .font(.ody(11, isToday ? .bold : .regular))
            .foregroundStyle(isToday ? p.accent : p.fg)
            .padding(.horizontal, 6)
            .frame(height: 31)
            .background(isToday ? Color.mix(p.accent, p.bg, 0.12) : Color.mix(p.fg, p.bg, isRestDay(day) ? 0.07 : 0.03))
            .contentShape(.rect)
            .onTapGesture { cal.select(day) }
            Rectangle().fill(p.border).frame(height: 1)
            HStack(spacing: 2) {
                ForEach(allDay) { e in
                    let c = cal.color(e, fallback: p.accent)
                    Text(e.summary)
                        .font(.ody(10.5, .bold)).lineLimit(1)
                        .foregroundStyle(c.readableInk)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(c, in: .rect(cornerRadius: 4))
                        .help(e.summary)
                        .onTapGesture { open(e) }
                        .accessibilityAddTraits(.isButton)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .frame(height: 24)
            .frame(maxWidth: .infinity)
            .clipped()
            .background(Color.mix(p.fg, p.bg, 0.015))
        }
        .frame(maxWidth: .infinity)
    }

    private func column(_ day: String) -> some View {
        let p = theme.palette
        let perMinute = hourHeight / 60
        let timed = cal.events(on: day).filter { !$0.allDay }
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { _ in
                    Rectangle().fill(.clear).frame(height: hourHeight)
                        .overlay(alignment: .bottom) { Rectangle().fill(p.tint(6)).frame(height: 1) }
                }
            }
            .contentShape(.rect)
            .onTapGesture { location in
                // Click an empty slot: new event at that quarter hour.
                let minute = Int((location.y / perMinute / 15).rounded(.down)) * 15
                create(cal.date(day).addingTimeInterval(Double(minute) * 60))
            }
            // Sweep an empty stretch to create an event for exactly that range (web drag-to-create).
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { v in sweep = Sweep(day: day, y0: v.startLocation.y, y1: v.location.y) }
                .onEnded { v in
                    sweep = nil
                    let r = CalendarEditing.range(fromY: v.startLocation.y, toY: v.location.y, perMinute: perMinute)
                    let d = cal.date(day)
                    createRange(d.addingTimeInterval(Double(r.start) * 60), d.addingTimeInterval(Double(r.end) * 60))
                })
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
            if let sweep, sweep.day == day {
                let r = CalendarEditing.range(fromY: sweep.y0, toY: sweep.y1, perMinute: perMinute)
                Text("\(Self.hhmm(r.start)) – \(Self.hhmm(r.end))")
                    .font(.ody(10.5, .semibold)).monospacedDigit().foregroundStyle(p.accent)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .frame(height: Double(r.end - r.start) * perMinute, alignment: .top)
                    .background(p.accent.opacity(0.15), in: .rect(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(p.accent, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .padding(.horizontal, 2)
                    .offset(y: Double(r.start) * perMinute)
                    .allowsHitTesting(false)
            }
            ForEach(timed) { e in
                let m = cal.minutes(e, on: day)
                let active = drag?.uid == e.uid ? drag : nil
                let stretch = active?.resize == true ? active!.offset.height : 0
                let shift = active?.resize == false ? active!.offset : .zero
                TimeBlock(event: e, color: cal.color(e, fallback: p.accent), day: day, cal: cal)
                    .frame(height: max(18, Double(m.end - m.start) * perMinute + stretch))
                    .overlay(alignment: .bottom) {
                        // Bottom edge: drag to change the end time (web .cal-wk-block-resize).
                        Color.clear.frame(height: 6).contentShape(.rect)
                            .pointerStyle(.frameResize(position: .bottom))
                            .gesture(DragGesture(minimumDistance: 1)
                                .onChanged { v in drag = Drag(uid: e.uid, offset: v.translation, resize: true) }
                                .onEnded { v in
                                    drag = nil
                                    if let end = CalendarEditing.resized(e, on: cal.date(day), endMinute: m.end,
                                                                          minuteDelta: v.translation.height / perMinute, calendar: cal.cal) {
                                        retime(e, nil, end, "Resize Event")
                                    }
                                })
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 2)
                    .offset(x: shift.width, y: Double(m.start) * perMinute + shift.height)
                    .opacity(active != nil && active?.resize == false ? 0.85 : 1)
                    .shadow(color: .black.opacity(active == nil ? 0 : 0.3), radius: 6, y: 3)
                    .zIndex(active == nil ? 0 : 1)
                    .onTapGesture { open(e) }
                    // Drag the block to another time or day (web week-view block move).
                    .gesture(DragGesture(minimumDistance: 4)
                        .onChanged { v in drag = Drag(uid: e.uid, offset: v.translation, resize: false) }
                        .onEnded { v in
                            drag = nil
                            let dayDelta = Int((v.translation.width / max(1, columnWidth + 1)).rounded())
                            if let r = CalendarEditing.moved(e, dayDelta: dayDelta, minuteDelta: v.translation.height / perMinute,
                                                             calendar: cal.cal) {
                                retime(e, r.start, r.end, "Move Event")
                            }
                        })
                    .contextMenu { EventMenu(event: e, open: open, delete: delete) }
            }
            if day == cal.today {
                TimelineView(.everyMinute) { ctx in
                    let c = cal.cal.dateComponents([.hour, .minute], from: ctx.date)
                    let y = Double((c.hour ?? 0) * 60 + (c.minute ?? 0)) * perMinute
                    ZStack(alignment: .leading) {
                        Rectangle().fill(p.accent.opacity(0.9)).frame(height: 2)
                        Circle().fill(p.accent).frame(width: 7, height: 7).offset(x: -3)
                    }
                    .offset(y: y - 1)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 24 * hourHeight, alignment: .top)
        .background(isRestDay(day) ? Color.mix(p.fg, p.bg, 0.025) : p.bg)
    }

    static func hhmm(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    private func hourLabel(_ h: Int) -> String {
        (cal.cal.date(bySettingHour: h, minute: 0, second: 0, of: .now) ?? .now).formatted(.dateTime.hour())
    }
}

/// A timed event block (web .cal-wk-block): tinted fill, 4px colour edge, name and times.
private struct TimeBlock: View {
    @Environment(ThemeStore.self) private var theme
    let event: CalendarEvent
    let color: Color
    let day: String
    let cal: CalendarGridModel
    @State private var hover = false

    var body: some View {
        let p = theme.palette
        let end = event.endLocal(calendar: cal.cal).minute.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) } ?? ""
        HStack(spacing: 0) {
            Rectangle().fill(color).frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.summary).font(.ody(12, .heavy)).lineLimit(1)
                Text(event.timeLabel(calendar: cal.cal) + "–" + end)
                    .font(.ody(10.5, .semibold)).monospacedDigit().opacity(0.82)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.mix(color, p.bg, hover ? 0.24 : 0.18))
        .clipShape(.rect(cornerRadius: 5))
        .contentShape(.rect)
        .onHover { hover = $0 }
        .help(event.summary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
