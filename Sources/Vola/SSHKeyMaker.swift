import Foundation

/// New SSH keys, made by the Mac's own `/usr/bin/ssh-keygen`, which writes the pair of files straight where the user
/// chose, the private one readable only by its owner (0600). The app never reads the private key, keeps no copy and
/// logs nothing of it.
enum SSHKeyMaker {
    enum Kind: String, CaseIterable, Sendable {
        case ed25519, rsa4096
        var arguments: [String] { self == .ed25519 ? ["-t", "ed25519"] : ["-t", "rsa", "-b", "4096"] }
        var fileName: String { self == .ed25519 ? "id_ed25519" : "id_rsa" }
    }

    struct Pair: Equatable, Sendable {
        var privateFile: URL
        var publicFile: URL
        /// The line for `authorized_keys` or a website's form.
        var publicKey: String
        var fingerprint: String
    }

    static func publicFile(of file: URL) -> URL { URL(fileURLWithPath: file.path + ".pub") }

    /// `passphrase` empty: a key without one. Nothing that exists is ever written over. It reads and writes files: never
    /// on the main actor, whoever calls.
    @concurrent static func make(_ kind: Kind, comment: String, passphrase: String, at file: URL) async throws -> Pair {
        let publicFile = publicFile(of: file)
        let fm = FileManager.default
        for f in [file, publicFile] where fm.fileExists(atPath: f.path) {
            throw ConversionError(String(format: L("Ya existe «%@»: elige otro nombre. Vola no sobrescribe claves."), f.lastPathComponent))
        }
        guard !passphrase.contains(where: \.isNewline), !comment.contains(where: \.isNewline) else {
            throw ConversionError(L("La contraseña y el comentario tienen que ser de una línea"))
        }
        // The passphrase never goes in the arguments, which every process of the Mac can read. ssh-keygen asks a helper
        // for it: a script with no secret in it that gives back one line of ssh-keygen's own input.
        let folder = fm.temporaryDirectory.appendingPathComponent("vola-ssh-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("ask")
        try Data("#!/bin/sh\nIFS= read -r line\nprintf '%s\\n' \"$line\"\n".utf8).write(to: helper)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        // The comment is a line of the input too: `Process` takes the accents of its arguments apart ("ñ" into "n" and
        // "~"), so the shell reads it and hands it over as it was typed. Then the passphrase, asked for twice.
        let made = try await run("/bin/sh", ["-c", "IFS= read -r comment; exec /usr/bin/ssh-keygen \"$@\" -C \"$comment\"", "sh", "-q"] + kind.arguments + ["-f", file.path],
                                 input: [comment, passphrase, passphrase].map { $0 + "\n" }.joined(),
                                 environment: ["SSH_ASKPASS": helper.path, "SSH_ASKPASS_REQUIRE": "force"])
        guard made.status == 0, fm.fileExists(atPath: file.path) else {
            throw ConversionError(String(format: L("ssh-keygen no ha podido crear la clave: %@"), made.error))
        }
        // How the passphrase gets there is ssh-keygen's business, so what came out is checked: a key that opens without
        // a passphrase when there is one is not what was asked for.
        let opens = try await run(keygen, ["-y", "-P", "", "-f", file.path]).status == 0
        guard opens == passphrase.isEmpty else {
            try? fm.removeItem(at: file)
            try? fm.removeItem(at: publicFile)
            throw ConversionError(L("La clave ha salido sin la contraseña pedida y se ha borrado"))
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let line = try String(contentsOf: publicFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        // "256 SHA256:… comment (ED25519)"
        let print = try await run(keygen, ["-l", "-f", publicFile.path]).output.split(separator: " ").first { $0.hasPrefix("SHA256:") }
        return Pair(privateFile: file, publicFile: publicFile, publicKey: line, fingerprint: print.map(String.init) ?? "")
    }

    private static let keygen = "/usr/bin/ssh-keygen"

    private static func run(_ tool: String, _ arguments: [String], input: String = "", environment: [String: String] = [:]) async throws
        -> (status: Int32, output: String, error: String) {
        let p = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.environment = environment
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr
        // Written before it starts: a few bytes, which the pipe holds, so nothing waits for a reader nor breaks without one.
        try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        let status: Int32 = try await withCheckedThrowingContinuation { done in
            p.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { p.terminationHandler = nil; done.resume(throwing: error) }
        }
        // What it says is a line or two: it never fills a pipe.
        func text(_ pipe: Pipe) -> String {
            String(decoding: (try? pipe.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (status, text(stdout), text(stderr))
    }
}
