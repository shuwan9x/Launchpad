# 启动台 · Launchpad

一个用 Swift + AppKit 写的 macOS 启动台替代品。默认 7×4 的可调分页网格、跟手翻页、拼音模糊搜索、分类与文件夹，界面用系统原生液态玻璃。

[下载 Launchpad（DMG）](https://github.com/shuwan9x/Launchpad/releases/latest)

![启动台主界面](docs/images/launchpad.png)

![启动台设置](docs/images/settings.png)

## 功能

- **分页网格**：可以调整行数、列数和图标大小，自动重新分页。支持鼠标滚轮、触控板、拖拽、屏幕边缘悬停、方向键和页码点导航。滚轮首次输入立即翻页，触控板跟随手势位移，并按松手时的位移决定是否翻页。
- **台前调度友好**：以 nonactivating auxiliary panel 呈现，打开时不会把原本在中央的应用收进左侧「最近应用」栏。
- **液态玻璃**：主窗口用 `NSGlassEffectView`，搜索框、分类栏、设置面板、文件夹图标用系统 `.glassEffect`；强度可在设置里调。
- **搜索**：中英文、大小写、拼音全拼/首字母、模糊子序列匹配（如 `cltr` → Calculator），支持按分类筛选。
- **文件夹**：拖拽建文件夹、拖入拖出、重命名，缩略图按 3×3 排布。
- **应用管理**：从更多应用目录扫描应用，可通过图标右键菜单将符合条件的应用移到废纸篓。
- **持久化**：可设置打开时返回第一页，也可停在上次浏览的页。应用顺序与文件夹结构写入 Application Support；应用目录用 FSEvents 监听，安装/卸载自动更新布局。
- **性能**：图标统一降采样到 160px 并用 NSCache 限流、后台解码；布局写盘去抖；`-O` 优化编译。

## 菜单与设置

- 右键点击主界面空白区打开菜单。右键单个图标可在访达显示、隐藏应用、强制退出运行中的应用，或把可卸载的应用移到废纸篓。
- 设置支持网格尺寸、自由布局、紧凑页面、JSON 布局备份和旧版 macOS 启动台布局导入。
- 可以管理隐藏应用和额外扫描目录，并选择显示器、触发角、快捷键、背景及标签颜色。

## 环境

- macOS 26 及以上（用到 `NSGlassEffectView` / `.glassEffect`）
- 构建需要提供 macOS 27 SDK 的 Xcode 命令行工具

可通过菜单栏九宫格图标、访达或设置中的全局快捷键打开。要固定到 Dock，请在「设置 → 关于」中选择「在访达中显示以添加到程序坞」，然后拖入选中的启动入口。也可以在「设置 → 通用」中启用全局四指捏合。

## 构建

```bash
./build.sh
```

产物为当前目录下的 `Launchpad.app`。脚本从 `AppIcon.png` 生成 icns，ad-hoc 签名。

`build.sh` 用 `swiftc -O` 全模块优化编译（相比默认 `-Onone`，搜索路径快约 1.6×，二进制小约 44%）。

## 测试

```bash
./Tests/run.sh
```

覆盖滚轮齿数换算、触控板手势路由、动量取消、翻页边界、果冻曲线端点、搜索与分类等。测试会把源码编到临时目录运行，不碰用户真实布局文件。

## 打 DMG

```bash
./make-dmg.sh
```

生成 `Launchpad-1.0.dmg`，包含应用和 `Applications` 快捷方式，可直接拖入安装。

DMG 内应用是 ad-hoc 签名、未经公证。首次打开若被 Gatekeeper 拦截，右键 → 打开；或在终端执行：

```bash
xattr -cr /Applications/Launchpad.app
```

## 源码结构

| 文件 | 作用 |
|---|---|
| `Sources/AppDelegate.swift` | 窗口、菜单栏入口、全局手势与键盘/滚轮监听、玻璃外观 |
| `Sources/LaunchpadView.swift` | 主视图、翻页状态机、果冻动画曲线、页码点 |
| `Sources/DraggableGrid.swift` | 拖拽排序、文件夹交互、应用启动 |
| `Sources/LaunchpadStore.swift` | 布局持久化、FSEvents 监听、搜索过滤 |
| `Sources/FuzzyMatcher.swift` | 拼音/模糊匹配与缓存 |
| `Sources/IconProvider.swift` | 图标降采样与 NSCache |
| `Sources/Glass.swift` | 背景可读性层与控件级玻璃 |
| `Sources/Components.swift` | 分类栏、设置面板、文件夹面板等 |
| `Sources/Model.swift` | 应用扫描、分类启发式、AppLauncher |
| `Tests/PagingInputTests.swift` | 分页输入回归测试 |

## 许可

尚未指定开源许可证。
