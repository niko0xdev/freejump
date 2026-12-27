import AppKit
import Foundation
import FreeJumpCore
import SwiftUI

@MainActor
final class MemorySettingsViewModel: ObservableObject {
    @Published var isMemoryEnabled: Bool
    @Published var isDiscoveryHookEnabled: Bool
    @Published var isAutoLearningEnabled: Bool
    @Published var requireSkillApproval: Bool
    @Published var backendEnabled: [MemoryBackendID: Bool]
    @Published var searchQuery: String = ""
    @Published var globalEntries: [MemoryEntry] = []
    @Published var appGroups: [(appKey: String, appName: String, entries: [MemoryEntry], seen: AppSeenRecord?)] = []
    @Published var pendingEntries: [MemoryEntry] = []
    @Published var appSeenOnly: [AppSeenRecord] = []
    @Published var frequentWorkspaceApps: [AppSeenRecord] = []
    @Published var routineApps: [AppRoutineStat] = []
    @Published var appTransitions: [AppTransitionStat] = []
    @Published var proceduralSkills: [ProceduralSkill] = []
    @Published var recentEpisodes: [SessionEpisode] = []
    @Published var corruptionWarning: String?
    @Published var statusMessage: String?
    @Published var statusIsError: Bool = false
    @Published var pendingImportData: Data?
    @Published var pendingImportPreview: MemoryImportReport?
    @Published var showImportPreview: Bool = false
    @Published var includeAppSeenInExport: Bool = false
    @Published var globalCustomInstruction: String = ""
    @Published var globalCustomInstructionID: String? = nil
    @Published var customAppName: String = ""
    @Published var customAppInstruction: String = ""
    @Published var skillPacks: [AppSkillPack] = []

    let store: SharedMemoryStore
    let skillStore: ProceduralSkillStore
    let preferences: UserDefaultsMemoryPreferences
    let writeGuard: MemoryWriteGuard

    init(
        store: SharedMemoryStore = .shared,
        preferences: UserDefaultsMemoryPreferences = .shared
    ) {
        self.store = store
        self.skillStore = ProceduralSkillStore.storeForMemoryStore(store)
        self.preferences = preferences
        self.writeGuard = MemoryWriteGuard(store: store, preferences: preferences)
        self.isMemoryEnabled = preferences.isMemoryEnabled
        self.isDiscoveryHookEnabled = preferences.isDiscoveryHookEnabled
        self.isAutoLearningEnabled = preferences.isAutoLearningEnabled
        self.requireSkillApproval = preferences.requireSkillApproval
        var map: [MemoryBackendID: Bool] = [:]
        for b in MemoryBackendID.allCases {
            map[b] = preferences.isBackendEnabled(b)
        }
        self.backendEnabled = map
    }

    func setMemoryEnabled(_ enabled: Bool) {
        isMemoryEnabled = enabled
        preferences.isMemoryEnabled = enabled
        Task { await refresh() }
    }

    func setDiscoveryHookEnabled(_ enabled: Bool) {
        isDiscoveryHookEnabled = enabled
        preferences.isDiscoveryHookEnabled = enabled
    }

    func setAutoLearningEnabled(_ enabled: Bool) {
        isAutoLearningEnabled = enabled
        preferences.isAutoLearningEnabled = enabled
    }

    func setRequireSkillApproval(_ enabled: Bool) {
        requireSkillApproval = enabled
        preferences.requireSkillApproval = enabled
    }

    func setBackendEnabled(_ backend: MemoryBackendID, enabled: Bool) {
        backendEnabled[backend] = enabled
        preferences.setBackendEnabled(backend, enabled: enabled)
    }

