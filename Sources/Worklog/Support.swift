import AppKit
import SwiftUI
import WorklogCore

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
        self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255, opacity: 1)
    }

    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .systemBlue
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

@MainActor
enum AppColor {
    /// Ordered so neighbours contrast: the most-used apps get the most distinct tones.
    static let palette: [Color] = ["#5B84C4", "#D9A441", "#46A39A", "#C56B86", "#8C74C2", "#86A55A", "#B98F68", "#8792A0"]
        .map { Color(hex: $0) }
    private static let key = "appColorSlots"
    private static var assigned: [String: Int] = (UserDefaults.standard.dictionary(forKey: key) as? [String: Int]) ?? [:]

    /// Each app keeps one color everywhere and across launches. A new app takes the least-used slot.
    static func forApp(_ id: String) -> Color {
        if let slot = assigned[id] { return palette[slot % palette.count] }
        var use = [Int](repeating: 0, count: palette.count)
        for slot in assigned.values { use[slot % palette.count] += 1 }
        let slot = use.indices.min { use[$0] < use[$1] } ?? 0
        assigned[id] = slot
        UserDefaults.standard.set(assigned, forKey: key)
        return palette[slot]
    }
}

/// The app's real icon, like Screen Time's lists.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]
    private static var missing: Set<String> = []

    static func icon(_ bundleID: String) -> NSImage? {
        if let hit = cache[bundleID] { return hit }
        if missing.contains(bundleID) { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            missing.insert(bundleID)
            return nil
        }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = image
        return image
    }
}

struct AppIconView: View {
    let bundleID: String
    var name: String?
    var size: CGFloat = 20

    var body: some View {
        if let icon = AppIcons.icon(bundleID) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            // App isn't installed here: its color with an initial.
            RoundedRectangle(cornerRadius: size * 0.23)
                .fill(AppColor.forApp(bundleID))
                .frame(width: size * 0.84, height: size * 0.84)
                .overlay {
                    Text(String((name ?? bundleID.components(separatedBy: ".").last ?? "?").prefix(1)).uppercased())
                        .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .frame(width: size, height: size)
        }
    }
}

enum Fmt {
    /// Monday-first calendar in the current time zone (weeks run Mon–Sun).
    static let calendar: Calendar = {
        var c = Calendar.current
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }()

    /// Friendly duration: "1 min", "45 min", "2h 35m". (Exports keep exact h:mm.)
    static func hm(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    /// "9:12 – 11:47 AM" when both ends share AM/PM, otherwise "9:12 AM – 1:05 PM".
    static func range(_ start: Date, _ end: Date) -> String {
        let (s, e) = (time(start), time(end))
        func split(_ t: String) -> (String, String)? {
            guard let i = t.lastIndex(where: { $0.isWhitespace }) else { return nil }
            return (String(t[..<i]), String(t[t.index(after: i)...]))
        }
        if let a = split(s), let b = split(e), a.1 == b.1 { return "\(a.0) – \(e)" }
        return "\(s) – \(e)"
    }

    /// "Nov 9 – 15, 2026", "Oct 26 – Nov 1, 2026" or "Dec 29, 2026 – Jan 4, 2027".
    static func dayRange(_ first: Date, _ last: Date) -> String {
        let md = Date.FormatStyle().month(.abbreviated).day()
        let year = Date.FormatStyle().year()
        if !calendar.isDate(first, equalTo: last, toGranularity: .year) {
            return "\(first.formatted(md)), \(first.formatted(year)) – \(last.formatted(md)), \(last.formatted(year))"
        }
        if calendar.isDate(first, inSameDayAs: last) { return "\(first.formatted(md)), \(first.formatted(year))" }
        let end = calendar.isDate(first, equalTo: last, toGranularity: .month)
            ? "\(calendar.component(.day, from: last))" : last.formatted(md)
        return "\(first.formatted(md)) – \(end), \(last.formatted(year))"
    }

    static func dayTitle(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: Date())
        return sameYear ? day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                        : day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
    }

    static func money(_ amount: Double, currency: String) -> String {
        amount.formatted(.currency(code: currency))
    }

    static func weekStart(for date: Date) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

// MARK: - Project identity
//
// A project looks the same wherever it appears: a round mark, then its name. The mark is the
// project's photo if it has one; otherwise its emoji on a soft tint of its color; otherwise the
// first letter of its name on its color. Every screen, menu and the menu bar get the mark from
// `ProjectMark`, so its shape and proportions always agree.

/// Photos chosen for projects, kept in the data folder's project-images/.
@MainActor
enum ProjectImages {
    private static var cache: [String: NSImage] = [:]

    static func image(for project: Project?) -> NSImage? {
        guard let name = project?.image, !name.isEmpty else { return nil }
        if let hit = cache[name] { return hit }
        guard let image = NSImage(contentsOf: Paths.projectImages.appendingPathComponent(name)) else { return nil }
        cache[name] = image
        return image
    }

