import Foundation

/// The bearer token: in the file "token" next to the config (mode 600), or, in a debug build only,
/// in EVENTKIT_MCP_TOKEN when that is set (for local testing). Not the keychain: a keychain item
/// asks for approval again after every rebuild, and nobody is at the Mac to click it.
public enum Token {
    public static let environmentVariable = "EVENTKIT_MCP_TOKEN"
    public static let minimumLength = 32

    /// Whether this is a debug build, the only kind that reads `environmentVariable`.
    public static let debugBuild: Bool = {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }()

    public struct Problem: Error, CustomStringConvertible, Equatable {
        public let description: String

        public init(description: String) { self.description = description }
    }

    /// Reads the token from `file`, or from `environment` when `useEnvironment` and the variable is
    /// set. Throws when it is shorter than `minimumLength` or when others may read the file.
    public static func read(
        file: URL, environment: [String: String] = ProcessInfo.processInfo.environment,
        useEnvironment: Bool = debugBuild
    ) throws -> String {
        if useEnvironment, let env = environment[environmentVariable], !env.isEmpty {
            guard env.utf8.count >= minimumLength else {
                throw Problem(description: "\(environmentVariable) is shorter than \(minimumLength) characters")
            }
            return env
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
            let data = FileManager.default.contents(atPath: file.path),
            let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            token.utf8.count >= minimumLength
        else {
            throw Problem(description: "no token of \(minimumLength)+ characters in \(file.path); run `eventkit-mcp install`")
        }
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        if mode & 0o077 != 0 { throw Problem(description: "\(file.path) must only be readable by you (chmod 600)") }
        return token
    }
}