    func refresh() async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await store.ensureOpen()
            let warning = await store.corruptionWarning
            let activeEntries: [MemoryEntry]
            if query.isEmpty {
                activeEntries = try await store.listEntries(status: .active, includeDeleted: false)
                    .filter { $0.scope == .global || $0.scope == .app }
            } else {
                activeEntries = try await store.searchEntries(query: query, scopes: [.global, .app], status: .active, limit: 200)
                    .map(\.entry)
            }
            let pending = try await store.listEntries(status: .pending, includeDeleted: false)
            let seen = try await store.listAppSeen()
            let frequent = (try? await store.topFrequentApps(limit: 8, minSeenCount: 2)) ?? []
            let bucket = TimeOfDayBucket.from(date: Date())
            let routines = (try? await store.topAppsForTimeBucket(bucket, limit: 6, minCount: 2)) ?? []
            let transitions = (try? await store.topAppTransitions(limit: 6, minCount: 2)) ?? []
            let procSkills = await skillStore.listSkills()
            let episodes = (try? await store.listRecentEpisodes(limit: 12)) ?? []
            let seenByKey = Dictionary(uniqueKeysWithValues: seen.map { ($0.appKey, $0) })

            let globals = activeEntries.filter { $0.scope == .global && $0.kind != .customInstruction }
            let globalCI = activeEntries.first { $0.scope == .global && $0.kind == .customInstruction }
            let apps = activeEntries.filter { $0.scope == .app }
            let loadedPacks = await AppSkillPackStore.shared.listPacks()
            let grouped = Dictionary(grouping: apps, by: \.scopeKey)
            let sortedGroups = grouped.keys.sorted().map { key -> (appKey: String, appName: String, entries: [MemoryEntry], seen: AppSeenRecord?) in
                let items = grouped[key] ?? []
                let seenRec = seenByKey[key]
                let displayName = items.compactMap(\.appName).first(where: { !$0.isEmpty }) ?? seenRec?.appName ?? key
                return (appKey: key, appName: displayName, entries: items, seen: seenRec)
            }
            let shownKeys = Set(sortedGroups.map(\.appKey))
            let unseenApps = query.isEmpty ? seen.filter { !shownKeys.contains($0.appKey) } : []

