import Cocoa
import Foundation
import IOKit.ps

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!

    private var statusMenuItem: NSMenuItem!
    private var powerMenuItem: NSMenuItem!
    private var toggleMenuItem: NSMenuItem!
    private var watchdogMenuItem: NSMenuItem!
    private var batteryGuardMenuItem: NSMenuItem!
    private var launchAtLoginMenuItem: NSMenuItem!
    private var autoUpdateMenuItem: NSMenuItem!
    private var checkUpdatesMenuItem: NSMenuItem!

    private var watchdogTimer: Timer?
    private var updateTimer: Timer?
    private let workerQueue = DispatchQueue(label: "com.eugene.stayawake.worker", qos: .utility)

    private var currentSleepDisabled: Bool = false
    private var lastError: String?
    private var batteryGuardTriggered: Bool = false

    private let githubRepo = "codiage/StayAwake"
    private var isCheckingUpdate = false
    private var isInstallingUpdate = false
    private var availableUpdate: (version: String, downloadURL: URL)?
    private var updateStatusNote: String?

    private let defaults = UserDefaults.standard
    private let kDesiredAwake = "desiredAwake"
    private let kWatchdogEnabled = "watchdogEnabled"
    private let kBatteryGuardEnabled = "batteryGuardEnabled"
    private let kAutoUpdateEnabled = "autoUpdateEnabled"
    private let batteryThreshold = 15

    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
    }

    private var desiredAwake: Bool {
        get { defaults.object(forKey: kDesiredAwake) as? Bool ?? true }
        set { defaults.set(newValue, forKey: kDesiredAwake) }
    }

    private var watchdogEnabled: Bool {
        get { defaults.object(forKey: kWatchdogEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: kWatchdogEnabled) }
    }

    private var batteryGuardEnabled: Bool {
        get { defaults.object(forKey: kBatteryGuardEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: kBatteryGuardEnabled) }
    }

    private var autoUpdateEnabled: Bool {
        get { defaults.object(forKey: kAutoUpdateEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: kAutoUpdateEnabled) }
    }

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.eugene.stayawake.plist")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Prevent duplicate instances
        if let bundleId = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            if running.count > 1 {
                NSApp.terminate(nil)
                return
            }
        }

        setupMenuBar()

        // Apply desired state on startup if watchdog is enabled
        refreshAndEnforce(isStartup: true)

        // Watchdog check every 30 seconds
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            self?.refreshAndEnforce(isStartup: false)
        }
        if let watchdogTimer = watchdogTimer {
            RunLoop.main.add(watchdogTimer, forMode: .common)
        }

        // Background update check: 10s after launch and every 24 hours
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0) { [weak self] in
            guard let self = self, self.autoUpdateEnabled else { return }
            self.checkForUpdates(userInitiated: false)
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 86400.0, repeats: true) { [weak self] _ in
            guard let self = self, self.autoUpdateEnabled else { return }
            self.checkForUpdates(userInitiated: false)
        }
        if let updateTimer = updateTimer {
            RunLoop.main.add(updateTimer, forMode: .common)
        }
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        menu = NSMenu()

        statusMenuItem = NSMenuItem(title: "Status: Checking...", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        powerMenuItem = NSMenuItem(title: "Power: —", action: nil, keyEquivalent: "")
        powerMenuItem.isEnabled = false
        menu.addItem(powerMenuItem)

        menu.addItem(NSMenuItem.separator())

        toggleMenuItem = NSMenuItem(title: "Disable Sleep (24/7 Mode)", action: #selector(toggleSleepMode), keyEquivalent: "")
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        menu.addItem(NSMenuItem.separator())

        watchdogMenuItem = NSMenuItem(title: "Keep Awake Watchdog", action: #selector(toggleWatchdog), keyEquivalent: "")
        watchdogMenuItem.target = self
        menu.addItem(watchdogMenuItem)

        batteryGuardMenuItem = NSMenuItem(title: "Battery Guard (Sleep < \(batteryThreshold)%)", action: #selector(toggleBatteryGuard), keyEquivalent: "")
        batteryGuardMenuItem.target = self
        menu.addItem(batteryGuardMenuItem)

        launchAtLoginMenuItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginMenuItem.target = self
        menu.addItem(launchAtLoginMenuItem)

        autoUpdateMenuItem = NSMenuItem(title: "Auto-Update from GitHub", action: #selector(toggleAutoUpdate), keyEquivalent: "")
        autoUpdateMenuItem.target = self
        menu.addItem(autoUpdateMenuItem)

        menu.addItem(NSMenuItem.separator())

        checkUpdatesMenuItem = NSMenuItem(title: "Check for Updates (v\(currentVersion))", action: #selector(handleUpdateMenuClick), keyEquivalent: "")
        checkUpdatesMenuItem.target = self
        menu.addItem(checkUpdatesMenuItem)

        let refreshItem = NSMenuItem(title: "Refresh Status", action: #selector(manualRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateUI(powerInfo: readPowerInfo())
    }

    // MARK: - Actions

    @objc private func toggleSleepMode() {
        let targetAwake = !currentSleepDisabled
        desiredAwake = targetAwake
        batteryGuardTriggered = false
        workerQueue.async { [weak self] in
            guard let self = self else { return }
            let ok = self.setSleepDisabled(targetAwake)
            let actual = self.readSleepDisabled()
            let power = self.readPowerInfo()
            DispatchQueue.main.async {
                self.currentSleepDisabled = actual
                self.lastError = ok ? nil : "Missing sudoers permission for pmset"
                self.updateUI(powerInfo: power)
            }
        }
    }

    @objc private func toggleWatchdog() {
        watchdogEnabled.toggle()
        refreshAndEnforce(isStartup: false)
    }

    @objc private func toggleBatteryGuard() {
        batteryGuardEnabled.toggle()
        if !batteryGuardEnabled {
            batteryGuardTriggered = false
        }
        refreshAndEnforce(isStartup: false)
    }

    @objc private func toggleLaunchAtLogin() {
        if isLaunchAtLoginEnabled() {
            try? FileManager.default.removeItem(at: launchAgentURL)
        } else {
            installLaunchAgent()
        }
        updateUI(powerInfo: readPowerInfo())
    }

    @objc private func toggleAutoUpdate() {
        autoUpdateEnabled.toggle()
        updateUI(powerInfo: readPowerInfo())
        if autoUpdateEnabled {
            checkForUpdates(userInitiated: false)
        }
    }

    @objc private func handleUpdateMenuClick() {
        if isInstallingUpdate || isCheckingUpdate { return }
        if let update = availableUpdate {
            downloadAndInstallUpdate(version: update.version, url: update.downloadURL)
        } else {
            checkForUpdates(userInitiated: true)
        }
    }

    @objc private func manualRefresh() {
        refreshAndEnforce(isStartup: false)
    }

    @objc private func quitApp() {
        // Intentionally preserve current SleepDisabled state on quit
        NSApp.terminate(nil)
    }

    // MARK: - Core Logic

    private func refreshAndEnforce(isStartup: Bool) {
        workerQueue.async { [weak self] in
            guard let self = self else { return }
            var actual = self.readSleepDisabled()
            let power = self.readPowerInfo()
            var errorText: String? = nil

            if self.batteryGuardEnabled && !power.onAC && power.percentage >= 0 && power.percentage < self.batteryThreshold {
                self.batteryGuardTriggered = true
                if actual {
                    let ok = self.setSleepDisabled(false)
                    if !ok { errorText = "Missing sudoers permission for pmset" }
                    actual = self.readSleepDisabled()
                }
            } else {
                if self.batteryGuardTriggered && (power.onAC || power.percentage >= self.batteryThreshold + 5) {
                    self.batteryGuardTriggered = false
                }

                if self.desiredAwake && !self.batteryGuardTriggered && (self.watchdogEnabled || isStartup) {
                    if !actual {
                        let ok = self.setSleepDisabled(true)
                        if !ok { errorText = "Missing sudoers permission for pmset" }
                        actual = self.readSleepDisabled()
                    }
                }
            }

            DispatchQueue.main.async {
                self.currentSleepDisabled = actual
                self.lastError = errorText
                self.updateUI(powerInfo: power)
            }
        }
    }

    private func updateUI(powerInfo: PowerInfo) {
        if let button = statusItem.button {
            let symbolName = currentSleepDisabled ? "bolt.shield.fill" : "moon.zzz"
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
            if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "StayAwake")?.withSymbolConfiguration(config) {
                image.isTemplate = true
                button.image = image
                button.imagePosition = .imageOnly
                button.title = ""
            } else {
                button.image = nil
                button.title = currentSleepDisabled ? "ON" : "ZZZ"
            }
            button.toolTip = currentSleepDisabled
                ? "StayAwake v\(currentVersion): Sleep Disabled (SleepDisabled = 1)"
                : "StayAwake v\(currentVersion): Normal Sleep (SleepDisabled = 0)"
        }

        if let err = lastError {
            statusMenuItem.title = "Error: \(err)"
        } else if batteryGuardTriggered {
            statusMenuItem.title = "Paused: Low Battery (< \(batteryThreshold)%)"
        } else if currentSleepDisabled {
            statusMenuItem.title = "Status: Awake (SleepDisabled = 1)"
        } else {
            statusMenuItem.title = "Status: Normal Sleep (SleepDisabled = 0)"
        }

        if powerInfo.percentage >= 0 {
            let src = powerInfo.onAC ? "AC Power" : "Battery"
            powerMenuItem.title = "Power: \(src) (\(powerInfo.percentage)%)"
        } else {
            powerMenuItem.title = "Power: \(powerInfo.onAC ? "AC Power" : "Battery")"
        }

        toggleMenuItem.title = currentSleepDisabled
            ? "Enable Normal Sleep (Travel Mode)"
            : "Disable Sleep (24/7 Mode)"

        watchdogMenuItem.state = watchdogEnabled ? .on : .off
        batteryGuardMenuItem.state = batteryGuardEnabled ? .on : .off
        launchAtLoginMenuItem.state = isLaunchAtLoginEnabled() ? .on : .off
        autoUpdateMenuItem.state = autoUpdateEnabled ? .on : .off

        if isInstallingUpdate {
            checkUpdatesMenuItem.title = "Installing Update..."
            checkUpdatesMenuItem.isEnabled = false
        } else if isCheckingUpdate {
            checkUpdatesMenuItem.title = "Checking for Updates..."
            checkUpdatesMenuItem.isEnabled = false
        } else if let update = availableUpdate {
            checkUpdatesMenuItem.title = "Update to v\(update.version)"
            checkUpdatesMenuItem.isEnabled = true
        } else if let note = updateStatusNote {
            checkUpdatesMenuItem.title = note
            checkUpdatesMenuItem.isEnabled = true
        } else {
            checkUpdatesMenuItem.title = "Check for Updates (v\(currentVersion))"
            checkUpdatesMenuItem.isEnabled = true
        }
    }

    // MARK: - GitHub Releases Auto-Updater

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    private func checkForUpdates(userInitiated: Bool) {
        guard !isCheckingUpdate, !isInstallingUpdate else { return }
        guard let url = URL(string: "https://api.github.com/repos/\(githubRepo)/releases/latest") else { return }

        isCheckingUpdate = true
        updateStatusNote = nil
        updateUI(powerInfo: readPowerInfo())

        var request = URLRequest(url: url)
        request.setValue("StayAwake/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.isCheckingUpdate = false
                guard error == nil,
                      let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data = data,
                      let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
                    if userInitiated {
                        self.updateStatusNote = "Failed to check for updates"
                    }
                    self.updateUI(powerInfo: self.readPowerInfo())
                    return
                }

                let remoteVersion = release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                if self.isVersion(remoteVersion, newerThan: self.currentVersion) {
                    let asset = release.assets.first(where: { $0.name.hasSuffix("arm64.zip") })
                        ?? release.assets.first(where: { $0.name.hasSuffix(".zip") })
                    if let asset = asset, let downloadURL = URL(string: asset.browser_download_url) {
                        self.availableUpdate = (remoteVersion, downloadURL)
                        self.updateUI(powerInfo: self.readPowerInfo())
                        if self.autoUpdateEnabled || userInitiated {
                            self.downloadAndInstallUpdate(version: remoteVersion, url: downloadURL)
                        }
                        return
                    }
                }

                self.availableUpdate = nil
                if userInitiated {
                    self.updateStatusNote = "Up to date (v\(self.currentVersion))"
                }
                self.updateUI(powerInfo: self.readPowerInfo())
            }
        }.resume()
    }

    private func downloadAndInstallUpdate(version: String, url: URL) {
        guard !isInstallingUpdate else { return }
        let targetAppPath = Bundle.main.bundlePath
        guard targetAppPath.hasSuffix(".app") else { return }

        isInstallingUpdate = true
        updateUI(powerInfo: readPowerInfo())

        var request = URLRequest(url: url)
        request.setValue("StayAwake/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 60

        URLSession.shared.downloadTask(with: request) { [weak self] tempURL, response, error in
            guard let self = self else { return }
            let fail: (String) -> Void = { msg in
                DispatchQueue.main.async {
                    self.isInstallingUpdate = false
                    self.updateStatusNote = msg
                    self.updateUI(powerInfo: self.readPowerInfo())
                }
            }

            guard error == nil,
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let tempURL = tempURL else {
                fail("Update download failed")
                return
            }

            let fm = FileManager.default
            let workDir = fm.temporaryDirectory.appendingPathComponent("stayawake-update-\(UUID().uuidString)")
            let zipPath = workDir.appendingPathComponent("update.zip")
            let extractDir = workDir.appendingPathComponent("extracted")

            do {
                try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
                try fm.moveItem(at: tempURL, to: zipPath)
            } catch {
                fail("Failed to prepare update")
                return
            }

            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", zipPath.path, extractDir.path]
            do {
                try ditto.run()
                ditto.waitUntilExit()
                guard ditto.terminationStatus == 0 else {
                    try? fm.removeItem(at: workDir)
                    fail("Failed to extract update")
                    return
                }
            } catch {
                try? fm.removeItem(at: workDir)
                fail("Failed to extract update")
                return
            }

            let newAppPath = extractDir.appendingPathComponent("StayAwake.app").path
            let newExecPath = extractDir.appendingPathComponent("StayAwake.app/Contents/MacOS/StayAwake").path
            guard fm.fileExists(atPath: newExecPath) else {
                try? fm.removeItem(at: workDir)
                fail("Invalid update archive")
                return
            }

            // Spawn detached updater script to replace bundle and relaunch
            let pid = ProcessInfo.processInfo.processIdentifier
            let script = """
            while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
            rm -rf "$1"
            mv "$2" "$1"
            xattr -dr com.apple.quarantine "$1" 2>/dev/null || true
            rm -rf "$3"
            open "$1"
            """

            let updater = Process()
            updater.executableURL = URL(fileURLWithPath: "/bin/sh")
            updater.arguments = ["-c", script, "--", targetAppPath, newAppPath, workDir.path]
            do {
                try updater.run()
            } catch {
                try? fm.removeItem(at: workDir)
                fail("Failed to launch updater")
                return
            }

            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }.resume()
    }

    private func isVersion(_ remote: String, newerThan local: String) -> Bool {
        let r = remote.split(separator: ".").map { Int($0) ?? 0 }
        let l = local.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(r.count, l.count)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }

    // MARK: - pmset & Power Helpers

    private func readSleepDisabled() -> Bool {
        let output = runCommand("/usr/bin/pmset", args: ["-g"])
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("SleepDisabled") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, parts[1] == "1" {
                    return true
                }
            }
        }
        return false
    }

    private func setSleepDisabled(_ disable: Bool) -> Bool {
        let value = disable ? "1" : "0"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", value]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func runCommand(_ path: String, args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    private struct PowerInfo {
        let onAC: Bool
        let percentage: Int
    }

    private func readPowerInfo() -> PowerInfo {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return PowerInfo(onAC: true, percentage: -1)
        }

        for source in sources {
            if let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] {
                let state = desc[kIOPSPowerSourceStateKey as String] as? String
                let onAC = (state == kIOPSACPowerValue as String)
                let cur = desc[kIOPSCurrentCapacityKey as String] as? Int ?? -1
                let max = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
                let pct = (cur >= 0 && max > 0) ? Int((Double(cur) / Double(max)) * 100.0) : -1
                return PowerInfo(onAC: onAC, percentage: pct)
            }
        }
        return PowerInfo(onAC: true, percentage: -1)
    }

    // MARK: - LaunchAgent

    private func isLaunchAtLoginEnabled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    private func installLaunchAgent() {
        let appExec = Bundle.main.executablePath
            ?? "/Applications/StayAwake.app/Contents/MacOS/StayAwake"

        let plist: [String: Any] = [
            "Label": "com.eugene.stayawake",
            "ProgramArguments": [appExec],
            "RunAtLoad": true,
            "KeepAlive": false
        ]

        let dir = launchAgentURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: launchAgentURL)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
