import AppKit
import SwiftUI
import WorklogCore

/// Details shown when a Timeline row is expanded.
struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    @State private var hovered: Sample?
    @State private var commits: [GitCommit] = []
    @State private var viewer: ScreenshotSelection?

    private var usage: [AppUsage] { SessionOverlay.appBreakdown(session) }
    /// The project's repository folder, set in Settings → Projects.
    private var repoPath: String? { model.settings.project(session.projectID)?.repoPath }
    private var shots: [Sample] { session.samples.filter { $0.shot != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.samples.isEmpty {
                Text("No activity recorded.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                breakdown
                strip
            }
            if !shots.isEmpty { filmstrip }
            if !commits.isEmpty { commitList }
        }
        .task(id: session.id + "\(session.end.timeIntervalSince1970)" + (repoPath ?? "")) {
            guard let repo = repoPath, !repo.isEmpty else { commits = []; return }
            commits = await Git.commits(repo: repo, from: session.start, to: session.end)
        }
        .sheet(item: $viewer) { selection in
            ScreenshotViewer(shots: shots, index: selection.index).environment(model)
        }
    }

    // MARK: App breakdown

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { geo in
                HStack(spacing: 1.5) {
                    ForEach(usage) { app in
                        Rectangle()
                            .fill(AppColor.forApp(app.id))
                            .frame(width: max(2, (geo.size.width - CGFloat(usage.count - 1) * 1.5) * app.seconds / max(1, session.duration)))
                            .help("\(app.name) \(Fmt.hm(app.seconds))")
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)

            FlowLayout(spacing: 16, lineSpacing: 4) {
                ForEach(usage.prefix(8)) { app in
                    HStack(spacing: 5) {
                        Circle().fill(AppColor.forApp(app.id)).frame(width: 8, height: 8)
                        Text(app.name)
                        Text(Fmt.hm(app.seconds)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
        }
    }

    // MARK: Minute strip

    private var strip: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                Canvas { context, size in
                    let total = max(60, session.duration)
                    let w = max(1.5, size.width * 60 / total - 0.5)
                    for s in session.samples {
                        let x = size.width * s.t.timeIntervalSince(session.start) / total
                        let rect = CGRect(x: min(max(0, x - w), size.width - w), y: 0, width: w, height: size.height)
                        context.fill(Path(rect), with: .color(AppColor.forApp(s.app ?? s.displayApp).opacity(s.isActive ? 0.9 : 0.3)))
                    }
                }
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        let t = session.start.addingTimeInterval(session.duration * point.x / max(1, geo.size.width))
                        hovered = session.samples.min { abs($0.t.timeIntervalSince(t) - 30) < abs($1.t.timeIntervalSince(t) - 30) }
                    case .ended:
                        hovered = nil
                    }
                }
            }
            .frame(height: 6)

            // Shows the minute under the pointer; blank otherwise.
            HStack(spacing: 6) {
                if let s = hovered {
                    Text(Fmt.time(s.t)).monospacedDigit()
                    Text(s.win ?? s.displayApp).foregroundStyle(.primary)
                    if s.win != nil { Text(s.displayApp) }
                    if !s.isActive { Text("idle") }
                } else {
                    Text(" ")
                }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    // MARK: Screenshots

    private var filmstrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(shots.enumerated()), id: \.offset) { index, sample in
                    Button {
                        viewer = ScreenshotSelection(index: index)
                    } label: {
                        VStack(spacing: 3) {
                            Thumbnail(url: model.screenshotURL(for: sample), maxPixel: 320)
                                .frame(width: 128, height: 80)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
                            Text(Fmt.time(sample.t)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Git

    private var commitList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Commits").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(commits) { commit in
                HStack(spacing: 8) {
                    Text(commit.hash).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text(commit.subject).font(.callout).lineLimit(1)
                    Spacer()
                    Text(Fmt.time(commit.date)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }
}

struct ScreenshotSelection: Identifiable {
    let index: Int
    var id: Int { index }
}

/// Simple wrapping layout for the legend.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, point) in result.points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return (points, maxX, y + lineHeight)
    }
}

// MARK: Thumbnails and the screenshot viewer

enum ImageLoader {
    private static let cache = NSCache<NSString, NSImage>()

    static func load(_ url: URL, maxPixel: Int) async -> NSImage? {
        let key = "\(url.path)#\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image = await Task.detached(priority: .utility) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}

struct Thumbnail: View {
    let url: URL?
    let maxPixel: Int
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            image = await ImageLoader.load(url, maxPixel: maxPixel)
        }
    }
}

/// Quick Look–style viewer with ← → navigation.
struct ScreenshotViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let shots: [Sample]
    @State var index: Int
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(index <= 0)
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(index >= shots.count - 1)
                Spacer()
                if shots.indices.contains(index) {
                    Text(Fmt.time(shots[index].t)).fontWeight(.medium).monospacedDigit()
                    Text(shots[index].displayApp).foregroundStyle(.secondary)
                    Text("\(index + 1) of \(shots.count)").foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            ZStack {
                Color.black.opacity(0.85)
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).padding(8)
                } else {
                    ProgressView()
                }
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .task(id: index) {
            guard shots.indices.contains(index), let url = model.screenshotURL(for: shots[index]) else { return }
            image = await ImageLoader.load(url, maxPixel: 2560)
        }
    }

    private func step(_ delta: Int) {
        index = min(max(0, index + delta), shots.count - 1)
    }
}

// MARK: Git

struct GitCommit: Identifiable, Equatable {
    let hash: String
    let subject: String
    let date: Date
    var id: String { hash }
}

enum Git {
    /// Commits made between two dates, read on demand with `git log --since --until`.
    static func commits(repo: String, from: Date, to: Date) async -> [GitCommit] {
        await Task.detached(priority: .utility) {
            let iso = ISO8601DateFormatter()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repo, "log", "--all", "--since=\(iso.string(from: from))",
                                 "--until=\(iso.string(from: to))", "--pretty=format:%h%x09%aI%x09%s"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap { line in
                let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3, let date = iso.date(from: String(parts[1])) else { return nil }
                return GitCommit(hash: String(parts[0]), subject: String(parts[2]), date: date)
            }
        }.value
    }
}
