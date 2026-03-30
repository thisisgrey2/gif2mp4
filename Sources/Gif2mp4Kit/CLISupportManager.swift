import Foundation

public struct CLIInstallationState: Equatable, Sendable {
    public let appBundlePath: String
    public let bundledCLIExecutableName: String

    public init(
        appBundlePath: String,
        bundledCLIExecutableName: String = Gif2mp4AppSupport.bundledCLIExecutableName
    ) {
        self.appBundlePath = appBundlePath
        self.bundledCLIExecutableName = bundledCLIExecutableName
    }

    public var bundledCLIURL: URL {
        Gif2mp4AppSupport.bundledCLIURL(forAppBundlePath: appBundlePath)
    }

    public var shellStateContents: String {
        """
        APP_BUNDLE_PATH=\(shellQuoted(appBundlePath))
        BUNDLED_CLI_EXECUTABLE_NAME=\(shellQuoted(bundledCLIExecutableName))
        """
    }
}

public enum CLISupportRefreshResult: Equatable, Sendable {
    case installed
    case skippedNotRunningFromBundle
    case failed(String)

    public var userMessage: String? {
        switch self {
        case .installed, .skippedNotRunningFromBundle:
            return nil
        case .failed(let message):
            return message
        }
    }
}

public final class CLIInstallationStateStore {
    private let defaults: UserDefaults
    private let stateFileURL: URL
    private let fileManager: FileManager

    public init(
        defaults: UserDefaults = Gif2mp4AppSupport.sharedDefaults(),
        stateFileURL: URL = Gif2mp4AppSupport.cliStateFileURL(),
        fileManager: FileManager = .default
    ) {
        self.defaults = defaults
        self.stateFileURL = stateFileURL
        self.fileManager = fileManager
    }

    public func save(_ state: CLIInstallationState) throws {
        defaults.set(state.appBundlePath, forKey: Gif2mp4AppSupport.currentAppBundlePathDefaultsKey)

        let directoryURL = stateFileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        try state.shellStateContents
            .appending("\n")
            .write(to: stateFileURL, atomically: true, encoding: .utf8)
    }

    public func load() -> CLIInstallationState? {
        guard
            let contents = try? String(contentsOf: stateFileURL, encoding: .utf8)
        else {
            return nil
        }

        let variables = contents
            .split(separator: "\n")
            .reduce(into: [String: String]()) { result, line in
                let lineString = String(line)
                guard let equalsIndex = lineString.firstIndex(of: "=") else {
                    return
                }
                let key = String(lineString[..<equalsIndex])
                let rawValue = String(lineString[lineString.index(after: equalsIndex)...])
                result[key] = unquoteShellValue(rawValue)
            }

        let bundlePath = variables["APP_BUNDLE_PATH"] ?? defaults.string(forKey: Gif2mp4AppSupport.currentAppBundlePathDefaultsKey)
        let executableName = variables["BUNDLED_CLI_EXECUTABLE_NAME"] ?? Gif2mp4AppSupport.bundledCLIExecutableName

        guard let bundlePath, !bundlePath.isEmpty else {
            return nil
        }

        return CLIInstallationState(
            appBundlePath: bundlePath,
            bundledCLIExecutableName: executableName
        )
    }
}

public struct CLIWrapperScriptBuilder {
    public init() {}

    public func makeScript(
        stateFileURL: URL,
        wrapperURL: URL = Gif2mp4AppSupport.wrapperInstallURL
    ) -> String {
        let statePath = shellQuoted(stateFileURL.path)
        let wrapperPath = shellQuoted(wrapperURL.path)
        let appName = Gif2mp4AppSupport.appName

        return """
        #!/bin/zsh
        set -euo pipefail
        STATE_FILE=\(statePath)
        SELF_PATH=\(wrapperPath)

        if [[ ! -f "$STATE_FILE" ]]; then
          rm -f "$SELF_PATH" 2>/dev/null || true
          print "\(appName) terminal command is no longer configured. Open \(appName).app to reinstall it." >&2
          exit 1
        fi

        source "$STATE_FILE"

        APP_PATH="${APP_BUNDLE_PATH:-}"
        CLI_NAME="${BUNDLED_CLI_EXECUTABLE_NAME:-\(Gif2mp4AppSupport.bundledCLIExecutableName)}"
        CLI_PATH="$APP_PATH/Contents/MacOS/$CLI_NAME"

        if [[ -n "$APP_PATH" && -d "$APP_PATH" && -x "$CLI_PATH" ]]; then
          exec "$CLI_PATH" "$@"
        fi

        rm -f "$SELF_PATH" 2>/dev/null || true
        print "\(appName) could not find its app bundle. Reopen \(appName).app to reinstall the terminal command." >&2
        exit 1
        """
    }
}

public final class CLISupportManager {
    private let fileManager: FileManager
    private let stateStore: CLIInstallationStateStore
    private let wrapperBuilder: CLIWrapperScriptBuilder
    private let wrapperInstallURL: URL
    private let stateFileURL: URL
    private let authorizationInstaller: @Sendable (String, URL) throws -> Void

