// Reel's release signing key: updates are signed with it, and Reel installs only updates whose signature
// checks out against the public half built into Updater.swift (Ed25519, via CryptoKit).
//
// The private key lives in the login Keychain of each Mac you release from (service "app.reel.release-signing").
// It's stored and read with Apple's `security` tool, which the item trusts, so using it doesn't prompt.
//
//   swift scripts/release-signing.swift create          make the key (once, ever) and print its public half
//   swift scripts/release-signing.swift public          print the public half (goes in Updater.swift)
//   swift scripts/release-signing.swift sign <file>     write <file>.sig and <file>.p256.sig (release.sh does this)
//   swift scripts/release-signing.swift verify <file>   check both against the public keys in Updater.swift / install.sh
//   swift scripts/release-signing.swift public-p256     print the P-256 public key (goes in install.sh)
//   swift scripts/release-signing.swift export <file>   write the private key to a file, to move it to another Mac
//   swift scripts/release-signing.swift import <file>   store a key exported on another Mac (then delete the file)
//
// install.sh can't check Ed25519 (macOS's own openssl, LibreSSL 3.3, doesn't do it), so releases are also signed
// with a P-256 key that's derived from the same secret (HKDF) — one key to keep, copy and back up.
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

/// The P-256 key install.sh checks against, derived from the release key (nothing more to store or copy).
func derivedP256(_ k: Curve25519.Signing.PrivateKey) -> P256.Signing.PrivateKey {
    for n in 0..<64 {   // a derived number that isn't a valid P-256 key is vanishingly rare; try the next one
        let raw = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: k.rawRepresentation), salt: Data("Reel".utf8),
                                         info: Data("install.sh P-256 #\(n)".utf8), outputByteCount: 32)
        if let p = try? P256.Signing.PrivateKey(rawRepresentation: raw.withUnsafeBytes { Data($0) }) { return p }
    }
    die("couldn't derive the P-256 key")
}

/// The P-256 public key in install.sh (PEM), checked with openssl.
func installShPEM() -> String? {
    guard let src = try? String(contentsOf: here.appendingPathComponent("../install.sh"), encoding: .utf8),
          let r = src.range(of: #"-----BEGIN PUBLIC KEY-----[\s\S]*?-----END PUBLIC KEY-----"#, options: .regularExpression) else { return nil }
    return String(src[r])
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
    if let pem = installShPEM(), pem != derivedP256(k).publicKey.pemRepresentation { die("install.sh's public key doesn't match this Mac's release key.") }
    guard let data = FileManager.default.contents(atPath: path) else { die("can't read \(path)") }
    let sig = try k.signature(for: data)
    try sig.base64EncodedString().write(toFile: path + ".sig", atomically: true, encoding: .utf8)
    let p256 = try derivedP256(k).signature(for: data)        // ECDSA over SHA-256, DER, for openssl
    try p256.derRepresentation.base64EncodedString().write(toFile: path + ".p256.sig", atomically: true, encoding: .utf8)
    print("signed \(path) → \(path).sig, \(path).p256.sig")
case "verify":
    guard let path = args.dropFirst().first, let data = FileManager.default.contents(atPath: path),
          let sigText = try? String(contentsOfFile: path + ".sig", encoding: .utf8),
          let sig = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)) else { die("usage: verify <file> (with <file>.sig beside it)") }
    guard let pub = builtInPublicKey() else { die("no releasePublicKey in Updater.swift") }
    guard pub.isValidSignature(sig, for: data) else { die("BAD signature (Ed25519, what Reel checks)") }
    // the P-256 one, the way install.sh checks it: macOS's own openssl and the key written in install.sh
    guard let pem = installShPEM() else { die("no public key in install.sh") }
    guard let p256Text = try? String(contentsOfFile: path + ".p256.sig", encoding: .utf8),
          let der = Data(base64Encoded: p256Text.trimmingCharacters(in: .whitespacesAndNewlines)) else { die("no \(path).p256.sig") }
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("reel-verify-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    try pem.write(to: tmp.appendingPathComponent("key.pem"), atomically: true, encoding: .utf8)
    try der.write(to: tmp.appendingPathComponent("sig.der"))
    let o = Process()
    o.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
    o.arguments = ["dgst", "-sha256", "-verify", tmp.appendingPathComponent("key.pem").path, "-signature", tmp.appendingPathComponent("sig.der").path, path]
    o.standardOutput = FileHandle.nullDevice; o.standardError = FileHandle.nullDevice
    try o.run(); o.waitUntilExit()
    guard o.terminationStatus == 0 else { die("BAD signature (P-256, what install.sh checks)") }
    print("good signatures (Ed25519 for Reel, P-256 for install.sh)")
case "public-p256":
    guard let k = storedKey() else { die("No release key in this Mac's Keychain.") }
    print(derivedP256(k).publicKey.pemRepresentation)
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
    die("usage: release-signing.swift create | public | public-p256 | sign <file> | verify <file> | export <file> | import <file>")
}
