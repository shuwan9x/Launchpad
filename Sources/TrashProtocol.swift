import Foundation
import Security

@objc(LaunchpadTrashProtocol) protocol TrashProtocol {
    func recycle(_ name: String, inode: UInt64, reply: @escaping (Bool) -> Void)
}

enum TrashService {
    static let label = "com.local.launchpad.trash"

    static func validName(_ name: String) -> Bool {
        name.hasSuffix(".app") && !name.hasPrefix(".") && !name.contains("/")
            && !name.utf8.contains(0) && name.utf8.count <= 255
            && name.lowercased() != "launchpad.app"
    }

    static func requirement(_ identifier: String) -> String? {
        var code: SecCode?
        var info: CFDictionary?; var executable: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &executable) == errSecSuccess, let executable,
              SecCodeCopySigningInformation(executable, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }
}
