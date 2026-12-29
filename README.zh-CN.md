# Trio

[English](README.md) · [在线说明书](https://kzwrime.github.io/Trio/) · [更新日志](https://kzwrime.github.io/Trio/changelog.html) · [安全策略](SECURITY.md)

Trio 是一款原生 macOS 菜单栏工具，集成窗口切换、剪贴板历史、截图贴图标注、滚动长截图与区域录屏。采用 Swift 与 AppKit 编写，无第三方依赖。

- **系统要求**：macOS 14.0 及以上（通用二进制：`arm64` 与 `x86_64`）
- **实测环境**：macOS 26.6（Apple 芯片）
- **应用体积**：约 4.7 MB，仅驻留菜单栏（`LSUIElement`）
- **网络隔离**：主进程通过内核沙箱禁止联网与创建子进程

## 下载

- **[下载 Trio 1.1.1（`Trio-1.1.1-universal.zip`，1.8 MB）](https://github.com/kzwrime/Trio/releases/latest/download/Trio-1.1.1-universal.zip)**
- [SHA256SUMS.txt](https://github.com/kzwrime/Trio/releases/latest/download/SHA256SUMS.txt)（`6e19737237a97520a479f563872d72734b181ab2d706b8eb3afb94b3f895b2b0`）
- [更新日志](CHANGELOG.md)（[在线查看](https://kzwrime.github.io/Trio/changelog.html)）
- [发布页（Releases）](https://github.com/kzwrime/Trio/releases/latest)

由于该版本使用本地自签名证书且未经 Apple 公证，首次启动前请校验哈希值并移除隔离属性：

```zsh
shasum -a 256 -c SHA256SUMS.txt
ditto -x -k Trio-1.1.1-universal.zip /Applications/
xattr -dr com.apple.quarantine /Applications/Trio.app
open -a /Applications/Trio.app
```

## 完整使用文档

中英双语说明书（安装步骤、Gatekeeper 处理、系统权限、快捷键速查、安全边界与卸载方法）已部署至：

**[https://kzwrime.github.io/Trio/](https://kzwrime.github.io/Trio/)**

## 从源码构建

需要安装 Xcode 命令行工具（`xcode-select --install`）。

```zsh
git clone https://github.com/kzwrime/Trio.git
cd Trio

# 运行核心逻辑单元测试
./Scripts/test.sh

# 编译通用版 Trio.app（输出至 ./dist/Trio.app）
./Scripts/build.sh

# 安装并启动
ditto ./dist/Trio.app /Applications/Trio.app
open -a /Applications/Trio.app
```

构建缓存和本地自签名钥匙串默认存放在 `./.build-work`（可通过环境变量 `TRIO_WORK_DIR` 覆盖）。`signing/` 目录包含私钥材料，已写入 `.gitignore`；**切勿提交或分发 `.build-work/signing`**。

## 所需系统权限

1. **辅助功能**（`Privacy_Accessibility`）：用于窗口切换、滚动长截图自动滚动及选中剪贴板条目后粘贴。
2. **屏幕录制**（`Privacy_ScreenCapture`）：用于截图、窗口缩略图与预览、滚动长截图及录屏。授权后需重新启动 Trio。
3. **从其他 App 粘贴**（`Privacy_Pasteboard`）：建议设为「允许」，以避免系统反复弹出确认提示。

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `Sources/TrioCore` | 纯逻辑模块，不依赖 AppKit（窗口排序与搜索、长图拼接、剪贴板策略与加密、标注渲染） |
| `Sources/CSystem` | 沙箱初始化及私有窗口接口动态查找的唯一入口 |
| `Sources/Trio` | AppKit 界面、全局热键、截图遮罩、录屏与系统集成 |
| `Tests/TrioCoreTests` | `TrioCore` 单元测试 |
| `Scripts/` | 构建、测试、签名、发布及端到端验证脚本 |
| `docs/` | 部署至 GitHub Pages 的中英双语静态说明书 |

## 默认快捷键

| 功能 | 快捷键 |
| --- | --- |
| 切换窗口（加 `⇧` 反向） | `⌥Tab` |
| 切换当前应用的窗口 | ``⌥` `` |
| 剪贴板历史 | `⌥V` |
| 截图 | `⌥A` |
| 截图并贴住 | `⌥S` |
| 延时截图（再按一次取消） | `⌥⇧A` |
| 录屏 / 停止录屏 | `⌥R` |
| 贴出剪贴板内容 | `⌥P` |

所有全局快捷键均可在「设置」中自定义。

## 分发说明

本地构建版本使用自签名证书（`Trio Local Signing`），未经 Apple 公证。运行未公证的预编译包前，需先移除下载隔离属性，或直接从源码自行构建。使用 Developer ID Application 证书进行公证和 DMG 打包的流程见 `Scripts/release.sh`。

由于公开 API 无法精确区分窗口 ID、Space 及直接切换到指定窗口，Trio 在 `Sources/CSystem` 中动态调用了少量 macOS 私有接口，因此无法上架 Mac App Store，且在 macOS 大版本更新后可能需要适配。
