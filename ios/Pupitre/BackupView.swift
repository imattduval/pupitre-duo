import SwiftUI
import UniformTypeIdentifiers

/// Feuille « Réglages » : synchronisation iCloud entre appareils, puis sauvegarde dans un dossier (choisir, sauvegarder, restaurer).
struct BackupView: View {
    @Environment(Backup.self) private var backup
    @Environment(CloudSync.self) private var cloud: CloudSync?
    @Environment(\.dismiss) private var dismiss
    @State private var isPickingFolder = false
    @State private var isConfirmingRestore = false
    @State private var isConfirmingSave = false
    @State private var pickerError: String?
    @State private var restoredCount: Int?
    private let onRestored: () -> Void

    init(onRestored: @escaping () -> Void) {
        self.onRestored = onRestored
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let cloud { cloudSection(cloud) }

                    Text("Sauvegarde dans un dossier")
                        .font(.title3.bold())
                        .padding(.top, 12)
                    Text("Pupitre copie vos morceaux, listes et réglages dans le fichier « \(Backup.fileName) », dans le dossier d'iCloud Drive de votre choix, et le met à jour chaque fois que vous quittez l'app.")
                    Text("Si ce dossier contient déjà une sauvegarde, elle n'est remplacée qu'après une restauration ou une sauvegarde faite à la main.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 12) {
                        status("folder", "Dossier", backup.folderName ?? "Aucun dossier choisi")
                        status("clock", "Dernière sauvegarde",
                               backup.lastSave?.formatted(date: .abbreviated, time: .shortened) ?? "Aucune")
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.panel, in: .rect(cornerRadius: 14))

                    if backup.awaitsChoice {
                        Label("\(backup.lastSave == nil ? "" : "Une sauvegarde\(backupDate) est déjà dans ce dossier. ")Sauvegarde automatique en pause : Restaurer la récupère, Sauvegarder maintenant la remplace.",
                              systemImage: "pause.circle.fill")
                            .foregroundStyle(Palette.chord)
                    }

                    if let message = pickerError ?? backup.lastError {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Palette.chord)
                    } else if let restoredCount {
                        Label(restoredCount == 1 ? "1 fichier restauré." : "\(restoredCount) fichiers restaurés.",
                              systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Palette.section)
                    }

