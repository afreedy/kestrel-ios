import AppKit
import CryptoKit
import Foundation
import Security

/// Turns a downloaded disk image into an app that may take this one's place.
enum MacUpdate {
    enum Fault: Error { case download, damaged, foreign }

    /// Nil when this copy can be replaced. A copy opened from the disk image can't, nor one macOS runs from a hidden place.
    static func trouble(_ bundle: URL = Bundle.main.bundleURL) -> String? {
        let here = FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path) && FileManager.default.isWritableFile(atPath: bundle.path)
        return here && !bundle.path.contains("/AppTranslocation/") ? nil : "Move Kestrel to Applications first, then open it from there."
    }

    static func download(_ file: NewRelease.File, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "kestrel-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appending(path: "Kestrel.dmg")
        do {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                let task = URLSession.shared.downloadTask(with: file.url) { url, answer, error in
                    guard let url, (answer as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { return done.resume(throwing: error ?? Fault.download) }
                    // It is gone once this returns.
                    done.resume(with: Result { try FileManager.default.moveItem(at: url, to: image) })
                }
                Task { while task.state == .running { progress(task.progress.fractionCompleted); try? await Task.sleep(for: .milliseconds(300)) } }
                task.resume()
            }
            guard try matches(image, file) else { throw Fault.damaged }
            return image
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
    static func matches(_ url: URL, _ file: NewRelease.File) throws -> Bool {
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == file.size else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sum = SHA256()
        while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty { sum.update(data: part) }
        return sum.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
    }

    /// The new app, checked and next to where it goes. Whoever signed this copy has to have signed that one.
    static func unpack(_ image: URL, build: Int, beside bundle: URL = Bundle.main.bundleURL) throws -> URL {
        let drive = image.deletingLastPathComponent().appending(path: "drive")
        defer { try? FileManager.default.removeItem(at: image.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        guard run("/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", drive.path, image.path) else { throw Fault.damaged }
        defer { if !run("/usr/bin/hdiutil", "detach", drive.path) { _ = run("/usr/bin/hdiutil", "detach", "-force", drive.path) } }
        let stage = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        let fresh = stage.appending(path: "Kestrel.app")
        do {
            try FileManager.default.copyItem(at: drive.appending(path: "Kestrel.app"), to: fresh)
            guard let own = ownRequirement(), signed(fresh, as: own) else { throw Fault.foreign }
            let info = NSDictionary(contentsOf: fresh.appending(path: "Contents/Info.plist"))
            guard info?["CFBundleVersion"] as? String == String(build) else { throw Fault.foreign }
            return fresh
        } catch {
            try? FileManager.default.removeItem(at: stage)
            throw error
        }
    }
    static func ownRequirement() -> SecRequirement? {
        var me: SecCode?, copy: SecStaticCode?, rule: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &copy) == errSecSuccess, let copy,
              SecCodeCopyDesignatedRequirement(copy, [], &rule) == errSecSuccess else { return nil }
        return rule
    }
    static func signed(_ app: URL, as rule: SecRequirement) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode), rule) == errSecSuccess
    }

    /// The old app stays whole if this fails.
    static func swap(_ fresh: URL, into bundle: URL = Bundle.main.bundleURL) throws {
        _ = try FileManager.default.replaceItemAt(bundle, withItemAt: fresh)
        try? FileManager.default.removeItem(at: fresh.deletingLastPathComponent())
    }
    /// Opens the new one as soon as this one has gone.
    static func reopen(_ arguments: [String], bundle: URL = Bundle.main.bundleURL) {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", #"pid=$1; app=$2; shift 2; while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open -n "$app" --args "$@""#, "kestrel",
                           String(ProcessInfo.processInfo.processIdentifier), bundle.path] + arguments
        try? shell.run()
    }
    private static func run(_ tool: String, _ arguments: String...) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }
}
