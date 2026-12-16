import SwiftUI
import ServiceManagement

enum TrashClient {
    static let service = SMAppService.daemon(plistName: TrashService.label + ".plist")
    static var enabled: Bool { service.status == .enabled && TrashService.requirement(TrashService.label) != nil }

    static func move(_ request: FinderTrash, app: AppItem, done: @escaping (Bool) -> Void) {
        let url = request.source
        var st = stat()
        guard enabled, let requirement = TrashService.requirement(TrashService.label),
              LauncherCommands.runningInstance(app) == nil,
              AppUninstaller.applicationURL(for: app) == url,
              lstat(url.path, &st) == 0, FinderTrash.id(url) == request.identity,
              let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                       appropriateFor: url, create: false) else { done(false); return }
        let connection = NSXPCConnection(machServiceName: TrashService.label, options: .privileged)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: TrashProtocol.self)
        var completed = false
        func finish(_ moved: Bool) {
            DispatchQueue.main.async {
                guard !completed else { return }
                completed = true
                connection.invalidate()
                done(moved && request.verified(trash.appendingPathComponent(url.lastPathComponent), trash: trash))
            }
        }
        connection.resume()
        guard let remote = connection.remoteObjectProxyWithErrorHandler({ _ in finish(false) }) as? TrashProtocol
        else { finish(false); return }
        remote.recycle(url.lastPathComponent, inode: st.st_ino) { finish($0) }
    }
}

struct HelperSettings: View {
    @State private var status = TrashClient.service.status
    @State private var failure = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("卸载辅助程序").fontWeight(.medium)
                Spacer()
                if status == .enabled {
                    Label("已启用", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if status == .requiresApproval {
                    Button("前往批准") { SMAppService.openSystemSettingsLoginItems() }
                }
                Button(status == .enabled || status == .requiresApproval ? "停用" : "启用") {
                    do {
                        if status == .enabled || status == .requiresApproval {
                            try TrashClient.service.unregister()
                        } else {
                            guard TrashService.requirement(TrashService.label) != nil else {
                                failure = "请安装带有开发团队签名的版本。"; return
                            }
                            try TrashClient.service.register()
                        }
                        failure = ""
                    } catch { failure = error.localizedDescription }
                    status = TrashClient.service.status
                    if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            Text("可选。系统批准后，管理员可将“应用程序”中的受限 App 移到废纸篓。不可用时改用访达。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !failure.isEmpty { Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = TrashClient.service.status
        }
    }
}
