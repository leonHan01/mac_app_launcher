# Mac Launcher

[English](README.md)

Mac Launcher 是一款使用 Objective-C 和 AppKit 构建的原生 macOS 应用启动器。它以 Launchpad 风格的全屏网格展示已安装应用及其系统图标，支持按显示名称、应用文件名、全拼和拼音首字母搜索。应用发现、搜索和偏好设置都在本机完成。

[快速上手](#快速上手) · [操作](#操作) · [验证](#验证) · [浏览器预览](#浏览器预览)

构建原生应用请运行 `./build-macos.sh`。浏览器预览适合检查布局，应用扫描、启动和窗口行为请在原生版本中确认。

## 快速上手

**适用范围**　macOS 13.0 及以上的 Apple Silicon Mac。

1. **安装并打开。** 打开 ARM64 DMG，将 `Mac Launcher.app` 拖入「应用程序」，然后从该文件夹打开。需要自行构建时，可参照[从源码构建](#从源码构建)。
2. **搜索并启动。** 如果 Notes 的显示名为「备忘录」，可以输入 `bwl`、`beiwanglu` 或 `bei wang lu`。结果高亮后按回车，或直接点击图标打开。
3. **再次唤起。** 搜索框为空时，按 Esc 隐藏启动器后，点击 Dock 图标即可重新打开。也可在设置中启用全局快捷键。

### 从源码构建

安装 Xcode Command Line Tools 后，在仓库根目录运行以下命令。

```bash
./build-macos.sh
open "build/Mac Launcher.app"
```

构建脚本先运行无窗口逻辑检查和生命周期源码检查，再编译 ARM64 应用。产物为 `build/Mac Launcher.app` 和 `build/Mac-Launcher-<版本>-arm64.dmg`，版本从 [native/Info.plist](native/Info.plist) 读取。1.5.9 的 DMG 为 `build/Mac-Launcher-1.5.9-arm64.dmg`。

脚本使用 ad-hoc 签名。在其他 Mac 上首次打开时，macOS 可能会要求在「系统设置 → 隐私与安全性」中确认。

## 应用截图

![Mac Launcher 主界面，包含全屏应用网格、搜索框和设置按钮](docs/launcher-screenshot.png)

上图使用 Sonoma 壁纸和示例应用排列。实际界面沿用你的桌面壁纸和应用顺序。

## 操作

| 操作 | 效果 |
| --- | --- |
| 输入名称、拼音或首字母 | 搜索应用并高亮最佳匹配 |
| 方向键 / 回车 | 编辑搜索词时左右键移动光标，按 ↓ 后用方向键选应用。回车只打开高亮的应用 |
| 点击图标 | 立即发出启动请求。等待超过 300 毫秒后可改选其他应用，12 秒后自动停止等待 |
| 滚轮、触控板、页面圆点、Page Up / Page Down | 翻页，每次触控板手势最多翻一页 |
| 搜索为空时拖动图标 | 调整顺序并自动保存。隐藏的应用保留位置，同一应用的不同副本按安装路径独立保存排序与隐藏状态，重装到原路径时沿用原设置 |
| 右上角设置 | 可仅查看已隐藏应用，搜索后批量恢复只作用于匹配项，支持撤销 |
| `⌘K` | 聚焦当前搜索框 |
| 全局唤起快捷键 | 在鼠标所在显示器打开启动器并聚焦搜索框。默认关闭，可在设置中选择 `⌃⇧空格`、`⌃⇧L` 或 `⌃⌘L` |
| `Esc` 或点击网格外空白处 | Esc 依次停止等待、清空当前搜索、关闭设置或隐藏启动器。停止等待不会取消已提交给系统的启动请求。点击空白直接关闭设置或隐藏启动器 |
| `⌘Tab` 切换到其他应用 | 立即隐藏启动器，保留后台进程和全局快捷键 |
| `⌘Q` | 完全退出 |

## 架构与性能

[原生实现](native/LauncherApp.m)使用 AppKit 构建搜索框、应用网格和设置列表。`AppDelegate` 管理窗口生命周期、当前页和选中状态。应用扫描和位图处理在后台执行，结果由主线程合并到界面。

```mermaid
flowchart LR
    Bundles["本机 .app 应用包"] --> Discovery["应用发现与 FSEvents"]
    Discovery --> Model["LauncherApplication（元数据与拼音字段）"]
    Model --> Search["搜索与分页"]
    Search -->|当前页结果| UI["AppKit 界面"]
    UI -->|搜索词| Search
    Model -->|路径和资源版本| Icons["图标加载与 NSCache"]
    UI -->|可见项和显示缩放| Icons
    Icons -->|更新可见图标| UI
```

- **应用发现。** 首次在后台最多并发读取两个应用，扫描目录包括 `/Applications`、`~/Applications` 和 `/System/Applications`。FSEvents 只监听已存在的应用目录，在后台筛选变更路径。再次打开时检查新增目录。再次唤起时先显示内存列表，再处理隐藏期间积累的变更。目录结构变化或事件丢失时全量扫描。监听不可用时，重新唤起最多每分钟触发一次回退扫描。
- **拼音搜索。** `CFStringTransform` 将显示名称转成连续全拼和首字母索引。每次查询只为每个候选评分一次。名称优先于全拼和首字母，同一字段内按精确、前缀、包含的顺序排序。
- **图标加载。** 后台队列每批最多处理 4 个图标，优先加载当前页或设置面板的可见行。通过 `NSWorkspace` 获取系统图标后，按显示器缩放比例生成位图。`NSCache` 按路径、资源版本和像素尺寸缓存位图，配置 32 MiB 成本软预算及 256 项数量限制。模型以弱引用持有图标，可见视图保留正在显示的图像。翻页会取消旧页尚未开始的请求，隐藏后停止派发图标任务。加载失败的图标可在应用资源版本变化后重试。设置面板复用已加载图标，缓存未命中时以 38 点为基准尺寸生成位图。
- **网格与壁纸。** 悬停时高亮图标，常用屏幕采用 7 列 5 行网格，较小屏幕自动减少行列，翻页通过复用界面视图和位移动画完成。打开和隐藏时使用淡入淡出动画。显示器变化时保留搜索、选中项和设置面板状态。ImageIO 将壁纸降采样至长边最多 1536 像素，再用 Accelerate 在后台生成静态模糊底图。外观和对比度变化仅更新色罩，启用「减少透明度」时使用不透明背景。
- **启动与本地偏好。** `NSWorkspace` 异步打开选中的应用，成功后隐藏启动器，失败时显示提示。Carbon 注册全局快捷键，`NSUserDefaults` 保存快捷键、隐藏项和图标顺序。

## 验证

在仓库根目录运行默认检查。

```bash
./scripts/check-launcher-logic.sh
./scripts/check-lifecycle.sh
```

如需检查 AppKit 布局约束和拖拽预览，在 macOS 图形会话中运行 `./scripts/check-launcher-logic.sh --layout`。

以下记录对应 2026 年 12 月 27 日验证的本地 1.5.9 源码。

| 验证项 | 状态 |
| --- | --- |
| 无窗口逻辑检查 | 通过，210 项断言 |
| 生命周期源码检查 | 通过，覆盖隐藏与从 Dock 重新唤起的源码路径 |
| AppKit 布局与拖拽预览 | 通过，含九种显示尺寸的逐格检查 |
| DMG 安装与首次启动 | 本次未验证 |
| 冷启动与重新唤起耗时 | 本次未测量 |

## 浏览器预览

浏览器预览使用示例应用数据并模拟启动。运行本地服务器后打开 <http://localhost:4173>。

```bash
python3 -m http.server 4173
```

## 项目结构

| 路径 | 用途 |
| --- | --- |
| [native/LauncherApp.m](native/LauncherApp.m) | AppKit 界面、应用发现、搜索与图标加载 |
| [native/Info.plist](native/Info.plist)、[native/Assets/](native/Assets/) | 应用包元数据与纸飞机图标资源 |
| [build-macos.sh](build-macos.sh) | 执行检查、编译、签名并打包 ARM64 应用 |
| [scripts/](scripts/)、[tests/](tests/) | 无窗口逻辑、生命周期源码及可选布局检查 |
| [index.html](index.html)、[script.js](script.js)、[styles.css](styles.css) | 浏览器预览 |

## 许可证

本项目目前尚未指定许可证。
