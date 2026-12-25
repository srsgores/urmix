import SwiftUI

/// One end of the cable drawn from the master section to the outputs it plays.
struct CableEnd: Equatable {
    let isMaster: Bool
    /// The master itself, or an output currently playing it.
    let isLive: Bool
    let frame: CGRect
}

struct CableEnds: PreferenceKey {
    static let space = "mixer"
    static let defaultValue: [CableEnd] = []

    static func reduce(value: inout [CableEnd], nextValue: () -> [CableEnd]) {
        value += nextValue()
    }
}

/// The cable itself: down from the master, along the gap between the rows, and into every output that plays it.
struct Cable: View {
    let ends: [CableEnd]

    var body: some View {
        Canvas { context, _ in
            guard let master = ends.first(where: \.isMaster) else { return }
            let outputs = ends.filter { !$0.isMaster && $0.isLive }
            guard let nearest = outputs.map(\.frame.minY).min(), nearest > master.frame.maxY else { return }
            let start = CGPoint(x: master.frame.midX, y: master.frame.maxY)
            // Sockets sit right of centre and just above each lane, clear of the section title and the link wire.
            let sockets = outputs.map { CGPoint(x: $0.frame.minX + $0.frame.width * 0.72, y: $0.frame.minY - 3) }
            let trunk = start.y + 12
            var path = Path()
            path.move(to: start)
            path.addLine(to: CGPoint(x: start.x, y: trunk))
            let reach = sockets.map(\.x) + [start.x]
            path.move(to: CGPoint(x: reach.min() ?? start.x, y: trunk))
            path.addLine(to: CGPoint(x: reach.max() ?? start.x, y: trunk))
            for socket in sockets {
                path.move(to: CGPoint(x: socket.x, y: trunk))
                path.addLine(to: socket)
            }
            context.addFilter(.shadow(color: Theme.mint.opacity(0.6), radius: 4))
            context.stroke(path, with: .color(Theme.mint), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            // Plugs: a jack where the cable leaves the master, and one at each output it lands on.
            for point in [start] + sockets {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)), with: .color(Theme.mint))
            }
        }
        .allowsHitTesting(false)
    }
}
