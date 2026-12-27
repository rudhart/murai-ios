import SwiftUI
import UIKit

/// Shared adaptive palette. Semantic fills are opaque to keep scrolling cheap.
enum MRTheme {
    static let accent = adaptive(0x196059, 0x9BE1CD)
    static let canvas = adaptive(0xF7F8F5, 0x101311)
    static let surface = adaptive(0xFFFFFF, 0x1A1E1B)
    static let raised = adaptive(0xE9EEE8, 0x28302A)
    static let ink = Color.primary
    static let muted = Color.secondary
    static let hairline = adaptive(0xDCE2DA, 0x333A34)

    // Neutral, solid navigation colors intentionally separate the dock/menu
    // from the live workspace palette.
    static let dockBase = adaptive(0xFFFFFF, 0x101010)
    static let dockInactive = adaptive(0x575757, 0xB3B3B3)
    static let navSelection = adaptive(0xECECEC, 0x292929)
    static let drawerLeading = adaptive(0xF3F3F3, 0x191919)
    static let drawerTrailing = adaptive(0xFFFFFF, 0x000000)

    private static func adaptive(_ day: UInt32, _ night: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? night : day
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255,
                           alpha: 1)
        })
    }
}

enum MRAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var scheme: ColorScheme? {
        switch self { case .system: return nil; case .light: return .light; case .dark: return .dark }
    }
    var title: LocalizedStringKey {
        switch self { case .system: return "System"; case .light: return "Light"; case .dark: return "Dark" }
    }
    var symbol: String {
        switch self { case .system: return "circle.lefthalf.filled"; case .light: return "sun.max"; case .dark: return "moon" }
    }
}

/// The approved, unchanged Magpie logo. Keep the old view's sizing API so
/// cards, preferences, restore/lock and privacy covers share one static mark.
struct MRSignalMark: View {
    var edge: CGFloat = 42

    var body: some View {
        Image("MagpieLogoMotion12")
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .foregroundStyle(Color.primary)
            .frame(width: edge, height: edge, alignment: .center)
            .accessibilityHidden(true)
    }
}
