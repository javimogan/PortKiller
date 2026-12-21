import SwiftUI

// MARK: - Actions shared by rows, badges and context menus

func openPort(_ port: Int) {
    if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
}

func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

func revealInFinder(_ path: String) {
    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
}

func openInTerminal(_ path: String) {
    guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
    else { return }
    NSWorkspace.shared.open([URL(fileURLWithPath: path, isDirectory: true)],
                            withApplicationAt: terminal,
                            configuration: NSWorkspace.OpenConfiguration())
}

// MARK: - Small controls

struct Chip: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .monospacedDigit()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
            .foregroundStyle(tint)
    }
}

struct KillButton: View {
    let help: String
    let hovering: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(hovering ? Color.red : Color.secondary.opacity(0.5))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Takes the kill button's place while a row is on its way out.
struct StoppingIndicator: View {
    var body: some View {
        ProgressView()
            .controlSize(.small)
            .scaleEffect(0.7)
            .frame(width: 18, height: 18)
            .help("Stopping…")
            .accessibilityLabel("Stopping")
    }
}

/// On the left, where macOS puts it, so it reads as "expand" and not as an action competing with
/// the kill button on the right.
struct DisclosureChevron: View {
    @Binding var expanded: Bool
    let what: String

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
        } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(expanded ? "Hide \(what)" : "Show \(what)")
        .accessibilityLabel(expanded ? "Hide \(what)" : "Show \(what)")
    }
}

struct PortBadge: View {
    let port: Int
    let exposed: Bool
    /// False for databases: the click copies the address instead of opening a browser on it.
    var http = true
    var large = false

    private var tint: Color { exposed ? .orange : .accentColor }
    private var address: String { "localhost:\(port)" }

    private var help: String {
        let action = http ? "Open http://\(address)" : "Copy \(address)"
        return exposed ? "\(action). Other devices on your network can reach this port too" : action
    }

    var body: some View {
        Button {
            if http { openPort(port) } else { copyToPasteboard(address) }
        } label: {
            HStack(spacing: 3) {
                if exposed {
                    Image(systemName: "network")
                        .font(.system(size: large ? 9 : 8, weight: .semibold))
                }
                Text(":\(String(port))")
                    .font(.system(size: large ? 12 : 11, weight: .semibold, design: .monospaced))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, large ? 3 : 1)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(help)
        .accessibilityLabel("Port \(port)\(exposed ? ", open to your network" : "")")
        .accessibilityHint(http ? "Opens in the browser" : "Copies the address")
    }
}

/// Wraps onto new lines instead of squeezing: a process can hold more ports than a row has room for.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let origins = arrange(subviews, width: bounds.width).origins
        for (subview, origin) in zip(subviews, origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                          proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            widest = max(widest, x + size.width)
            lineHeight = max(lineHeight, size.height)
            x += size.width + spacing
        }
        return (origins, CGSize(width: widest, height: y + lineHeight))
    }
}

// MARK: - Cursor

/// Pointing-hand cursor over anything clickable.
///
/// An `onHover` that pushes and pops `NSCursor` loses track whenever the view is rebuilt — and
/// this list rebuilds every 3 seconds, so the cursor kept snapping back to an arrow mid-hover.
/// A cursor rect is owned by AppKit instead: it survives redraws and needs no push/pop balance.
private struct PointerCursorOverlay: NSViewRepresentable {
    final class CursorView: NSView {
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        // Invisible to clicks, so the SwiftUI view underneath still receives them.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView { CursorView() }

    func updateNSView(_ view: NSView, context: Context) {
        view.window?.invalidateCursorRects(for: view)
    }
}

extension View {
    func pointerCursor() -> some View { overlay(PointerCursorOverlay()) }
}

// MARK: - Icons

/// Real macOS icon for anything that lives in a .app; a brand-tinted symbol for dev tools,
/// which have no icon the system knows about.
struct GroupIcon: View {
    let group: ProcGroup

    var body: some View {
        Group {
            if let bundle = group.appBundle {
                Image(nsImage: IconCache.icon(for: bundle))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
                    .frame(width: 24, height: 24)
            } else {
                let tint = brandTint(group.label)
                Image(systemName: group.icon)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 24, height: 24)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(tint)
            }
        }
        .accessibilityHidden(true)
    }
}

/// `NSWorkspace.icon(forFile:)` hits the disk, and the list redraws every 3 seconds.
@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for path: String) -> NSImage {
        if let cached = cache[path] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache[path] = icon
        return icon
    }
}
