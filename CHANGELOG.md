# Changelog / 更新日志

[Online Changelog / 在线更新日志](https://kzwrime.github.io/Trio/changelog.html) · [Documentation / 使用文档](https://kzwrime.github.io/Trio/docs.html) · [GitHub Releases](https://github.com/kzwrime/Trio/releases)

All releases are universal macOS binaries (`arm64` & `x86_64`) targeting macOS 14.0+ and signed locally with `Trio Local Signing`.

---

## [v1.1.1] - 2026-12-29

- **Release**: [Trio 1.1.1](https://github.com/kzwrime/Trio/releases/tag/v1.1.1)
- **Download**: [`Trio-1.1.1-universal.zip`](https://github.com/kzwrime/Trio/releases/download/v1.1.1/Trio-1.1.1-universal.zip) (1.8 MB)
- **SHA-256**: `6e19737237a97520a479f563872d72734b181ab2d706b8eb3afb94b3f895b2b0`

### Fixed / 修复
- **Alt+Tab unexpected parking / 修复切换器意外停住需按回车的问题**:
  - Changed "Double-tap Option+Tab to stay open in search" to default off (still toggleable in Settings; pressing `Space` or typing while holding `⌥` still parks on demand), and restricted double-tap detection to same-scope forward presses.
  - Shortened modifier hold grace to 50 ms, sampled modifier state immediately on open, and committed instead of parking when unmodified typing arrives right after releasing `⌥`.
  - Added pass-through `flagsChanged` monitoring in `KeyInterceptor` with drain-timer teardown guards so releasing the modifier commits immediately (0–2 ms event-driven latency).
- **Mouse interaction & multi-display switcher issues / 修复鼠标位置引发的切换器异常**:
  - Disabled panel mouse hit-testing during the initial 60 ms hidden reveal window (`ignoresMouseEvents`) and reset the pointer anchor when the panel appears or during keyboard navigation/filtering, preventing silent selection jumps or stray clicks when the cursor rests near screen center.
  - Deduplicated pointer movement inside the active tile so minor cursor motion does not cancel live `WindowPeek`.
  - Paired `mouseDown`/`mouseUp` inside visible tile clips, enabled first-mouse clicks, and reset scroll position on open and filter changes.
  - Fixed dual-display screen edge and Dock detection (`NSScreen.underMouse`) via unified AppKit geometry matching (`Geometry.screenIndex(for:in:)`).

### Improved / 优化
- **Regression coverage / 自动化验证补强**: Added unit tests for `SwitcherPointerGuard` and multi-display screen matching (59/59 core tests) plus headless focus/commit timing checks in the UI harness.

---

## [v1.1.0] - 2026-12-25

- **Release**: [Trio 1.1](https://github.com/kzwrime/Trio/releases/tag/v1.1.0)
- **Download**: [`Trio-1.1-universal.zip`](https://github.com/kzwrime/Trio/releases/download/v1.1.0/Trio-1.1-universal.zip) (1.8 MB)
- **SHA-256**: `7b24eb4564d1706d722baca57fb2910665d6b676d42d2126b207dda5de4b15c2`

### Added / 新增
- **Pinned image right-click toolbar / 贴图右键工具栏**: Right-click any pinned screenshot to show/hide its floating toolbar or switch directly to Select/Move and all 8 annotation tools from the context submenu—including while actively annotating.
- **Pin toolbar Save & Copy buttons / 贴图工具栏补全保存与拷贝**: Added direct Save and Copy actions to the floating pin annotation bar.

### Improved / 优化
- **Mosaic redaction workflow / 马赛克打码体验**: Removed the ink brush fill option so mosaic is the default fill (keeping Mosaic and Solid fills across Freehand and Rectangle shapes).

### Fixed / 修复
- **Stable mosaic colors & fixed canvas grid / 修复马赛克变色与闪烁**: Locked the sampled palette per drawn mosaic stroke and anchored mosaic cells to a fixed canvas grid with per-cell coordinate hashing, preventing new strokes from altering older ones and stopping cells from shimmering during long curved strokes.
- **Stable annotation toolbar placement / 修复工具栏展开时跳动**: Reserved the expanded two-row height up front for both capture and pin toolbars so switching to tools with secondary options (such as Arrow) no longer makes the bar jump from below to above.
- **Pin state synchronization / 修复贴图交互状态同步**: Fixed state sync during zoom, drag, and canceled save dialogs.

---

## [v1.0.0] - 2026-12-24

- **Release**: [Trio 1.0](https://github.com/kzwrime/Trio/releases/tag/v1.0.0)
- **Download**: [`Trio-1.0-universal.zip`](https://github.com/kzwrime/Trio/releases/download/v1.0.0/Trio-1.0-universal.zip) (1.8 MB)
- **SHA-256**: `aba162db5c8f958b6451a2157450c23a6d5d104e37bc35acdb6c476bb25f3cba`

### Added / 新增
- **Window Switcher / 窗口切换器**: Native `⌥Tab` / `⌥\`` switcher with Card and List styles, live fuzzy search, adjustable-delay in-place `WindowPeek`, cross-Space focus, and mouse hover/click support.
- **Clipboard History / 剪贴板历史**: Menu-bar-triggered history (`⇧⌘V`) supporting text, images, files, pinning, search, paste-as-plain-text, and privacy filters for concealed/password-manager items.
- **Screenshot Capture, Annotation & Pinning / 截图、标注与贴图**: Region/window capture (`⇧⌘A`), 8 annotation tools (rectangle, ellipse, arrow, line, freehand, mosaic/solid redaction, text, numbered step badges), floating translucent desktop pins, and quick export.
- **Scrolling Capture & Region Recording / 滚动长截图与区域录屏**: Automated scrolling capture with seamless image stitching and H.264/MP4 region recording with countdown and cursor options.
- **Kernel Sandbox & Offline Architecture / 内核沙箱与零依赖架构**: Pure Swift + AppKit universal binary (`arm64` & `x86_64`) with zero third-party dependencies and Seatbelt kernel sandboxing disabling networking and subprocess creation in the main process.
