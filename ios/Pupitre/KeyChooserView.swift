import SwiftUI

/// Feuille « Tonalité » : choisir d'un toucher une tonalité facile au piano, adaptée à la voix qui chante.
struct KeyChooserView: View {
    let song: Song
    let analysis: KeyFinder.Analysis
    /// Passe par le lecteur : chaque réglage est retenu pour ce morceau, comme le reste.
    let onChange: ((inout Song) -> Void) -> Void
    @Environment(Moods.self) private var moods
    @Environment(\.dismiss) private var dismiss
    @State private var isGuessed = false

    private var voice: KeyFinder.Voice? { song.originalVoice.flatMap(KeyFinder.Voice.init) }
    private var current: Int { KeyFinder.Analysis.normalized(song.transpose) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let origin = analysis.origin, let found = analysis.suggestions(originalVoice: voice) {
                    summary(origin: origin)
                    voicePicker
                    VStack(spacing: 10) {
                        bigButton("Facile au piano", found.easy)
                        // Voix d'origine inconnue : homme et femme tomberaient sur la même tonalité que « Facile ».
                        if voice != nil {
                            bigButton("Pour une voix d'homme", found.male)
                            bigButton("Pour une voix de femme", found.female)
                        }
                    }
                    grid
                }
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Palette.panel)
        .task { await guessVoice() }
    }

    private func summary(origin: KeyFinder.Key) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tonalité").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("D'origine : \(origin.name) (d'après les accords)").font(.subheadline).foregroundStyle(.secondary)
            if let now = analysis.option(song.transpose) {
                Text("Actuelle : \(now.key.name), \(offset(now.transpose))").font(.headline).foregroundStyle(Palette.chord)
            }
        }
    }

    private var voicePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chanté à l'origine par").font(.subheadline.bold()).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                voiceButton("Une femme", .femme)
                voiceButton("Un homme", .homme)
            }
            if isGuessed {
                Text("Deviné par Apple Intelligence, touche pour corriger.").font(.caption).foregroundStyle(.secondary)
            } else if voice == nil {
                Text("Indique-le pour décaler d'une quarte vers l'autre voix.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func voiceButton(_ title: String, _ value: KeyFinder.Voice) -> some View {
        let isOn = voice == value
        return Button {
            isGuessed = false
            onChange { $0.originalVoice = value.rawValue }
        } label: {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(isOn ? Palette.button : Palette.background, in: .rect(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(isOn ? 0 : 0.35), lineWidth: 1))
                .foregroundStyle(isOn ? Color.black : Color.white)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func bigButton(_ title: String, _ option: KeyFinder.Option) -> some View {
        let isOn = option.transpose == current
        return Button { apply(option) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.bold()).opacity(0.75)
                    Text(option.key.name).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(offset(option.transpose)).font(.headline).monospacedDigit()
                    Text(ease(option.key)).font(.caption)
                }
                if isOn { Image(systemName: "checkmark.circle.fill").font(.title2) }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 68)
            .background(isOn ? Palette.button : Palette.background, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(isOn ? 0 : 0.35), lineWidth: 1))
            .foregroundStyle(isOn ? Color.black : Color.white)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) : \(option.key.name), \(offset(option.transpose)), \(ease(option.key))")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// Les douze tonalités ; la marque homme ou femme seulement quand la voix d'origine est connue, sinon elle ne dit rien.
    private var grid: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Toutes les tonalités").font(.subheadline.bold()).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 10)], spacing: 10) {
                ForEach(analysis.options, id: \.transpose) { option in
                    gridButton(option)
                }
            }
        }
    }

    private func gridButton(_ option: KeyFinder.Option) -> some View {
        let isOn = option.transpose == current
        let voices = voice == nil ? [] : KeyFinder.Voice.allCases.filter {
            // Distance sur le cercle : +6 et +7 visés pour une femme sont aussi −6 et −5.
            abs(KeyFinder.Analysis.normalized(option.transpose - KeyFinder.target(for: $0, original: voice))) <= 2
        }
        return Button { apply(option) } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Text(option.key.shortName).font(.headline)
                    Text(offset(option.transpose)).font(.caption.bold()).monospacedDigit().opacity(0.7)
                }
                Text(ease(option.key)).font(.caption2).lineLimit(1).minimumScaleFactor(0.8).opacity(0.8)
                if !voices.isEmpty {
                    Text(voices.map { $0 == .femme ? "femme" : "homme" }.joined(separator: " · "))
                        .font(.caption2.bold()).foregroundStyle(isOn ? Color.black : Palette.section)
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(isOn ? Palette.button : Palette.background, in: .rect(cornerRadius: 14))
            .foregroundStyle(isOn ? Color.black : Color.white)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.key.name), \(offset(option.transpose)), \(ease(option.key))"
                            + (voices.isEmpty ? "" : ", voix de \(voices.map(\.rawValue).joined(separator: " et de "))"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func apply(_ option: KeyFinder.Option) {
        onChange { $0.transpose = option.transpose }
        dismiss()
    }

    private func offset(_ steps: Int) -> String { steps == 0 ? "d'origine" : steps > 0 ? "+\(steps)" : "−\(-steps)" }

    private func ease(_ key: KeyFinder.Key) -> String {
        switch key.accidentals {
        case 0: "aucune touche noire"
        case 1: "1 altération"
        case let count: "\(count) altérations"
        }
    }

    /// Une seule requête courte, et seulement si rien n'est choisi ; le choix fait pendant l'attente l'emporte.
    private func guessVoice() async {
        guard song.originalVoice == nil, moods.isAvailable,
              let guess = await moods.guessVoice(title: song.title, artist: song.artist) else { return }
        var applied = false
        onChange { song in
            guard song.originalVoice == nil else { return }
            song.originalVoice = guess.rawValue
            applied = true
        }
        isGuessed = applied
    }
}
