import SwiftUI

/// Carte « Tonalité », posée au-dessus de la barre : le morceau reste visible. Un toucher choisit le ton et referme.
struct KeyChooserView: View {
    let song: Song
    let analysis: KeyFinder.Analysis
    let columns: Int
    /// Passe par le lecteur : chaque réglage est retenu pour ce morceau, comme le reste.
    let onChange: ((inout Song) -> Void) -> Void
    let onClose: () -> Void
    @Environment(Moods.self) private var moods

    private var voice: KeyFinder.Voice? { song.originalVoice.flatMap(KeyFinder.Voice.init) }
    private var current: Int { KeyFinder.Analysis.normalized(song.transpose) }

    var body: some View {
        // Petite fenêtre d'iPad : la carte défile plutôt que de cacher des tons.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .background(Palette.panel)
        .clipShape(.rect(cornerRadius: 26))
        // Tuiles de taille fixe : au-delà, les noms seraient coupés.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .task { await guessVoice() }
    }

    private var content: some View {
        VStack(spacing: 4) {
            if let found = analysis.suggestions(originalVoice: voice) {
                HStack(spacing: 10) {
                    suggestion("Facile", found.easy)
                    // Voix d'origine inconnue : homme et femme tomberaient sur la même tonalité que « Facile ».
                    suggestion("Homme", voice == nil ? nil : found.male)
                    suggestion("Femme", voice == nil ? nil : found.female)
                }
                .padding(.bottom, 8)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                    // Toujours à partir de C : chaque ton garde sa place d'un morceau à l'autre.
                    ForEach(analysis.options.sorted { $0.key.tonic < $1.key.tonic }, id: \.transpose) { gridButton($0) }
                }
                voiceButton
            }
        }
        .padding(.horizontal, 16).padding(.top, 16)
    }

    private func suggestion(_ word: String, _ option: KeyFinder.Option?) -> some View {
        Button { if let option { apply(option) } } label: {
            VStack(spacing: 2) {
                Text(option?.key.shortName ?? "–").font(.title.bold()).foregroundStyle(option == nil ? Color.white : Palette.chord)
                Text(option.map { "\(word) \(KeyFinder.signed($0.transpose))" } ?? word)
                    .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 78)
            .background(Palette.block, in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Le style grise lui-même la tuile désactivée.
        .disabled(option == nil)
        .accessibilityLabel(option.map { "\(word) : \(spoken($0))" } ?? "\(word) : voix d'origine à indiquer d'abord")
        .accessibilityAddTraits(option?.transpose == current ? .isSelected : [])
    }

    private func gridButton(_ option: KeyFinder.Option) -> some View {
        let isOn = option.transpose == current
        // Une altération au plus : les tons faciles ressortent sans un mot.
        let isEasy = option.key.accidentals <= 1
        return Button { apply(option) } label: {
            VStack(spacing: 0) {
                Text(option.key.shortName).font(.title3.weight(isOn || isEasy ? .bold : .medium))
                Text(KeyFinder.signed(option.transpose)).font(.footnote.weight(.semibold)).monospacedDigit()
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(isOn ? Palette.button : Palette.block, in: .rect(cornerRadius: 16))
            .foregroundStyle(isOn ? Color.black : isEasy ? Color.white : Color.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken(option))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// Corrige la devinette d'Apple Intelligence : un toucher passe d'une voix à l'autre.
    private var voiceButton: some View {
        Button {
            onChange { $0.originalVoice = (voice == .femme ? KeyFinder.Voice.homme : .femme).rawValue }
        } label: {
            Text(voice.map { "Original : \($0.rawValue)" } ?? "Original ?")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, 24)
                .frame(minHeight: 56)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(voice.map { "Voix d'origine : \($0.rawValue)" } ?? "Voix d'origine inconnue")
        .accessibilityHint(voice == .femme ? "Passe à homme" : "Passe à femme")
    }

    private func apply(_ option: KeyFinder.Option) {
        onChange { $0.transpose = option.transpose }
        onClose()
    }

    /// VoiceOver garde le nom complet en français et la facilité, que la carte ne montre plus en toutes lettres.
    private func spoken(_ option: KeyFinder.Option) -> String {
        let ease = switch option.key.accidentals {
        case 0: "aucune touche noire"
        case 1: "1 altération"
        case let count: "\(count) altérations"
        }
        return "\(option.key.name), \(option.transpose == 0 ? "d'origine" : KeyFinder.signed(option.transpose)), \(ease)"
    }

    /// Une seule requête courte, et seulement si rien n'est choisi ; le choix fait pendant l'attente l'emporte.
    private func guessVoice() async {
        let url = song.url
        guard song.originalVoice == nil, moods.isAvailable,
              let guess = await moods.guessVoice(title: song.title, artist: song.artist) else { return }
        // Le lecteur peut être passé à un autre morceau : la réponse ne vaut que pour celui de la question.
        onChange { if $0.url == url, $0.originalVoice == nil { $0.originalVoice = guess.rawValue } }
    }
}
