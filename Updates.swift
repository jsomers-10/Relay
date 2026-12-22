import AppKit
import CryptoKit

enum RelayRelease {
    static let repository = "repos/jsomers-10/Relay/releases"
    static let publicKey = "bFV9VGNUrhiTW5zBdsuwqDcGMRrVM3lCl1lfZCEZQgg="

    struct Release: Decodable {
        struct Asset: Decodable {
            let id: Int
            let name: String
            let size: Int
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        var version: String { String(tag_name.dropFirst()) }
    }

    static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.map(String.init).joined(separator: ".") == version,
              numbers.allSatisfy({ $0 >= 0 }) else { throw Failure("Unrecognized release version.") }
        return numbers
    }

    // gh handles private-repository credentials outside Relay and its web view.
    private static func run(_ executable: String, _ arguments: [String], limit: Int = 0) throws -> Data {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.currentDirectoryURL = URL(fileURLWithPath: "/")
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        task.environment = environment
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        defer { timeout.cancel() }
        var data = Data()
        while true {
            let part = pipe.fileHandleForReading.availableData
            if part.isEmpty { break }
            if data.count + part.count > limit {
                if task.isRunning { task.terminate() }
                throw Failure("Unexpected update file size.")
            }
            data.append(part)
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw Failure("Could not complete the update check. Verify your connection and GitHub CLI access to jsomers-10/Relay.")
        }
        return data
    }

    static func api(_ path: String, limit: Int, binary: Bool = false) throws -> Data {
        guard let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile) else {
            throw Failure("Install GitHub CLI and sign in with gh auth login to access private updates.")
        }
        var args = ["api", "--hostname", "github.com", repository + path]
        if binary { args += ["-H", "Accept: application/octet-stream"] }
        return try run(gh, args, limit: limit)
    }

    static func latest(after current: String) throws -> Release? {
        let data = try api("/latest", limit: 2_000_000)
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard release.tag_name.hasPrefix("v"), !release.draft, !release.prerelease else {
            throw Failure("No stable Relay release found.")
        }
        return try components(current).lexicographicallyPrecedes(components(release.version)) ? release : nil
    }

    static func download(_ release: Release) throws -> (Data, Data) {
        let name = "Relay-\(release.version)-macOS.zip"
        guard let archive = release.assets.first(where: { $0.name == name }),
              let signature = release.assets.first(where: { $0.name == name + ".sig" }),
              signature.size == 64, (1...200_000_000).contains(archive.size) else {
            throw Failure("This release is missing a signed macOS download. Check again later.")
        }
        let sig = try api("/assets/\(signature.id)", limit: 64, binary: true)
        let zip = try api("/assets/\(archive.id)", limit: archive.size, binary: true)
        return (zip, sig)
    }

    static func prepare(_ zip: Data, signature: Data, version: String, in folder: URL) throws -> URL {
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: publicKey)!)
        guard key.isValidSignature(signature, for: zip) else {
            throw Failure("Relay could not verify the update signature. Installation stopped.")
        }
        let archive = folder.appendingPathComponent("update.zip")
        try zip.write(to: archive)
        let app = folder.appendingPathComponent("Relay.app")
        do {
            _ = try run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path])
            _ = try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", app.path])
            let info = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            guard let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String:Any],
                  plist["CFBundleIdentifier"] as? String == "local.relay.iptv",
                  plist["CFBundleShortVersionString"] as? String == version,
                  plist["CFBundleExecutable"] as? String == "Relay",
                  FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/Relay").path)
            else { throw Failure("Wrong application or version.") }
        } catch { throw Failure("The downloaded app failed verification. Check for updates again.") }
        return app
    }

    static func swap(_ installed: URL, _ staged: URL) throws {
        guard renamex_np(installed.path, staged.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Failure("Relay cannot replace this copy. Move it to a writable Applications folder and try again.")
        }
    }
}

final class RelayUpdater {
    private let current = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.0.0"
    private var release: RelayRelease.Release?
    private var busy = false
    private var message = ""
    private var lastCheck = Date.distantPast
    var changed: (([String:Any]) -> Void)?
    var canRestart: (() -> Bool)?

    func publish(prompt: Bool = false) {
        changed?(["current":current, "latest":release?.version ?? "", "busy":busy,
                  "message":message, "prompt":prompt])
    }

    func check(automatic: Bool) {
        guard !busy, !automatic || Date().timeIntervalSince(lastCheck) > 300 else { publish(); return }
        lastCheck = Date()
        busy = true
        message = "Checking for updates…"
        publish()
        DispatchQueue.global(qos:.utility).async { [self] in
            let result = Result { try RelayRelease.latest(after:current) }
            DispatchQueue.main.async { [self] in
                busy = false
                switch result {
                case .success(let newer):
                    release = newer
                    message = newer.map { "Relay \($0.version) is available." } ?? "Relay is up to date."
                    publish(prompt: automatic && newer != nil)
                case .failure(let error):
                    release = nil
                    message = error.localizedDescription
                    publish()
                }
            }
        }
    }

    private func ready() -> Bool {
        if canRestart?() == true { return true }
        busy = false
        message = "Finish active recordings, downloads and playlist updates before installing."
        publish()
        return false
    }

    func install() {
        guard !busy, let release, ready() else { return }
        busy = true
        message = "Downloading and verifying Relay \(release.version)…"
        publish()
        let installed = Bundle.main.bundleURL
        let folder = installed.deletingLastPathComponent().appendingPathComponent(".Relay-update-" + UUID().uuidString)
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            do {
                let (zip, signature) = try RelayRelease.download(release)
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                let staged = try RelayRelease.prepare(zip, signature:signature, version:release.version, in:folder)
                DispatchQueue.main.async { [self] in
                    guard ready() else { try? FileManager.default.removeItem(at:folder); return }
                    do { try RelayRelease.swap(installed, staged) }
                    catch { fail(error, folder); return }
                    message = "Restarting Relay…"
                    publish()
                    saveCurrentPlayback()
                    let config = NSWorkspace.OpenConfiguration()
                    config.createsNewApplicationInstance = true
                    NSWorkspace.shared.openApplication(at:installed,configuration:config) { app, error in
                        DispatchQueue.main.async { [self] in
                            if app == nil || app?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                                do { try RelayRelease.swap(installed, staged) }
                                catch {
                                    busy = false
                                    message = "Restart failed. Previous copy saved at \(staged.path)."
                                    publish()
                                    return
                                }
                                fail(Failure("Restart failed. The previous version was restored."), folder)
                                return
                            }
                            try? FileManager.default.removeItem(at:folder)
                            NSApp.terminate(nil)
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async { [self] in fail(error, folder) }
            }
        }
    }

    private func fail(_ error: Error, _ folder: URL) {
        try? FileManager.default.removeItem(at:folder)
        busy = false
        message = error.localizedDescription
        publish()
    }
}
