import SwiftUI

enum Palette {
    static let lanes: [Color] = [
        Color(red: 0.11, green: 0.74, blue: 0.86),
        Color(red: 0.93, green: 0.33, blue: 0.62),
        Color(red: 0.98, green: 0.73, blue: 0.16),
        Color(red: 0.35, green: 0.80, blue: 0.42),
        Color(red: 0.62, green: 0.45, blue: 0.96),
        Color(red: 0.98, green: 0.52, blue: 0.24),
        Color(red: 0.30, green: 0.52, blue: 0.98),
        Color(red: 0.92, green: 0.30, blue: 0.30),
    ]
    static func lane(_ i: Int) -> Color { lanes[((i % lanes.count) + lanes.count) % lanes.count] }

    static let added = Color(red: 0.30, green: 0.75, blue: 0.40)
    static let removed = Color(red: 0.90, green: 0.33, blue: 0.33)
    static let modified = Color(red: 0.95, green: 0.65, blue: 0.20)
    static let renamed = Color(red: 0.35, green: 0.60, blue: 0.95)
    static let addedBg = Color.green.opacity(0.14)
    static let removedBg = Color.red.opacity(0.14)
    static let hunkBg = Color.blue.opacity(0.10)
}

struct StatusIcon: View {
    let status: String

    var body: some View {
        let (sym, color): (String, Color) = switch status {
        case "added": ("plus.square.fill", Palette.added)
        case "untracked": ("plus.square.dashed", Palette.added)
        case "deleted": ("minus.square.fill", Palette.removed)
        case "renamed", "copied": ("arrow.right.square.fill", Palette.renamed)
        case "conflicted": ("exclamationmark.triangle.fill", Palette.removed)
        case "typechange": ("t.square.fill", Palette.renamed)
        default: ("pencil.circle.fill", Palette.modified)
        }
        Image(systemName: sym).foregroundStyle(color).frame(width: 16)
    }
}

struct Avatar: View {
    let name: String
    var email: String? = nil
    var size: CGFloat = 22
    var color: Color { Palette.lane(abs(name.hashValue) % Palette.lanes.count) }

    var body: some View {
        if Prefs.avatars, let email, let img = AvatarStore.shared.image(for: email) {
            Image(nsImage: img).resizable().frame(width: size, height: size).clipShape(Circle())
        } else {
            initials
        }
    }

    private var initials: some View {
        Text(Fmt.initials(name))
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(color.gradient))
    }
}

struct SectionHeader<Trailing: View>: View {
    let title: String
    let count: Int?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11, weight: .semibold)).textCase(.uppercase).foregroundStyle(.secondary)
            if let count { Text("\(count)").font(.system(size: 10, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(.quaternary)) }
            Spacer()
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
    }
}

struct HoverHighlight: ViewModifier {
    @State private var hovering = false
    var selected: Bool
    var tint: Color = .accentColor

    func body(content: Content) -> some View {
        content
            .background(selected ? tint.opacity(0.22) : hovering ? Color.primary.opacity(0.05) : .clear)
            .onHover { hovering = $0 }
    }
}

extension View {
    func rowHighlight(selected: Bool = false, tint: Color = .accentColor) -> some View { modifier(HoverHighlight(selected: selected, tint: tint)) }
}