                    bigButton("Choisir le dossier", icon: "folder", filled: backup.folderName == nil) {
                        pickerError = nil
                        isPickingFolder = true
                    }
                    if backup.folderName != nil {
                        // Après une réinstallation, le bouton plein doit être celui qui récupère, pas celui qui écrase.
                        bigButton("Sauvegarder maintenant", icon: "icloud.and.arrow.up", filled: !backup.awaitsChoice) {
                            if backup.lastSave != nil || backup.awaitsChoice {
                                isConfirmingSave = true
                            } else {
                                save()
                            }
                        }
                        bigButton("Restaurer", icon: "icloud.and.arrow.down", filled: backup.awaitsChoice) {
                            isConfirmingRestore = true
                        }
                    }
                }
                .padding(20)
            }
            .background(Palette.background)
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    pickerError = nil
                    restoredCount = nil
                    backup.setFolder(url)
                case .failure(let error):
                    pickerError = "Dossier inaccessible : \(error.localizedDescription)"
                }
            }
            .alert("Restaurer la sauvegarde ?", isPresented: $isConfirmingRestore) {
                Button("Remplacer mes données", role: .destructive, action: restore)
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Les morceaux, listes, historique et réglages actuels seront remplacés par ceux de la sauvegarde\(backupDate). Cette action ne peut pas être annulée.\(cloud == nil ? "" : " Ton autre appareil n'est pas touché : la synchro te demandera ensuite quoi garder s'il a d'autres données.")")
            }
            .alert("Remplacer la sauvegarde\(backupDate) par les données de cet iPhone ?", isPresented: $isConfirmingSave) {
                Button("Remplacer la sauvegarde", role: .destructive, action: save)
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("La sauvegarde du dossier sera perdue. Cette action ne peut pas être annulée.")
            }
        }
    }

    /// En tête : la synchro est le moyen normal de retrouver ses données ; le dossier reste une copie à part.
    @ViewBuilder
    private func cloudSection(_ cloud: CloudSync) -> some View {
        Text("Synchronisation iCloud")
            .font(.title3.bold())
        Text("Avec le même identifiant Apple, l'iPhone et l'iPad retrouvent les mêmes données, à l'ouverture et à la fermeture de l'app.")
            .font(.subheadline)
            .foregroundStyle(.secondary)

        if let choice = cloud.pendingChoice {
            VStack(alignment: .leading, spacing: 12) {
                Text("Données trouvées sur ton autre appareil (\(choice.remoteDevice))")
                    .font(.headline)
                status(icon(for: choice.remoteDevice), choice.remoteDevice, choice.remoteSummary)
                status(icon(for: cloud.deviceName), "Cet \(cloud.deviceName)", choice.localSummary)
                Text("L'historique, les paroles chargées, les ambiances et le ton ou la vitesse de chaque morceau sont réunis dans tous les cas. Les favoris, playlists, concerts et À travailler viennent de l'appareil choisi.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                // Un seul choix : grisés pendant qu'il s'applique.
                Group {
                    bigButton("Garder celles de l'\(choice.remoteDevice)", icon: icon(for: choice.remoteDevice), filled: true) {
                        Task { await cloud.resolve(keep: .remote) }
                    }
                    bigButton("Garder celles de cet \(cloud.deviceName)", icon: icon(for: cloud.deviceName), filled: true) {
                        Task { await cloud.resolve(keep: .local) }
                    }
                }
                .disabled(cloud.state == .syncing)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.panel, in: .rect(cornerRadius: 14))
        }

        VStack(alignment: .leading, spacing: 12) {
            status("icloud", "État", cloudStatus(cloud))
            if cloud.state != .unavailable {
                // Sans autre appareil vu, « Activée » ne dit pas que rien ne passe de l'un à l'autre.
                status(icon(for: cloud.seen?.name ?? (cloud.deviceName.hasPrefix("iPad") ? "iPhone" : "iPad")), "Autre appareil",
                       cloud.seen.map { "Données de l'\($0.name) du " + $0.date.formatted(date: .abbreviated, time: .shortened) }
                           ?? "Aucun autre appareil trouvé : vérifie que l'iPhone et l'iPad utilisent le même identifiant Apple, avec iCloud Drive activé pour Dm9.")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: .rect(cornerRadius: 14))
        // Jamais grisé : relancer sert aussi juste après s'être connecté à iCloud.
        bigButton("Synchroniser maintenant", icon: "arrow.triangle.2.circlepath", filled: false) {
            Task { await cloud.syncNow() }
        }
    }

    private func cloudStatus(_ cloud: CloudSync) -> String {
        switch cloud.state {
        case .unavailable: "iCloud indisponible : connecte-toi à iCloud et active iCloud Drive pour Dm9 dans Réglages."
        case .syncing: "Synchronisation en cours…"
        case .needsChoice: "En attente de ton choix"
        case .failed(let message): "Erreur : \(message)"
        case .idle where cloud.isDeferred:
            "Données reçues : elles s'afficheront quand le morceau, la page ou la feuille ouverte sera refermé."
        case .idle where cloud.isWaitingForDownload:
            "Téléchargement des données d'iCloud…"
        case .idle:
            cloud.lastSync.map {
                "Activée · dernière synchro " + $0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated,
                                                             time: .shortened)
            } ?? "Activée"
        }
    }

    private func icon(for device: String) -> String {
        device.hasPrefix("iPad") ? "ipad" : "iphone"
    }

    private var backupDate: String {
        backup.lastSave.map { " du " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
    }

    private func save() {
        pickerError = nil
        restoredCount = nil
        backup.saveNow()
    }

    private func restore() {
        pickerError = nil
        do {
            restoredCount = try backup.restore()
            // L'ancien état commun ne vaut plus : la restauration n'efface rien sur l'autre appareil sans ton choix.
            cloud?.forgetBase()
            onRestored()
            if let cloud { Task { await cloud.syncNow() } }
        } catch {
            // Le message lisible est déjà dans backup.lastError, affiché plus haut.
            restoredCount = nil
        }
    }

    private func status(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(Palette.chord)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Text(value).font(.headline)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func bigButton(_ title: String, icon: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 60)
                .background(filled ? Palette.button : Palette.panel, in: .rect(cornerRadius: 14))
                .foregroundStyle(filled ? Color.black : Palette.chord)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
