import SwiftUI

/// Matte charcoal hardware: near-black surfaces, hairline seams, thin type, one gold accent.
enum Theme {
    static let gold = Color(red: 0.93, green: 0.72, blue: 0.33)
    static let mint = Color(red: 0.45, green: 0.93, blue: 0.68)
    static let red = Color(red: 0.96, green: 0.26, blue: 0.24)
    static let blue = Color(red: 0.45, green: 0.62, blue: 0.98)
    static let yellow = Color(red: 1, green: 0.8, blue: 0.16)
    static let text = Color(white: 0.86)
    static let dim = Color(white: 0.5)
    static let faint = Color(white: 0.36)
    static let backdrop = LinearGradient(colors: [Color(white: 0.1), Color(white: 0.055)], startPoint: .top, endPoint: .bottom)
    static let slab = LinearGradient(colors: [Color(white: 0.135), Color(white: 0.105)], startPoint: .top, endPoint: .bottom)
    static let bevel = LinearGradient(colors: [.white.opacity(0.1), .white.opacity(0.015)], startPoint: .top, endPoint: .bottom)
    static let ring = AngularGradient(
        colors: [gold, Color(red: 0.5, green: 0.33, blue: 0.1), Color(red: 1, green: 0.93, blue: 0.7), gold,
                 Color(red: 0.5, green: 0.33, blue: 0.1), gold],
        center: .center)
}

extension View {
    /// A raised matte panel.
    func slab(radius: CGFloat = 14) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius).fill(Theme.slab)
                .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.bevel, lineWidth: 1) }
                .shadow(color: .black.opacity(0.6), radius: 14, y: 8)
        }
    }

    func caption(_ color: Color = Theme.dim) -> some View {
        font(.system(size: 10, weight: .medium)).kerning(1.3).foregroundStyle(color).lineLimit(1)
    }
}

func readout(_ level: Int) -> String {
    let decibels = Wire.decibels(level)
    return decibels.isInfinite ? "−∞" : String(format: "%+.1f", decibels).replacingOccurrences(of: "-", with: "−")
}

/// The decibels someone typed, or nil if it is not a level. Minus infinity is silence.
/// Anything Swift would read as a number but nobody means as a level, such as "inf" or "1e3", is refused: these drive speakers.
func parseDecibels(_ text: String) -> Double? {
    var text = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasSuffix("db") { text = text.dropLast(2).trimmingCharacters(in: .whitespaces) }
    // Typographic minus signs, as the readout itself prints, and decimal commas.
    text = text.replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: ",", with: ".")
    if ["-inf", "-∞", "off"].contains(text) { return -.infinity }
    guard text.allSatisfy({ "0123456789.+-".contains($0) }) else { return nil }
    return Double(text)
}

/// A pan or balance position in words.
func panReadout(_ value: Int) -> String {
    value == 0 ? "Centre" : value < 0 ? "Left \(-value)" : "Right \(value)"
}
