import Foundation
import SystemConfiguration

final class TrashServer: NSObject, NSXPCListenerDelegate, TrashProtocol {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier >= 501 else { return false }
        connection.exportedInterface = NSXPCInterface(with: TrashProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func recycle(_ name: String, inode: UInt64, reply: @escaping (Bool) -> Void) {
        guard let uid = NSXPCConnection.current()?.effectiveUserIdentifier else { reply(false); return }
        reply(Self.move(name, inode, uid))
    }

    static func move(_ name: String, _ inode: UInt64, _ uid: uid_t) -> Bool {
        var console: uid_t = 0
        var user = uuid_t(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
        var group = user; var member: Int32 = 0
        guard geteuid() == 0, TrashService.validName(name),
              let login = SCDynamicStoreCopyConsoleUser(nil, &console, nil) as String?,
              uid == console, uid >= 501, !login.contains("/"), !login.hasPrefix("."),
              mbr_uid_to_uuid(uid, &user) == 0,
              mbr_gid_to_uuid(80, &group) == 0, mbr_check_membership(&user, &group, &member) == 0, member == 1 else { return false }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let apps = open("/Applications", flags)
        guard apps >= 0 else { return false }
        defer { close(apps) }
        let home = open("/Users/" + login, flags)
        guard home >= 0 else { return false }
        defer { close(home) }
        let trash = openat(home, ".Trash", flags)
        guard trash >= 0 else { return false }
        defer { close(trash) }
        var st = stat()
        guard fstat(home, &st) == 0, st.st_uid == uid,
              fstat(trash, &st) == 0, st.st_uid == uid, st.st_mode & 0o077 == 0,
              fstatat(apps, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
              st.st_ino == inode, st.st_uid == 0, st.st_mode & S_IFMT == S_IFDIR else { return false }
        return renameatx_np(apps, name, trash, name, UInt32(RENAME_EXCL)) == 0
    }
}

guard let requirement = TrashService.requirement("com.local.launchpad") else { exit(1) }
let delegate = TrashServer()
let listener = NSXPCListener(machServiceName: TrashService.label)
listener.setConnectionCodeSigningRequirement(requirement)
listener.delegate = delegate
listener.resume()
dispatchMain()