            self.corruptionWarning = warning
            self.globalEntries = globals
            self.globalCustomInstruction = globalCI?.text ?? ""
            self.globalCustomInstructionID = globalCI?.id
            self.skillPacks = loadedPacks
            self.appGroups = sortedGroups
            self.pendingEntries = pending
            self.appSeenOnly = unseenApps
            self.frequentWorkspaceApps = frequent
            self.routineApps = routines
            self.appTransitions = transitions
            self.proceduralSkills = procSkills
            self.recentEpisodes = episodes
        } catch {
            self.statusMessage = error.localizedDescription
            self.statusIsError = true
        }
    }

    func togglePin(_ entry: MemoryEntry) {
        Task {
            _ = try? await store.setPinned(id: entry.id, pinned: !entry.pinned)
            await refresh()
        }
    }

    func updateEntry(_ entry: MemoryEntry, newText: String) async -> MemoryRejectionReason? {
        let result = await writeGuard.updateExisting(
            id: entry.id,
            scope: entry.scope,
            appName: entry.appName,
            bundleIdentifier: entry.scope == .app && entry.scopeKey.contains(".") ? entry.scopeKey : nil,
            kind: entry.kind,
            newText: newText
        )
        switch result {
        case .saved, .duplicate:
            await refresh()
            return nil
        case .rejected(let reason):
            return reason
        }
    }

    func saveGlobalCustomInstruction() {
        let text = globalCustomInstruction
        let existingID = globalCustomInstructionID
        Task {
            let res = await writeGuard.saveCustomInstruction(scope: .global, text: text, existingID: existingID)
            switch res {
            case .saved, .duplicate:
                statusMessage = Localizer.string("memory.custom_saved")
                statusIsError = false
            case .rejected(let reason):
                statusMessage = "Rejected: \(reason.rawValue)"
                statusIsError = true
            }
            await refresh()
        }
    }

    func saveAppCustomInstruction() {
        let app = customAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = customAppInstruction
        guard !app.isEmpty else { return }
        Task {
            let res = await writeGuard.saveCustomInstruction(scope: .app, appName: app, text: text)
            switch res {
            case .saved, .duplicate:
                customAppName = ""
                customAppInstruction = ""
                statusMessage = Localizer.string("memory.custom_saved")
                statusIsError = false
            case .rejected(let reason):
                statusMessage = "Rejected: \(reason.rawValue)"
                statusIsError = true
            }
            await refresh()
        }
    }

    func promoteGroupToSkill(appName: String, appKey: String, entries: [MemoryEntry]) {
        Task {
            do {
                let bid = appKey.contains(".") ? appKey : nil
                _ = try await AppSkillPackStore.shared.promoteToSkill(appName: appName, bundleIdentifier: bid, entries: entries)
                statusMessage = Localizer.format("memory.skill_promoted", appName)
                statusIsError = false
                await refresh()
            } catch {
                statusMessage = "\(error)"
                statusIsError = true
            }
        }
    }

    func importSkillPack() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        Task {
            do {
                let pack = try await AppSkillPackStore.shared.importPack(data: data)
                statusMessage = Localizer.format("memory.skill_imported", pack.appName)
                statusIsError = false
                await refresh()
            } catch {
                statusMessage = "\(error)"
                statusIsError = true
            }
        }
    }

    func exportSkillPack(_ pack: AppSkillPack) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(pack.id).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if let data = try? await AppSkillPackStore.shared.exportPack(id: pack.id) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func deleteSkillPack(_ pack: AppSkillPack) {
        Task {
            try? await AppSkillPackStore.shared.deletePack(id: pack.id)
            await refresh()
        }
    }

    func deleteEntry(_ entry: MemoryEntry) {
        Task {
            try? await store.softDeleteEntry(id: entry.id)
            await refresh()
        }
    }

    func deleteAllForApp(_ appKey: String) {
        Task {
            try? await store.softDeleteAllForApp(appKey: appKey)
            await refresh()
        }
    }

    func setAppSuppressed(_ appKey: String, appName: String, suppressed: Bool) {
        Task {
            try? await store.setAppHintState(appKey: appKey, state: suppressed ? .suppressed : .none, appName: appName)
            await refresh()
        }
    }

    func approvePending(_ entry: MemoryEntry) {
        Task {
            _ = try? await store.approvePendingEntry(id: entry.id)
            await refresh()
        }
    }

    func rejectPending(_ entry: MemoryEntry) {
        Task {
            try? await store.softDeleteEntry(id: entry.id)
            await refresh()
        }
    }

    func approveProceduralSkill(_ skill: ProceduralSkill) {
        Task {
            _ = try? await skillStore.approvePendingSkill(id: skill.id)
            await refresh()
        }
    }

    func rejectProceduralSkill(_ skill: ProceduralSkill) {
        Task {
            try? await skillStore.rejectPendingSkill(id: skill.id)
            await refresh()
        }
    }

    func toggleProceduralSkillStatus(_ skill: ProceduralSkill) {
        Task {
            let next: ProceduralSkillStatus = (skill.status == .active) ? .disabled : .active
            _ = try? await skillStore.setStatus(id: skill.id, status: next)
            await refresh()
        }
    }

    func saveEditedProceduralSkill(id: String, markdown: String) async -> String? {
        guard let parsed = ProceduralSkill.parse(markdown: markdown, fallbackID: id) else {
            return "Invalid SKILL.md format (requires YAML frontmatter + body)."
        }
        do {
            _ = try await skillStore.saveSkill(parsed)
            await refresh()
            return nil
        } catch let err as ProceduralSkillValidationError {
            return "Rejected: \(err)"
        } catch {
            return error.localizedDescription
        }
    }

    func deleteProceduralSkill(_ skill: ProceduralSkill) {
        Task {
            try? await skillStore.deleteSkill(id: skill.id)
            await refresh()
        }
    }

    func openProceduralSkillsFolder() {
        Task {
            try? await skillStore.ensureDirectories()
            let url = await skillStore.directoryURL
            NSWorkspace.shared.open(url)
        }
    }

    func deleteEpisode(_ episode: SessionEpisode) {
        Task {
            try? await store.deleteEpisode(id: episode.id)
            await refresh()
        }
    }

    func forgetEverything() {
        Task {
            try? await store.forgetEverything()
            try? await skillStore.forgetAll()
            statusMessage = Localizer.string("memory.status.forgot_all")
            statusIsError = false
            await refresh()
        }
    }

    func exportJSON() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "freejump-memory.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let includeSeen = includeAppSeenInExport
        Task {
            do {
                let data = try await MemoryExporter.export(from: store, includeAppSeen: includeSeen)
                try data.write(to: url, options: .atomic)
                statusMessage = Localizer.format("memory.status.exported", url.lastPathComponent)
                statusIsError = false
            } catch {
                statusMessage = error.localizedDescription
                statusIsError = true
            }
        }
    }

    func beginImportJSON() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try Data(contentsOf: url)
                let preview = try await MemoryImporter.preview(data: data, guard: writeGuard, store: store)
                pendingImportData = data
                pendingImportPreview = preview
                showImportPreview = true
            } catch {
                statusMessage = Localizer.string("memory.status.import_invalid")
                statusIsError = true
            }
        }
    }

    func confirmImport() {
        guard let data = pendingImportData else { return }
        showImportPreview = false
        pendingImportData = nil
        pendingImportPreview = nil
        Task {
            do {
                let report = try await MemoryImporter.importData(data: data, writeGuard: writeGuard, store: store)
                statusMessage = Localizer.format(
                    "memory.status.imported",
                    report.importedCount,
                    report.duplicateCount,
                    report.rejected.count
                )
                statusIsError = !report.rejected.isEmpty
                await refresh()
            } catch {
                statusMessage = Localizer.string("memory.status.import_invalid")
                statusIsError = true
            }
        }
    }
}