    /// Copies a picture into the data folder as a square PNG and returns its file name (nil if it can't be read).
    static func save(from url: URL, projectID: String) -> String? {
        guard let original = NSImage(contentsOf: url), original.size.width > 0, original.size.height > 0 else { return nil }
        let square = squareCopy(of: original, side: 256)
        guard let tiff = square.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        // A new name each time, so a changed picture is never served from the cache.
        let name = "\(projectID)-\(Int(Date().timeIntervalSince1970)).png"
        do {
            try FileManager.default.createDirectory(at: Paths.projectImages, withIntermediateDirectories: true)
            try png.write(to: Paths.projectImages.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }
}

@MainActor
enum ProjectMark {
    private static var cache: [String: NSImage] = [:]

    /// The letter or emoji drawn when the project has no photo.
    static func letter(for project: Project?) -> String {
        guard let project, project.id != Project.unassignedID else { return "?" }
        if project.id == Project.offID { return "–" }
        if let icon = project.icon, !icon.isEmpty { return icon }
        return String(project.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
    }

    /// The mark as a round image exactly `side` points wide. Menus, pop-up buttons and the menu bar
    /// show an image at its own size and ignore SwiftUI's frame, so the image is made to measure.
    static func image(for project: Project?, side: CGFloat) -> NSImage {
        let text = letter(for: project)
        let hex = project?.color ?? "#9A9A9A"
        let key = "\(project?.image ?? "")|\(text)|\(hex)|\(Int((side * 4).rounded()))"
        if let hit = cache[key] { return hit }
        let image = drawMark(photo: ProjectImages.image(for: project), text: text, color: NSColor(Color(hex: hex)), side: side)
        cache[key] = image
        return image
    }
}

// Plain functions rather than members of the main-actor enums above: AppKit decides when and where
// an image's drawing handler runs.

private func drawMark(photo: NSImage?, text: String, color: NSColor, side: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        NSBezierPath(ovalIn: rect).addClip()
        let emoji = text.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x2000) }
        if let photo {
            photo.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        } else if emoji {
            // An emoji brings its own colors, so it sits on a soft tint of the project's color.
            color.withAlphaComponent(0.22).setFill()
            NSBezierPath(rect: rect).fill()
            let label = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: rect.height * 0.58)])
            let size = label.size()
            label.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        } else {
            // A letter sits on the full color, in white, or in near-black when the color is pale.
            color.setFill()
            NSBezierPath(rect: rect).fill()
            var pale = false
            if let c = color.usingColorSpace(.sRGB) {
                pale = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.72
            }
            let font = NSFont.systemFont(ofSize: rect.height * 0.52, weight: .semibold)
            let ink = pale ? NSColor.black.withAlphaComponent(0.75) : NSColor.white
            let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
            // Centered on the capital's own height, so the letter sits in the middle of the circle.
            label.draw(at: NSPoint(x: rect.midX - label.size().width / 2, y: rect.midY - font.capHeight / 2 + font.descender))
        }
        // A hairline edge keeps a pale photo or color from melting into a pale background.
        let edge = NSBezierPath(ovalIn: rect.insetBy(dx: 0.25, dy: 0.25))
        edge.lineWidth = 0.5
        NSColor.black.withAlphaComponent(0.12).setStroke()
        edge.stroke()
        return true
    }
}

/// Fills a square with the picture, cropping the longer side evenly.
private func squareCopy(of original: NSImage, side: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        let scale = max(rect.width / original.size.width, rect.height / original.size.height)
        let width = original.size.width * scale, height = original.size.height * scale
        original.draw(in: NSRect(x: (rect.width - width) / 2, y: (rect.height - height) / 2, width: width, height: height),
                      from: .zero, operation: .sourceOver, fraction: 1)
        return true
    }
}

/// A project's round mark.
struct ProjectBadge: View {
    let project: Project?
    var size: CGFloat = 16

    var body: some View {
        Image(nsImage: ProjectMark.image(for: project, side: size))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Mark + name: how a project is shown in a line of text.
struct ProjectTag: View {
    let project: Project?
    var showName = true

    var body: some View {
        HStack(spacing: 5) {
            ProjectBadge(project: project, size: 15)
            if showName {
                Text(project?.name ?? "Unknown").foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// Mark + name for an item in a menu or a pop-up.
struct ProjectMenuLabel: View {
    let project: Project

    var body: some View {
        Label {
            Text(project.name)
        } icon: {
            Image(nsImage: ProjectMark.image(for: project, side: 16))
        }
    }
}

/// Icon and title with a consistent gap, for buttons that show both.
struct IconTitleLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

/// A short label in a pill. It never shrinks or wraps: a long title beside it is shortened instead.
struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.primary.opacity(0.07), in: Capsule())
            .foregroundStyle(.secondary)
    }
}

/// Grouped rows on a quiet background.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Reports whether the hosting window is actually on screen (open, not minimized, not fully covered).
private struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> TrackerView {
        let view = TrackerView()
        view.onChange = { value in
            DispatchQueue.main.async { if visible != value { visible = value } }
        }
        return view
    }

    func updateNSView(_ nsView: TrackerView, context: Context) {}

    final class TrackerView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { onChange?(false); return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in self?.report() }
            report()
        }

        private func report() { onChange?(window?.occlusionState.contains(.visible) ?? false) }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

/// Refreshes the model once a minute, but only while the window is visible. When the window
/// (or the menu bar panel) is closed there is no timer at all.
struct MinuteRefresh: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .background(WindowVisibilityReader(visible: $visible))
            .task(id: visible) {
                guard visible else { return }
                while !Task.isCancelled {
                    await model.tick()
                    try? await Task.sleep(for: .seconds(60))
                }
            }
            .task(id: model.version) { await model.refreshTotals() }
            // Coming back to the app refreshes immediately (event-driven, not a timer).
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await model.tick() }
            }
    }
}

/// A filled button that looks the same on any background. The system's prominent style is drawn
/// see-through in the menu bar panel, which washes its colour out in dark mode.
struct SolidButtonStyle: ButtonStyle {
    var color: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(configuration.isPressed ? 0.75 : 1)))
            .compositingGroup()
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(Capsule())
    }
}
