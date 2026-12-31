// Fenêtre dédiée « Tâches par projet » : colonne projets à gauche, checklist concise à droite.
// Pas de @State : certaines installations de swiftc sans Xcode ne fournissent pas sa macro.

import AppKit
import SwiftUI

@MainActor
private final class ProjectTasksUIState: ObservableObject {
    @Published var newTaskText = ""
    @Published var newTaskPriority: TaskPriority = .none
    @Published var expandedDoneProjectIDs: Set<String> = []
    @Published var renamingID: String?
    @Published var renameDraft = ""
    @Published var hoveredTaskID: String?
    @Published var editingTaskID: String?
    @Published var editTaskDraft = ""
    @Published var editTaskOriginal = ""
    @Published var expandedTaskIDs: Set<String> = []
    @Published var statusBanner: String?
    @Published var copiedFilePath = false
}

struct ProjectTasksView: View {
    @ObservedObject var store: ProjectTasksStore
    @ObservedObject private var languageStore = LanguageStore.shared
    @StateObject private var ui = ProjectTasksUIState()
    // Seul état hors de `ui` : le focus clavier ne peut être porté que par @FocusState.
    @FocusState private var taskEditorFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detailPane
        }
        .frame(minWidth: 480, minHeight: 320)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.locale, languageStore.locale)
        .onAppear { store.reloadIfChanged() }
        .onChange(of: store.selectedProject?.id) { _ in
            ui.editingTaskID = nil
            ui.newTaskPriority = .none
            ui.hoveredTaskID = nil
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.tr("Projets", en: "Projects"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if store.totalPendingCount > 0 {
                    Text("\(store.totalPendingCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if store.projects.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("Aucun projet", en: "No projects"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("Ajoute un dossier ou scanne T3 Code, Codex et Claude Code.",
                                 en: "Add a folder or scan T3 Code, Codex and Claude Code."))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.sortedProjects) { project in
                            projectRow(project)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
            }

            if store.isFileUnreadable {
                Text(L10n.tr("tasks.json est illisible : rien n’est modifié tant qu’il n’est pas réparé.",
                             en: "tasks.json is unreadable: nothing changes until it is fixed."))
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if store.isInboxMissing {
                inboxNotice(L10n.tr("Dossier de la boîte de réception introuvable ou inaccessible.",
                                    en: "Inbox folder missing or not accessible."))
            } else if store.inboxRejected > 0 {
                inboxNotice(L10n.tr("Boîte de réception : \(store.inboxRejected) fichier(s) laissé(s) (vide, trop gros ou illisible).",
                                    en: "Inbox: \(store.inboxRejected) file(s) left (empty, too big or unreadable)."))
            }

            if let statusBanner = ui.statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08))
            }

            Divider()

            HStack(spacing: 4) {
                Button(action: pickFolder) {
                    Label(L10n.tr("Ajouter", en: "Add"), systemImage: "folder.badge.plus")
                        .font(.caption)
                        .lineLimit(1)
                }
                .buttonStyle(.borderless)
                .help(L10n.tr("Ajouter un dossier de projet", en: "Add a project folder"))

                Spacer(minLength: 0)

                inboxMenu

                Spacer(minLength: 0)

                Button(action: runScan) {
                    Label(L10n.tr("Scanner", en: "Scan"), systemImage: "arrow.down.circle")
                        .font(.caption)
                        .lineLimit(1)
                }
                .buttonStyle(.borderless)
                .disabled(store.isScanning)
                .help(L10n.tr("Importer les projets de T3 Code, Codex et Claude Code (lecture seule)",
                              en: "Import projects from T3 Code, Codex and Claude Code (read-only)"))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
        .frame(width: 185)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    private func inboxNotice(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.orange)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inboxMenu: some View {
        Menu {
            if let folder = store.inboxFolder {
                Button(L10n.tr("Ouvrir le dossier", en: "Open folder")) { NSWorkspace.shared.open(folder) }
                Button(L10n.tr("Changer de dossier…", en: "Change folder…"), action: pickInbox)
                Button(L10n.tr("Désactiver", en: "Turn off")) { store.setInbox(nil) }
            } else {
                Button(L10n.tr("Choisir un dossier…", en: "Choose folder…"), action: pickInbox)
            }
        } label: {
            Image(systemName: store.inboxFolder == nil ? "tray" : "tray.and.arrow.down.fill")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.tr("Boîte de réception : chaque fichier .txt du dossier choisi devient une tâche",
                      en: "Inbox: each .txt file in the chosen folder becomes a task"))
        .accessibilityLabel(L10n.tr("Boîte de réception", en: "Inbox"))
        .accessibilityValue(store.inboxFolder == nil ? L10n.tr("Désactivée", en: "Off") : L10n.tr("Activée", en: "On"))
    }

    private func pickInbox() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = L10n.tr("Choisir", en: "Choose")
        panel.message = L10n.tr("Chaque fichier .txt de ce dossier devient une tâche, puis est supprimé.",
                                en: "Each .txt file in this folder becomes a task, then is deleted.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        // Un dossier déjà rempli n'est peut-être pas celui voulu : confirmer avant de consommer ses fichiers.
        let count = TaskInbox.candidates(in: folder)?.count ?? 0
        if count > 0 {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.tr("Ce dossier contient \(count) fichier(s) .txt",
                                        en: "This folder holds \(count) .txt file(s)")
            alert.informativeText = L10n.tr("Ils deviendront des tâches puis seront supprimés du dossier.",
                                            en: "They will become tasks and be deleted from the folder.")
            alert.addButton(withTitle: L10n.tr("Annuler", en: "Cancel"))
            alert.addButton(withTitle: L10n.tr("Importer et supprimer", en: "Import and delete"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        store.setInbox(folder)
    }

    private func projectRow(_ project: ProjectEntry) -> some View {
        let selected = store.selectedProject?.id == project.id
        return Group {
            if ui.renamingID == project.id {
                TextField("", text: $ui.renameDraft, onCommit: {
                    store.renameProject(id: project.id, name: ui.renameDraft)
                    ui.renamingID = nil
                })
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
            } else {
                Button {
                    store.selectedProjectID = project.id
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.caption)
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                        Text(project.name)
                            .font(.callout.weight(selected ? .medium : .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        if project.pendingCount > 0 {
                            Text("\(project.pendingCount)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(selected ? 0.2 : 0.12),
                                            in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(selected ? Color.accentColor.opacity(0.18) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(L10n.tr("Renommer", en: "Rename")) {
                        ui.renameDraft = project.name
                        ui.renamingID = project.id
                    }
                    Button(L10n.tr("Ouvrir dans le Finder", en: "Reveal in Finder")) {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.path)
                    }
                    Divider()
                    Button(L10n.tr("Retirer de la liste", en: "Remove from list"), role: .destructive) {
                        store.removeProject(id: project.id)
                    }
                }
            }
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailPane: some View {
        if let project = store.selectedProject {
            VStack(alignment: .leading, spacing: 0) {
                detailHeader(project)
                Divider()
                taskList(project)
                Divider()
                addTaskBar(project)
            }
        } else {
            emptyState
        }
    }

    private func detailHeader(_ project: ProjectEntry) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name)
                    .font(.headline)
                    .lineLimit(1)
                Button {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.path)
                } label: {
                    Text(project.displayPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("Ouvrir le dossier dans le Finder", en: "Reveal folder in Finder"))
            }

            Spacer(minLength: 8)

            if project.completedCount > 0 {
                Button {
                    if project.tasks.contains(where: { $0.done && $0.id == ui.editingTaskID }) {
                        ui.editingTaskID = nil
                    }
                    store.clearCompleted(projectID: project.id)
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(L10n.tr("Effacer les tâches terminées", en: "Clear completed tasks"))
                .accessibilityLabel(L10n.tr("Effacer les tâches terminées", en: "Clear completed tasks"))
            }

            Button(action: copyTasksFilePath) {
                Image(systemName: ui.copiedFilePath ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(ui.copiedFilePath ? Color.green : Color.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("Copier le chemin de tasks.json (pour tes agents)",
                          en: "Copy tasks.json path (for your agents)"))
            .accessibilityLabel(L10n.tr("Copier le chemin du fichier de tâches", en: "Copy tasks file path"))

            Button { store.reload(force: true) } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(L10n.tr("Relire tasks.json", en: "Reload tasks.json"))
            .accessibilityLabel(L10n.tr("Relire le fichier de tâches", en: "Reload tasks file"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func taskList(_ project: ProjectEntry) -> some View {
        let open = project.openTasks
        let completed = project.completedTasks
        if project.tasks.isEmpty {
            VStack(spacing: 6) {
                Spacer()
                Text(L10n.tr("Aucune tâche pour ce projet", en: "No tasks for this project"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(L10n.tr("Ajoute quelques mots ci-dessous ou laisse tes agents écrire dans tasks.json.",
                             en: "Add a short note below or let your agents update tasks.json."))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if open.isEmpty {
                        Text(L10n.tr("Toutes les tâches sont terminées", en: "All tasks completed"))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)
                    }
                    ForEach(open) { item in
                        taskRow(item, in: project)
                    }
                    if !completed.isEmpty {
                        doneSection(completed, in: project)
                            .padding(.top, open.isEmpty ? 0 : 8)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }

    private func doneSection(_ completed: [ProjectTaskItem], in project: ProjectEntry) -> some View {
        let expanded = ui.expandedDoneProjectIDs.contains(project.id)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if expanded {
                    if completed.contains(where: { $0.id == ui.editingTaskID }) {
                        commitEdit(in: project)
                    }
                    ui.expandedDoneProjectIDs.remove(project.id)
                } else {
                    ui.expandedDoneProjectIDs.insert(project.id)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Text(L10n.tr("Terminé", en: "Done"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("\(completed.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? L10n.tr("Replier les tâches terminées", en: "Collapse completed tasks")
                                        : L10n.tr("Afficher les tâches terminées", en: "Show completed tasks"))

            if expanded {
                ForEach(completed) { item in
                    taskRow(item, in: project)
                }
            }
        }
        .padding(.bottom, expanded ? 4 : 0)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.12), lineWidth: 1))
    }

    private func taskRow(_ item: ProjectTaskItem, in project: ProjectEntry) -> some View {
        let editing = ui.editingTaskID == item.id
        let expanded = ui.expandedTaskIDs.contains(item.id)
        let hovered = ui.hoveredTaskID == item.id
        return HStack(alignment: .top, spacing: 8) {
            Button {
                if ui.editingTaskID == item.id { commitEdit(in: project) }
                store.toggleTask(projectID: project.id, taskID: item.id)
            } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.callout)
                    .foregroundStyle(item.done ? Color.green : Color.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .padding(.top, 1)
            .accessibilityLabel(item.done ? L10n.tr("Marquer à faire", en: "Mark incomplete")
                                          : L10n.tr("Marquer terminée", en: "Mark complete"))

            if editing {
                taskEditor(item, in: project)
            } else {
                Button {
                    toggleExpansion(item.id)
                } label: {
                    Text(item.text)
                        .font(.callout)
                        .strikethrough(item.done, color: .secondary)
                        .foregroundStyle(item.done ? .secondary : .primary)
                        .lineLimit(expanded ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.text)
                .accessibilityHint(expanded ? L10n.tr("Replier le texte", en: "Collapse text")
                                            : L10n.tr("Afficher tout le texte", en: "Show full text"))

                Button {
                    startEditing(item, in: project)
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovered ? 1 : 0)
                .help(L10n.tr("Modifier", en: "Edit"))
                .accessibilityLabel(L10n.tr("Modifier la tâche", en: "Edit task"))
            }

            priorityMenu(item, in: project, hovered: hovered)

            Button {
                deleteTask(item.id, in: project)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovered ? 1 : 0.25)
            .help(L10n.tr("Supprimer", en: "Delete"))
            .accessibilityLabel(L10n.tr("Supprimer la tâche", en: "Delete task"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(hovered || editing ? Color.secondary.opacity(0.08) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            ui.hoveredTaskID = inside ? item.id : (ui.hoveredTaskID == item.id ? nil : ui.hoveredTaskID)
        }
        .contextMenu {
            Button(L10n.tr("Modifier", en: "Edit")) { startEditing(item, in: project) }
            Button(L10n.tr("Copier", en: "Copy")) { copyToPasteboard(item.text) }
            Menu(L10n.tr("Importance", en: "Priority")) {
                ForEach(TaskPriority.allCases, id: \.self) { level in
                    Button {
                        store.setTaskPriority(projectID: project.id, taskID: item.id, priority: level)
                    } label: {
                        if item.priority == level {
                            Label(priorityTitle(level), systemImage: "checkmark")
                        } else {
                            Text(priorityTitle(level))
                        }
                    }
                }
            }
            Divider()
            Button(L10n.tr("Supprimer", en: "Delete"), role: .destructive) { deleteTask(item.id, in: project) }
        }
    }

    private func priorityMenu(_ item: ProjectTaskItem, in project: ProjectEntry, hovered: Bool) -> some View {
        Menu {
            ForEach(TaskPriority.allCases, id: \.self) { level in
                Button {
                    store.setTaskPriority(projectID: project.id, taskID: item.id, priority: level)
                } label: {
                    if item.priority == level {
                        Label(priorityTitle(level), systemImage: "checkmark")
                    } else {
                        Text(priorityTitle(level))
                    }
                }
            }
        } label: {
            Image(systemName: item.priority == .none ? "flag" : "flag.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(item.priority == .none ? Color.secondary : priorityColor(item.priority))
                .opacity(item.done ? 0.5 : 1)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .opacity(item.priority != .none || hovered ? 1 : 0)
        .help(L10n.tr("Importance : ", en: "Priority: ") + priorityTitle(item.priority))
        .accessibilityLabel(L10n.tr("Importance", en: "Priority"))
        .accessibilityValue(priorityTitle(item.priority))
    }

    private func priorityTitle(_ level: TaskPriority) -> String {
        switch level {
        case .none: return L10n.tr("Aucune", en: "None")
        case .low: return L10n.tr("Basse", en: "Low")
        case .medium: return L10n.tr("Moyenne", en: "Medium")
        case .high: return L10n.tr("Haute", en: "High")
        }
    }

    private func priorityColor(_ level: TaskPriority) -> Color {
        switch level {
        case .none: return .secondary
        case .low: return .blue
        case .medium: return .orange
        case .high: return .red
        }
    }

    private func taskEditor(_ item: ProjectTaskItem, in project: ProjectEntry) -> some View {
        HStack(alignment: .top, spacing: 4) {
            TextField(L10n.tr("Texte de la tâche", en: "Task text"), text: $ui.editTaskDraft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .lineLimit(1...6)
                .focused($taskEditorFocused)
                .onSubmit { commitEdit(in: project) }
                .onExitCommand { ui.editingTaskID = nil }
                .onAppear { DispatchQueue.main.async { taskEditorFocused = true } }

            Button {
                commitEdit(in: project)
            } label: {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("Enregistrer (Entrée)", en: "Save (Return)"))
            .accessibilityLabel(L10n.tr("Enregistrer la tâche", en: "Save task"))

            Button {
                ui.editingTaskID = nil
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("Annuler (Échap)", en: "Cancel (Esc)"))
            .accessibilityLabel(L10n.tr("Annuler la modification", en: "Cancel editing"))
        }
        .frame(maxWidth: .infinity)
    }

    private func addTaskBar(_ project: ProjectEntry) -> some View {
        HStack(spacing: 8) {
            TextField(L10n.tr("Nouvelle tâche courte…", en: "Short task…"), text: $ui.newTaskText)
                .textFieldStyle(.plain)
                .font(.callout)
                .onSubmit { submitTask(for: project.id) }

            Menu {
                ForEach(TaskPriority.allCases, id: \.self) { level in
                    Button {
                        ui.newTaskPriority = level
                    } label: {
                        if ui.newTaskPriority == level {
                            Label(priorityTitle(level), systemImage: "checkmark")
                        } else {
                            Text(priorityTitle(level))
                        }
                    }
                }
            } label: {
                Image(systemName: ui.newTaskPriority == .none ? "flag" : "flag.fill")
                    .foregroundStyle(ui.newTaskPriority == .none ? Color.secondary : priorityColor(ui.newTaskPriority))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.tr("Importance de la nouvelle tâche : ", en: "New task priority: ")
                  + priorityTitle(ui.newTaskPriority))
            .accessibilityLabel(L10n.tr("Importance de la nouvelle tâche", en: "New task priority"))
            .accessibilityValue(priorityTitle(ui.newTaskPriority))

            Button {
                submitTask(for: project.id)
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(ui.newTaskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                     ? Color.secondary.opacity(0.4) : Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(ui.newTaskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(L10n.tr("Ajouter la tâche", en: "Add task"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checklist")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(L10n.tr("Tâches par projet", en: "Project tasks"))
                .font(.headline)
            Text(L10n.tr("Un pense-bête local et privé, stocké dans un seul fichier JSON que tes agents peuvent aussi lire ou compléter.",
                         en: "A local, private checklist stored in a single JSON file your agents can also read or update."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
            HStack(spacing: 8) {
                Button(L10n.tr("Ajouter un dossier…", en: "Add folder…"), action: pickFolder)
                    .buttonStyle(.borderedProminent)
                Button(L10n.tr("Scanner les projets", en: "Scan projects"), action: runScan)
                    .buttonStyle(.bordered)
                    .disabled(store.isScanning)
                    .help(L10n.tr("Importer les projets de T3 Code, Codex et Claude Code (lecture seule)",
                                  en: "Import projects from T3 Code, Codex and Claude Code (read-only)"))
            }
            Button(action: copyTasksFilePath) {
                Label(ui.copiedFilePath
                      ? L10n.tr("Chemin copié", en: "Path copied")
                      : L10n.tr("Copier le chemin de tasks.json", en: "Copy tasks.json path"),
                      systemImage: ui.copiedFilePath ? "checkmark" : "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(ui.copiedFilePath ? .green : .secondary)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }

    // MARK: - Actions

    private func submitTask(for projectID: String) {
        guard store.addTask(projectID: projectID, text: ui.newTaskText, priority: ui.newTaskPriority) != nil else { return }
        ui.newTaskText = ""
        ui.newTaskPriority = .none
    }

    private func toggleExpansion(_ taskID: String) {
        if ui.expandedTaskIDs.remove(taskID) == nil { ui.expandedTaskIDs.insert(taskID) }
    }

    /// Une modification déjà ouverte sur une autre tâche est enregistrée, pour ne pas perdre la saisie.
    private func startEditing(_ item: ProjectTaskItem, in project: ProjectEntry) {
        guard ui.editingTaskID != item.id else { return }
        commitEdit(in: project)
        ui.editTaskOriginal = item.text
        ui.editTaskDraft = item.text
        ui.editingTaskID = item.id
    }

    /// Un brouillon vide ou inchangé ne réécrit pas ; si un agent a modifié la tâche sur disque entre-temps, on n'écrase pas.
    private func commitEdit(in project: ProjectEntry) {
        guard let taskID = ui.editingTaskID else { return }
        let original = ui.editTaskOriginal
        let cleaned = ProjectTaskItem.clean(ui.editTaskDraft)
        ui.editingTaskID = nil
        ui.editTaskOriginal = ""
        guard !cleaned.isEmpty, cleaned != original else { return }
        guard store.updateTask(projectID: project.id, taskID: taskID, text: cleaned, expecting: original) else {
            flashStatus(L10n.tr("Tâche modifiée dans tasks.json entre-temps ; édition ignorée.",
                                en: "Task changed in tasks.json meanwhile; edit skipped."))
            return
        }
    }

    private func deleteTask(_ taskID: String, in project: ProjectEntry) {
        if ui.editingTaskID == taskID { ui.editingTaskID = nil }
        ui.expandedTaskIDs.remove(taskID)
        store.deleteTask(projectID: project.id, taskID: taskID)
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.tr("Ajouter", en: "Add")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            store.addProject(path: url.path)
        }
    }

    private func runScan() {
        Task { @MainActor in
            guard let result = await store.scanProjects() else { return }
            reportScan(result)
        }
    }

    private func reportScan(_ result: ProjectImportResult) {
        switch result {
        case .imported(let count):
            let fr = count == 1 ? "1 projet importé." : "\(count) projets importés."
            let en = count == 1 ? "1 project imported." : "\(count) projects imported."
            flashStatus(L10n.tr(fr, en: en))
        case .upToDate:
            flashStatus(L10n.tr("Projets déjà à jour.", en: "Projects already up to date."))
        case .notFound:
            flashStatus(L10n.tr("Aucune source trouvée (T3 Code, Codex, Claude Code).",
                                en: "No source found (T3 Code, Codex, Claude Code)."))
        }
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func copyTasksFilePath() {
        copyToPasteboard(store.fileURL.path)
        ui.copiedFilePath = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { ui.copiedFilePath = false }
    }

    private func flashStatus(_ message: String) {
        ui.statusBanner = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
            if ui.statusBanner == message { ui.statusBanner = nil }
        }
    }
}
