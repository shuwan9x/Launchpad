import AppKit

@main
struct LaunchpadMain {
    static func main() {
        // 搜索和文件夹重命名都只接受普通文本。初始化 AppKit 前关闭本进程的自动填充推断。
        UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicControllerEnabled": false])
        // 新版 AppKit 移除了上面的偏好项。动态查找以兼容没有此入口的系统。
        if let symbol = dlsym(dlopen(nil, RTLD_LAZY), "SetNSAutoFillHeuristicsEnabled") {
            typealias SetAutoFillHeuristics = @convention(c) (Bool) -> Void
            unsafeBitCast(symbol, to: SetAutoFillHeuristics.self)(false)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // accessory：app 不参与「当前应用」竞争。
        // 台前调度下一旦本 app 成为 active app，系统会把原本在中央的其它程序
        // 收进左侧「最近应用」栏。nonactivatingPanel 只保证窗口成为 key 时不
        // 激活 app，挡不住点 Dock 图标 / open -a 时 LaunchServices 的显式激活，
        // 所以必须在 app 层面彻底退出前台竞争（Spotlight 也是这个模式）。
        // 代价：没有 Dock 图标；打开入口为 Finder 双击 / open -a / 分布式通知 /
        // 全局四指捏合 / 菜单栏图标。
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
