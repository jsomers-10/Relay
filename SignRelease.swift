// Run with swift SignRelease.swift path/to/Relay-VERSION-macOS.zip on the release Mac.
import Foundation
import CryptoKit

let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/relay-release")
let file = folder.appendingPathComponent("signing.key")
guard CommandLine.arguments.count == 2 else { exit(2) }
let argument = CommandLine.arguments[1]
if argument == "--initialize" {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let key = Curve25519.Signing.PrivateKey()
    let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { fatalError("Cannot create a new signing key. Check for an existing key first.") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: key.rawRepresentation)
    try handle.close()
    print(key.publicKey.rawRepresentation.base64EncodedString())
} else {
    let archive = URL(fileURLWithPath: argument)
    let bytes = try Data(contentsOf: archive)
    // Verify the exact bytes we will sign, including the pinned Keychain peer.
    let pin = try String(contentsOf:folder.appendingPathComponent("codesign.sha1"),encoding:.utf8)
        .trimmingCharacters(in:.whitespacesAndNewlines)
    guard pin.range(of:"^[A-Fa-f0-9]{40}$",options:.regularExpression) != nil else{exit(2)}
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer {try? FileManager.default.removeItem(at:temp)}
    func run(_ executable:String,_ args:[String]) throws {
        let process=Process()
        process.executableURL=URL(fileURLWithPath:executable)
        process.arguments=args
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus==0 else{throw CocoaError(.fileReadCorruptFile)}
    }
    let zip=temp.appendingPathComponent("update.zip")
    try bytes.write(to:zip)
    try run("/usr/bin/ditto",["-x","-k",zip.path,temp.path])
    let app=temp.appendingPathComponent("Relay.app")
    let helper=app.appendingPathComponent("Contents/Helpers/RelayKeychain")
    for (url,id) in [(app,"local.relay.iptv"),(helper,"local.relay.iptv.keychain")] {
        let rule = "identifier \"\(id)\" and certificate leaf = H\"\(pin)\""
        try run("/usr/bin/codesign",["--verify","--strict","--deep","-R="+rule,url.path])
    }
    guard try Data(contentsOf:helper) == Data(contentsOf:folder.appendingPathComponent("RelayKeychain")) else{exit(3)}
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: file))
    let signature = try key.signature(for: bytes)
    try signature.write(to: archive.appendingPathExtension("sig"), options: .atomic)
}
