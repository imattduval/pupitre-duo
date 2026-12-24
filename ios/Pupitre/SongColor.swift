import SwiftUI

/// Couleur donnée à un morceau pour qu'il ressorte dans les listes. Gardée par son nom dans Song.color.
enum SongColor: String, CaseIterable {
    case rouge, orange, vert, turquoise, bleu, rose

    var color: Color {
        switch self {
        case .rouge: Color(red: 1.0, green: 0.30, blue: 0.30)
        case .orange: Color(red: 1.0, green: 0.55, blue: 0.13)
        case .vert: Color(red: 0.24, green: 0.80, blue: 0.36)
        case .turquoise: Color(red: 0.10, green: 0.78, blue: 0.80)
        case .bleu: Color(red: 0.25, green: 0.50, blue: 1.0)
        case .rose: Color(red: 0.96, green: 0.36, blue: 0.80)
        }
    }
}

extension Song {
    var tint: SongColor? { color.flatMap(SongColor.init) }
}

/// Bulle ouverte par le bouton couleur du lecteur : un toucher choisit, retoucher la couleur choisie l'enlève.
struct SongColorPicker: View {
    let selected: SongColor?
    let onPick: (SongColor?) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SongColor.allCases, id: \.self) { item in
                let isOn = item == selected
                Button { onPick(isOn ? nil : item) } label: {
                    Circle()
                        .fill(item.color)
                        .frame(width: 34, height: 34)
                        .padding(4)
                        .overlay { if isOn { Circle().stroke(.white, lineWidth: 3) } }
                        .frame(width: 52, height: 56)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isOn ? "Enlever la couleur \(item.rawValue)" : "Couleur \(item.rawValue)")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .presentationCompactAdaptation(.popover)
        .presentationBackground(Palette.panel)
    }
}
