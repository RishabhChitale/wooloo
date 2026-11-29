import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var destinations: HerdrDestinations
    @SceneStorage("HerdrConnectionWindowID") private var connectionWindowID = ""
    private let documents: WorkspaceDocumentStore?
    private let window: ContentWindowModel?
    private let search: WorkspaceSearchModel?
    private let managesRuntime: Bool
    private let notifier: HerdrNotifier

    init() {
        let notifier = HerdrNotifier.shared
        _destinations = StateObject(wrappedValue: HerdrDestinations(notifier: notifier, pool: .shared))
        self.notifier = notifier
        documents = nil
        window = nil
        search = nil
        managesRuntime = true
    }

    init(herdr: HerdrStore, documents: WorkspaceDocumentStore? = nil, window: ContentWindowModel? = nil,
         search: WorkspaceSearchModel? = nil) {
        let notifier = HerdrNotifier()
        _destinations = StateObject(wrappedValue: HerdrDestinations(store: herdr, notifier: notifier, pool: nil))
        self.notifier = notifier
        self.documents = documents
        self.window = window
        self.search = search
        managesRuntime = false
    }

    var body: some View {
        DestinationContentView(herdr: destinations.active, destinations: destinations,
                               notifier: notifier, documents: documents, window: window, search: search,
                               managesRuntime: managesRuntime, restorationID: managesRuntime ? $connectionWindowID : nil)
    }
}

private struct DestinationContentView: View {
    @Environment(\.woolooTypography) private var typography
    @ObservedObject private var runtime = HerdrRuntimeModel.shared
    private var managesRuntime = true
    @ObservedObject private var herdr: HerdrStore
    @ObservedObject private var destinations: HerdrDestinations
    @StateObject private var window = ContentWindowModel()
    @StateObject private var chrome = IntegratedWindowChrome()
    @State private var tabContentWidth: CGFloat = 0
    @State private var hoveredTabID: String?
    @State private var showsPerformance = false
    @State private var ameExplorerTab = "files"
    @StateObject private var shortcutStore = HerdrShortcutStore()
    private var shortcutMap: HerdrShortcutMap { shortcutStore.map }
    @State private var shortcutPrefixActive = false
    @AppStorage(HerdrShortcutMap.previousContextKey) private var previousContextShortcut = "prefix+backspace"
    @ObservedObject private var catalog = HerdrConnectionCatalog.shared
    private let restorationID: Binding<String>?
    /// All panels use the store’s active host; nil is this Mac.
    private var explorerMachine: HerdrMachineProfile? { herdr.machine }
    @StateObject private var documentStore = WorkspaceDocumentStore()
    private var documents: [WorkspaceDocument] { documentStore.visibleDocuments }
    private var activeDocumentID: String? {
        get { documentStore.activeID }
        nonmutating set { documentStore.activeID = newValue }
    }
    /// The focused editor tab's file or changes, for the explorer to select.
    private var activeFile: WorkspaceActiveFile? {
        guard let id = commands.focusedDocumentID, let document = documentStore.document(id),
              document.kind != .commit, !document.isUntitled else { return nil }
        return WorkspaceActiveFile(location: document.location, path: document.path)
    }
    @StateObject private var search = WorkspaceSearchModel()
    private var workspaceContext: WorkspaceContext { WorkspaceContext(store: herdr) }
    private var explorerLocation: WorkspaceFileLocation? { workspaceContext.location }
    @AppStorage("SidebarWidth") private var sidebarWidth = 206.0
    /// Split mode (a compact layout for half-screen windows): "auto" follows the window, "on" and "off" force it.
    /// The layout it takes over is a transient override; the stored sidebar and rail preferences stay as they were.
    @AppStorage(SplitMode.defaultsKey) private var splitModeRaw = SplitMode.Preference.auto.rawValue
    @State private var autoSplit = false
    @State private var splitWindow = SplitWindowBox()
    private var splitActive: Bool {
        SplitMode.Preference(rawValue: splitModeRaw).map { $0.isActive(auto: autoSplit) } ?? autoSplit
    }
    /// The Spaces column's width in Split mode.
    private static let splitSidebarWidth = 150.0
    @AppStorage("FilesSidebarWidth") private var filesSidebarWidth = 244.0
    @AppStorage("FilesSidebarWidthBeforeNarrow") private var filesSidebarWidthBeforeNarrow = 244.0
    @AppStorage("AgentsInSelectedSpaceOnly") private var agentsInSelectedSpaceOnly = false

    /// Pixel themes list only the selected Space's agents (as the Windows rail does) until the person picks a scope.
    private var scopeAgentsToSpace: Bool {
        if theme.isPixel { return true }
        return agentsInSelectedSpaceOnly
    }
    @AppStorage("AgentsCompact") private var agentsCompact = false
    @State private var followsHerdrAgentView = true
    @AppStorage("filesSidebarShowsExplorer") private var showsExplorer = false
    @AppStorage("filesSidebarShowsGitHub") private var showsGitHub = false
    @AppStorage(RightSidebarLayout.spacesOnlyKey) private var spacesOnly = false
    @State private var spacesContentHeight: CGFloat = 0
    @State private var popupDocument: (session: String, space: String?, tab: String?, document: String)?

    @StateObject private var themes = ThemeStore()
    @ObservedObject private var notifier: HerdrNotifier
    @State private var destinationPanels: [String: PanelContent] = [:]
    @AppStorage(WoolooTypography.baseKey) private var interfaceTextSize = WoolooTypography.defaultBase
    @AppStorage(WoolooTypography.codeKey) private var codeTextSize = WoolooTypography.defaultCode
    private var textScale: WoolooTypography {
        WoolooTypography(base: interfaceTextSize.clamped(to: WoolooTypography.baseRange),
                         code: codeTextSize.clamped(to: WoolooTypography.codeRange))
    }
    private var theme: WoolooTheme { themes.theme }
    private var sidebarBackground: Color { theme.sidebarBackground }
    private var barBackground: Color { theme.barBackground }

    private var selectedWorkspace: HerdrWorkspace? { herdr.selectedWorkspace }
    private var selectedTabs: [HerdrTab] { herdr.selectedTabs }
    private var selectedPanes: [HerdrPane] { herdr.selectedPanes }


    private func presentPopup(_ terminalID: String?) {
        if terminalID != nil {
            if let activeDocumentID {
                popupDocument = (herdr.contextID, herdr.selectedWorkspaceID, herdr.selectedTabID, activeDocumentID)
                self.activeDocumentID = nil
            }
            window.quickOpen.dismiss()
            window.commandPalette.dismiss()
        } else if let previous = popupDocument {
            popupDocument = nil
            guard activeDocumentID == nil, herdr.contextID == previous.session,
                  herdr.selectedWorkspaceID == previous.space, herdr.selectedTabID == previous.tab,
                  documentStore.document(previous.document) != nil || previous.document == WorkspaceSearchModel.tabID else { return }
            activeDocumentID = previous.document
        }
    }

    init(herdr: HerdrStore, destinations: HerdrDestinations, notifier: HerdrNotifier,
         documents: WorkspaceDocumentStore?, window: ContentWindowModel?, search: WorkspaceSearchModel?, managesRuntime: Bool,
         restorationID: Binding<String>? = nil) {
        self.herdr = herdr
        self.destinations = destinations
        self.notifier = notifier
        self.managesRuntime = managesRuntime
        self.restorationID = restorationID
        if let documents { _documentStore = StateObject(wrappedValue: documents) }
        if let window { _window = StateObject(wrappedValue: window) }
        if let search { _search = StateObject(wrappedValue: search) }
    }