    public init(
        fileManager: FileManager = .default,
        stateStore: CLIInstallationStateStore = CLIInstallationStateStore(),
        wrapperBuilder: CLIWrapperScriptBuilder = CLIWrapperScriptBuilder(),
        wrapperInstallURL: URL = Gif2mp4AppSupport.wrapperInstallURL,
        stateFileURL: URL = Gif2mp4AppSupport.cliStateFileURL(),
        authorizationInstaller: (@Sendable (String, URL) throws -> Void)? = nil
    ) {
        self.fileManager = fileManager
        self.stateStore = stateStore
        self.wrapperBuilder = wrapperBuilder
        self.wrapperInstallURL = wrapperInstallURL
        self.stateFileURL = stateFileURL
        self.authorizationInstaller = authorizationInstaller ?? Self.defaultAuthorizationInstaller
    }

    public func refreshForCurrentApp(bundleURL: URL = Bundle.main.bundleURL) -> CLISupportRefreshResult {
        let normalizedBundleURL = bundleURL.resolvingSymlinksInPath().standardizedFileURL
        guard normalizedBundleURL.pathExtension.lowercased() == "app" else {
            return .skippedNotRunningFromBundle
        }

        let state = CLIInstallationState(appBundlePath: normalizedBundleURL.path)
        do {
            try stateStore.save(state)
            let wrapperContents = wrapperBuilder.makeScript(
                stateFileURL: stateFileURL,
                wrapperURL: wrapperInstallURL
            )
            try installWrapper(wrapperContents)
            return .installed
        } catch {
            return .failed("Gif2mp4 could not install the terminal command automatically. \(error.localizedDescription)")
        }
    }

    func installWrapper(_ wrapperContents: String) throws {
        if existingWrapperMatches(wrapperContents) {
            return
        }

        do {
            try writeWrapperDirectly(wrapperContents)
        } catch {
            guard shouldRetryWithAuthorization(for: error) else {
                throw error
            }
            try authorizationInstaller(wrapperContents, wrapperInstallURL)
        }
    }

    private func writeWrapperDirectly(_ wrapperContents: String) throws {
        let parentDirectoryURL = wrapperInstallURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDirectoryURL, withIntermediateDirectories: true)
        try wrapperContents.write(to: wrapperInstallURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperInstallURL.path)
    }

    private func existingWrapperMatches(_ wrapperContents: String) -> Bool {
        guard
            let existingContents = try? String(contentsOf: wrapperInstallURL, encoding: .utf8),
            existingContents == wrapperContents,
            let attributes = try? fileManager.attributesOfItem(atPath: wrapperInstallURL.path),
            let permissions = attributes[.posixPermissions] as? NSNumber
        else {
            return false
        }

        return permissions.intValue & 0o111 != 0
    }

    private func shouldRetryWithAuthorization(for error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == NSFileWriteNoPermissionError || nsError.code == NSFileWriteUnknownError
        }

        if nsError.domain == NSPOSIXErrorDomain, let posixCode = POSIXErrorCode(rawValue: Int32(nsError.code)) {
            return posixCode == .EACCES || posixCode == .EPERM
        }

        return false
    }

    private static func defaultAuthorizationInstaller(
        wrapperContents: String,
        wrapperInstallURL: URL
    ) throws {
        try installWrapperWithAuthorization(
            wrapperContents: wrapperContents,
            wrapperInstallURL: wrapperInstallURL
        )
    }

    private static func installWrapperWithAuthorization(
        wrapperContents: String,
        wrapperInstallURL: URL
    ) throws {
        let temporaryWrapperURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gif2mp4-wrapper-\(UUID().uuidString)")
        try wrapperContents.write(to: temporaryWrapperURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporaryWrapperURL.path)
        defer { try? FileManager.default.removeItem(at: temporaryWrapperURL) }

        let destinationDirectory = wrapperInstallURL.deletingLastPathComponent().path
        let shellCommand = "/bin/mkdir -p \(shellQuoted(destinationDirectory)) && /usr/bin/install -m 755 \(shellQuoted(temporaryWrapperURL.path)) \(shellQuoted(wrapperInstallURL.path))"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e",
            #"on run argv"#,
            "-e",
            #"set shellCommand to item 1 of argv"#,
            "-e",
            #"do shell script shellCommand with administrator privileges"#,
            "-e",
            #"end run"#,
            "--",
            shellCommand,
        ]

        let errorPipe = Pipe()
        process.standardError = errorPipe

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let errorOutput = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let errorOutput, !errorOutput.isEmpty {
                throw NSError(
                    domain: Gif2mp4AppSupport.bundleIdentifier,
                    code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: errorOutput]
                )
            }
            throw NSError(
                domain: Gif2mp4AppSupport.bundleIdentifier,
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "Administrator authorization was declined or failed."]
            )
        }
    }
}

private func shellQuoted(_ value: String) -> String {
    let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
    return "'\(escaped)'"
}

private func unquoteShellValue(_ value: String) -> String {
    guard value.count >= 2, value.first == "'", value.last == "'" else {
        return value
    }

    let inner = String(value.dropFirst().dropLast())
    return inner.replacingOccurrences(of: "'\\''", with: "'")
}
