import Foundation
import Security
#if RELAY_KEY_HELPER || RELAY_PINNED_KEYCHAIN
import CryptoKit

// Match the peer to our own signing certificate, not just its bundle ID.
private func peerRequirement(_ identifier:String) -> SecRequirement? {
    var me:SecCode?
    var disk:SecStaticCode?
    var info:CFDictionary?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
          SecCodeCopyStaticCode(me, [], &disk) == errSecSuccess, let disk,
          SecCodeCopySigningInformation(disk, SecCSFlags(rawValue:kSecCSSigningInformation), &info) == errSecSuccess,
          let chain = (info as? [String:Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
          let leaf = chain.first else {return nil}
    let pin = Insecure.SHA1.hash(data:SecCertificateCopyData(leaf) as Data).map{String(format:"%02x",$0)}.joined()
    let rule = "identifier \"\(identifier)\" and certificate leaf = H\"\(pin)\""
    var requirement:SecRequirement?
    guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess else{return nil}
    return requirement
}
#endif
import LocalAuthentication

// Only the native settings sheet handles the user's TMDB credential.
enum TMDBKey {
    // These identifiers and the login Keychain backend predate 2.10.2.
    // Neither the release version nor the signing hash belongs in this lookup.
    private static let query:[String:Any] = [
        kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"local.relay.iptv.tmdb",
        kSecAttrAccount as String:"metadata"
    ]
    enum Read {
        case saved(String), missing, unavailable(OSStatus)
    }
    #if RELAY_PINNED_KEYCHAIN
    // The release helper has a stable code hash across app updates. Only the
    // operation goes in argv. Credentials travel through private pipes.
    private static func request(_ operation:String, input:Data = Data()) -> (OSStatus,Data) {
        let failed = (errSecNotAvailable,Data())
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/RelayKeychain")
        var helper:SecStaticCode?
        guard let rule = peerRequirement("local.relay.iptv.keychain"),
              SecStaticCodeCreateWithPath(url as CFURL, [], &helper) == errSecSuccess, let helper,
              SecStaticCodeCheckValidity(helper, [], rule) == errSecSuccess else{return failed}
        let task = Process(), source = Pipe(), reply = Pipe()
        task.executableURL = url
        task.arguments = [operation]
        task.standardInput = source
        task.standardOutput = reply
        task.standardError = FileHandle.nullDevice
        task.environment = [:]
        do {
            try task.run()
            if !input.isEmpty {try source.fileHandleForWriting.write(contentsOf:input)}
            try source.fileHandleForWriting.close()
            let data = try reply.fileHandleForReading.readToEnd() ?? Data()
            task.waitUntilExit()
            guard task.terminationStatus == 0, data.count >= 4 else{return failed}
            return (data.withUnsafeBytes{$0.loadUnaligned(as:OSStatus.self)},Data(data.dropFirst(4)))
        } catch { source.fileHandleForWriting.closeFile(); return failed }
    }

    static func read(interactive:Bool = true) -> Read {
        let (status,data) = request(interactive ? "read":"quiet")
        if status == errSecItemNotFound {return .missing}
        guard status == errSecSuccess else{return .unavailable(status)}
        guard let value=String(data:data,encoding:.utf8),!value.isEmpty else{return .unavailable(errSecDecode)}
        return .saved(value)
    }
    static func insert(_ value:String) -> OSStatus {request("insert",input:Data(value.utf8)).0}
    static func disconnect() -> Bool {request("disconnect").0 == errSecSuccess}
    #else
    static func read(interactive:Bool = true) -> Read {
        var q = query
        q[kSecReturnData as String] = true
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            q[kSecUseAuthenticationContext as String] = context
        }
        var result:CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound {return .missing}
        guard status == errSecSuccess else {return .unavailable(status)}
        guard let data = result as? Data,let value = String(data:data,encoding:.utf8),
              !value.isEmpty else {return .unavailable(errSecDecode)}
        return .saved(value)
    }
    // Setup is insert-only. If another copy saved a key since lookup, read
    // that item again instead of overwriting a credential we couldn't access.
    static func insert(_ value:String) -> OSStatus {
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(item as CFDictionary,nil)
    }

    static func disconnect() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
    #endif
}

#if RELAY_KEY_HELPER
@main enum RelayKeychain {
    static func main() {
        let parent = getppid()
        var caller:SecCode?
        guard parent > 1, CommandLine.arguments.count == 2,
              let rule = peerRequirement("local.relay.iptv"),
              SecCodeCopyGuestWithAttributes(nil,[kSecGuestAttributePid as String:parent] as CFDictionary,[],&caller) == errSecSuccess,
              let caller, SecCodeCheckValidity(caller,[],rule) == errSecSuccess,
              getppid() == parent else {exit(1)}
        var status:OSStatus
        var result = Data()
        switch CommandLine.arguments[1] {
        case "quiet","read":
            let interactive = CommandLine.arguments[1] == "read"
            if !interactive && SecKeychainSetUserInteractionAllowed(false) != errSecSuccess {exit(1)}
            switch TMDBKey.read(interactive:interactive) {
            case .saved(let value):status=errSecSuccess;result=Data(value.utf8)
            case .missing:status=errSecItemNotFound
            case .unavailable(let error):status=error
            }
        case "insert":
            let data=FileHandle.standardInput.readDataToEndOfFile()
            guard (1...4096).contains(data.count), let value=String(data:data,encoding:.utf8) else{exit(1)}
            status=TMDBKey.insert(value)
        case "disconnect":status=TMDBKey.disconnect() ? errSecSuccess:errSecAuthFailed
        default:exit(1)
        }
        guard getppid() == parent else{exit(1)}
        var response=withUnsafeBytes(of:&status){Data($0)}
        response.append(result)
        FileHandle.standardOutput.write(response)
    }
}
#endif
