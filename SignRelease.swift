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
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: file))
    let archive = URL(fileURLWithPath: argument)
    let bytes = try Data(contentsOf: archive)
    let signature = try key.signature(for: bytes)
    try signature.write(to: archive.appendingPathExtension("sig"), options: .atomic)
}
