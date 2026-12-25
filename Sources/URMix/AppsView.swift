import SwiftUI

/// A speaker layout drawn as it sits in the room: the listener in the middle, front at the top.
struct LayoutGlyph: View {
    let layout: SpeakerLayout
    var tint: Color = Theme.dim

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height), dot = side * 0.17
            let place = { (point: CGPoint) in CGPoint(x: point.x * side, y: point.y * side) }
            for speaker in layout.speakers {
                let centre = place(speaker)
                context.fill(Path(roundedRect: CGRect(x: centre.x - dot / 2, y: centre.y - dot / 2, width: dot, height: dot),
                                  cornerRadius: dot * 0.3), with: .color(tint))
            }
            if layout.hasSubwoofer {
                let centre = place(CGPoint(x: 0.86, y: 0.53))
                context.stroke(Path(ellipseIn: CGRect(x: centre.x - dot * 0.4, y: centre.y - dot * 0.4, width: dot * 0.8, height: dot * 0.8)),
                               with: .color(tint), lineWidth: max(side * 0.045, 1))
            }
            let head = place(CGPoint(x: 0.5, y: 0.55))
            context.stroke(Path(ellipseIn: CGRect(x: head.x - dot * 0.55, y: head.y - dot * 0.55, width: dot * 1.1, height: dot * 1.1)),
                           with: .color(tint.opacity(0.6)), lineWidth: max(side * 0.045, 1))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Three choices, any of which may be unselected: clicking the lit one again clears it.
struct LayoutPicker: View {
    let selection: SpeakerLayout?
    let choose: (SpeakerLayout) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SpeakerLayout.allCases, id: \.self) { layout in
                let isSelected = layout == selection
                let ink = isSelected ? Color.black.opacity(0.85) : Theme.dim
                Button { choose(layout) } label: {
                    HStack(spacing: 5) {
                        LayoutGlyph(layout: layout, tint: ink).frame(width: 13, height: 13)
                        Text(layout.rawValue).font(.system(size: 11, weight: isSelected ? .semibold : .regular)).foregroundStyle(ink)
                    }
                    .frame(width: 70, height: 24)
                    .background { if isSelected { RoundedRectangle(cornerRadius: 6).fill(Theme.gold) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(layout.rawValue)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// One speaker layout: its picture, and the output levels it holds as small faders.
/// The one in use is ringed; clicking another switches to it.
struct LayoutTile: View {
    let layout: SpeakerLayout
    @Environment(Profiles.self) private var profiles
    @State private var isHovered = false

    var body: some View {
        let isActive = profiles.active == layout
        Button { profiles.apply(layout) } label: { face(isActive: isActive) }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .help(isActive ? "In Use Now" : "Switch To \(layout.rawValue) Now")
            .accessibilityLabel("\(layout.rawValue) Speaker Layout")
            .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func face(isActive: Bool) -> some View {
        HStack(spacing: 14) {
            LayoutGlyph(layout: layout, tint: isActive ? Theme.gold : Theme.dim).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 7) {
                Text(layout.rawValue).font(.system(size: 14, weight: .semibold)).foregroundStyle(isActive ? Theme.text : Theme.dim)
                // The levels this layout brings with it: Main, then the four line outs.
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(profiles.outputLevels(for: layout).enumerated()), id: \.offset) { output, level in
                        Capsule().fill(isActive ? Theme.gold : Theme.faint)
                            .frame(width: 4, height: 3 + 17 * CGFloat(level) / 127)
                            .padding(.trailing, output == 0 ? 3 : 0)
                    }
                }
                .frame(height: 20, alignment: .bottom)
                .help("Its Output Levels: Main, Then Each Line Out")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 12).fill(Theme.slab)
                .overlay { RoundedRectangle(cornerRadius: 12).fill(.white.opacity(isHovered && !isActive ? 0.05 : 0)) }
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(isActive ? AnyShapeStyle(Theme.ring) : AnyShapeStyle(Theme.bevel), lineWidth: isActive ? 1.5 : 1)
                }
        }
        .contentShape(Rectangle())
    }
}

/// Speaker layout per app: when an app with a layout starts, the speakers switch to it
/// and the mixer returns to how it was the last time that layout was in use.
struct AppsView: View {
    @Environment(Profiles.self) private var profiles
    @State private var search = ""

    private var matches: [AppEntry] {
        search.isEmpty ? profiles.apps : profiles.apps.filter { $0.name.localizedStandardContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) { ForEach(SpeakerLayout.allCases, id: \.self) { LayoutTile(layout: $0) } }
            VStack(spacing: 0) {
                searchField
                Divider().opacity(0.4)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        // Not an app, so it steps aside while one is being looked for.
                        if search.isEmpty {
                            row(icon: Image(systemName: "square.grid.3x3.square"), name: "Everything Else", isRunning: false,
                                isDeciding: profiles.cause == nil && !profiles.isManual,
                                selection: profiles.fallback) { profiles.setFallback($0) }
                        }
                        ForEach(matches) { app in
                            Divider().opacity(0.4)
                            row(icon: Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)), name: app.name,
                                isRunning: profiles.isRunning(app), isDeciding: profiles.cause == app.id && !profiles.isManual,
                                selection: profiles.assignments[app.id]) { profiles.assign($0, to: app) }
                        }
                    }
                }
            }
            .slab()
        }
        .padding(.horizontal, 20).padding(.top, 38).padding(.bottom, 20)
        .frame(minWidth: 560, minHeight: 420)
        .background(Theme.backdrop)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onAppear { profiles.loadApps() }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.dim).accessibilityHidden(true)
            TextField("Search Apps", text: $search)
                .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.text)
                .onExitCommand { search = "" }
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.dim) }
                    .buttonStyle(.plain).help("Clear").accessibilityLabel("Clear Search")
            }
        }
        .frame(height: 16)
        .padding(.vertical, 9).padding(.horizontal, 12)
    }

    /// The row whose choice is in force right now carries the same gold as the ringed tile above.
    private func row(icon: Image, name: String, isRunning: Bool, isDeciding: Bool, selection: SpeakerLayout?,
                     choose: @escaping (SpeakerLayout) -> Void) -> some View {
        HStack(spacing: 10) {
            icon.resizable().scaledToFit().frame(width: 22, height: 22).foregroundStyle(Theme.dim)
            Text(name).font(.system(size: 12, weight: isDeciding ? .semibold : .regular)).foregroundStyle(Theme.text).lineLimit(1)
            if isRunning { Circle().fill(Theme.mint).frame(width: 5, height: 5).help("Running") }
            Spacer()
            LayoutPicker(selection: selection, choose: choose)
                .accessibilityElement(children: .contain).accessibilityLabel("Layout for \(name)")
        }
        .padding(.vertical, 7).padding(.horizontal, 12)
        .background { if isDeciding { Theme.gold.opacity(0.08) } }
        .overlay(alignment: .leading) { if isDeciding { Rectangle().fill(Theme.gold).frame(width: 2) } }
        .help(isDeciding ? "Deciding The Layout Right Now" : "")
    }
}