    private var windowBody: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                windowHeader
                if managesRuntime && runtime.showsSetup {
                    HerdrSetupView(runtime: runtime)
                } else {
                    content(totalWidth: geometry.size.width)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        // Split mode lets the window go narrow enough to tile beside another app; Off keeps the usual minimum.
        .frame(minWidth: splitModeRaw == SplitMode.Preference.off.rawValue ? 850 : SplitMode.minimumWidth,
               minHeight: managesRuntime && runtime.showsSetup ? 580 : 380)
        .background {
            SplitModeObserver(box: splitWindow) { width, screenWidth in
                let engaged = SplitMode.autoEngaged(current: autoSplit, windowWidth: width, screenWidth: screenWidth)
                if engaged != autoSplit { autoSplit = engaged }
            }
            .frame(width: 0, height: 0)
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleSplitMode)) { _ in
            // Every window hears the menu item; only the one in front acts on it.
            guard splitWindow.window == nil || splitWindow.window?.isKeyWindow == true else { return }
            splitModeRaw = (splitActive ? SplitMode.Preference.off : SplitMode.Preference.on).rawValue
        }
    }

    private var windowContent: some View {
        windowBody
        .preferredColorScheme(theme.colorScheme)
        .environment(\.woolooTheme, theme)
        .environment(\.woolooTypography, textScale)
        .tint(theme.accent)
        .task {
            if let restorationID, !ProcessInfo.processInfo.arguments.contains("-HerdrLastSession") {
                restorationID.wrappedValue = destinations.restoreWindow(restorationID.wrappedValue)
            }
            if managesRuntime { catalog.acquire() }
            guard !managesRuntime || !runtime.showsSetup else { return }
            guard !Task.isCancelled else { return }
            destinations.start()
            window.commandStore = destinations.active
            SelfShot.stateProvider = { destinations.active.debugSummary }
            if managesRuntime {
                if let profiles = await catalog.freshMachines(), destinations.isRunning { destinations.refresh(profiles) }
            }
        }
        .background { DestinationWindowObserver(destinations: destinations).frame(width: 0, height: 0) }
        .background { IntegratedWindowObserver(chrome: chrome).frame(width: 0, height: 0) }
        .onChange(of: runtime.showsSetup) { _, showsSetup in
            guard managesRuntime, herdr.machine == nil else { return }
            if showsSetup {
                herdr.stop()
            } else {
                if !destinations.isRunning {
                    destinations.configureInitialSession(runtime.connectedSession ?? herdr.sessionName)
                }
                destinations.start()
                destinations.localSession(runtime.connectedSession ?? herdr.sessionName)
                window.commandStore = destinations.active
                loadMachines()
                shortcutStore.reload()
            }
        }
        .focusedSceneValue(\.woolooCommands, WoolooCommandContext(
            availability: commands.availability,
            showsSidebar: window.showsSidebar,
            showsFilesSidebar: window.showsFilesSidebar,
            perform: handleShortcut
        ))
        .onDisappear {
            destinations.stop()
            if managesRuntime { catalog.release() }
            Task {
                do { try await documentStore.flushPersistence() }
                catch { documentStore.persistenceError = error.localizedDescription }
            }
        }
        .overlay { pickers }
        .overlay { HerdrToastStack(notifier: notifier) }
        .overlay { InactiveWindowOverlay(background: theme.contentBackground) }
        .background { TerminalHostObserver(store: herdr, theme: theme).id(herdr.contextID).frame(width: 0, height: 0) }
        .background { WorkspaceDiskComparisonPresenter(store: documentStore).frame(width: 0, height: 0) }
        .background { WorkspaceSessionWindowGuard(store: documentStore).frame(width: 0, height: 0) }
    }

    private var windowBehavior: some View {
        followingPanels(windowContent)
        .onAppear {
            documentStore.permitsBackgroundAccess = { [weak destinations] location in
                let context = location.machine?.contextID(session: location.session) ?? location.session
                return destinations?.openedContextIDs.contains(context) == true
            }
            destinations.onConnectionsChanged = { [weak documentStore] in documentStore?.connectionAccessChanged() }
            destinations.onOpenTerminal = { [documentStore, window] in
                documentStore.activeID = nil
                window.focusedPanel = .main
            }
            destinations.isTerminalVisible = { [documentStore, window] in
                documentStore.activeID == nil && window.focusedPanel == .main
            }
            notifier.reloadSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .woolooLocalConfigSaved)) { _ in
            for store in destinations.stores { store.reloadAgentViewSettings() }
            notifier.reloadSettings()
            notifier.refreshDockBadge()
        }
        .onChange(of: previousContextShortcut) { _, _ in shortcutStore.reload() }
        .onChange(of: herdr.selectedPaneID) { _, _ in destinations.acknowledgeVisiblePane() }
        .onChange(of: herdr.surfaceLayout) { _, _ in destinations.acknowledgeVisiblePane() }
        .onChange(of: activeDocumentID) { _, _ in destinations.acknowledgeVisiblePane() }
        .onChange(of: destinations.terminalRequestID) { _, _ in showSelectedSpace() }
        .onChange(of: herdr.surfaceLayout?.popupTerminalID) { _, terminalID in presentPopup(terminalID) }
        .onChange(of: workspaceContext, initial: true) { old, new in
            applyWorkspaceTransition(from: old, to: new)
        }
        // Editing a preview keeps it open, so later previews never replace unsaved work.
        .onChange(of: documents.contains { $0.isPreview && $0.isDirty }) { _, edited in
            if edited { documentStore.keepEditedPreviewsOpen() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            destinations.acknowledgeVisiblePane()
            documentStore.checkDisk()
            if managesRuntime { catalog.refresh() }
        }
        .onChange(of: catalog.generation) { _, _ in
            if managesRuntime && catalog.machinesLoaded { destinations.refresh(catalog.machines) }
        }
        .onChange(of: destinations.openedContextIDs) { _, _ in
            documentStore.connectionAccessChanged()
            if !destinations.canAccessActiveDestination { window.showsSettings = false }
        }
        .onReceive(Self.diskChanges) { checkDisk(after: $0) }
        // The poll skips a hidden window; one shown again is checked at once, as on activation.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { notification in
            guard let shown = notification.object as? NSWindow, shown === destinations.nativeWindow,
                  shown.occlusionState.contains(.visible), NSApp.isActive else { return }
            documentStore.checkDisk()
        }
        // A window minimized, on another desktop or covered by others has no tab anyone is reading.
        .task {
            await documentStore.pollRemoteDisk(isActive: { [destinations] in
                NSApp.isActive && destinations.nativeWindow?.occlusionState.contains(.visible) != false
            })
        }
    }

    private var windowSheets: some View {
        windowBehavior
        .sheet(isPresented: $window.showsSessionPicker) {
            HerdrConnectionsView(destinations: destinations, documents: documentStore,
                catalog: catalog, runtime: runtime, closeConnection: removeConnection)
        }
        .sheet(isPresented: $window.showsSettings) {
            if destinations.canAccessActiveDestination {
                HerdrSettingsView(socketPath: herdr.socketPath, sessionName: herdr.sessionName,
                              machine: herdr.machine,
                              showShortcuts: window.settingsShowShortcuts,
                              showRemoteAccess: window.settingsShowRemoteAccess)
                    .environment(\.woolooTheme, theme)
                    .environment(\.woolooTypography, textScale)
            } else {
                VStack(spacing: 16) {
                    Text("Choose a connection before opening its settings.")
                    Button("Done") { window.showsSettings = false }.keyboardShortcut(.cancelAction)
                }.padding(24)
            }
        }
    }

    private var windowAlerts: some View {
        windowSheets
        .alert("Herdr action failed", isPresented: Binding(
            get: { herdr.actionError != nil },
            set: { if !$0 { herdr.clearActionError() } }
        )) {
            Button("OK", role: .cancel) { herdr.clearActionError() }
        } message: {
            Text(herdr.actionError ?? "")
        }
        .alert("Editor session recovery", isPresented: Binding(
            get: { documentStore.persistenceError != nil },
            set: { if !$0 { documentStore.persistenceError = nil } }
        )) {
            Button("OK", role: .cancel) { documentStore.persistenceError = nil }
        } message: {
            Text(documentStore.persistenceError ?? "")
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: Binding(
            get: { window.pendingCloseDocumentID != nil },
            set: { if !$0 { window.pendingCloseDocumentID = nil } }
        )) {
            Button("Discard and close", role: .destructive) {
                if let id = window.pendingCloseDocumentID { closeDocument(id, force: true) }
                window.pendingCloseDocumentID = nil
            }
        }
        .sheet(isPresented: Binding(
            get: { window.saveAsDocumentID != nil }, set: { if !$0 { window.saveAsDocumentID = nil } }
        )) {
            if let id = window.saveAsDocumentID, let document = documentStore.document(id) {
                UntitledSaveSheet(title: document.title, location: document.location,
                                  save: { await commands.saveUntitled(as: $0) },
                                  cancel: { window.saveAsDocumentID = nil })
                    .environment(\.woolooTheme, theme)
                    .environment(\.woolooTypography, textScale)
            }
        }
    }

    var body: some View {
        windowAlerts
        .alert(window.renameTarget?.title ?? "Rename", isPresented: Binding(
            get: { window.renameTarget != nil }, set: { if !$0 { window.renameTarget = nil } }
        )) {
            TextField("Name", text: $window.renameText)
            Button("Rename") { commitRename() }
            Button("Cancel", role: .cancel) { window.renameTarget = nil }
        }
        // Here rather than in the document's view, which a tab saved from its context menu lacks.
        .background { overwriteAlert }
        .confirmationDialog(window.closeTarget?.title ?? "Close?", isPresented: Binding(
            get: { window.closeTarget != nil }, set: { if !$0 { cancelClose() } }
        )) {
            Button(window.closeTarget?.isLastTab == true ? "Close Space" : "Close",
                   role: .destructive) { commitClose() }
            Button(window.closeTarget?.isLastTab == true ? "Keep Space" : "Cancel", role: .cancel) { cancelClose() }
        } message: {
            if case .lastTab = window.closeTarget {
                Text("This is the last terminal tab. Close the Space, or keep it with its active agent session.")
            } else {
                Text("Processes running in its terminals will be terminated.")
            }
        }
    }

    /// Go to File and the command palette, over the whole window.
    private var pickers: some View {
        ZStack {
            QuickOpenOverlay(model: window.quickOpen) { commands.openQuickOpenSelection() }
            CommandPaletteOverlay(model: window.commandPalette) { commands.runCommandPaletteSelection() }
        }
        .environment(\.woolooTheme, theme)
        .environment(\.woolooTypography, textScale)
    }

    private func content(totalWidth: CGFloat) -> some View {
        // Keep the terminal area usable however wide the sidebars are dragged.
        let mainMinimum = 360.0
        let split = splitActive
        let left = split ? 0 : (window.showsSidebar ? sidebarWidth : 0)
        let right = split ? Self.splitSidebarWidth : (window.showsFilesSidebar ? filesSidebarWidth : 0)
        return contentColumns(totalWidth: totalWidth, left: left, right: right, mainMinimum: split ? 200 : mainMinimum)
            .onReceive(NotificationCenter.default.publisher(for: .fitPCPanes)) { _ in
                // Split mode sizes everything itself; Fit and Narrow would only change the saved widths.
                guard !splitActive else { return }
                fitSidebarForPCPanes(totalWidth: totalWidth, left: left)
            }
            .onReceive(NotificationCenter.default.publisher(for: .narrowSpacesSidebar)) { _ in
                guard !splitActive else { return }
                narrowOrRestoreSpacesSidebar()
            }
    }

    /// Sets the Spaces sidebar so the mirrored PC terminals show every column at normal text size when the
    /// window is wide enough, else as narrow as the sidebar goes.
    private func fitSidebarForPCPanes(totalWidth: CGFloat, left: Double) {
        let columns = herdr.naturalColumns
        guard columns > 0 else { return }
        let terminal = CGFloat(columns) * TerminalPaneView.cellWidth + 20 + 18
        let target = Double(totalWidth - terminal) - left
        filesSidebarWidth = min(560, max(130, target))
    }

    private func narrowOrRestoreSpacesSidebar() {
        if filesSidebarWidth > 140 {
            filesSidebarWidthBeforeNarrow = filesSidebarWidth
            filesSidebarWidth = 130
        } else {
            filesSidebarWidth = filesSidebarWidthBeforeNarrow
        }
    }

    private func contentColumns(totalWidth: CGFloat, left: Double, right: Double, mainMinimum: Double) -> some View {
        HStack(spacing: 0) {
            if window.showsSidebar && !splitActive {
                sidebar.frame(width: sidebarWidth)
                SidebarResizeHandle(width: $sidebarWidth, defaultWidth: 206, edge: .leading,
                                    range: 160...max(160, min(420, totalWidth - right - mainMinimum)))
            }
            mainArea
            if splitActive && destinations.canAccessActiveDestination {
                Divider()
                splitSpacesColumn.frame(width: Self.splitSidebarWidth)
            } else if window.showsFilesSidebar && destinations.canAccessActiveDestination {
                SidebarResizeHandle(width: $filesSidebarWidth, defaultWidth: 244, edge: .trailing,
                                    range: 130...max(130, min(560, totalWidth - left - mainMinimum)))
                VStack(spacing: 0) {
                    CompanionPanel(store: herdr, agents: herdr.snapshot?.agents ?? [], workspaceID: herdr.selectedWorkspaceID,
                                   width: filesSidebarWidth, spacesOnly: spacesOnly)
                    filesSidebarSpaces
                    HStack(spacing: 12) {
                        if theme.isPixel {
                            Button {
                                window.settingsShowShortcuts = false
                                window.settingsShowRemoteAccess = false
                                window.showsSettings = true
                            } label: {
                                Label("Settings", systemImage: "gearshape")
                                    .font(theme.chromeFont(typography.secondary))
                                    .foregroundStyle(Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Herdr settings")
                            .accessibilityIdentifier("sidebar-settings")
                        }
                        Spacer()
                        Button { showsGitHub.toggle() } label: {
                            Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                                .font(.system(size: typography.secondary, weight: showsGitHub ? .semibold : .regular))
                                .foregroundStyle(showsGitHub ? theme.accent : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(showsGitHub ? "Hide GitHub" : "Show GitHub")
                        .accessibilityIdentifier("toggle-github")
                        Button { showsExplorer.toggle() } label: {
                            Label("Files", systemImage: "folder")
                                .font(.system(size: typography.secondary, weight: showsExplorer ? .semibold : .regular))
                                .foregroundStyle(showsExplorer ? theme.accent : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(showsExplorer ? "Hide the file explorer" : "Show the file explorer")
                        .accessibilityIdentifier("toggle-file-explorer")
                    }
                    .padding(.horizontal, 11)
                    .frame(height: typography.metric(24))
                    Divider()
                    if !showsExplorer && !showsGitHub {
                        // Every section keeps its natural height; the rest is empty at the bottom.
                        Spacer(minLength: 0)
                    } else {
                    WorkspaceBrowserView(location: explorerLocation,
                                     machine: explorerMachine,
                                     refreshVersion: window.fileRefreshVersion,
                                     onOpenFile: { location, path, preview in
                                         openDocument(.file, path: path, at: location, preview: preview)
                                     },
                                     onOpenDiff: { location, path, preview in
                                         openDocument(.change, path: path, at: location, preview: preview)
                                     },
                                     onNewTab: { [contextID = herdr.contextID] cwd in
                                         guard destinations.active === herdr, herdr.contextID == contextID else { return }
                                         activeDocumentID = nil
                                         herdr.createTab(cwd: cwd)
                                     },
                                     onNewSpace: { [contextID = herdr.contextID] cwd, label in
                                         guard destinations.active === herdr, herdr.contextID == contextID else { return }
                                         activeDocumentID = nil
                                         destinations.createSpace(on: herdr, cwd: cwd, label: label)
                                     },
                                     onFindInFolder: { location, path in
                                         guard canOpen(at: location) else { return }
                                         search.setLocation(location)
                                         search.options.include = path.isEmpty ? "" : path + "/**"
                                         search.showsFilters = !path.isEmpty
                                         openSearch(replace: false)
                                     },
                                     onOpenWorktree: { [contextID = herdr.contextID] path, repository in
                                         guard destinations.active === herdr, herdr.contextID == contextID else { return }
                                         openWorktree(path: path, repository: repository)
                                     },
                                     onOpenCommitFile: { location, commit, file in
                                         openDocument(.commit, path: file.path, at: location,
                                                      commit: commit.id, originalPath: file.originalPath)
                                     },
                                     activeFile: activeFile,
                                     onOpenScopedDiff: { location, path, scope in
                                         openDocument(.change, path: path, at: location, scope: scope)
                                     },
                                     commandTarget: window.explorer,
                                     spaces: herdr.snapshot?.workspaces ?? [],
                                     showsExplorer: showsExplorer,
                                     showsGitHub: showsGitHub)
                    }
                }
                .frame(width: filesSidebarWidth)
            }
        }
    }

    @ViewBuilder
    private var globalActions: some View {
        Button("New Space on \(herdr.machine?.label ?? "Local") · \(herdr.sessionName)", systemImage: "plus.square") { commands.perform(.newWorkspace) }
            .disabled(!herdr.isConnected)
        Button("New Tab", systemImage: "plus") { commands.perform(.newTab) }
            .disabled(!herdr.isConnected || herdr.selectedWorkspaceID == nil)
        Divider()
        Button(window.showsSidebar ? "Hide Sidebar" : "Show Sidebar",
               systemImage: "sidebar.left") { commands.perform(.toggleSidebar) }
        Button(window.showsFilesSidebar ? "Hide Files and Changes" : "Show Files and Changes",
               systemImage: "sidebar.right") { commands.perform(.toggleFilesSidebar) }
        Button("Refresh Explorer", systemImage: "arrow.clockwise") { commands.perform(.refreshFiles) }
        Button("Find in Project…", systemImage: "magnifyingglass") { openSearch(replace: false) }
        Button("Replace in Project…", systemImage: "text.magnifyingglass") { openSearch(replace: true) }
        Button("Go to File…", systemImage: "doc.text.magnifyingglass") { commands.perform(.quickOpen) }
            .disabled(explorerLocation == nil)
        Button("Command Palette…", systemImage: "command") { commands.perform(.commandPalette) }
        Divider()
        Button("Keyboard Shortcuts…", systemImage: "keyboard") { commands.perform(.help) }
        Button("Herdr Settings…", systemImage: "gearshape") { commands.perform(.settings) }
        Button("Reload Herdr Config", systemImage: "arrow.triangle.2.circlepath") { commands.perform(.reloadConfig) }
            .disabled(!herdr.isConnected)
        Button("Back to Previous Context", systemImage: "arrow.uturn.backward") { destinations.goBack() }
            .disabled(destinations.previous == nil)
        Button("Connections…", systemImage: "network") { window.showsSessionPicker = true }
    }

    /// The Spaces list and its New Space button; the left sidebar and the top of the right one show it.
    private func spacesHeader(spacesToggle: Bool) -> some View {
        let showsTheme: Bool = spacesToggle || !window.showsFilesSidebar || theme.isPixel
        return spacesHeaderRow(spacesToggle: spacesToggle, showsTheme: showsTheme)
    }

    private func spacesHeaderRow(spacesToggle: Bool, showsTheme: Bool) -> some View {
            HStack(spacing: 0) {
                if spacesToggle {
                    Button { spacesOnly.toggle() } label: {
                        sectionTitle("SPACES", icon: "square.stack", tint: spacesOnly ? theme.accent : nil)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(spacesOnly ? "Show Ame-chan and JINE" : "Show only Spaces")
                    .accessibilityIdentifier("toggle-spaces-only")
                } else {
                    sectionTitle("SPACES", icon: "square.stack")
                }
                Spacer()
                Button { commands.perform(.toggleSidebar) } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: typography.secondary, weight: .semibold))
                        .frame(width: 23, height: typography.metric(20))
                }
                .buttonStyle(.plain)
                .help(window.showsSidebar ? "Hide Sidebar" : "Show Sidebar")
                .accessibilityIdentifier("toggle-left-sidebar")
                Button {
                    activeDocumentID = nil
                    destinations.createSpace(on: herdr)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: typography.secondary, weight: .semibold))
                        .frame(width: 23, height: typography.metric(20))
                }
                .buttonStyle(.plain)
                .help("New Space")
                .disabled(!herdr.isConnected)
                if showsTheme {
                    ThemeButton().padding(.leading, 3)
                }
            }
    }

    private func duplicateLabels(for store: HerdrStore) -> Set<String> {
        var labels: Set<String> = []
        guard store.machine == nil else { return labels }
        for other in destinations.stores where other.machine != nil && other.isConnected {
            let spaces: [HerdrWorkspace] = (other.snapshot ?? other.cachedSnapshot)?.workspaces ?? []
            for space in spaces { labels.insert(space.label) }
        }
        return labels
    }

    private func spacesList(compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(destinations.stores, id: \.contextID) { store in
                HerdrDestinationSection(store: store, notifier: notifier,
                    spaceDrag: window.spaceDrag, tabDrag: window.tabDrag,
                    active: store === herdr, grouped: true,
                    hiddenLabels: duplicateLabels(for: store),
                    compact: compact,
                    manage: { window.showsSessionPicker = true },
                    remove: { Task { await removeConnection(store) } },
                    select: { destinations.select(store, workspaceID: $0) },
                    create: { destinations.createSpace(on: store) },
                    rename: { space in
                        window.renameText = space.label
                        window.renameTarget = .workspace(space.workspaceID)
                        window.renameConnection = HerdrActionConnection(store)
                    }, close: { space in
                        window.closeTarget = .workspace(space.workspaceID, space.label)
                        window.closeConnection = HerdrActionConnection(store)
                    })
            }
            if let error = destinations.catalogError {
                Text(error).font(.caption).foregroundStyle(theme.warning)
            }
        }
    }

    private func spacesSection(spacesToggle: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            spacesHeader(spacesToggle: spacesToggle)
            spacesList()
        }
    }

    /// Split mode's Spaces column: just the list, narrow and tight, under a header with New Space.
    private var splitSpacesColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                sectionTitle("SPACES", icon: "square.stack")
                Spacer(minLength: 0)
                Button {
                    activeDocumentID = nil
                    destinations.createSpace(on: herdr)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: typography.secondary, weight: .semibold))
                        .frame(width: 23, height: typography.metric(20))
                }
                .buttonStyle(.plain)
                .help("New Space")
                .disabled(!herdr.isConnected)
            }
            .padding(.horizontal, 5)
            .padding(.top, 7)
            .padding(.bottom, 3)
            ScrollView {
                spacesList(compact: true)
                    .padding(.horizontal, 3)
                    .padding(.bottom, 7)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The Spaces list on top of the right sidebar, so Spaces stay reachable with the left sidebar
    /// hidden. It is as tall as its rows, up to about six, and scrolls beyond that.
    @ViewBuilder
    private var filesSidebarSpaces: some View {
        let scroll = ScrollView {
            spacesList()
                .padding(.horizontal, 7)
                .padding(.bottom, 7)
                .background {
                    GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size.height, initial: true) { _, height in
                            spacesContentHeight = height
                        }
                    }
                }
        }
        VStack(alignment: .leading, spacing: 0) {
            spacesHeader(spacesToggle: true)
                .padding(.horizontal, 7)
                .padding(.top, 7)
                .padding(.bottom, 3)
            if RightSidebarLayout.spacesFillsSidebar(spacesOnly: spacesOnly) && !showsExplorer && !showsGitHub {
                // Fills the sidebar from the top down to the Files and GitHub row; with a panel open
                // below, Spaces keep their usual height.
                scroll.frame(maxHeight: .infinity)
            } else {
                scroll.frame(height: min(spacesContentHeight, typography.metric(210)))
            }
        }
    }

    /// The Windows app keeps Spaces in the right column; the left rail holds only agents, usage, tasks and host.
    private var spacesLiveOnTheRight: Bool {
        theme.isPixel && window.showsFilesSidebar && destinations.canAccessActiveDestination
    }

    /// Windows order: CLAUDE usage, ACTIVE TASKS, then HOST, under the agents.
    @ViewBuilder
    private var pixelRailFooter: some View {
        Divider()
        pixelUsageSection.padding(7)
        Divider()
        ActiveTasksSection(agents: herdr.snapshot?.agents ?? []).padding(7)
        Divider()
        hostSection.padding(7)
    }

    @ViewBuilder
    private var classicRailFooter: some View {
        Divider()
        hostSection.padding(7)
        Divider()
        AgentQuotaSection(machine: explorerMachine).padding(7)
    }

    /// A PC's Claude usage comes from the numbers the PC publishes (no sign-in tokens leave it); the Mac's own
    /// usage keeps the opt-in quota reader.
    @ViewBuilder
    private var pixelUsageSection: some View {
        if explorerMachine != nil {
            PcClaudeSection()
        } else {
            AgentQuotaSection(machine: explorerMachine)
        }
    }

    @ViewBuilder
    private var hostSection: some View {
        let directory: String? = explorerLocation?.machine?.id == explorerMachine?.id ? explorerLocation?.root : nil
        if theme.isPixel && explorerMachine != nil {
            PcHostSection()
        } else {
            HostStatsSection(machine: explorerMachine, directory: directory)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if !spacesLiveOnTheRight {
                        spacesSection()
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 0) {
                            if theme.isPixel { pixelAgentsHeading } else { sectionTitle("AGENTS", icon: "sparkles") }
                            Spacer()
                            if let state = herdr.agentViewState, let label = state.label {
                                Menu {
                                    if let source = state.view?.source { Text("View from \(source)") }
                                    if state.unavailable {
                                        Text("This Herdr view is unavailable. Showing all agents.")
                                    } else {
                                        Toggle("Follow Herdr View", isOn: $followsHerdrAgentView)
                                    }
                                } label: {
                                    Text(state.unavailable ? "Unavailable" : label)
                                        .font(.system(size: typography.caption))
                                        .foregroundStyle(state.unavailable || !followsHerdrAgentView ? .secondary : theme.accent)
                                        .lineLimit(1)
                                        .frame(maxWidth: 75)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(state.unavailable ? "Herdr's agent view could not be applied. The Space filter still applies."
                                      : "\(label) — \(state.view?.source ?? "Herdr"). \(followsHerdrAgentView ? "Following Herdr's view." : "Showing all agents in this window.")")
                                .accessibilityLabel("Herdr Agent View: \(label)")
                                .accessibilityIdentifier("herdr-agent-view")
                            }
                            if theme.isPixel { agentsCompactToggle }
                            if !theme.isPixel {
                                Button {
                                    agentsInSelectedSpaceOnly = !scopeAgentsToSpace
                                } label: {
                                    Image(systemName: scopeAgentsToSpace
                                          ? "line.3.horizontal.decrease.circle.fill"
                                          : "line.3.horizontal.decrease.circle")
                                        .font(.system(size: typography.body, weight: .semibold))
                                        .foregroundStyle(scopeAgentsToSpace ? theme.accent : .secondary)
                                        .frame(width: 23, height: typography.metric(20))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("agents-space-filter")
                                .help(scopeAgentsToSpace ? "Show Agents in All Spaces"
                                                                : "Show Agents in Selected Space Only")
                            }
                        }
                        let agents = herdr.visibleAgents(inSelectedSpaceOnly: scopeAgentsToSpace,
                                                         followHerdrView: followsHerdrAgentView)
                        if agents.isEmpty {
                            Text(followsHerdrAgentView && herdr.agentViewState?.view != nil
                                 ? (scopeAgentsToSpace ? "No agents match this view in this Space" : "No agents match this view")
                                 : (scopeAgentsToSpace ? "No agents in this Space" : "No agents"))
                                .font(.system(size: typography.body))
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                        }
                        ForEach(agents) { agent in
                            Button {
                                focusAgent(agent)
                            } label: {
                                if theme.isPixel {
                                    pixelAgentCard(agent, selected: agent.paneID == herdr.selectedPaneID)
                                } else {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 7) {
                                        AgentStatusDot(status: agent.agentStatus)
                                        Text(agentLocation(agent))
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        Text(agent.displayStatus)
                                            .lineLimit(1)
                                    }
                                    .font(.system(size: typography.secondary))
                                    .foregroundStyle(.secondary)
                                    HStack(spacing: 5) {
                                        Text(agent.displayName)
                                            .font(.system(size: typography.body, weight: .medium))
                                            .lineLimit(1)
                                        if let alert = notifier.attention(for: agent.paneID, contextID: herdr.contextID) {
                                            Label(alert.label, systemImage: alert.icon)
                                                .font(.system(size: typography.caption, weight: .semibold))
                                                .foregroundStyle(alert == .request ? theme.warning : theme.success)
                                                .padding(.horizontal, 5)
                                                .frame(height: 15)
                                                .background((alert == .request ? theme.warning : theme.success).opacity(0.16),
                                                            in: Capsule())
                                        }
                                    }
                                    .padding(.leading, 13)
                                    if let detail = agent.detail {
                                        Text(detail)
                                            .font(.system(size: typography.secondary))
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                            .padding(.leading, 13)
                                    }
                                }
                                .sidebarRow(selected: agent.paneID == herdr.selectedPaneID,
                                            height: agent.detail == nil ? 44 : 59)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(agentTooltip(agent))
                            .contextMenu {
                                Button("Focus Pane", systemImage: "scope") { focusAgent(agent) }
                                Button("Focus and Zoom", systemImage: "arrow.up.left.and.arrow.down.right") {
                                    focusAgent(agent)
                                    herdr.zoomPane()
                                }
                                Divider()
                                Button("Rename Agent…", systemImage: "pencil") {
                                    window.renameText = agent.displayName
                                    window.renameTarget = .agent(agent.paneID)
                                }
                                Button("Copy Agent Name", systemImage: "doc.on.doc") {
                                    AppActions.copy(agent.displayName)
                                }
                                Divider()
                                Button("Close Pane…", systemImage: "xmark.square", role: .destructive) {
                                    commands.requestClosePane(agent.paneID)
                                }
                            }
                        }
                    }
                }
                .padding(7)
            }

            if destinations.canAccessActiveDestination {
                if theme.isPixel {
                    pixelRailFooter
                } else {
                    classicRailFooter
                }
            }
            Divider()
            HStack(spacing: 0) {
                Button { window.showsSessionPicker = true } label: {
                    Label("Connections…", systemImage: "network")
                        .font(.system(size: typography.secondary))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 11)
                        .frame(height: typography.metric(29))
                }.buttonStyle(.plain)
                if destinations.canAccessActiveDestination {
                    RemoteAccessIndicator { commands.perform("remote_access") }
                }
                Button {
                    window.settingsShowShortcuts = false
                    window.settingsShowRemoteAccess = false
                    window.showsSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .frame(width: 29, height: typography.metric(29))
                }.buttonStyle(.plain).help("Herdr settings").disabled(!destinations.canAccessActiveDestination)
            }
        }
        .background(sidebarBackground)
    }

    private func loadMachines() { catalog.refresh() }

    private func removeConnection(_ store: HerdrStore) async {
        do {
            // A failed backup leaves the connection and its accessible editor in place.
            try await documentStore.flushPersistence()
            destinations.remove(store)
            if !destinations.canAccessActiveDestination {
                window.tabDrag.cancel()
                window.spaceDrag.cancel()
                window.quickOpen.dismiss()
                window.commandPalette.dismiss()
                search.setLocation(nil)
            }
        } catch { documentStore.persistenceError = error.localizedDescription }
    }

    private var mainArea: some View {
        VStack(spacing: 0) {
            Group {
                if destinations.canAccessActiveDestination { mainContent }
                else {
                    ContentUnavailableView {
                        Label(destinations.isActiveDestinationOpen ? "Checking connection…" : "Connection closed in this window", systemImage: "network")
                    } description: {
                        Text("Your drafts are preserved. Open a connection or save a copy from Connections.")
                    } actions: {
                        Button("Connections…") { window.showsSessionPicker = true }
                    }
                }
            }
            .id(herdr.contextID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { if theme.isPixel && showsPerformance { performancePage } }
            .overlay(alignment: .topTrailing) {
                if theme.isPixel { AmeToastHost(agents: herdr.snapshot?.agents ?? []) }
            }
            .onChange(of: herdr.selectedTabID) { _, _ in showsPerformance = false }
            Divider()
            statusBar
        }
    }

    /// Under the panes, level with the sidebar's session bar: the sidebar toggles, the selected
    /// Space and the prefix and connection state.
    @ViewBuilder
    private var statusBar: some View {
        if theme.isPixel { pixelStatusBar } else { classicStatusBar }
    }

    /// The Windows app's footer: machine, Git counts, agent count and the command palette hint.
    private var pixelStatusBar: some View {
        let agents = herdr.snapshot?.agents ?? []
        let needs = agents.filter { $0.agentStatus == "blocked" }.count
        let git = selectedWorkspace.flatMap { herdr.workspaceGitStatuses[$0.workspaceID] }
        let footerCwd = selectedPanes.first(where: { $0.paneID == herdr.selectedPaneID })?.cwd ?? selectedPanes.first?.cwd
        return HStack(spacing: 16) {
            Button { window.showsSidebar.toggle() } label: {
                Image(systemName: "sidebar.left")
                    .frame(width: 22, height: typography.metric(29))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(window.showsSidebar ? "Hide sidebar" : "Show sidebar")
            HStack(spacing: 6) {
                Image(systemName: herdr.machine == nil ? "desktopcomputer" : "server.rack")
                Text(herdr.machine?.label ?? "This computer").lineLimit(1)
            }
            .help(herdr.machine?.target ?? "This Mac")
            FooterBranchLabel(cwd: footerCwd, local: herdr.machine == nil, remoteBranch: selectedWorkspace?.branch)
            if let git, git.ahead > 0 || git.behind > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                    Text("↑\(git.ahead) ↓\(git.behind)")
                }
            }
            HStack(spacing: 6) {
                Rectangle().fill(theme.muted).frame(width: 6, height: 6)
                Text("\(agents.count) \(agents.count == 1 ? "agent" : "agents")")
                if needs > 0 {
                    Text("· \(needs) \(needs == 1 ? "needs" : "need") you").foregroundStyle(theme.error)
                }
            }
            if shortcutPrefixActive {
                Text("PREFIX").foregroundStyle(theme.accent)
            }
            Spacer()
            if !herdr.isConnected {
                Text("Disconnected").foregroundStyle(theme.warning)
            } else if !herdr.inputReady {
                Text("Connecting terminal…").foregroundStyle(theme.warning)
            }
            Button { commands.perform(.commandPalette) } label: {
                Text("⌘⇧P  commands").foregroundStyle(theme.muted.opacity(0.8))
            }
            .buttonStyle(.plain)
            .help("Command Palette")
            Button { window.showsFilesSidebar.toggle() } label: {
                Image(systemName: "sidebar.right")
                    .frame(width: 22, height: typography.metric(29))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(window.showsFilesSidebar ? "Hide Files and Changes" : "Show Files and Changes")
        }
        .font(theme.chromeFont(typography.secondary))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: typography.metric(29))
        .background(sidebarBackground)
        .contentShape(Rectangle())
        .contextMenu {
            if let selectedWorkspace {
                spaceActions(selectedWorkspace)
                Divider()
            }
            globalActions
        }
    }

    private var classicStatusBar: some View {
        HStack(spacing: 8) {
            Button { window.showsSidebar.toggle() } label: {
                Image(systemName: "sidebar.left")
                    .frame(width: 22, height: typography.metric(29))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(window.showsSidebar ? "Hide sidebar" : "Show sidebar")
            Text(destinations.canAccessActiveDestination ? "\(herdr.machine?.label ?? "Local") · \(herdr.sessionName)" : "No active connection")
                .lineLimit(1)
                .help(herdr.machine?.target ?? "This Mac")
            Text(selectedWorkspace?.label ?? "Herdr")
                .lineLimit(1)
            if shortcutPrefixActive {
                Text("PREFIX")
                    .font(.system(size: typography.caption, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.accent)
            }
            Spacer()
            if !herdr.isConnected {
                Text("Disconnected").foregroundStyle(theme.warning)
            } else if !herdr.inputReady {
                Text("Connecting terminal…").foregroundStyle(theme.warning)
            }
            Button { window.showsFilesSidebar.toggle() } label: {
                Image(systemName: "sidebar.right")
                    .frame(width: 22, height: typography.metric(29))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(window.showsFilesSidebar ? "Hide Files and Changes" : "Show Files and Changes")
        }
        .font(.system(size: typography.secondary, design: .monospaced))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .frame(height: typography.metric(29))
        .background(sidebarBackground)
        .contentShape(Rectangle())
        .contextMenu {
            if let selectedWorkspace {
                spaceActions(selectedWorkspace)
                Divider()
            }
            globalActions
        }
    }

    /// Keeps the split panels in step with the tabs: opening a tab that has a side panel focuses
    /// that panel, and closing a tab closes its panel.
    private func followingPanels(_ content: some View) -> some View {
        content
            .onChange(of: activeDocumentID) { old, new in commands.activeDocumentChanged(from: old, to: new) }
            .onChange(of: documentStore.documents.map(\.backupID)) { _, _ in commands.prunePanels() }
            .onChange(of: window.showsSearchTab) { _, _ in commands.prunePanels() }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            if herdr.isConnected || !documents.isEmpty {
                let layout = commands.panelLayout
                // A tab made active while it has a side panel shows there; the redirect follows.
                let mainShows = commands.mainPanelContent.flatMap { layout.contains($0) ? nil : $0 } ?? .main
                PanelLayoutView(layout: layout, mainShows: mainShows, drop: panelDrop,
                                setRatio: { path, ratio in setPanelRatio(ratio, at: path) }) { panel, shows in
                    contentPanel(panel, shows: shows)
                }
            } else {
                connectionState
            }
        }
    }

    /// A panel's view. A document or Search has the same view in the main panel and in a side
    /// panel, where a header is added, so moving it between them keeps the view.
    @ViewBuilder
    private func contentPanel(_ panel: PanelContent, shows: PanelContent) -> some View {
        switch shows {
        case .main:
            terminalsPanel
        case .search, .document:
            VStack(spacing: 0) {
                if panel != .main {
                    panelHeader(panel)
                    Divider()
                }
                if case .document(let backupID) = shows {
                    if let index = documentStore.documents.firstIndex(where: { $0.backupID == backupID }) {
                        documentView(at: index, focused: commands.focusedPanel == panel)
                    }
                } else {
                    searchView
                }
            }
            .background(theme.contentBackground)
        }
    }

    /// The pane header's split, maximize and close buttons; only for panes Herdr runs on this Mac.
    private var paneActionHandler: ((String, String) -> Void)? {
        guard theme.isPixel, herdr.machine == nil else { return nil }
        return { action, id in
            herdr.select(paneID: id)
            switch action {
            case "split-right": herdr.splitPane("right")
            case "split-down": herdr.splitPane("down")
            case "zoom": herdr.zoomPane()
            case "close": herdr.closePane(id)
            default: break
            }
        }
    }

    /// Titles for the Ame theme's pane headers: the agent's name and detail, or "Shell" and the folder.
    private var paneHeaders: [String: TerminalPaneHeader] {
        var agents: [String: HerdrAgent] = [:]
        for agent in herdr.snapshot?.agents ?? [] { agents[agent.paneID] = agent }
        var result: [String: TerminalPaneHeader] = [:]
        for pane in selectedPanes {
            let folder = (pane.cwd ?? "").replacingOccurrences(of: "\\", with: "/")
                .split(separator: "/").suffix(2).joined(separator: "/")
            let scaled = herdr.fitScale < 0.995 ? " · scaled \(Int((herdr.fitScale * 100).rounded()))%" : ""
            if let agent = agents[pane.paneID] {
                result[pane.paneID] = TerminalPaneHeader(title: agent.displayName, sub: (agent.detail ?? folder) + scaled,
                                                         status: agent.agentStatus ?? pane.agentStatus)
            } else {
                result[pane.paneID] = TerminalPaneHeader(title: "Shell", sub: folder + scaled, status: pane.agentStatus)
            }
        }
        return result
    }

    /// The main panel showing the selected terminal tab.
    @ViewBuilder
    private var terminalsPanel: some View {
        if !herdr.isConnected {
            connectionState
        } else if herdr.showsLiveSurface {
            GeometryReader { geometry in
                TerminalPaneView(
                    text: "",
                    paneID: herdr.selectedPaneID ?? selectedPanes[0].paneID,
                    surfaceFeed: herdr.surfaceFeed,
                    paneHeaders: paneHeaders,
                    paneAction: paneActionHandler,
                    fitScale: herdr.fitScale,
                    splitPane: splitActive ? { [weak herdr] surface in herdr?.splitPaneID(in: surface) } : nil,
                    onPresentSurface: { herdr.acknowledgeAgentSurface($0) },
                    sendPopupInput: { event, id, boot in herdr.sendPopupInput(event, terminalID: id, bootID: boot) },
                    closePopup: { id, boot in herdr.closePopup(terminalID: id, bootID: boot) },
                    shortcutMap: shortcutMap,
                    onShortcut: handleShortcut,
                    onPrefixChanged: { shortcutPrefixActive = $0 },
                    selectPane: { id in herdr.select(paneID: id) },
                    sendText: { text, id in herdr.sendText(text, to: id) },
                    sendPaste: { text, id in herdr.sendPaste(text, to: id) },
                    sendKey: { key, id in herdr.sendKey(key, to: id) },
                    sendMouse: { mouse, id in herdr.sendMouse(mouse, to: id) },
                    setSplitRatio: { path, ratio in herdr.setSplitRatio(path: path, ratio: ratio) },
                    tabDrop: terminalTabDrop,
                    fileLinks: herdr.terminalFileLinks,
                    openFileLink: { file, paneID, resolved in commands.openTerminalFile(file, paneID: paneID, resolved: resolved) }
                )
                .onAppear { resizeSurface(to: geometry.size) }
                .onChange(of: geometry.size) { _, size in resizeSurface(to: size) }
                .onChange(of: splitActive) { _, _ in resizeSurface(to: geometry.size) }
            }
        } else if let layout = herdr.snapshot?.layouts.first(where: { $0.tabID == herdr.selectedTabID }),
           !layout.panes.isEmpty {
            GeometryReader { geometry in
                ForEach(layout.panes, id: \.paneID) { item in
                    if let pane = selectedPanes.first(where: { $0.paneID == item.paneID }) {
                        let width = geometry.size.width * CGFloat(item.rect.width) / CGFloat(max(layout.area.width, 1))
                        let height = geometry.size.height * CGFloat(item.rect.height) / CGFloat(max(layout.area.height, 1))
                        let x = geometry.size.width * CGFloat(item.rect.x - layout.area.x) / CGFloat(max(layout.area.width, 1)) + width / 2
                        let y = geometry.size.height * CGFloat(item.rect.y - layout.area.y) / CGFloat(max(layout.area.height, 1)) + height / 2
                        terminalPane(pane)
                            .frame(width: max(width - 2, 1), height: max(height - 2, 1))
                            .position(x: x, y: y)
                    }
                }
            }
        } else if let pane = selectedPanes.first {
            terminalPane(pane)
        } else {
            emptyState("This tab has no panes")
        }
    }

    private var searchView: some View {
        WorkspaceSearchView(model: search, expectedContext: workspaceContext) { location, path, line, range in
            openDocument(.file, path: path, at: location,
                         reveal: WorkspaceDocumentReveal(line: line, range: range))
        }
    }

    private func documentView(at index: Int, focused: Bool) -> some View {
        let id = documentStore.documents[index].id
        return WorkspaceDocumentView(document: $documentStore.documents[index], onSave: {
            saveDocument(id)
        }, onReload: {
            documentStore.revert(id)
        }, onKeepEdits: {
            documentStore.keepEdits(id)
        }, onCompareDisk: {
            documentStore.compareWithDisk(id)
        }, onOpenFile: { [sourceID = documentStore.documents[index].backupID] path in
            commands.openRelatedDocument(.file, path: path, sourceID: sourceID)
        }, onScroll: { position, anchor in
            documentStore.recordScroll(id, position: position, anchor: anchor)
        }, onReplaceText: { revision, range, text in
            documentStore.replaceText(id, in: range, with: text, ifRevision: revision)
        }, previewScroll: documentStore.documents[index].supportsPreview
            ? documentStore.previewScroll(for: documentStore.documents[index].backupID) : nil,
        commandTarget: window.editor, symbolTarget: window.symbols, isFocused: focused)
        .id(id)
    }

    private func panelHeader(_ content: PanelContent) -> some View {
        let id = commands.tabID(of: content)
        let document = id.flatMap(documentStore.document)
        let focused = commands.focusedPanel == content
        return HStack(spacing: 5) {
            Image(systemName: document?.icon ?? "magnifyingglass")
                .foregroundStyle(theme.accent)
            Text(document?.title ?? search.title).lineLimit(1)
                .strikethrough(document?.isDeletedOnDisk == true)
                .foregroundStyle(focused ? .primary : .secondary)
            if document?.isDirty == true { Circle().fill(theme.warning).frame(width: 5, height: 5) }
            Spacer(minLength: 6)
            Button { if let id { commands.dropTab(id, on: .main, zone: .center) } } label: {
                Image(systemName: "rectangle.portrait.and.arrow.forward")
                    .frame(width: 22, height: typography.metric(25))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show in Main Panel")
            Button { commands.closePanel(content) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: typography.tiny))
                    .frame(width: 22, height: typography.metric(25))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close Split (the tab stays open)")
        }
        .font(.system(size: typography.body))
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .frame(height: typography.metric(27))
        .background(barBackground)
        .overlay(alignment: .top) {
            if focused { Rectangle().fill(theme.accent).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .help(document.map { $0.isUntitled ? "\($0.title) · not saved yet" : "\($0.location.machineLabel) · \($0.path)" }
              ?? "Project Search")
        .onDrag { window.tabDrag.begin(content == .search ? .search : .document, id: id ?? "") }
        .contextMenu {
            if let id {
                Button("Show in Main Panel", systemImage: "rectangle.portrait.and.arrow.forward") {
                    commands.dropTab(id, on: .main, zone: .center)
                }
            }
            Button("Close Split", systemImage: "rectangle.split.2x1.slash") { commands.closePanel(content) }
            Divider()
            if content == .search {
                Button("Close Search", systemImage: "xmark") { closeSearch() }
            } else if let id {
                Button("Close Tab", systemImage: "xmark") { closeDocument(id) }
            }
        }
    }

    /// Document and Search tabs dragged from the tab bar or a panel header onto the panels:
    /// the middle of a panel shows the tab there, a side splits the panel.
    private var panelDrop: PanelDropHandler {
        PanelDropHandler(
            dragged: { [drag = window.tabDrag] in drag.draggedPanelTab.flatMap(commands.panelContent(forTab:)) },
            accepts: { content, target, zone in
                PanelDrop.accepts(content, on: target, zone: zone, mainShows: commands.mainPanelContent)
            },
            drop: { [drag = window.tabDrag] target, zone in
                guard let id = drag.dropPanelTab() else { return false }
                return commands.dropTab(id, on: target, zone: zone)
            },
            focus: { commands.focusPanel($0) })
    }

    private func setPanelRatio(_ ratio: Double, at path: [Bool]) {
        let key = WorkspaceSessionPersistence.key(for: documentStore.space)
        guard let layout = window.panelLayouts[key] else { return }
        window.panelLayouts[key] = layout.settingRatio(ratio, at: path)
    }

    /// A tab's background: strong while its panel has focus, faint while it shows in another
    /// panel, none while hidden. Every tab type uses it.
    private func tabBackground(_ content: PanelContent?, inMain: Bool) -> Color {
        let focused = commands.focusedPanel
        let visible = inMain || content.map { $0 != .main && commands.panelLayout.contains($0) } == true
        guard visible else { return .clear }
        let hasFocus = inMain ? focused == .main : content == focused
        return Color.primary.opacity(hasFocus ? 0.09 : 0.045)
    }

    /// One titlebar across the window; tabs may use the space above the files sidebar, too.
    private var windowHeader: some View {
        HStack(spacing: 0) {
            WindowDragRegion()
                .frame(width: max(chrome.metrics.controlsWidth, window.showsSidebar && !splitActive ? sidebarWidth + 1 : 0))
            if managesRuntime && runtime.showsSetup {
                WindowDragRegion()
            } else {
                tabBar
            }
            // Always keep somewhere to grab the window, even when the tabs overflow.
            WindowDragRegion().frame(width: 44)
            if !(managesRuntime && runtime.showsSetup) {
                splitModeButton
            }
        }
        .frame(height: max(textScale.metric(30), chrome.metrics.minimumHeight))
        .background(barBackground)
        .overlay(alignment: .bottom) { (theme.isPixel ? theme.ameBorderColor : Color.primary.opacity(0.08)).frame(height: 1) }
    }

    /// Top right of the window: switches Split mode on or off (the View menu also offers Auto).
    private var splitModeButton: some View {
        let preference = SplitMode.Preference(rawValue: splitModeRaw) ?? .auto
        return Button {
            splitModeRaw = (splitActive ? SplitMode.Preference.off : SplitMode.Preference.on).rawValue
        } label: {
            Image(systemName: splitActive ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                .font(.system(size: typography.secondary + 1, weight: .medium))
                .foregroundStyle(splitActive ? theme.accent : Color.secondary)
                .frame(width: 28, height: typography.metric(24))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 6)
        .help("Split mode (\(preference.title)\(preference == .auto && splitActive ? ", on now" : "")). Shows just the commander terminal and the Spaces list. Click to turn it \(splitActive ? "off" : "on"); View > Split Mode has Auto.")
        .accessibilityIdentifier("toggle-split-mode")
    }

    private var focusedTabID: String? { commands.focusedTabID }

    private func tabIsFocused(_ id: String) -> Bool { focusedTabID == id }

    private func tabIsVisible(_ id: String) -> Bool {
        if let content = commands.panelContent(forTab: id) {
            return activeDocumentID == id || commands.panelLayout.contains(content)
        }
        return activeDocumentID == nil && herdr.selectedTabID == id
    }

    private func tabAccessibilityState(_ id: String) -> String {
        tabIsFocused(id) ? "Focused" : tabIsVisible(id) ? "Visible in another panel" : "Hidden"
    }

    /// Terminal, Search and document tabs keep their independent drag groups. Creation and
    /// the all-tabs menu stay outside the scroll view so overflow cannot hide those controls.
    private var tabBar: some View {
        HStack(spacing: 0) {
            GeometryReader { viewport in
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(selectedTabs.enumerated()), id: \.element.id) { index, tab in
                                terminalTab(tab, index: index).id(tab.tabID)
                            }
                            if theme.isPixel { performanceTab }
                            if !documents.isEmpty || window.showsSearchTab {
                                Divider().frame(height: textScale.metric(17)).padding(.horizontal, 3)
                                    .frame(maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                    .tabDropAtEnd(drag: window.tabDrag, [.terminal: terminalTabsEnd])
                            }
                            if window.showsSearchTab {
                                searchTab
                                    .fixedSize(horizontal: true, vertical: false)
                                    .id(WorkspaceSearchModel.tabID)
                            }
                            ForEach(Array(documents.enumerated()), id: \.element.id) { index, document in
                                documentTab(document, index: index).id(document.id)
                            }
                            WindowDragRegion().frame(minWidth: 16, maxWidth: .infinity)
                                .tabDropAtEnd(drag: window.tabDrag, [
                                    .terminal: terminalTabsEnd,
                                    .document: TabDropEnd(lastIndex: documents.count - 1, onMove: { documentStore.move($0, to: $1) })
                                ])
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabContentWidth = $0 }
                        .frame(minWidth: viewport.size.width, maxHeight: .infinity, alignment: .leading)
                    }
                    .onChange(of: focusedTabID, initial: true) { _, id in
                        if let id { scroll.scrollTo(id) }
                    }
                    .onChange(of: viewport.size.width) { _, _ in
                        if let id = focusedTabID { scroll.scrollTo(id) }
                    }
                    .onChange(of: tabContentWidth) { _, _ in
                        if let id = focusedTabID { scroll.scrollTo(id) }
                    }
                }
                // This native pane-detach target covers only the scroll viewport, never the
                // window controls, creation buttons or dedicated window drag region.
                .overlay {
                    TerminalPaneTabDropView(accent: NSColor(theme.accent), canDetach: { pane in
                        herdr.selectedPanes.count > 1 && herdr.selectedPanes.contains { $0.paneID == pane }
                    }, detach: { pane in
                        guard herdr.detachPane(pane) else { return false }
                        activeDocumentID = nil
                        commands.focusPanel(.main)
                        return true
                    })
                }
                .clipped()
                .overlay(alignment: .trailing) {
                    if tabContentWidth > viewport.size.width + 1 {
                        Color.primary.opacity(0.12).frame(width: 1).allowsHitTesting(false)
                    }
                }
            }
            if theme.isPixel {
                panelButton("Files", symbol: "folder", tab: "files")
                panelButton("Changes", symbol: "arrow.triangle.branch", tab: "changes")
            }
            Button { commands.perform(.newTab) } label: {
                TabBarAddIcon(symbol: "terminal").frame(width: 28, height: textScale.metric(30))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Terminal Tab")
            .accessibilityLabel("New Terminal Tab")
            .disabled(!herdr.isConnected || herdr.selectedWorkspaceID == nil)
            Button { commands.newUntitledFile() } label: {
                TabBarAddIcon(symbol: "doc").frame(width: 28, height: textScale.metric(30))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Untitled File")
            .accessibilityLabel("New Untitled File")
            .disabled(explorerLocation == nil)
            allTabsMenu
        }
    }

    private func tabMenuTitle(_ title: String, id: String) -> String {
        title + (tabIsVisible(id) && !tabIsFocused(id) ? " · Visible" : "")
    }

    private var allTabsMenu: some View {
        Menu {
            if !selectedTabs.isEmpty {
                Section("Terminals") {
                    ForEach(selectedTabs) { tab in
                        Button { herdr.select(tabID: tab.tabID); activeDocumentID = nil; commands.focusPanel(.main) } label: {
                            Label(tabMenuTitle(tab.label, id: tab.tabID), systemImage: tabIsFocused(tab.tabID) ? "checkmark" : "terminal")
                        }
                        .accessibilityLabel(terminalTabAccessibilityLabel(tab) + ", " + tabAccessibilityState(tab.tabID))
                    }
                }
            }
            if window.showsSearchTab {
                Button { commands.selectTab(WorkspaceSearchModel.tabID) } label: {
                    Label(tabMenuTitle(search.title, id: WorkspaceSearchModel.tabID),
                          systemImage: tabIsFocused(WorkspaceSearchModel.tabID) ? "checkmark" : "magnifyingglass")
                }
            }
            if !documents.isEmpty {
                Section("Documents") {
                    ForEach(documents) { document in
                        Button { commands.selectTab(document.id) } label: {
                            Label(tabMenuTitle(document.tabTitle(among: documents), id: document.id) + (document.isDirty ? " • Unsaved" : ""),
                                  systemImage: tabIsFocused(document.id) ? "checkmark" : document.icon)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "chevron.down").frame(width: 24, height: textScale.metric(30))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .menuIndicator(.hidden)
        .help("All Tabs")
        .accessibilityLabel("All Tabs")
        .disabled(selectedTabs.isEmpty && documents.isEmpty && !window.showsSearchTab)
    }

    private func tabCloseButton(title: String, visible: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: textScale.tiny))
                .frame(width: 22, height: textScale.metric(30))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(visible ? 1 : 0.45)
        .help("Close \(title)")
        .accessibilityLabel("Close \(title)")
    }

    private var terminalTabsEnd: TabDropEnd {
        TabDropEnd(lastIndex: selectedTabs.count - 1, onMove: { herdr.moveTab($0, to: $1) })
    }

    private func terminalTabAccessibilityLabel(_ tab: HerdrTab) -> String {
        let marks = notifier.attentionCount(inTab: tab.tabID, snapshot: herdr.snapshot, contextID: herdr.contextID)
        var label = "Terminal: \(tab.label)"
        if marks.requests > 0 { label += ", \(marks.requests) attention requests" }
        if marks.done > 0 { label += ", \(marks.done) completed" }
        return label
    }

    private func terminalTab(_ tab: HerdrTab, index: Int) -> some View {
        HStack(spacing: 0) {
            Button {
                herdr.select(tabID: tab.tabID)
                activeDocumentID = nil
                commands.focusPanel(.main)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "terminal")
                        .font(.system(size: textScale.secondary))
                    Text(tab.label).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: textScale.base * 12)
                    let marks = notifier.attentionCount(inTab: tab.tabID, snapshot: herdr.snapshot, contextID: herdr.contextID)
                    HerdrAttentionBadge(requests: marks.requests, done: marks.done)
                }
                .font(theme.chromeFont(textScale.body))
                .foregroundStyle(theme.isPixel && !tabIsFocused(tab.tabID) ? theme.muted : Color.primary)
                .padding(.leading, 8)
                .padding(.trailing, 3)
                .frame(height: textScale.metric(30))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(terminalTabAccessibilityLabel(tab))
            .accessibilityValue(tabAccessibilityState(tab.tabID))
            .accessibilityAddTraits(tabIsFocused(tab.tabID) ? .isSelected : [])
            tabCloseButton(title: tab.label, visible: hoveredTabID == tab.tabID || tabIsFocused(tab.tabID)) { closeTerminalTab(tab) }
        }
        .modifier(EditorTabStyle(selected: tabIsFocused(tab.tabID),
                                 presence: tabBackground(nil, inMain: activeDocumentID == nil && herdr.selectedTabID == tab.tabID)))
        .fixedSize(horizontal: true, vertical: false)
        .help(tab.label)
        .onHover { hoveredTabID = $0 ? tab.tabID : nil }
        .onMiddleClick { closeTerminalTab(tab) }
        .contextMenu {
            Button("New Tab", systemImage: "plus") {
                activeDocumentID = nil
                herdr.createTab()
            }
            Button("Rename Tab…", systemImage: "pencil") {
                window.renameText = tab.label
                window.renameTarget = .tab(tab.tabID)
            }
            Divider()
            Button("Close Tab…", systemImage: "xmark", role: .destructive) { closeTerminalTab(tab) }
        }
        .tabReorder(.terminal, id: tab.tabID, index: index, drag: window.tabDrag,
                    connection: HerdrActionConnection(herdr), destinations: destinations,
                    shouldFollow: { [weak documentStore, weak window, weak destinations, weak herdr,
                                     documentRevision = documentStore.navigationRevision,
                                     panelRevision = window.navigationRevision] in
                        guard let documentStore, let window, let destinations, let herdr else { return false }
                        return documentStore.activeID == nil && window.focusedPanel == .main
                            && documentStore.navigationRevision == documentRevision
                            && window.navigationRevision == panelRevision && destinations.active === herdr
                    },
                    onMove: { herdr.moveTab($0, to: $1) })
    }

    /// A single-pane terminal tab dragged from the tab bar onto the selected tab's panes splits
    /// next to the pane under the pointer. Other drags, and tabs that cannot move, are ignored.
    private var terminalTabDrop: TerminalTabDropHandler {
        TerminalTabDropHandler(
            accepts: { [herdr, drag = window.tabDrag] in
                drag.draggedTerminalTab.map { herdr.canSplit(tabID: $0) } ?? false
            },
            drop: { [herdr, drag = window.tabDrag] paneID, edge in
                guard let tabID = drag.dropTerminalTab() else { return false }
                return herdr.splitTab(tabID, nextTo: paneID, edge: edge)
            },
            targets: { [herdr] source in
                herdr.selectedPanes.filter { herdr.canMovePane(source, nextTo: $0.paneID) }
                    .map { (id: $0.paneID, title: $0.paneID) }
            },
            movePane: { [herdr] in herdr.movePane($0, nextTo: $1, edge: $2) },
            canDetach: { [herdr] source in
                herdr.selectedPanes.count > 1 && herdr.selectedPanes.contains { $0.paneID == source }
            },
            detach: { [herdr] in herdr.detachPane($0) })
    }

    /// Asks before closing a terminal tab, or its Space when this is the last tab.
    private func closeTerminalTab(_ tab: HerdrTab) {
        commands.requestCloseTab(tab)
    }

    /// The Windows app's Performance tab: host load and agent usage, in a popover here.
    private var performanceTab: some View {
        Button { showsPerformance.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "chart.bar.xaxis").foregroundStyle(theme.accent)
                Text("Performance")
            }
            .font(theme.chromeFont(textScale.body))
            .foregroundStyle(showsPerformance ? theme.text : theme.muted)
            .padding(.horizontal, 8)
            .frame(height: textScale.metric(30))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(EditorTabStyle(selected: showsPerformance, presence: Color.clear))
        .fixedSize(horizontal: true, vertical: false)
        .help("Host performance and agent usage")
    }

    /// The Performance tab's page: it covers the panes until another tab is chosen.
    private var performancePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("PERFORMANCE")
                    .font(theme.chromeFont(typography.secondary, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(theme.accent)
                HostStatsSection(machine: explorerMachine,
                    directory: explorerLocation?.machine?.id == explorerMachine?.id ? explorerLocation?.root : nil)
                Divider()
                AgentQuotaSection(machine: explorerMachine)
            }
            .padding(16)
            .frame(maxWidth: 520, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.contentBackground)
        .overlay(Rectangle().strokeBorder(theme.ameBorderColor, lineWidth: 2))
    }

    /// Files and Changes buttons of the Windows app's tab bar: they open that view in the right sidebar.
    private func panelButton(_ title: String, symbol: String, tab: String) -> some View {
        let on = window.showsFilesSidebar && showsExplorer && ameExplorerTab == tab
        return Button {
            if on {
                window.showsFilesSidebar = false
            } else {
                showsExplorer = true
                ameExplorerTab = tab
                window.showsFilesSidebar = true
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .woolooExplorerTab, object: tab)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(theme.chromeFont(textScale.secondary))
            .foregroundStyle(on ? theme.text : theme.muted)
            .padding(.horizontal, 8)
            .frame(height: textScale.metric(24))
            .background(on ? theme.ameSelected : Color.clear,
                        in: RoundedRectangle(cornerRadius: theme.ameTabRadius > 0 ? 6 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 1)
        .help(on ? "Hide \(title)" : "Show \(title)")
        .accessibilityIdentifier("panel-button-\(tab)")
    }

    private var searchTab: some View {
        HStack(spacing: 0) {
            Button { openSearch(replace: false) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(theme.accent)
                    Text(search.title).lineLimit(1).truncationMode(.middle).frame(maxWidth: textScale.base * 12)
                }
                .font(theme.chromeFont(textScale.body))
                .padding(.leading, 8)
                .padding(.trailing, 3)
                .frame(height: textScale.metric(30))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search: \(search.title)")
            .accessibilityValue(tabAccessibilityState(WorkspaceSearchModel.tabID))
            .accessibilityAddTraits(tabIsFocused(WorkspaceSearchModel.tabID) ? .isSelected : [])
            tabCloseButton(title: search.title, visible: hoveredTabID == WorkspaceSearchModel.tabID || tabIsFocused(WorkspaceSearchModel.tabID)) { closeSearch() }
        }
        .modifier(EditorTabStyle(selected: tabIsFocused(WorkspaceSearchModel.tabID),
                                 presence: tabBackground(.search, inMain: activeDocumentID == WorkspaceSearchModel.tabID)))
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hoveredTabID = $0 ? WorkspaceSearchModel.tabID : nil }
        .help("Project Search")
        .onMiddleClick { closeSearch() }
        .onDrag { window.tabDrag.begin(.search, id: WorkspaceSearchModel.tabID) }
        .contextMenu {
            splitActions(WorkspaceSearchModel.tabID)
            Divider()
            Button("Close Search", systemImage: "xmark") { closeSearch() }
        }
    }

    private func documentTab(_ document: WorkspaceDocument, index: Int) -> some View {
        HStack(spacing: 0) {
            Button { commands.selectTab(document.id) } label: {
                HStack(spacing: 5) {
                    Image(systemName: document.icon)
                        .foregroundStyle(theme.accent)
                    Text(document.tabTitle(among: documents)).lineLimit(1).truncationMode(.middle)
                        .italic(document.isPreview).strikethrough(document.isDeletedOnDisk)
                        .frame(maxWidth: textScale.base * 12)
                    if document.isDirty { Circle().fill(theme.warning).frame(width: 5, height: 5) }
                }
                .font(theme.chromeFont(textScale.body))
                .padding(.leading, 8)
                .padding(.trailing, 3)
                .frame(height: textScale.metric(30))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Document: \(document.tabTitle(among: documents))" +
                                (document.isDirty ? ", unsaved changes" : "") +
                                (document.isPreview ? ", preview" : "") +
                                (document.isDeletedOnDisk ? ", deleted on disk" : ""))
            .accessibilityValue(tabAccessibilityState(document.id))
            .accessibilityAddTraits(tabIsFocused(document.id) ? .isSelected : [])
            .simultaneousGesture(TapGesture(count: 2).onEnded { keepDocumentOpen(document.id) })
            tabCloseButton(title: document.tabTitle(among: documents), visible: hoveredTabID == document.id || tabIsFocused(document.id)) { closeDocument(document.id) }
        }
        .modifier(EditorTabStyle(selected: tabIsFocused(document.id),
                                 presence: tabBackground(.document(document.backupID), inMain: activeDocumentID == document.id)))
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hoveredTabID = $0 ? document.id : nil }
        .help(document.isUntitled ? "\(document.title) · not saved yet"
              : "\(document.location.machineLabel) · \(document.location.workspaceLabel) · \(document.location.absolutePath(document.path))")
        .onMiddleClick { closeDocument(document.id) }
        .contextMenu { documentActions(document) }
        .tabReorder(.document, id: document.id, index: index, drag: window.tabDrag,
                    onMove: { documentStore.move($0, to: $1) })
    }

    private func terminalPane(_ pane: HerdrPane) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "terminal")
                Text(pane.paneID).fontWeight(.medium)
                Spacer(minLength: 5)
                if let error = herdr.inputError {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(theme.warning)
                        .help(error)
                }
                Text(pane.cwd ?? "")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: typography.secondary, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(height: typography.metric(26))
            .background(barBackground)
            .contentShape(Rectangle())
            .onTapGesture { herdr.selectedPaneID = pane.paneID }
            .contextMenu {
                Button("Split Right", systemImage: "rectangle.split.2x1") {
                    herdr.selectedPaneID = pane.paneID
                    herdr.splitPane("right")
                }
                Button("Split Down", systemImage: "rectangle.split.1x2") {
                    herdr.selectedPaneID = pane.paneID
                    herdr.splitPane("down")
                }
                Button("Zoom Pane", systemImage: "arrow.up.left.and.arrow.down.right") {
                    herdr.selectedPaneID = pane.paneID
                    herdr.zoomPane()
                }
                if let cwd = pane.cwd {
                    Divider()
                    Button("Copy Working Directory", systemImage: "doc.on.doc") { AppActions.copy(cwd) }
                    Button("Reveal in Finder", systemImage: "folder") { AppActions.reveal(cwd) }
                }
                Divider()
                Button("Close Pane…", systemImage: "xmark.square", role: .destructive) {
                    commands.requestClosePane(pane.paneID)
                }
            }
            Divider()
            TerminalPaneView(
                text: herdr.paneText[pane.paneID] ?? "Reading pane…",
                paneID: pane.paneID,
                shortcutMap: shortcutMap,
                onShortcut: handleShortcut,
                onPrefixChanged: { shortcutPrefixActive = $0 },
                sendText: { text, id in herdr.sendText(text, to: id) },
                sendPaste: { text, id in herdr.sendPaste(text, to: id) },
                sendKey: { key, id in herdr.sendKey(key, to: id) },
                sendMouse: { mouse, id in herdr.sendMouse(mouse, to: id) },
                setSplitRatio: { path, ratio in herdr.setSplitRatio(path: path, ratio: ratio) },
                tabDrop: terminalTabDrop
            )
            .id(pane.paneID)
        }
        .background(theme.contentBackground)
        .overlay {
            Rectangle()
                .stroke(pane.paneID == herdr.selectedPaneID ? theme.accent.opacity(0.45) : Color.clear, lineWidth: 1)
        }
    }

    private func openDocument(_ kind: WorkspaceDocumentKind, path: String, at location: WorkspaceFileLocation,
                              reveal: WorkspaceDocumentReveal? = nil,
                              commit: String? = nil, originalPath: String? = nil,
                              scope: WorkspaceDiffScope? = nil, preview: Bool = false) {
        guard canOpen(at: location) else { return }
        documentStore.open(kind, path: path, at: location, reveal: reveal, commit: commit,
                           originalPath: originalPath, scope: scope, preview: preview)
    }

    private func keepDocumentOpen(_ id: String) {
        documentStore.keepOpen(id)
    }

    /// Posted when the explorer reloads its Space, on file events here and its polls over SSH,
    /// on file events its listing skips, and after Git and file operations.
    private static let diskChanges = NotificationCenter.default.publisher(for: WorkspaceFiles.repositoryDidChange)
        .merge(with: NotificationCenter.default.publisher(for: WorkspaceFiles.filesDidChange))
        .receive(on: DispatchQueue.main)

    /// Open files may have changed on disk: at one location, or anywhere without one.
    private func checkDisk(after notification: Notification) {
        documentStore.checkDisk(at: notification.object as? String)
    }

    private var overwriteAlert: some View {
        let target = commands.overwriteTarget
        return Color.clear.alert(target.map(DocumentOverwriteChoice.title) ?? "", isPresented: Binding(
            get: { target != nil },
            // Each button, Cancel also for Escape, settles its own document.
            set: { _ in }
        ), presenting: target) { document in
            ForEach(DocumentOverwriteChoice.allCases, id: \.self) { choice in
                Button(choice.title, role: choice.role) { commands.resolveOverwrite(document.id, choice) }
            }
        } message: { _ in
            Text(DocumentOverwriteChoice.message)
        }
    }

    private func saveDocument(_ id: String) {
        commands.saveDocument(id)
    }

    private var commands: ContentCommands {
        ContentCommands(window: window, herdr: herdr, documents: documentStore, search: search,
                        explorerLocation: explorerLocation, workspaceContext: workspaceContext,
                        effects: ContentCommandEffects(reloadAppConfig: {
                            shortcutStore.reload()
                            themes.reload()
                        }, previousContext: { destinations.goBack() },
                        createWorkspace: { destinations.createSpace(on: herdr) },
                        isCurrentDestination: { [contextID = herdr.contextID] in
                            destinations.canAccessActiveDestination && destinations.active === herdr && herdr.contextID == contextID
                        }),
                        bindingLabel: { [shortcutMap] in shortcutMap.displayLabel(for: $0) })
    }

    private func openSearch(replace: Bool) {
        commands.openSearch(replace: replace)
    }

    private func closeSearch() {
        commands.closeSearch()
    }

    private func closeDocument(_ id: String, force: Bool = false) {
        commands.closeDocument(id, force: force)
    }

    @ViewBuilder
    private func spaceActions(_ workspace: HerdrWorkspace) -> some View {
        let root = herdr.snapshot.flatMap {
            WorkspaceFiles.location(snapshot: $0, workspaceID: workspace.workspaceID,
                                    session: herdr.sessionName, machine: herdr.machine)?.root
        }
        Button("New Tab in Space", systemImage: "plus") {
            herdr.select(workspaceID: workspace.workspaceID)
            activeDocumentID = nil
            herdr.createTab()
        }
        Button("Rename Space…", systemImage: "pencil") {
            window.renameText = workspace.label
            window.renameTarget = .workspace(workspace.workspaceID)
            window.renameConnection = HerdrActionConnection(herdr)
        }
        if let root {
            Divider()
            Button("Copy Path", systemImage: "doc.on.doc") { AppActions.copy(root) }
            if herdr.machine == nil {
                Button("Reveal in Finder", systemImage: "folder") { AppActions.reveal(root) }
            }
        }
        Divider()
        Button("Close Space…", systemImage: "xmark", role: .destructive) {
            window.closeTarget = .workspace(workspace.workspaceID, workspace.label)
            window.closeConnection = HerdrActionConnection(herdr)
        }
    }

    @ViewBuilder
    private func documentActions(_ document: WorkspaceDocument) -> some View {
        if document.isPreview {
            Button("Keep Open", systemImage: "pin") { keepDocumentOpen(document.id) }
            Divider()
        }
        if document.isUntitled {
            Button("Save As…", systemImage: "square.and.arrow.down") { saveDocument(document.id) }
        } else if document.kind == .file {
            Button("Save", systemImage: "square.and.arrow.down") { saveDocument(document.id) }
                .disabled(!document.canSave)
            Button("Open Changes", systemImage: "arrow.left.arrow.right") {
                commands.openRelatedDocument(.change, path: document.path, sourceID: document.backupID)
            }
        } else {
            Button("Open File", systemImage: "doc.text") {
                commands.openRelatedDocument(.file, path: document.path, sourceID: document.backupID)
            }
        }
        Divider()
        splitActions(document.id)
        if !document.isUntitled {
            Divider()
            Button("Copy Path", systemImage: "doc.on.doc") { AppActions.copy(document.location.absolutePath(document.path)) }
            Button("Copy Relative Path") { AppActions.copy(document.path) }
        }
        if document.location.isLocal && !document.isUntitled {
            Button("Reveal in Finder", systemImage: "folder") {
                AppActions.reveal(document.location.absolutePath(document.path))
            }
        }
        Divider()
        Button("Close", systemImage: "xmark") { closeDocument(document.id) }
        Button("Close Others") {
            for other in documents where other.id != document.id { closeDocument(other.id) }
        }
            .disabled(documents.count < 2)
        Button("Close All") {
            for other in documents { closeDocument(other.id) }
        }
    }

    /// Opening a document or Search tab in a panel of its own, beside the focused panel, or
    /// putting it back in the main panel.
    @ViewBuilder
    private func splitActions(_ id: String) -> some View {
        Button("Split Right", systemImage: "rectangle.split.2x1") { commands.splitTab(id, edge: .right) }
        Button("Split Down", systemImage: "rectangle.split.1x2") { commands.splitTab(id, edge: .bottom) }
        if let content = commands.panelContent(forTab: id), commands.panelLayout.contains(content) {
            Button("Show in Main Panel", systemImage: "rectangle.portrait.and.arrow.forward") {
                commands.dropTab(id, on: .main, zone: .center)
            }
        }
    }

    /// Focuses the Space already open on a worktree, or opens a new one there.
    private func openWorktree(path: String, repository: String?) {
        activeDocumentID = nil
        herdr.openWorktree(path, repository: repository)
    }

    private func focusAgent(_ agent: HerdrAgent) {
        focusPane(agent.paneID)
    }

    private func focusPane(_ paneID: String) {
        guard let pane = herdr.snapshot?.panes.first(where: { $0.paneID == paneID }) else { return }
        herdr.select(workspaceID: pane.workspaceID, tabID: pane.tabID, paneID: pane.paneID)
        activeDocumentID = nil
        notifier.acknowledge(paneID: paneID, contextID: herdr.contextID)
    }

    /// Applies navigation effects once, without waiting for any panel's asynchronous load.
    private func applyWorkspaceTransition(from old: WorkspaceContext, to new: WorkspaceContext) {
        search.currentFileIdentity = { [destinations] in
            WorkspaceContext(store: destinations.active).fileIdentity
        }
        if old.destinationID != new.destinationID {
            destinationPanels[old.destinationID] = window.focusedPanel
            window.commandStore = herdr
            followsHerdrAgentView = true
        }
        if old.destinationID != new.destinationID || old.space != new.space || documentStore.space != new.space {
            window.tabDrag.cancel()
            window.spaceDrag.cancel()
            window.commandPalette.dismiss()
            window.quickOpen.dismiss()
            showSelectedSpace()
        } else if old.fileIdentity != new.fileIdentity {
            window.quickOpen.dismiss()
        }
        search.setLocation(new.location)
    }

    private func canOpen(at location: WorkspaceFileLocation) -> Bool {
        let context = WorkspaceContext(store: destinations.active)
        return destinations.canAccessActiveDestination && destinations.active === herdr && context.space == documentStore.space
            && context.fileIdentity == location.identity
    }

    private func showSelectedSpace() {
        let space = herdr.selectedWorkspaceID.map { "\(herdr.contextID)|\($0)" }
        let legacy = herdr.machine != nil ? herdr.selectedWorkspaceID.map { "\(herdr.legacyContextID)|\($0)" } : nil
        documentStore.showSpace(space, legacySpace: legacy, machine: herdr.machine)
        if destinations.wantsTerminal {
            documentStore.activeID = nil
            window.focusedPanel = .main
        } else {
            window.focusedPanel = destinationPanels[herdr.contextID] ?? .main
        }
    }

    private func commitRename() {
        commands.commitRename()
    }

    private func cancelClose() { commands.cancelClose() }

    private func commitClose() {
        commands.commitClose()
    }

    private func handleShortcut(_ action: String) {
        if !destinations.canAccessActiveDestination, ["settings", "help", "remote_access"].contains(action) {
            window.showsSessionPicker = true
            return
        }
        if action == "previous_context" { destinations.goBack() }
        else { commands.perform(action) }
    }

    private func resizeSurface(to size: CGSize) {
        // The store picks the columns: it shrinks the text when a mirrored PC terminal is wider than this area.
        herdr.setSurfaceViewport(size, split: splitActive)
    }

    /// Shown until the session connects. A stopped server can be started from here.
    @ViewBuilder
    private var connectionState: some View {
        if managesRuntime && herdr.machine == nil && herdr.isServerStopped {
            VStack(spacing: 8) {
                Image(systemName: "power")
                    .font(.system(size: 24, weight: .light))
                Text("The \(herdr.sessionName) session is not running")
                    .font(.headline)
                Text("Start its Herdr server, or choose another session in the sidebar.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                Button {
                    let session = herdr.sessionName
                    Task { await runtime.startServer(session: session) }
                } label: {
                    if runtime.isStartingServer {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Starting Herdr…")
                        }
                    } else {
                        Text("Start Herdr")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(runtime.isStartingServer)
                .padding(.top, 4)
                if let error = runtime.serverStartError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                        .textSelection(.enabled)
                }
                Text(herdr.socketPath)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyState(herdr.errorMessage ?? "Connecting to \(herdr.sessionName) session…")
        }
    }

    private func emptyState(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "network")
                .font(.system(size: 24, weight: .light))
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Text(herdr.socketPath)
                .font(.caption.monospaced())
                .textSelection(.enabled)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Matches the EXPLORER and GITHUB headers of the files sidebar.
    private func sectionTitle(_ title: String, icon: String, tint: Color? = nil) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(theme.chromeFont(typography.secondary, weight: .semibold))
                .tracking(0.7)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if !theme.isPixel {
                Image(systemName: icon)
                    .font(.system(size: typography.secondary))
            }
        }
        .foregroundStyle(tint ?? Color.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
    }

    /// The Windows strip's heading: "AGENTS · <Space>".
    private var pixelAgentsHeading: some View {
        Text("\(theme.ameArrowOpen) AGENTS" + (selectedWorkspace.map { " · \($0.label)" } ?? ""))
            .font(theme.chromeFont(typography.secondary, weight: .semibold))
            .tracking(0.7)
            .lineLimit(1)
            .foregroundStyle(theme.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
    }

    private var agentsCompactToggle: some View {
        Button { agentsCompact.toggle() } label: {
            Text(agentsCompact ? "[+] expand" : "[-] compact")
                .font(theme.chromeFont(typography.caption))
                .foregroundStyle(theme.muted)
                .padding(.horizontal, 4)
        }
        .buttonStyle(.plain)
        .help(agentsCompact ? "Show agent details" : "Hide agent details")
    }

    /// An agent card as in the Windows strip: status square, name, machine badge, then status and detail.
    private func pixelAgentCard(_ agent: HerdrAgent, selected: Bool) -> some View {
        AgentCardRoleReader(name: agent.displayName, key: herdr.machine == nil ? nil : agent.paneID) { role in
            pixelAgentCard(agent, role: role, selected: selected)
        }
    }

    /// Which end of the line joining a commander to its partner this card draws; nil without both in its tab.
    private func pairEnd(_ agent: HerdrAgent) -> AgentPairBracket.End? {
        let own = AgentCardRole(agent.displayName).label
        guard own != "Agent" else { return nil }
        let other = own == "Commander" ? "Second commander" : "Commander"
        let paired = herdr.snapshot?.agents.contains {
            $0.tabID == agent.tabID && AgentCardRole($0.displayName).label == other
        } == true
        return paired ? (own == "Commander" ? .top : .bottom) : nil
    }

    private func pixelAgentCard(_ agent: HerdrAgent, role: AgentCardRole, selected: Bool) -> some View {
        let working = agent.agentStatus == "working"
        let end = pairEnd(agent)
        return HStack(spacing: 8) {
            AgentSpriteView(agentName: agent.displayName, alternateKey: agent.paneID, isLocal: herdr.machine == nil, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(role.title)
                        .font(theme.chromeFont(typography.body, weight: .semibold))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    Text(herdr.machine == nil ? "MAC" : "PC")
                        .font(theme.chromeFont(typography.caption, weight: .semibold))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 3)
                        .overlay(Rectangle().strokeBorder(theme.accent.opacity(0.6), lineWidth: 1))
                }
                if !agentsCompact {
                    Text("\(role.label) \(agent.displayStatus.capitalized)")
                        .font(theme.chromeFont(typography.secondary))
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .sidebarRow(selected: selected, height: agentsCompact ? 28 : 44)
        .overlay(Rectangle().strokeBorder(theme.ameBorderColor, lineWidth: selected || working ? 0 : 1))
        .overlay(Rectangle().strokeBorder(Color.orange, lineWidth: selected || working ? 2 : 0))
        .padding(.trailing, end == nil ? 0 : AgentPairBracket.width)
        .overlay(alignment: .trailing) {
            if let end {
                AgentPairBracket(end: end)
                    .stroke(theme.muted, lineWidth: 1)
                    .frame(width: AgentPairBracket.width)
            }
        }
    }

    private func agentLocation(_ agent: HerdrAgent) -> String {
        let workspace = herdr.snapshot?.workspaces.first { $0.workspaceID == agent.workspaceID }?.label
            ?? agent.workspaceID ?? "Space"
        let tab = herdr.snapshot?.tabs.first { $0.tabID == agent.tabID }?.label
        return tab.map { "\(workspace) · \($0)" } ?? workspace
    }

    private func agentTooltip(_ agent: HerdrAgent) -> String {
        var lines = [agent.displayName, agentLocation(agent), agent.displayStatus]
        if let detail = agent.detail { lines.append(detail) }
        return lines.joined(separator: "\n")
    }
}

extension View {
    func sidebarRow(selected: Bool, height: CGFloat = 27, horizontal: CGFloat = 8) -> some View {
        modifier(SidebarRowModifier(selected: selected, height: height, horizontal: horizontal))
    }
}

private struct SidebarRowModifier: ViewModifier {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let selected: Bool
    /// Height at 11 pt text; grows with the interface text size.
    let height: CGFloat
    var horizontal: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, horizontal)
            .frame(minHeight: typography.metric(height))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? (theme.isPixel ? theme.ameSelected : Color.primary.opacity(0.08)) : Color.clear,
                in: RoundedRectangle(cornerRadius: theme.isPixel ? 0 : 4)
            )
            .overlay {
                if theme.isPixel && selected {
                    Rectangle().strokeBorder(theme.accent, lineWidth: 2)
                }
            }
            // Plain buttons only hit-test drawn pixels; make the whole row clickable.
            .contentShape(Rectangle())
    }
}

