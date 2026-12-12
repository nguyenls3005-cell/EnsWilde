import SwiftUI

struct ThemesUIView: View {
    @ObservedObject private var localizationManager = LocalizationManager.shared
    @ObservedObject var toolStore: ToolStore
    let globalPrefsURL: URL
    let springboardPrefsURL: URL

    @AppStorage("themesUIEnabled") private var persistedThemesUIEnabled: Bool = false

    @State private var solariumForceFallback = false
    @State private var disableSolarium = false
    @State private var ignoreSolariumLinkedOnCheck = false
    @State private var disallowGlassTime = false
    @State private var disableGlassDock = false
    @State private var disableSpecularMotion = false
    @State private var disableOuterRefraction = false
    @State private var allowHDR = true
    @State private var suppressDynamicIsland = false

    @State private var isRunning = false
    @State private var statusMessage = ""
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false

    var body: some View {
        Form {
            Section(L("themes_ui_title")) {
                Toggle(L("enable_tool"), isOn: $toolStore.themesUIEnabled)
                    .onChange(of: toolStore.themesUIEnabled) { _, newValue in
                        persistedThemesUIEnabled = newValue
                        UserDefaults.standard.set(newValue, forKey: "themesUIEnabled")
                        saveLocalPrefsOnly()
                    }
            }

            Section(header: Text(L("section_liquid_glass"))) {
                Toggle(L("themes_force_fallback"), isOn: $solariumForceFallback)
                    .onChange(of: solariumForceFallback) { _, _ in saveLocalPrefsOnly() }

                Toggle(L("themes_disable_swiftui"), isOn: $disableSolarium)
                    .onChange(of: disableSolarium) { _, _ in saveLocalPrefsOnly() }

                Toggle(L("themes_ignore_check"), isOn: $ignoreSolariumLinkedOnCheck)
                    .onChange(of: ignoreSolariumLinkedOnCheck) { _, _ in saveLocalPrefsOnly() }

                Toggle(L("themes_disable_glass_time"), isOn: $disallowGlassTime)
                    .onChange(of: disallowGlassTime) { _, _ in saveLocalPrefsOnly() }

                Toggle(L("themes_disable_glass_dock"), isOn: $disableGlassDock)
                    .onChange(of: disableGlassDock) { _, _ in saveLocalPrefsOnly() }

                Toggle(L("themes_disable_specular"), isOn: $disableSpecularMotion)
                    .onChange(of: disableSpecularMotion) { _, _ in saveLocalPrefsOnly() }

                Toggle(L("themes_disable_refraction"), isOn: $disableOuterRefraction)
                    .onChange(of: disableOuterRefraction) { _, _ in saveLocalPrefsOnly() }

                Toggle(L("themes_disable_hdr"), isOn: Binding(
                    get: { !allowHDR },
                    set: { allowHDR = !$0 }
                ))
                .onChange(of: allowHDR) { _, _ in saveLocalPrefsOnly() }
            }

            Section(header: Text(L("themes_springboard_section"))) {
                Toggle(L("themes_hide_dynamic_island"), isOn: $suppressDynamicIsland)
                    .onChange(of: suppressDynamicIsland) { _, _ in saveLocalPrefsOnly() }
            }

            Section(header: Text(L("section_save_settings"))) {
                Button {
                    saveAndApplySolarium()
                } label: {
                    HStack {
                        Image(systemName: "square.and.arrow.down")
                        Text("Save Changes & Delete Solarium")
                    }
                }
                .disabled(isRunning)

                Button(role: .destructive) {
                    revertAndRestore()
                } label: {
                    HStack {
                        Image(systemName: "arrow.counterclockwise")
                        Text(L("themes_reset_button"))
                    }
                }
                .disabled(isRunning)
            }

            if !statusMessage.isEmpty {
                Section(header: Text("Status")) {
                    HStack {
                        if isRunning {
                            ProgressView()
                                .padding(.trailing, 6)
                        }
                        Text(statusMessage)
                            .font(.footnote)
                    }
                }
            }
        }
        .padding(.bottom, 84)
        .headerProminence(.increased)
        .navigationTitle(L("themes_ui_title"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            toolStore.themesUIEnabled = persistedThemesUIEnabled
            loadAllPreferences()
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    private func loadAllPreferences() {
        if FileManager.default.fileExists(atPath: globalPrefsURL.path) {
            if let dict = NSDictionary(contentsOf: globalPrefsURL) as? [String: Any] {
                solariumForceFallback = (dict["SolariumForceFallback"] as? Bool) ?? false
                disableSolarium = (dict["com.apple.SwiftUI.DisableSolarium"] as? Bool) ?? false
                ignoreSolariumLinkedOnCheck = (dict["com.apple.SwiftUI.IgnoreSolariumLinkedOnCheck"] as? Bool) ?? false
                disallowGlassTime = (dict["SBDisallowGlassTime"] as? Bool) ?? false
                disableGlassDock = (dict["SBDisableGlassDock"] as? Bool) ?? false
                disableSpecularMotion = (dict["SBDisableSpecularEverywhereUsingLSSAssertion"] as? Bool) ?? false
                disableOuterRefraction = (dict["SolariumDisableOuterRefraction"] as? Bool) ?? false
                allowHDR = (dict["SolariumAllowHDR"] as? Bool) ?? true
            }
        }

        if FileManager.default.fileExists(atPath: springboardPrefsURL.path) {
            if let dict = NSDictionary(contentsOf: springboardPrefsURL) as? [String: Any] {
                suppressDynamicIsland = (dict["SBSuppressDynamicIslandCompletely"] as? Bool) ?? false
            }
        }
    }

    private func saveLocalPrefsOnly() {
        let globalDict = NSMutableDictionary()
        if solariumForceFallback { globalDict["SolariumForceFallback"] = true }
        if disableSolarium { globalDict["com.apple.SwiftUI.DisableSolarium"] = true }
        if ignoreSolariumLinkedOnCheck { globalDict["com.apple.SwiftUI.IgnoreSolariumLinkedOnCheck"] = true }
        if disallowGlassTime { globalDict["SBDisallowGlassTime"] = true }
        if disableGlassDock { globalDict["SBDisableGlassDock"] = true }
        if disableSpecularMotion { globalDict["SBDisableSpecularEverywhereUsingLSSAssertion"] = true }
        if disableOuterRefraction { globalDict["SolariumDisableOuterRefraction"] = true }
        if !allowHDR { globalDict["SolariumAllowHDR"] = false }
        try? (globalDict as NSDictionary).write(to: globalPrefsURL)

        let sbDict: NSDictionary = ["SBSuppressDynamicIslandCompletely": suppressDynamicIsland]
        try? sbDict.write(to: springboardPrefsURL)
    }

    private func saveAndApplySolarium() {
        guard !isRunning else { return }
        isRunning = true
        persistedThemesUIEnabled = toolStore.themesUIEnabled
        UserDefaults.standard.set(toolStore.themesUIEnabled, forKey: "themesUIEnabled")
        saveLocalPrefsOnly()
        GLOBAL_LOG.beginNewSession(header: "=== Themes UI · Save & Delete Solarium ===")

        Task { @MainActor in
            do {
                try await Hotd0gSolariumTask.deleteSolariumKeys { msg in
                    statusMessage = msg
                }
                isRunning = false
                alertTitle = "Success"
                alertMessage = "Saved settings and deleted Solarium keys in Global.plist. Respring to apply."
                showAlert = true
            } catch {
                isRunning = false
                statusMessage = error.localizedDescription
                alertTitle = "Error"
                alertMessage = error.localizedDescription
                showAlert = true
            }
        }
    }

    private func revertAndRestore() {
        guard !isRunning else { return }
        isRunning = true
        GLOBAL_LOG.beginNewSession(header: "=== Themes UI · Revert & Restore ===")

        solariumForceFallback = false
        disableSolarium = false
        ignoreSolariumLinkedOnCheck = false
        disallowGlassTime = false
        disableGlassDock = false
        disableSpecularMotion = false
        disableOuterRefraction = false
        allowHDR = true
        suppressDynamicIsland = false
        toolStore.themesUIEnabled = false
        persistedThemesUIEnabled = false
        UserDefaults.standard.set(false, forKey: "themesUIEnabled")
        saveLocalPrefsOnly()

        Task { @MainActor in
            do {
                try await Hotd0gSolariumTask.restoreBackup { msg in
                    statusMessage = msg
                }
                isRunning = false
                alertTitle = "Restored"
                alertMessage = "Reset toggles and restored Global.plist backup. Respring to apply."
                showAlert = true
            } catch {
                isRunning = false
                statusMessage = error.localizedDescription
                alertTitle = "Error"
                alertMessage = error.localizedDescription
                showAlert = true
            }
        }
    }

    init(toolStore: ToolStore) {
        self.toolStore = toolStore
        let documentsDirectory = URL.documentsDirectory
        globalPrefsURL = documentsDirectory.appendingPathComponent("GlobalPreferences.plist")
        springboardPrefsURL = documentsDirectory.appendingPathComponent("SpringboardPreferences.plist")
    }
}
