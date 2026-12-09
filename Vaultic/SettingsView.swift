import SwiftUI

#if os(iOS)
import MessageUI
import UIKit
#endif

import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    /// Opens the App Store review form for the "Rate Autheris" row. Cross-platform,
    /// so the Mac preferences window uses the same row with no branch.
    @Environment(\.openURL) private var openURL
    @ObservedObject var dataStore: OTPDataStore

    /// How this view is being shown.
    ///
    /// The settings themselves are identical either way; only the container differs.
    /// Defaulted so the existing sheet call sites are unchanged.
    var presentation: Presentation = .sheet
    /// The page to open on, such as Folders when Home turns them on. `nil` opens the list.
    var initialPage: SettingsPage? = nil

    /// The two containers this screen can be drawn in.
    enum Presentation {
        /// A list of pages in a sheet, opened side by side on iPad — what iPhone and
        /// iPad use.
        case sheet
        /// The same settings distributed across tabs, in the Mac preferences window.
        case preferences
    }
    @AppStorage("enablePrivacyBlur") private var enablePrivacyBlur = true
    @AppStorage("hideCodesInAppSwitcher") private var hideCodesInAppSwitcher = true
    @AppStorage("hideCodesWhenScreenCaptured") private var hideCodesWhenScreenCaptured = true
    @AppStorage(AppLockEnabledKey) private var enableAppLock = false
    /// Same key the logo lookup reads, so the switch and the network request cannot
    /// drift apart.
    @AppStorage(AppPreferences.fetchIssuerLogosKey) private var fetchIssuerLogos = AppPreferences.fetchIssuerLogosDefault
    @AppStorage(AppPreferences.sendCodesToWatchKey) private var sendCodesToWatch = AppPreferences.sendCodesToWatchDefault
    @AppStorage("accentTheme") private var accentThemeRaw = ""
    @AppStorage("appearanceMode") private var appearanceModeRaw = AppearanceMode.system.rawValue
    @AppStorage(TokenOrganizationStore.enabledKey) private var foldersEnabled = false
    /// Same key `OTPDataStore` owns, so the toggle and the sync engine cannot drift.
    @AppStorage(OTPDataStore.syncEnabledKey) private var isICloudSyncEnabled = false

    /// The open page. `nil` shows the list of pages on iPhone.
    @State private var selectedPage: SettingsPage?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @State private var showingTeardownDialog = false
    @State private var showingDeleteCloudDataDialog = false
    @State private var syncErrorMessage: String?
    @State private var showingSyncError = false

    @State private var showingBackupView = false
    /// The open transfer sheet and the link it shows.
    ///
    /// The link is built once as the sheet opens rather than on every redraw of
    /// this screen — it encodes and compresses the whole vault. The sheet is
    /// presented *from* this value (`sheet(item:)`), so its first frame always has
    /// the link: presenting from a flag set alongside it let SwiftUI draw the
    /// sheet before the link arrived, and "too large" flashed up first. SwiftUI
    /// sets it back to `nil` when the sheet closes, which drops the link — it
    /// holds every secret.
    @State private var transferSheet: TransferSheet?
    @State private var showingImporter = false
    @State private var importMessage: (title: String, body: String)?
    /// Whether the import behind `importMessage` earns a review ask once its
    /// alert is dismissed. See `ReviewPromptPolicy.importEarnsAsk`.
    @State private var importEarnedReviewAsk = false
    @State private var showingChangelog = false
    @State private var showingRecentlyDeleted = false
    @State private var showingSupportMail = false
    @State private var supportTo = "support@autheris.app"
    @State private var supportSubject = "Support Request from Autheris User"
    @State private var supportBody = SupportMailData.troubleshootingTemplate()
    @State private var showingSupportError = false
    /// The diagnostics file being offered, and any failure to build it.
    @State private var diagnosticsShareURL: URL?
    @State private var showingDiagnosticsShare = false
    @State private var diagnosticsErrorMessage: String?
    @State private var showingDiagnosticsError = false
    @State private var showingAppLockUnavailable = false
    @State private var showingAppLockMoveFailed = false
    @State private var showingAppLockPasscodeWarning = false
    @State private var supportErrorMessage = ""

    private var appMarketingVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "—"
    }
    
    private var appBuildNumber: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "—"
    }

    /// Intercepts the toggle so turning sync *off* can ask how to tear down first,
    /// rather than silently discarding the user's iCloud copy.
    private var syncToggleBinding: Binding<Bool> {
        Binding(
            get: { isICloudSyncEnabled },
            set: { newValue in
                if newValue {
                    isICloudSyncEnabled = true
                    dataStore.setSyncEnabled(true)
                    // Only here, where the user turned it on: the app can flip
                    // the stored value itself, which must not count.
                    ReviewPrompt.momentFinished(codeCount: dataStore.codes.count)
                } else {
                    showingTeardownDialog = true
                }
            }
        )
    }

    private var statusTint: Color {
        switch dataStore.syncStatus {
        case .synced: return .green
        case .syncing: return .secondary
        case .disabled: return .secondary
        case .waitingForNetwork: return .orange
        case .accountUnavailable: return .orange
        case .unavailable: return .red
        case .failed: return .red
        }
    }

    // `body` is split across four properties, in modifier order, because as
    // one expression it was too long for the compiler to type-check in time
    // (Xcode 26 gives up on it). Nothing here changes what the screen does.
    var body: some View {
        contentWithSheets
        .confirmationDialog(
            "Turn off iCloud Sync?",
            isPresented: $showingTeardownDialog,
            titleVisibility: .visible
        ) {
            Button("Keep Tokens on This Device") {
                isICloudSyncEnabled = false
                dataStore.setSyncEnabled(false)
            }
            Button("Delete Tokens from iCloud", role: .destructive) {
                Task { await teardown(deleteCloudData: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            // Deleting the iCloud copy does not reach into other devices: each one
            // with sync still on holds its own copy and uploads it again at its
            // next sync. So the dialog says what to do first, rather than
            // promising a removal it cannot make.
            Text("Tokens stay on this device either way. Before deleting from iCloud, turn off iCloud Sync on your other devices — any device that still has it on will upload its tokens again.")
        }
        .confirmationDialog(
            "Delete Tokens from iCloud?",
            isPresented: $showingDeleteCloudDataDialog,
            titleVisibility: .visible
        ) {
            Button("Delete from iCloud", role: .destructive) {
                Task { await teardown(deleteCloudData: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes your tokens from iCloud — including data saved by earlier versions of Autheris — then turns sync off. Tokens on this device are kept. Turn off iCloud Sync on your other devices first: any device that still has it on will upload its tokens again.")
        }
        .alert(
            "iCloud Sync",
            isPresented: $showingSyncError
        ) {
            Button("OK", role: .cancel) { syncErrorMessage = nil }
        } message: {
            Text(syncErrorMessage ?? "")
        }
    }

    /// `contentWithAlerts` with the sheets.
    private var contentWithSheets: some View {
        contentWithAlerts
        .sheet(isPresented: $showingBackupView) {
            BackupView(dataStore: dataStore)
        }
        .sheet(item: $transferSheet) { sheet in
            if let link = sheet.link {
                QRCodeView(link: link, title: "Export Tokens")
            } else {
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 50))
                        .foregroundStyle(.orange)
                    
                    Text("Unable to Generate QR Code")
                        .font(.headline)
                    
                    Text(transferUnavailableReason)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    
                    Button("Dismiss") {
                        transferSheet = nil
                    }
                    .padding(.top, 20)
                }
                .padding()
            }
        }
        .sheet(isPresented: $showingChangelog) {
            ChangelogView()
        }
        .sheet(isPresented: $showingRecentlyDeleted) {
            RecentlyDeletedView(dataStore: dataStore)
        }
        .sheet(isPresented: $showingSupportMail) {
            SupportMailComposer(
                to: supportTo,
                subject: supportSubject,
                messageBody: supportBody
            )
        }
        .platformShareSheet(isPresented: $showingDiagnosticsShare,
                            items: diagnosticsShareURL.map { [$0] } ?? [])
    }

    /// `trackedContent` with the alerts, the iCloud refresh and the importer.
    private var contentWithAlerts: some View {
        trackedContent
        // Shared by both containers, so it is attached outside the branch: the
        // Help tab can trigger the same support error as the iPhone's Help section.
        .alert(
            "Support Email",
            isPresented: $showingSupportError
        ) {
            Button("OK", role: .cancel) { showingSupportError = false }
        } message: {
            Text(supportErrorMessage)
        }
        .alert(
            "Export Diagnostics",
            isPresented: $showingDiagnosticsError
        ) {
            Button("OK", role: .cancel) { diagnosticsErrorMessage = nil }
        } message: {
            Text(diagnosticsErrorMessage ?? "")
        }
        .alert("App Lock Unavailable", isPresented: $showingAppLockUnavailable) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("App Lock needs a passcode or password on this device to unlock Autheris. Set one up, then turn App Lock on again.")
        }
        .alert("Turn On App Lock?", isPresented: $showingAppLockPasscodeWarning) {
            Button("Turn On") { Task { await switchAppLock(on: true) } }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("App Lock keeps your codes in a form that needs your passcode. If you remove your device passcode, Autheris can't read your codes until you set a passcode again. If you plan to turn off your passcode or Face ID, turn App Lock off first.")
        }
        .alert("App Lock Unchanged", isPresented: $showingAppLockMoveFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Your codes couldn't be moved to the new protection, so App Lock is as it was. Try again.")
        }
        .task {
            // Re-check the iCloud account each time Settings opens, so a user who
            // signed in while the app was running sees the toggle enabled.
            await dataStore.refreshSyncAvailability()
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.json, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleImportedFile(result)
        }
        .alert(
            Text(importMessage?.title ?? "Import"),
            isPresented: Binding(
                get: { importMessage != nil },
                set: { if !$0 { dismissImportMessage() } }
            ),
            presenting: importMessage
        ) { _ in
            Button("OK") { dismissImportMessage() }
        } message: { message in
            Text(message.body)
        }
    }

    /// The screen for this platform, with the change tracking that earns the
    /// review ask.
    private var trackedContent: some View {
        Group {
            #if os(macOS)
            if presentation == .preferences {
                macPreferencesBody
            } else {
                sheetBody
            }
            #else
            sheetBody
            #endif
        }
        // A change to any setting on this screen is what earns the review ask —
        // see `ReviewPrompt.momentFinished`.
        //
        // `onChange` does not fire for the values already present when the screen
        // appears, so opening Settings is never itself "doing something", and
        // flipping a toggle back and forth counts as the two changes it is.
        //
        // The iCloud sync toggle is deliberately absent from this list: it is a
        // flow with its own dialogs rather than a plain preference, and the app
        // itself can flip it when the account changes — which would be the app
        // counting its own housekeeping as a user action.
        .onChange(of: enablePrivacyBlur) { _, _ in settingsDidChange() }
        .onChange(of: hideCodesInAppSwitcher) { _, _ in settingsDidChange() }
        .onChange(of: hideCodesWhenScreenCaptured) { _, _ in settingsDidChange() }
        .onChange(of: enableAppLock) { _, _ in settingsDidChange() }
        .onChange(of: accentThemeRaw) { _, _ in settingsDidChange() }
    }

    @ViewBuilder
    private var syncStatusRow: some View {
        // The delete can take several seconds — it waits for any sync already
        // running — so it says so rather than leaving the screen looking idle.
        if dataStore.isDeletingCloudData {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Deleting from iCloud…")
                    .font(.subheadline.weight(.medium))
            }
        } else {
            syncStatusDetails
        }
    }

    @ViewBuilder
    private var syncStatusDetails: some View {
        HStack(spacing: 10) {
            if dataStore.syncStatus.isBusy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: dataStore.syncStatus.systemImage)
                    .foregroundStyle(statusTint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(dataStore.syncStatus.title)
                    .font(.subheadline.weight(.medium))
                if let detail = dataStore.syncStatus.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if dataStore.syncStatus.allowsRetry {
                Button("Retry") {
                    Task { await dataStore.syncNow() }
                }
                .font(.caption.weight(.semibold))
            }
        }
    }

    /// Leaving sync off is the safe outcome if the cloud delete fails, so the
    /// error is surfaced and the toggle stays where it was.
    private func teardown(deleteCloudData: Bool) async {
        do {
            try await dataStore.disableSync(deleteCloudData: deleteCloudData)
            isICloudSyncEnabled = false
        } catch {
            syncErrorMessage = error.localizedDescription
            showingSyncError = true
        }
    }

    private func handleImportedFile(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let didStartAccessing = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let data = try Data(contentsOf: url)
                let tokens = try ExternalImportParser.parse(data: data)
                guard case .imported(let added, _) = dataStore.addCodes(tokens) else {
                    importMessage = (String(localized: "Codes Unavailable"), OTPDataStore.vaultUnavailableMessage)
                    return
                }

                guard added > 0 else {
                    importMessage = (
                        String(localized: "No New Tokens"),
                        String(localized: "All tokens in this file are already in Autheris.")
                    )
                    return
                }

                importEarnedReviewAsk = ReviewPromptPolicy.importEarnsAsk(added: added)
                importMessage = (
                    String(localized: "Import Complete"),
                    String(localized: "Added \(added) tokens to Autheris.")
                )
            } catch {
                importMessage = (String(localized: "Import Failed"), error.localizedDescription)
            }

        case .failure(let error):
            importMessage = (String(localized: "Import Failed"), error.localizedDescription)
        }
    }

    /// Called by any change to a setting on this screen.
    ///
    /// `ReviewPrompt` owns the rules and records the ask; this only reports that
    /// something changed, which is one of the moments that earns an ask.
    private func settingsDidChange() {
        ReviewPrompt.momentFinished(codeCount: dataStore.codes.count)
    }

    /// Clears the import result, asking for a review if the import earned it —
    /// now, as the alert goes, rather than on top of it.
    private func dismissImportMessage() {
        importMessage = nil
        if importEarnedReviewAsk {
            importEarnedReviewAsk = false
            ReviewPrompt.momentFinished(codeCount: dataStore.codes.count)
        }
    }

    /// Writes a `DiagnosticsReport` to a temporary file and offers it through the
    /// system share sheet. Nothing is uploaded by the app itself: the person
    /// decides where the file goes.
    private func exportDiagnostics() {
        let folders = TokenOrganizationStore(defaults: .standard)
        let report = DiagnosticsReport.make(
            codes: dataStore.codes,
            appVersion: appMarketingVersion,
            appBuild: appBuildNumber,
            osName: PlatformApplication.osName,
            osVersion: PlatformApplication.osVersion,
            deviceModel: PlatformApplication.deviceModel,
            locale: Locale.current.identifier,
            syncEnabled: dataStore.isSyncEnabled,
            syncStatus: dataStore.syncStatus,
            folderCount: foldersEnabled ? folders.organization.folders.count : nil,
            settings: DiagnosticsReport.Settings(
                appLock: enableAppLock,
                fetchIssuerLogos: fetchIssuerLogos,
                privacyBlur: enablePrivacyBlur,
                hideInAppSwitcher: hideCodesInAppSwitcher,
                hideWhenScreenCaptured: hideCodesWhenScreenCaptured,
                foldersEnabled: foldersEnabled,
                appearance: appearanceModeRaw,
                accentTheme: accentThemeRaw,
                sendCodesToWatch: sendCodesToWatch
            )
        )

        do {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(DiagnosticsReport.suggestedFileName)
            try report.encodedJSON().write(to: url, options: .atomic)
            diagnosticsShareURL = url
            showingDiagnosticsShare = true
        } catch {
            diagnosticsErrorMessage = String(localized: "Couldn't create the diagnostics file.")
            showingDiagnosticsError = true
        }
    }

    private func presentSupportEmail() {
        supportTo = "support@autheris.app"
        supportSubject = "Support Request from Autheris User"
        supportBody = SupportMailData.troubleshootingTemplate()

        if PlatformApplication.hasInAppMailComposer {
            showingSupportMail = true
            return
        }

        // Fallback: hand the draft to the user's own mail client via mailto:.
        // On the Mac this is the only path, and the better one.
        guard let url = SupportMailData.mailtoURL(to: supportTo, subject: supportSubject, body: supportBody) else {
            supportErrorMessage = String(localized: "Unable to open Mail. Please email \(supportTo) with subject \"\(supportSubject)\".")
            showingSupportError = true
            return
        }

        PlatformApplication.openMail(url)
    }
    // MARK: - Containers

    /// The iOS and iPad container: a short list of pages, each opening on its own.
    ///
    /// A split view, so iPad shows the list as a sidebar beside the open page and
    /// iPhone pushes the page. Each page is built from the same sections the Mac
    /// shows in its tabs, so every setting still lives in exactly one place.
    private var sheetBody: some View {
        NavigationSplitView {
            settingsSidebar
        } detail: {
            // A stack of its own, so Recently Deleted can push inside the Data page.
            NavigationStack {
                if let selectedPage {
                    settingsPage(selectedPage)
                } else {
                    ContentUnavailableView("Settings", systemImage: "gearshape")
                }
            }
        }
        #if os(iOS)
        // Side by side there is room for a page from the start, as in the system
        // Settings app. On iPhone nothing is chosen, so the list shows first.
        .onAppear {
            if let initialPage {
                selectedPage = initialPage
            } else if horizontalSizeClass == .regular, selectedPage == nil {
                selectedPage = .privacy
            }
        }
        // A page-sized sheet on iPad, so the sidebar and the page both have room.
        .presentationSizing(.page)
        #endif
        // A macOS sheet carries no size of its own.
        .platformSheetSize(minWidth: 520, minHeight: 640)
    }

    /// The top level: the app, then the pages in three groups.
    private var settingsSidebar: some View {
        List(selection: $selectedPage) {
            appHeaderSection

            Section {
                pageRow(.privacy)
                pageRow(.sync, value: isICloudSyncEnabled ? "On" : "Off")
                pageRow(.appearance, value: accentThemeName)
                pageRow(.organize, value: foldersEnabled ? "On" : "Off")
            }

            Section {
                pageRow(.data)
                pageRow(.help)
            }
        }
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .platformSheetTrailing) {
                Button("Done") {
                    dismiss()
                }
            }
        }
    }

    /// A row that opens `page`, with its icon tile and, where it helps, the
    /// page's current state at the trailing edge.
    private func pageRow(_ page: SettingsPage, value: LocalizedStringKey? = nil) -> some View {
        NavigationLink(value: page) {
            LabeledContent {
                if let value {
                    Text(value)
                }
            } label: {
                Label {
                    Text(page.title)
                } icon: {
                    SettingsRowIcon(systemImage: page.systemImage, tint: page.tint)
                }
            }
        }
    }

    private var accentThemeName: LocalizedStringKey {
        AccentTheme(rawValue: accentThemeRaw)?.displayName ?? "Default"
    }

    /// One page: its sections, under the page's title.
    @ViewBuilder
    private func settingsPage(_ page: SettingsPage) -> some View {
        // Folders has a list and sheets of its own, so it is shown as it is.
        if page == .organize {
            FoldersSettingsView()
        } else {
            List {
                switch page {
                case .privacy:
                    privacySettingsSection
                case .sync:
                    syncSettingsSection
                case .appearance:
                    appearanceSettingsSection
                case .organize:
                    EmptyView()
                case .data:
                    dataSettingsSection
                case .help:
                    helpSettingsSection
                    aboutSettingsSection
                }
            }
            .navigationTitle(page.title)
            .inlineNavigationTitle()
        }
    }

    /// Whether a section names its group in a header. A page already does that in
    /// its title, so only the Mac tabs, which hold more than one group, need it.
    private var showsGroupHeaders: Bool {
        presentation == .preferences
    }

    #if os(macOS)
    /// The Mac container: the same settings as a real preferences window.
    ///
    /// The window, its title and its toolbar all come from the `Settings` scene —
    /// macOS turns a `TabView` of `Label` tab items into the standard preferences
    /// toolbar — so this only has to say which sections go where. The iOS app-header
    /// section is deliberately absent: the window title and the version rows say the
    /// same thing, and a logo badge in a preferences pane is a phone idiom.
    private var macPreferencesBody: some View {
        TabView {
            Form {
                appearanceSettingsSection
                aboutSettingsSection
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                privacySettingsSection
            }
            .formStyle(.grouped)
            .tabItem { Label("Privacy", systemImage: "hand.raised") }

            Form {
                syncSettingsSection
            }
            .formStyle(.grouped)
            .tabItem { Label("iCloud", systemImage: "icloud") }

            // Folders keeps its own list and sheets, so it is shown as it is, not in a Form.
            FoldersSettingsView()
                .tabItem { Label("Folders", systemImage: "folder") }

            Form {
                dataSettingsSection
            }
            .formStyle(.grouped)
            .tabItem { Label("Data", systemImage: "externaldrive") }

            Form {
                helpSettingsSection
            }
            .formStyle(.grouped)
            .tabItem { Label("Help", systemImage: "questionmark.circle") }
        }
        .frame(width: 620, height: 520)
    }
    #endif

    // MARK: - Sections
    //
    // Written once and composed by both containers: the iOS/iPad pages each show
    // one group, and the Mac preferences window distributes them across tabs. Every
    // setting therefore lives in exactly one place.

    @ViewBuilder
    private var appHeaderSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    Image("Logo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 54, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        // Keeps the logo's edge visible on a light card, where its white tile blends in.
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(.secondary.opacity(0.25), lineWidth: 0.5)
                        )

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Autheris")
                            .font(.title3.weight(.semibold))
                        Text("Version \(appMarketingVersion) (\(appBuildNumber))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()
                }

                Text("Listed in awesome-privacy's 2-Factor Authentication section, alongside Aegis and 2FAS.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var privacySettingsSection: some View {
        #if os(macOS)
        Section {
            privacyScreenToggles
            appLockToggle
            fetchLogosToggle
        } header: {
            if showsGroupHeaders {
                Text("Privacy")
            }
        } footer: {
            // A Mac preferences window is narrower and its tab is short, so a
            // per-switch list reads as a wall of text. The switch labels carry the
            // meaning already; this says what they add up to.
            VStack(alignment: .leading, spacing: 8) {
                Text("Codes are hidden whenever Autheris isn't the frontmost app, and while the screen is being recorded or mirrored. App Lock re-locks 30 seconds after you leave Autheris or lock your Mac. With App Lock on, your codes are also stored so that macOS itself asks for Touch ID or your password before they can be read.")
                fetchLogosFooter
            }
            .settingsFooterStyle()
        }
        #else
        // One group per decision, each explained right under its switches rather
        // than in one long footer below all of them.
        Section {
            privacyScreenToggles
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("• **Blur when backgrounded**: Automatically blurs the app when you switch to another app or go to the home screen.")
                Text("• **Hide codes in app switcher**: Shows a privacy screen instead of your OTP codes when using the app switcher.")
                Text("• **Hide codes while recording or mirroring**: Shows a privacy screen while the screen is being recorded or sent to another display.")
            }
            .settingsFooterStyle()
        }

        Section {
            appLockToggle
        } footer: {
            Text("Locks Autheris when opened, or when you return after 30 seconds in the background.")
                .settingsFooterStyle()
        }

        // The one switch here that reaches the network, so its footer says exactly
        // what it does rather than leaving it to the label.
        Section {
            fetchLogosToggle
        } footer: {
            fetchLogosFooter
                .settingsFooterStyle()
        }

        // Also leaves the device: to the user's own watch. Only an iPhone can pair one.
        if WatchTokenRelay.deviceCanPairWatch {
            Section {
                Toggle("Send codes to Apple Watch", isOn: $sendCodesToWatch)
                    .platformAccentToggle()
            } footer: {
                Text("**Send codes to Apple Watch** copies your codes, setup keys included, to Autheris on your paired Apple Watch so it can show them. Turned off, they are removed from the watch.")
                    .settingsFooterStyle()
            }
        }
        #endif
    }

    @ViewBuilder
    private var privacyScreenToggles: some View {
        Toggle("Blur when backgrounded", isOn: $enablePrivacyBlur)
            .platformAccentToggle()
        Toggle("Hide codes in app switcher", isOn: $hideCodesInAppSwitcher)
            .platformAccentToggle()
        Toggle("Hide codes while recording or mirroring", isOn: $hideCodesWhenScreenCaptured)
            .platformAccentToggle()
    }

    private var appLockToggle: some View {
        Toggle(appLockToggleLabel, isOn: appLockToggleBinding)
            .platformAccentToggle()
    }

    private var fetchLogosToggle: some View {
        Toggle("Fetch service logos", isOn: $fetchIssuerLogos)
            .platformAccentToggle()
    }

    private var fetchLogosFooter: some View {
        Text("**Fetch service logos** looks each service's icon up by name at logo.dev, which tells that logo service which brands you have. Turned off, nothing new is looked up and any service without a saved icon shows its letter.")
    }

    /// Turning App Lock on takes effect straight away; turning it off asks for
    /// authentication first, so a phone unlocked moments ago can't be stripped of it.
    ///
    /// It only turns on when the device can authenticate its owner. Without a
    /// passcode the lock screen would have nothing to ask for.
    private var appLockToggleBinding: Binding<Bool> {
        Binding(
            get: { enableAppLock },
            set: { newValue in
                guard !newValue else {
                    if AppLockManager.canLock() {
                        showingAppLockPasscodeWarning = true
                    } else {
                        showingAppLockUnavailable = true
                    }
                    return
                }
                Task { await switchAppLock(on: false) }
            }
        )
    }

    /// Turns App Lock on or off, moving the codes into or out of the form that needs
    /// the owner's authentication. The switch changes only after the move, so a move
    /// that fails leaves App Lock as it was.
    private func switchAppLock(on: Bool) async {
        if on {
            guard let context = await AppLockManager.authenticateForVault(
                reason: String(localized: "Authenticate to turn on App Lock.")
            ) else { return }
            guard VaultKeychain.moveAll(toProtected: true, context: context) else {
                showingAppLockMoveFailed = true
                return
            }
            VaultSession.shared.begin(context)
            enableAppLock = true
            dataStore.saveCodes()
            return
        }

        // With no codes bound, there is nothing to move and the switch asks as it
        // always has. Bound codes can only be moved with the owner's authentication.
        guard VaultKeychain.hasBoundItems() else {
            if await AppLockManager.reauthenticate(
                reason: String(localized: "Authenticate to turn off App Lock.")
            ) {
                enableAppLock = false
            }
            return
        }
        guard let context = await AppLockManager.authenticateForVault(
            reason: String(localized: "Authenticate to turn off App Lock.")
        ) else { return }
        guard VaultKeychain.moveAll(toProtected: false, context: context) else {
            showingAppLockMoveFailed = true
            return
        }
        VaultSession.shared.begin(context)
        enableAppLock = false
        dataStore.saveCodes()
    }

    /// Why there is no transfer QR code: the codes can't be read, or there are
    /// more than one QR code holds even in the compact format.
    private var transferUnavailableReason: String {
        dataStore.isVaultLoaded
            ? String(localized: "This export is too large for a single QR code. Use Backup from the menu to transfer your tokens as a file instead.")
            : OTPDataStore.vaultUnavailableMessage
    }

    /// The App Lock switch's label.
    ///
    /// macOS has no Face ID, and on a Mac without Touch ID the system falls back to
    /// the login password — so naming Face ID there would be wrong twice over.
    ///
    /// `LocalizedStringKey`, not `String`: a `String` reaches `Toggle` as text that
    /// is already final, so this label shipped in English in every language.
    private var appLockToggleLabel: LocalizedStringKey {
        #if os(macOS)
        return "Require Touch ID or password"
        #else
        return "Require Face ID / Touch ID"
        #endif
    }

    @ViewBuilder
    private var syncSettingsSection: some View {
        Section {
            Toggle("Sync with iCloud", isOn: syncToggleBinding)
                .platformAccentToggle()
                // Turning sync off or on mid-delete would race the delete.
                .disabled(dataStore.isDeletingCloudData)
    
            syncStatusRow

            if isICloudSyncEnabled {
                // Syncs straight away rather than at the next edit, launch or push.
                // Off while a sync or a delete from iCloud is already running.
                Button {
                    Task { await dataStore.syncNow() }
                } label: {
                    actionRowLabel("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .platformPlainButton()
                .disabled(isSyncRunning)
            }
    
            if !dataStore.isSyncAvailable && !isICloudSyncEnabled
                && !dataStore.syncStatus.isConfigurationFailure {
                // Explain, but do not block: the toggle must stay usable, and
                // the status row reports the precise reason if it fails.
                Text("iCloud isn't reachable right now. You can still turn sync on — it will connect once iCloud is available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
    
            if isICloudSyncEnabled {
                Button(role: .destructive) {
                    showingDeleteCloudDataDialog = true
                } label: {
                    Text("Delete Tokens from iCloud")
                }
                .disabled(dataStore.isDeletingCloudData)
            }
        } header: {
            if showsGroupHeaders {
                Text("iCloud Sync")
            }
        } footer: {
            Text("Syncs your tokens and folders through your private iCloud database. Secret keys and folder names are end-to-end encrypted and are never stored in a readable form.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    /// Whether a sync, or a delete from iCloud, is running, so Sync Now waits for it.
    private var isSyncRunning: Bool {
        if case .syncing = dataStore.syncStatus { return true }
        return dataStore.isDeletingCloudData
    }

    @ViewBuilder
    private var appearanceSettingsSection: some View {
        Section {
            Picker("Mode", selection: $appearanceModeRaw) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.displayName).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)

            PlatformSwatchRow {
                Button {
                    accentThemeRaw = ""
                } label: {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 36, height: 36)
                        .overlay(
                            Circle()
                                .stroke(
                                    accentThemeRaw.isEmpty
                                        ? Color.primary
                                        : Color.clear,
                                    lineWidth: 3
                                )
                        )
                        .overlay(
                            // A colour-swatch glyph, not a word: `verbatim` keeps
                            // it out of the catalog.
                            Text(verbatim: "A")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Default")
    
                ForEach(AccentTheme.allCases) { theme in
                    Button {
                        accentThemeRaw = theme.rawValue
                    } label: {
                        Circle()
                            .fill(theme.color)
                            .frame(width: 36, height: 36)
                            .overlay(
                                Circle()
                                    .stroke(
                                        theme.rawValue == accentThemeRaw
                                            ? Color.primary
                                            : Color.clear,
                                        lineWidth: 3
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.displayName)
                }
            }
        } header: {
            if showsGroupHeaders {
                Text("Appearance")
            }
        } footer: {
            Text("Choose an accent tint, or use the default Autheris color.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    @ViewBuilder
    private var dataSettingsSection: some View {
        Section {
            Button {
                showingImporter = true
            } label: {
                actionRowLabel("Import from Another App", systemImage: "square.and.arrow.down")
            }
            .platformPlainButton()
    
            Button {
                Task {
                    if await AppLockManager.reauthenticate(
                        reason: String(localized: "Authenticate to back up your tokens.")
                    ) {
                        showingBackupView = true
                    }
                }
            } label: {
                actionRowLabel("Backup", systemImage: "externaldrive.badge.plus")
            }
            .platformPlainButton()
            
            Button {
                Task {
                    if await AppLockManager.reauthenticate(
                        reason: String(localized: "Authenticate to export your tokens.")
                    ) {
                        transferSheet = TransferSheet(link: dataStore.transferLink())
                    }
                }
            } label: {
                actionRowLabel("Transfer via QR Code", systemImage: "qrcode")
            }
            .platformPlainButton()
    
            #if os(macOS)
            // A `NavigationLink` needs a navigation stack to push into. The Mac
            // Data tab is a plain form in the preferences window — pushing would
            // replace the tab's content and leave the tab bar stranded above a back
            // button — so it opens the same screen as a sheet instead.
            Button {
                showingRecentlyDeleted = true
            } label: {
                recentlyDeletedRowLabel
            }
            .platformPlainButton()
            #else
            NavigationLink {
                RecentlyDeletedView(dataStore: dataStore)
            } label: {
                recentlyDeletedRowLabel
            }
            #endif
        } header: {
            if showsGroupHeaders {
                Text("Data")
            }
        } footer: {
            Text("Imports unencrypted Aegis, andOTP, and 2FAS backup files. Deleted codes stay recoverable on this device for \(TrashBin.retentionDays) days.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    /// An action row in the Data and Help sections.
    ///
    /// iOS already draws a `Button` in a `List` as a plain row. macOS draws its
    /// default bordered chrome instead, and around a `Label` that wraps the icon and
    /// the title in *separate* grey capsules — so a row read as two grey pills
    /// rather than a setting. The fix is `.platformPlainButton()` at the call site;
    /// this supplies the trailing chevron those rows need in exchange, because a
    /// chrome-less row otherwise gives no hint that it opens anything.
    ///
    /// The title is a `LocalizedStringKey` and not a `String`: a `String` parameter
    /// carries a literal straight to `Label` without a lookup, which is how these
    /// five rows came to be the only English left on an otherwise translated Mac
    /// Settings window.
    @ViewBuilder
    private func actionRowLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        #if os(macOS)
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            actionRowChevron
        }
        // Without this the row only responds to a click directly on its icon or text:
        // a plain-styled macOS button is hittable only where its label draws, and the
        // `Spacer` draws nothing.
        .platformActionRowHitArea()
        #else
        // The title in the primary colour and the icon in the tint: a `Button` in a
        // `List` otherwise draws both in the tint, which set these rows apart from
        // the navigation rows beside them.
        Label {
            // `Color.primary`, not `.primary`: the hierarchical style resolves
            // against the button's tint and stays blue.
            Text(title)
                .foregroundStyle(Color.primary)
        } icon: {
            Image(systemName: systemImage)
        }
        #endif
    }

    #if os(macOS)
    private var actionRowChevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
    }
    #endif

    /// The Recently Deleted row, shared by the `Button` and `NavigationLink` forms.
    private var recentlyDeletedRowLabel: some View {
        HStack {
            Label("Recently Deleted", systemImage: "trash")
            Spacer()
            if !dataStore.trash.isEmpty {
                // A count badge: `verbatim` keeps a bare "%lld" out of the catalog.
                Text(verbatim: "\(dataStore.trash.count)")
                    .foregroundStyle(.secondary)
            }
            #if os(macOS)
            actionRowChevron
            #endif
        }
        .platformActionRowHitArea()
    }

    @ViewBuilder
    private var helpSettingsSection: some View {
        Section {
            Button {
                showingChangelog = true
            } label: {
                actionRowLabel("Changelog", systemImage: "list.bullet.rectangle")
            }
            .platformPlainButton()
            
            Button {
                presentSupportEmail()
            } label: {
                actionRowLabel("Support", systemImage: "envelope")
            }
            .platformPlainButton()

            // A local, user-initiated snapshot for support. It never contains a
            // code, a label, an account or a secret; see `DiagnosticsReport`.
            Button {
                exportDiagnostics()
            } label: {
                actionRowLabel("Export Diagnostics", systemImage: "doc.text.magnifyingglass")
            }
            .platformPlainButton()

            // The only review control the user owns. Apple's guidance is explicit
            // that the review *prompt* must not be raised from a button tap — it
            // may present nothing, and it does nothing at all in TestFlight — so a
            // settings screen gets the write-review link instead, which opens the
            // App Store app on the review form every time.
            Button {
                if let url = ReviewPrompt.writeReviewURL { openURL(url) }
            } label: {
                actionRowLabel("Rate Autheris", systemImage: "star")
            }
            .platformPlainButton()
        } header: {
            if showsGroupHeaders {
                Text("Help")
            }
        } footer: {
            Text("Includes app and device details to help with support. It never includes your codes or secrets.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var aboutSettingsSection: some View {
        Section {
            LabeledContent("Version", value: appMarketingVersion)
            LabeledContent("Build", value: appBuildNumber)
    
            Link(destination: URL(string: "https://autheris.app")!) {
                LabeledContent("Website", value: "autheris.app")
            }
        } header: {
            Text("About")
        } footer: {
            Text("Made by Hunter Eddington")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

}

private struct SupportMailData {
    let to: String
    let subject: String
    let body: String

    static func troubleshootingTemplate() -> String {
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "Unknown"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "Unknown"

        return """
        Hi Autheris Support,

        I need help with:
        - Issue summary:
        - What I expected to happen:
        - What actually happened:
        - Steps to reproduce:

        Error message (if any):
        -

        Troubleshooting tried:
        -

        Device info:
        - Device: \(PlatformApplication.deviceDescription)
        - \(PlatformApplication.osName): \(PlatformApplication.osVersion)
        - Autheris: \(appVersion) (\(build))

        Thanks!
        """
    }

    static func mailtoURL(to: String, subject: String, body: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = to
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body)
        ]
        return components.url
    }
}

/// The support-mail draft, as a sheet.
///
/// iOS presents `MFMailComposeViewController`, which is the only place a draft
/// can be composed and sent without leaving the app. macOS has no such
/// controller, so this renders nothing there — and nothing needs it to, because
/// `PlatformApplication.hasInAppMailComposer` is `false` and the caller takes the
/// `mailto:` route instead. The sheet is kept rather than branched at the call
/// site so the view hierarchy stays the same shape on both platforms.
private struct SupportMailComposer: View {
    let to: String
    let subject: String
    /// Named `messageBody` rather than `body`: `body` is already the `View`
    /// requirement on this struct.
    let messageBody: String

    var body: some View {
        #if os(iOS)
        MailComposerRepresentable(to: to, subject: subject, messageBody: messageBody)
        #else
        EmptyView()
        #endif
    }
}

#if os(iOS)
private struct MailComposerRepresentable: UIViewControllerRepresentable {
    let to: String
    let subject: String
    let messageBody: String

    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: { dismiss() })
    }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let vc = MFMailComposeViewController()
        vc.mailComposeDelegate = context.coordinator
        vc.setToRecipients([to])
        vc.setSubject(subject)
        vc.setMessageBody(messageBody, isHTML: false)
        return vc
    }

    func updateUIViewController(_ uiViewController: MFMailComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        private let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func mailComposeController(
            _ controller: MFMailComposeViewController,
            didFinishWith result: MFMailComposeResult,
            error: Error?
        ) {
            onFinish()
        }
    }
}
#endif

#Preview {
    SettingsView(dataStore: OTPDataStore())
}

/// What the transfer sheet shows: the link, or `nil` when there is none to show
/// (see `OTPDataStore.transferLink()`). A fresh id each time, so each opening
/// is its own presentation.
private struct TransferSheet: Identifiable {
    let id = UUID()
    let link: String?
}