/// Dim the whole window when another app or window is active, keeping live output readable.
/// Observe activity here so focus changes do not invalidate the terminal/editor hierarchy.
private struct InactiveWindowOverlay: View {
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("DimInactiveWindows") private var dimsInactiveWindows = true
    let background: Color

    var body: some View {
        background
            .opacity(dimsInactiveWindows && activeState == .inactive ? 0.35 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: activeState)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

enum AppActions {
    static func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    static func reveal(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}

private struct SidebarResizeHandle: View {
    @Environment(\.woolooTypography) private var typography
    @Binding var width: Double
    let defaultWidth: Double
    /// The side of the window the sidebar sits on; dragging away from it widens the sidebar.
    let edge: HorizontalEdge
    let range: ClosedRange<Double>

    @State private var dragStartWidth: Double?

    var body: some View {
        Divider()
            .overlay {
                // An AppKit view, so the resize cursor wins over the hosting view's arrow and the
                // neighbouring text views' I-beam; SwiftUI's onHover with NSCursor.push loses to both.
                ResizeHandleArea(
                    onDrag: { translation in
                        let start = dragStartWidth ?? width
                        dragStartWidth = start
                        let delta = edge == .leading ? translation : -translation
                        width = min(max(start + delta, range.lowerBound), range.upperBound)
                    },
                    onDragEnd: { dragStartWidth = nil },
                    onReset: { width = defaultWidth }
                )
                .frame(width: 9)
            }
            .zIndex(1)
            .onChange(of: range) { _, range in
                width = min(max(width, range.lowerBound), range.upperBound)
            }
    }
}

/// A resize handle as an AppKit view, so its cursor wins over the hosting view's arrow and the
/// neighbouring text views' I-beam. `vertical` handles resize heights.
struct ResizeHandleArea: NSViewRepresentable {
    var vertical = false
    var tooltip = "Drag to resize · double-click to reset"
    let onDrag: (Double) -> Void
    let onDragEnd: () -> Void
    let onReset: () -> Void

    func makeNSView(context: Context) -> ResizeHandleView {
        let view = ResizeHandleView()
        view.toolTip = tooltip
        return view
    }

    func updateNSView(_ view: ResizeHandleView, context: Context) {
        view.vertical = vertical
        view.toolTip = tooltip
        view.onDrag = onDrag
        view.onDragEnd = onDragEnd
        view.onReset = onReset
    }
}

final class ResizeHandleView: NSView {
    /// Resizes heights: dragging down is positive.
    var vertical = false {
        didSet { if vertical != oldValue { window?.invalidateCursorRects(for: self) } }
    }
    var onDrag: (Double) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    var onReset: () -> Void = {}
    private var dragStart: CGFloat?
    private var cursorTrackingArea: NSTrackingArea?
    private var cursor: NSCursor { vertical ? .resizeUpDown : .resizeLeftRight }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        cursorTrackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        cursor.set()
    }

    /// Window coordinates grow upwards; heights grow as the pointer goes down.
    private func position(_ event: NSEvent) -> CGFloat {
        vertical ? -event.locationInWindow.y : event.locationInWindow.x
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            dragStart = nil
            onReset()
        } else {
            dragStart = position(event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        // The pointer leaves the handle while the view catches up; keep the cursor until mouse up.
        cursor.set()
        onDrag(position(event) - dragStart)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        onDragEnd()
    }
}

/// A Space's or agent's state as Herdr's sidebar draws it: a dot while working, blocked or
/// finished and unseen, a ring once seen. Herdr marks panes seen when their tab is focused,
/// which selecting a Space, tab or pane here does.
struct AgentStatusDot: View {
    let status: String?
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        let color = theme.agentStatus(status)
        if theme.isPixel {
            // Square marks for Ame, tall bars for Mint Bot, as in the Windows app.
            Rectangle().fill(color)
                .frame(width: theme.id == "mint" ? 4 : 7, height: theme.id == "mint" ? 12 : 7)
        } else {
            Group {
                switch WoolooTheme.agentStatusMark(status) {
                case .dot: Circle().fill(color)
                case .ring: Circle().strokeBorder(color, lineWidth: 1.25)
                case .faint: Circle().fill(color).padding(1.5)
                }
            }
            .frame(width: 6, height: 6)
        }
    }
}

/// Keep window-focus observation outside the terminal hierarchy, like the inactive overlay.
private struct TerminalHostObserver: View {
    @Environment(\.controlActiveState) private var activeState
    let store: HerdrStore
    let theme: WoolooTheme

    var body: some View {
        Color.clear
            .onChange(of: theme, initial: true) { _, theme in
                store.updateTerminalHost(theme: theme, focused: activeState == .key)
            }
            .onChange(of: activeState) { _, state in
                store.updateTerminalHost(theme: theme, focused: state == .key)
            }
    }
}

/// Split mode: a compact layout for a window tiled beside another app, which squashes the usual
/// three columns. It shows only the commander terminal and a narrow Spaces list.
enum SplitMode {
    /// UserDefaults key (in the app's own domain) holding a `Preference` raw value.
    static let defaultsKey = "splitMode"
    /// How narrow the window may get while Split mode is allowed.
    static let minimumWidth: CGFloat = 420

    enum Preference: String, CaseIterable {
        case auto, on, off

        var title: String {
            switch self {
            case .auto: "Auto"
            case .on: "On"
            case .off: "Off"
            }
        }

        func isActive(auto: Bool) -> Bool {
            switch self {
            case .auto: auto
            case .on: true
            case .off: false
            }
        }
    }

    /// Auto mode engages below this window width, or when the window covers about half its screen.
    static let engageWidth: CGFloat = 900
    static let engageScreenShare: CGFloat = 0.55
    /// ...and lets go only once the window is clearly bigger again, so it does not flicker at the edge.
    static let releaseWidth: CGFloat = 960
    static let releaseScreenShare: CGFloat = 0.6

    static func autoEngaged(current: Bool, windowWidth: CGFloat, screenWidth: CGFloat) -> Bool {
        let share = screenWidth > 0 ? windowWidth / screenWidth : 1
        if current { return !(windowWidth >= releaseWidth && share > releaseScreenShare) }
        return windowWidth < engageWidth || share <= engageScreenShare
    }
}

extension Notification.Name {
    /// Turns Split mode on or off in the front window (View > Toggle Split Mode).
    static let toggleSplitMode = Notification.Name("wooloo.toggleSplitMode")
}

/// The window a ContentView lives in, for the menu item to find out whether it is the one in front.
final class SplitWindowBox {
    weak var window: NSWindow?
}

/// Reports the window's width and its screen's usable width whenever either changes.
struct SplitModeObserver: NSViewRepresentable {
    let box: SplitWindowBox
    let onChange: (_ windowWidth: CGFloat, _ screenWidth: CGFloat) -> Void

    func makeNSView(context: Context) -> ObserverView { ObserverView() }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.box = box
        view.onChange = onChange
        view.report()
    }

    static func dismantleNSView(_ view: ObserverView, coordinator: ()) { view.stopObserving() }

    final class ObserverView: NSView {
        var box: SplitWindowBox?
        var onChange: ((CGFloat, CGFloat) -> Void)?

        override func viewDidMoveToWindow() {
            stopObserving()
            guard let window else { return }
            box?.window = window
            for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                         NSWindow.didChangeScreenNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: window)
            }
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        func stopObserving() { NotificationCenter.default.removeObserver(self) }

        @objc private func windowChanged(_ note: Notification) {
            // Resize notifications arrive while SwiftUI is laying out; state changes wait for the next turn.
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        func report() {
            guard let window else { return }
            box?.window = window
            let screenWidth = window.screen?.visibleFrame.width ?? 0
            onChange?(window.frame.width, screenWidth)
        }
    }
}
