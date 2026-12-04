// Reel's release signing key: updates are signed with it, and Reel installs only updates whose signature
// checks out against the public half built into Updater.swift (Ed25519, via CryptoKit).
//
// The private key lives in the login Keychain of each Mac you release from (service "app.reel.release-signing").
// It's stored and read with Apple's `security` tool, which the item trusts, so using it doesn't prompt.
//
//   swift scripts/release-signing.swift create          make the key (once, ever) and print its public half
//   swift scripts/release-signing.swift public          print the public half (goes in Updater.swift)
//   swift scripts/release-signing.swift sign <file>     write <file>.sig (release.sh does this)
//   swift scripts/release-signing.swift verify <file>   check <file>.sig against the public key in Updater.swift
//   swift scripts/release-signing.swift export <file>   write the private key to a file, to move it to another Mac
//   swift scripts/release-signing.swift import <file>   store a key exported on another Mac (then delete the file)
//
// Keep a backup (export it into your password manager): without the key, no further update can be installed
// automatically — everyone would have to download the next version by hand.
import CryptoKit
import Foundation

let service = "app.reel.release-signing", account = "Reel release key"
let args = CommandLine.arguments.dropFirst()
let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

func die(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }

@discardableResult
func security(_ arguments: [String], input: String? = nil) -> (status: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = arguments
    let out = Pipe(), inPipe = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    if input != nil { p.standardInput = inPipe }
    do { try p.run() } catch { die("couldn't run /usr/bin/security") }
    if let input { inPipe.fileHandleForWriting.write(input.data(using: .utf8)!); try? inPipe.fileHandleForWriting.close() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
}

func storedKey() -> Curve25519.Signing.PrivateKey? {
    let r = security(["find-generic-password", "-s", service, "-a", account, "-w"])
    guard r.status == 0, let raw = Data(base64Encoded: r.out) else { return nil }
    return try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
}

/// Stored through `security -i` so the key goes in on standard input, never on a command line.
func store(_ key: Curve25519.Signing.PrivateKey) {
    let b64 = key.rawRepresentation.base64EncodedString()
    let cmd = "add-generic-password -U -s \(service) -a \"\(account)\" -l \"Reel release signing key\" -T /usr/bin/security -w \(b64)\n"
    guard security(["-i"], input: cmd).status == 0, storedKey()?.rawRepresentation == key.rawRepresentation else {
        die("couldn't store the key in the login Keychain")
    }
}

/// The public key Updater.swift checks updates against.
func builtInPublicKey() -> Curve25519.Signing.PublicKey? {
    guard let src = try? String(contentsOf: here.appendingPathComponent("../Sources/Reel/Updater.swift"), encoding: .utf8),
          let m = src.firstMatch(of: #/releasePublicKey = "([A-Za-z0-9+\/=]+)"/#), let raw = Data(base64Encoded: String(m.1)) else { return nil }
    return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
}

switch args.first {
case "create":
    if let k = storedKey() { print("A key already exists. Its public half:\n\(k.publicKey.rawRepresentation.base64EncodedString())"); exit(0) }
    let k = Curve25519.Signing.PrivateKey()
    store(k)
    print("Created Reel's release key in the login Keychain. Public half (for Updater.swift):")
    print(k.publicKey.rawRepresentation.base64EncodedString())
case "public":
    guard let k = storedKey() else { die("No release key in this Mac's Keychain (create it, or import it from the Mac that has it).") }
    print(k.publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard let path = args.dropFirst().first else { die("usage: sign <file>") }
    guard let k = storedKey() else {
        die("No release key in this Mac's Keychain, so the release can't be signed (and Reel wouldn't install it).\n"
            + "On the Mac that has it: swift scripts/release-signing.swift export <file>; here: … import <file>")
    }
    if let pub = builtInPublicKey(), pub.rawRepresentation != k.publicKey.rawRepresentation {
        die("This Mac's release key isn't the one Updater.swift trusts.")
    }
    guard let data = FileManager.default.contents(atPath: path) else { die("can't read \(path)") }
    let sig = try k.signature(for: data)
    try sig.base64EncodedString().write(toFile: path + ".sig", atomically: true, encoding: .utf8)
    print("signed \(path) → \(path).sig")
case "verify":
    guard let path = args.dropFirst().first, let data = FileManager.default.contents(atPath: path),
          let sigText = try? String(contentsOfFile: path + ".sig", encoding: .utf8),
          let sig = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)) else { die("usage: verify <file> (with <file>.sig beside it)") }
    guard let pub = builtInPublicKey() else { die("no releasePublicKey in Updater.swift") }
    if pub.isValidSignature(sig, for: data) { print("good signature") } else { die("BAD signature") }
case "export":
    guard let path = args.dropFirst().first else { die("usage: export <file>") }
    guard let k = storedKey() else { die("No release key in this Mac's Keychain.") }
    FileManager.default.createFile(atPath: path, contents: Data((k.rawRepresentation.base64EncodedString() + "\n").utf8),
                                   attributes: [.posixPermissions: 0o600])
    print("Wrote the private key to \(path). Import it on the other Mac, keep a copy in your password manager, then delete this file.")
case "import":
    guard let path = args.dropFirst().first, let text = try? String(contentsOfFile: path, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { die("usage: import <file> (a key written by export)") }
    if let pub = builtInPublicKey(), pub.rawRepresentation != k.publicKey.rawRepresentation {
        die("That key isn't the one Updater.swift trusts — not imported.")
    }
    store(k)
    print("Imported Reel's release key into this Mac's Keychain. You can delete \(path) now.")
default:
    die("usage: release-signing.swift create | public | sign <file> | verify <file> | export <file> | import <file>")
}
