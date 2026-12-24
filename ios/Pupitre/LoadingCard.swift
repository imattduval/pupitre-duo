import SwiftUI

/// Le morceau demandé à UG, en bas de l'écran : l'attente, ou ce qui a empêché de l'ouvrir.
/// Jamais plein écran et jamais de site ouvert sans un toucher : la liste reste utilisable derrière.
struct LoadingCard: View {
    enum Status: Equatable {
        case loading, offline, tooLong, noText, verification, failed

        init(_ error: Error) {
            self = switch error {
            case LoadError.needsBrowser: .verification
            case LoadError.timedOut, URLError.timedOut: .tooLong
            case LoadError.noText: .noText
            case is URLError: .offline
            default: .failed
            }
        }
    }

    let title: String
    let status: Status
    /// « Annuler » pendant l'attente, « Fermer » après un échec ; nil dans une liste, où la carte ne recouvre rien.
    var onClose: (() -> Void)?
    let onRetry: () -> Void
    let onOpenSite: () -> Void
    /// Chercher une autre version du même morceau ; sert seulement à une tab sans paroles en texte.
    var onSearch: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if status == .loading { ProgressView() }
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.headline).lineLimit(2)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                if let onClose, status == .loading {
                    Button(action: onClose) {
                        Text("Annuler")
                            .font(.headline)
                            .foregroundStyle(Palette.chord)
                            .frame(minWidth: 72, minHeight: 52, alignment: .trailing)
                            .contentShape(.rect)
                    }
                } else if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                            .frame(width: 52, height: 52)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel("Fermer")
                    // La cible déborde dans la marge : la croix reste alignée sur les boutons du bas.
                    .padding(.trailing, -14)
                }
            }
            if status != .loading {
                let choices = choices
                // Côte à côte si les deux tiennent, sinon l'un sous l'autre : jamais un intitulé coupé.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        action(choices[0], isMain: true)
                        action(choices[1], isMain: false).fixedSize()
                    }
                    VStack(spacing: 8) {
                        action(choices[0], isMain: true)
                        action(choices[1], isMain: false)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, status == .loading ? 8 : 12)
        .padding(.bottom, status == .loading ? 8 : 16)
        .frame(maxWidth: 520)
        .background(Palette.panel, in: .rect(cornerRadius: 20))
        // La carte passe au-dessus de lignes de la même couleur : le trait la détache.
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.2), lineWidth: 1))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        // VoiceOver reste sur la ligne touchée : l'attente puis l'échec lui sont dits.
        .onChange(of: status, initial: true) {
            AccessibilityNotification.Announcement([headline, detail].compactMap(\.self).joined(separator: ". ")).post()
        }
    }

    private typealias Choice = (label: String, run: () -> Void)

    /// Le premier est mis en avant.
    private var choices: [Choice] {
        let retry: Choice = ("Réessayer", onRetry)
        let site: Choice = ("Ouvrir sur Ultimate Guitar", onOpenSite)
        return switch status {
        // Réessayer d'abord échouerait encore : la page passe en premier.
        case .verification: [site, retry]
        case .noText: [("Chercher une autre version", onSearch), site]
        default: [retry, site]
        }
    }

    private func action(_ choice: Choice, isMain: Bool) -> some View {
        Button(action: choice.run) {
            Text(choice.label)
                .font(.headline)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(isMain ? Palette.button : Palette.background, in: .rect(cornerRadius: 14))
                .foregroundStyle(isMain ? Color.black : Color.white)
                .contentShape(.rect)
        }
    }

    private var headline: String {
        switch status {
        case .loading: "Chargement de \(title)…"
        case .offline: "Pas de réseau"
        case .tooLong: "Trop long à charger"
        case .noText: "Pas de paroles en texte"
        case .verification: "Vérification demandée"
        case .failed: "Chargement impossible"
        }
    }

    private var detail: String? {
        switch status {
        case .loading: nil
        case .offline: "\(title) : vérifie le Wi-Fi, puis réessaie."
        case .tooLong: "\(title) : Ultimate Guitar n'a pas répondu en 10 secondes."
        case .noText: "\(title) : cette version se lit seulement sur le site."
        case .verification: "\(title) : ouvre la page, réponds à la vérification, puis réessaie."
        case .failed: "\(title) : rien de lisible reçu d'Ultimate Guitar."
        }
    }
}