struct MemorySettingsPane: View {
    @StateObject private var vm: MemorySettingsViewModel
    @State private var confirmForgetAll = false
    @State private var editingEntry: MemoryEntry?
    @State private var editDraft = ""
    @State private var editError: String?
    @State private var editingSkill: ProceduralSkill?
    @State private var skillMarkdownDraft = ""
    @State private var skillEditError: String?

    init(store: SharedMemoryStore = .shared, preferences: UserDefaultsMemoryPreferences = .shared) {
        _vm = StateObject(wrappedValue: MemorySettingsViewModel(store: store, preferences: preferences))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Localizer.string("settings.tab.memory"))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Text(Localizer.string("memory.subtitle"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                Spacer()
                Button(Localizer.string("memory.forget_all"), role: .destructive) {
                    confirmForgetAll = true
                }
                .buttonStyle(FJSecondaryButtonStyle())
                .accessibilityLabel(Localizer.string("memory.forget_all"))
            }

            if let warning = vm.corruptionWarning {
                Text(warning)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.statusWarning)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(FJTheme.statusWarningBg, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
            }

            if let msg = vm.statusMessage {
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(vm.statusIsError ? FJTheme.statusWarning : FJTheme.statusSuccess)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(FJTheme.bgBody.opacity(0.65), in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 10) {
                Toggle(Localizer.string("memory.master_toggle"), isOn: Binding(
                    get: { vm.isMemoryEnabled },
                    set: { vm.setMemoryEnabled($0) }
                ))
                .font(.system(size: 13, weight: .medium))
                .accessibilityLabel(Localizer.string("memory.master_toggle"))

                Toggle(Localizer.string("memory.discovery_toggle"), isOn: Binding(
                    get: { vm.isDiscoveryHookEnabled },
                    set: { vm.setDiscoveryHookEnabled($0) }
                ))
                .font(.system(size: 12.5))
                .disabled(!vm.isMemoryEnabled)
                .accessibilityLabel(Localizer.string("memory.discovery_toggle"))

                Toggle("Auto-learn behavior, corrections & procedural skills", isOn: Binding(
                    get: { vm.isAutoLearningEnabled },
                    set: { vm.setAutoLearningEnabled($0) }
                ))
                .font(.system(size: 12.5))
                .disabled(!vm.isMemoryEnabled)

                Toggle("Review newly learned skills before activating", isOn: Binding(
                    get: { vm.requireSkillApproval },
                    set: { vm.setRequireSkillApproval($0) }
                ))
                .font(.system(size: 12))
                .disabled(!vm.isMemoryEnabled || !vm.isAutoLearningEnabled)

                Text(Localizer.string("memory.backends_title"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(FJTheme.textSecondary)
                    .padding(.top, 2)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], alignment: .leading, spacing: 6) {
                    ForEach(MemoryBackendID.allCases) { backend in
                        Toggle(backend.displayName, isOn: Binding(
                            get: { vm.backendEnabled[backend] ?? true },
                            set: { vm.setBackendEnabled(backend, enabled: $0) }
                        ))
                        .font(.system(size: 12))
                        .disabled(!vm.isMemoryEnabled)
                        .accessibilityLabel(Localizer.format("memory.backend_toggle_a11y", backend.displayName))
                    }
                }
            }
            .padding(12)
            .background(FJTheme.bgBody.opacity(0.55), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                    .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
            )

            HStack(spacing: 8) {
                TextField(Localizer.string("memory.search_placeholder"), text: $vm.searchQuery)
                    .textFieldStyle(FJTextFieldStyle())
                    .accessibilityLabel(Localizer.string("memory.search_placeholder"))
                    .onChange(of: vm.searchQuery) { _, _ in
                        Task { await vm.refresh() }
                    }
                Button(Localizer.string("memory.export_btn")) {
                    vm.exportJSON()
                }
                .buttonStyle(FJSecondaryButtonStyle())
                .accessibilityLabel(Localizer.string("memory.export_btn"))
                Button(Localizer.string("memory.import_btn")) {
                    vm.beginImportJSON()
                }
                .buttonStyle(FJSecondaryButtonStyle())
                .accessibilityLabel(Localizer.string("memory.import_btn"))
            }

            Toggle(Localizer.string("memory.export_include_seen"), isOn: $vm.includeAppSeenInExport)
                .font(.system(size: 11))
                .foregroundStyle(FJTheme.textSecondary)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(Localizer.string("memory.custom_title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Spacer()
                    Text("\(vm.globalCustomInstruction.count) / \(MemoryWriteGuard.maxCustomInstructionLength)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(vm.globalCustomInstruction.count > MemoryWriteGuard.maxCustomInstructionLength ? FJTheme.statusError : FJTheme.textTertiary)
                }
                TextEditor(text: $vm.globalCustomInstruction)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(height: 68)
                    .background(FJTheme.bgInput, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(FJTheme.borderDefault, lineWidth: FJTheme.hairline)
                    )
                HStack {
                    Button(Localizer.string("memory.custom_save_global")) {
                        vm.saveGlobalCustomInstruction()
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                    Spacer()
                }
                HStack(spacing: 6) {
                    TextField(Localizer.string("memory.custom_app_placeholder"), text: $vm.customAppName)
                        .textFieldStyle(FJTextFieldStyle())
                        .frame(width: 120)
                    TextField(Localizer.string("memory.custom_rule_placeholder"), text: $vm.customAppInstruction)
                        .textFieldStyle(FJTextFieldStyle())
                    Button(Localizer.string("action.add")) {
                        vm.saveAppCustomInstruction()
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(Localizer.string("memory.skills_title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Spacer()
                    Button(Localizer.string("memory.skill_import_btn")) {
                        vm.importSkillPack()
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
                if vm.skillPacks.isEmpty {
                    Text(Localizer.string("memory.skills_empty"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.textTertiary)
                } else {
                    ForEach(vm.skillPacks) { pack in
                        HStack {
                            Text("\(pack.appName) (\(pack.shortcuts.count) shortcuts)")
                                .font(.system(size: 12))
                                .foregroundStyle(FJTheme.textPrimary)
                            Spacer()
                            Button(Localizer.string("memory.export_btn")) {
                                vm.exportSkillPack(pack)
                            }
                            .font(.system(size: 11))
                            .buttonStyle(.borderless)
                            Button(role: .destructive) {
                                vm.deleteSkillPack(pack)
                            } label: {
                                Image(systemName: "trash").font(.system(size: 11))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            if !vm.frequentWorkspaceApps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Learned Workspace Apps")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(vm.frequentWorkspaceApps) { app in
                                HStack(spacing: 5) {
                                    Text(app.appName)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(FJTheme.textPrimary)
                                    Text("×\(app.seenCount)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(FJTheme.textSecondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(FJTheme.bgBody.opacity(0.8), in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
                                )
                            }
                        }
                    }
                }
            }

            if !vm.routineApps.isEmpty || !vm.appTransitions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Learned Routine Profile (\(TimeOfDayBucket.from(date: Date()).displayName))")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    if !vm.routineApps.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(vm.routineApps) { stat in
                                    Text("\(stat.appName) ×\(stat.count)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(FJTheme.textPrimary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(FJTheme.bgBody.opacity(0.8), in: Capsule())
                                }
                            }
                        }
                    }
                    if !vm.appTransitions.isEmpty {
                        Text("Common flows: " + vm.appTransitions.map { "\($0.fromAppName) → \($0.toAppName) (×\($0.count))" }.joined(separator: " · "))
                            .font(.system(size: 11.5))
                            .foregroundStyle(FJTheme.textSecondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Learned Procedural Skills (Markdown)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Spacer()
                    Button("Open Folder") {
                        vm.openProceduralSkillsFolder()
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
                if vm.proceduralSkills.isEmpty {
                    Text("No distilled skills yet. Complete multi-step workflows and FreeJump will turn them into editable .md skills.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.textTertiary)
                } else {
                    ForEach(vm.proceduralSkills) { skill in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(skill.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(FJTheme.textPrimary)
                                    FJStatusBadge(
                                        text: skill.status == .pending ? "Pending" : (skill.source == .refined ? "Refined v\(skill.version)" : skill.source.rawValue.capitalized),
                                        tone: skill.status == .pending ? .warning : (skill.status == .active ? .success : .neutral)
                                    )
                                }
                                Text("\(skill.description) · uses \(skill.useCount) (\(skill.successCount) ok)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(FJTheme.textSecondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            if skill.status == .pending {
                                Button("Approve") { vm.approveProceduralSkill(skill) }
                                    .buttonStyle(FJPrimaryButtonStyle())
                                Button("Reject") { vm.rejectProceduralSkill(skill) }
                                    .buttonStyle(FJSecondaryButtonStyle())
                            } else {
                                Button(skill.status == .active ? "Pause" : "Enable") {
                                    vm.toggleProceduralSkillStatus(skill)
                                }
                                .font(.system(size: 11))
                                .buttonStyle(.borderless)
                                Button {
                                    editingSkill = skill
                                    skillMarkdownDraft = skill.toMarkdown()
                                    skillEditError = nil
                                } label: {
                                    Image(systemName: "doc.text").font(.system(size: 11))
                                }
                                .buttonStyle(.borderless)
                                Button(role: .destructive) {
                                    vm.deleteProceduralSkill(skill)
                                } label: {
                                    Image(systemName: "trash").font(.system(size: 11))
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(8)
                        .fjInteractiveCard(selected: false, cornerRadius: FJTheme.radiusElement)
                    }
                }
            }

            if !vm.recentEpisodes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent Episodic Memory")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    ForEach(vm.recentEpisodes.prefix(6)) { ep in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ep.prompt)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(FJTheme.textPrimary)
                                    .lineLimit(1)
                                Text(ep.outcomeSummary)
                                    .font(.system(size: 11))
                                    .foregroundStyle(FJTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                vm.deleteEpisode(ep)
                            } label: {
                                Image(systemName: "trash").font(.system(size: 11))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(6)
                        .background(FJTheme.bgBody.opacity(0.45), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }

            if !vm.pendingEntries.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Localizer.string("memory.pending_title"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FJTheme.statusWarning)
                    ForEach(vm.pendingEntries) { entry in
                        HStack(spacing: 8) {
                            Text(entry.text)
                                .font(.system(size: 12))
                                .foregroundStyle(FJTheme.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button(Localizer.string("action.allow_once")) {
                                vm.approvePending(entry)
                            }
                            .buttonStyle(FJPrimaryButtonStyle())
                            Button(Localizer.string("action.deny")) {
                                vm.rejectPending(entry)
                            }
                            .buttonStyle(FJSecondaryButtonStyle())
                        }
                        .padding(8)
                        .background(FJTheme.statusWarningBg.opacity(0.6), in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                    }
                }
            }

            if vm.globalEntries.isEmpty && vm.appGroups.isEmpty && vm.pendingEntries.isEmpty && vm.appSeenOnly.isEmpty {
                Text(Localizer.string("memory.empty"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(FJTheme.textTertiary)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                if !vm.globalEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Localizer.string("memory.scope_global"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(FJTheme.textSecondary)
                        ForEach(vm.globalEntries) { entry in
                            entryRow(entry)
                        }
                    }
                }

                ForEach(vm.appGroups, id: \.appKey) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(group.appName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(FJTheme.textPrimary)
                            Spacer()
                            if let seen = group.seen {
                                Toggle(Localizer.string("memory.suppress_nudges"), isOn: Binding(
                                    get: { seen.hintState == .suppressed },
                                    set: { vm.setAppSuppressed(group.appKey, appName: group.appName, suppressed: $0) }
                                ))
                                .font(.system(size: 11))
                                .toggleStyle(.checkbox)
                                .accessibilityLabel(Localizer.format("memory.suppress_nudges_a11y", group.appName))
                            }
                            Button(Localizer.string("memory.promote_skill")) {
                                vm.promoteGroupToSkill(appName: group.appName, appKey: group.appKey, entries: group.entries)
                            }
                            .font(.system(size: 11))
                            .buttonStyle(.borderless)
                            Button(Localizer.string("memory.delete_app_all"), role: .destructive) {
                                vm.deleteAllForApp(group.appKey)
                            }
                            .font(.system(size: 11))
                            .buttonStyle(.borderless)
                            .foregroundStyle(FJTheme.statusError)
                            .accessibilityLabel(Localizer.format("memory.delete_app_all_a11y", group.appName))
                        }
                        ForEach(group.entries) { entry in
                            entryRow(entry)
                        }
                    }
                }

                if !vm.appSeenOnly.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Localizer.string("memory.seen_apps_title"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(FJTheme.textSecondary)
                        ForEach(vm.appSeenOnly) { seen in
                            HStack {
                                Text(seen.appName)
                                    .font(.system(size: 12))
                                    .foregroundStyle(FJTheme.textPrimary)
                                Spacer()
                                Toggle(Localizer.string("memory.suppress_nudges"), isOn: Binding(
                                    get: { seen.hintState == .suppressed },
                                    set: { vm.setAppSuppressed(seen.appKey, appName: seen.appName, suppressed: $0) }
                                ))
                                .font(.system(size: 11))
                                .toggleStyle(.checkbox)
                                .accessibilityLabel(Localizer.format("memory.suppress_nudges_a11y", seen.appName))
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }

            Text(Localizer.string("memory.privacy_footnote"))
                .font(.system(size: 11))
                .foregroundStyle(FJTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task {
            await vm.refresh()
        }
        .confirmationDialog(Localizer.string("memory.forget_confirm_title"), isPresented: $confirmForgetAll, titleVisibility: .visible) {
            Button(Localizer.string("memory.forget_all"), role: .destructive) {
                vm.forgetEverything()
            }
            Button(Localizer.string("action.cancel"), role: .cancel) {}
        } message: {
            Text(Localizer.string("memory.forget_confirm_body"))
        }
        .alert(Localizer.string("memory.import_preview_title"), isPresented: $vm.showImportPreview) {
            Button(Localizer.string("action.cancel"), role: .cancel) {
                vm.pendingImportData = nil
                vm.pendingImportPreview = nil
            }
            Button(Localizer.string("memory.import_confirm")) {
                vm.confirmImport()
            }
        } message: {
            if let report = vm.pendingImportPreview {
                Text(Localizer.format(
                    "memory.import_preview_body",
                    report.importedCount,
                    report.duplicateCount,
                    report.skippedPinnedCount,
                    report.rejected.count
                ))
            }
        }
        .sheet(item: $editingEntry) { entry in
            VStack(alignment: .leading, spacing: 12) {
                Text(Localizer.string("memory.edit_title"))
                    .font(.system(size: 15, weight: .semibold))
                TextField(Localizer.string("memory.edit_placeholder"), text: $editDraft)
                    .textFieldStyle(FJTextFieldStyle())
                if let editError {
                    Text(editError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.statusError)
                }
                HStack {
                    Spacer()
                    Button(Localizer.string("action.cancel")) {
                        editingEntry = nil
                        editError = nil
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                    Button(Localizer.string("settings.fast_gui.save")) {
                        Task {
                            if let reason = await vm.updateEntry(entry, newText: editDraft) {
                                editError = Localizer.format("memory.reject_reason", reason.rawValue)
                            } else {
                                editingEntry = nil
                                editError = nil
                            }
                        }
                    }
                    .buttonStyle(FJPrimaryButtonStyle())
                }
            }
            .padding(20)
            .frame(width: 420)
            .onAppear {
                editDraft = entry.text
                editError = nil
            }
        }
        .sheet(item: $editingSkill) { skill in
            VStack(alignment: .leading, spacing: 12) {
                Text("Edit Skill — \(skill.id).md")
                    .font(.system(size: 15, weight: .semibold))
                TextEditor(text: $skillMarkdownDraft)
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(minHeight: 240)
                    .background(FJTheme.bgInput, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                if let skillEditError {
                    Text(skillEditError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.statusError)
                }
                HStack {
                    Spacer()
                    Button(Localizer.string("action.cancel")) {
                        editingSkill = nil
                        skillEditError = nil
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                    Button(Localizer.string("settings.fast_gui.save")) {
                        Task {
                            if let err = await vm.saveEditedProceduralSkill(id: skill.id, markdown: skillMarkdownDraft) {
                                skillEditError = err
                            } else {
                                editingSkill = nil
                                skillEditError = nil
                            }
                        }
                    }
                    .buttonStyle(FJPrimaryButtonStyle())
                }
            }
            .padding(20)
            .frame(width: 560, height: 380)
        }
    }

    private func entryRow(_ entry: MemoryEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(FJTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    FJStatusBadge(text: entry.source.rawValue, tone: entry.source == .user ? .success : (entry.source == .agent ? .warning : .neutral))
                    Text(entry.kind.rawValue)
                        .font(.system(size: 10.5))
                        .foregroundStyle(FJTheme.textTertiary)
                    if let lastUsed = entry.lastUsedAt {
                        Text(lastUsed, style: .date)
                            .font(.system(size: 10.5))
                            .foregroundStyle(FJTheme.textTertiary)
                    }
                    if entry.useCount > 0 {
                        Text("×\(entry.useCount)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(FJTheme.textTertiary)
                    }
                }
            }
            Spacer(minLength: 4)
            Button {
                vm.togglePin(entry)
            } label: {
                Image(systemName: entry.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 11))
                    .foregroundStyle(entry.pinned ? FJTheme.accentDefault : FJTheme.textTertiary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Localizer.string(entry.pinned ? "memory.unpin_a11y" : "memory.pin_a11y"))

            Button {
                editingEntry = entry
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Localizer.string("memory.edit_a11y"))

            Button(role: .destructive) {
                vm.deleteEntry(entry)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.statusError)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Localizer.string("memory.delete_a11y"))
        }
        .padding(10)
        .fjInteractiveCard(selected: false, cornerRadius: FJTheme.radiusElement)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(entry.source.rawValue) \(entry.kind.rawValue): \(entry.text)")
    }
}
