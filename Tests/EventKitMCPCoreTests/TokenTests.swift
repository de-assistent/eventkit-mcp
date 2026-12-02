import EventKitMCPCore
import Foundation
import Testing

@Suite struct TokenTests {
    /// A token file in a folder of its own, removed afterwards.
    func withTokenFile(_ contents: String?, mode: Int = 0o600, _ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("token-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("token")
        if let contents {
            try Data(contents.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        }
        try body(file)
    }

    let good = String(repeating: "a", count: 64)

    @Test func readsAFileOnlyTheOwnerCanRead() throws {
        try withTokenFile(good + "\n") { file throws in
            #expect(try Token.read(file: file, environment: [:], useEnvironment: false) == good)
        }
        try withTokenFile(good, mode: 0o400) { file throws in
            #expect(try Token.read(file: file, environment: [:], useEnvironment: false) == good)
        }
    }

    @Test func refusesAFileOthersMayRead() throws {
        for mode in [0o644, 0o640, 0o604, 0o660, 0o606] {
            try withTokenFile(good, mode: mode) { file throws in
                #expect(throws: Token.Problem(description: "\(file.path) must only be readable by you (chmod 600)")) {
                    try Token.read(file: file, environment: [:], useEnvironment: false)
                }
            }
        }
    }

    @Test func needsThirtyTwoCharacters() throws {
        let exactly = String(repeating: "b", count: 32)
        try withTokenFile("  \(exactly)\n") { file throws in
            #expect(try Token.read(file: file, environment: [:], useEnvironment: false) == exactly)
        }
        // Whitespace around it does not count.
        try withTokenFile(" \(String(repeating: "b", count: 31)) \n") { file throws in
            #expect(throws: Token.Problem(description: "no token of 32+ characters in \(file.path); run `eventkit-mcp install`")) {
                try Token.read(file: file, environment: [:], useEnvironment: false)
            }
        }
    }

    @Test func aMissingFileIsNoToken() throws {
        try withTokenFile(nil) { file throws in
            #expect(throws: Token.Problem.self) { try Token.read(file: file, environment: [:], useEnvironment: false) }
        }
    }

    @Test func theVariableCountsOnlyWhenAllowed() throws {
        let env = String(repeating: "e", count: 40)
        try withTokenFile(good) { file throws in
            #expect(try Token.read(file: file, environment: ["EVENTKIT_MCP_TOKEN": env], useEnvironment: true) == env)
            // A release build reads the file whatever the variable says.
            #expect(try Token.read(file: file, environment: ["EVENTKIT_MCP_TOKEN": env], useEnvironment: false) == good)
            // Set but empty: the file.
            #expect(try Token.read(file: file, environment: ["EVENTKIT_MCP_TOKEN": ""], useEnvironment: true) == good)
        }
        // With the variable the file is not needed.
        try withTokenFile(nil) { file throws in
            #expect(try Token.read(file: file, environment: ["EVENTKIT_MCP_TOKEN": env], useEnvironment: true) == env)
        }
    }

    @Test func aShortVariableIsRefused() throws {
        try withTokenFile(good) { file throws in
            #expect(throws: Token.Problem(description: "EVENTKIT_MCP_TOKEN is shorter than 32 characters")) {
                try Token.read(file: file, environment: ["EVENTKIT_MCP_TOKEN": "short"], useEnvironment: true)
            }
        }
    }

    @Test func onlyADebugBuildReadsTheVariable() {
        #if DEBUG
        #expect(Token.debugBuild)
        #else
        #expect(!Token.debugBuild)
        #endif
    }
}
