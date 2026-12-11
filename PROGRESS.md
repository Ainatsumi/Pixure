# Pixure Flutter 版进度

## 首阶段

- 在独立目录开发 Windows 版 Flutter 界面，原版仍从上一级目录启动。
- 通过 Python 桥接复用现有 Edge 登录配置、Pixiv 读取、预览缓存和原图下载。
- 首个验收流程为打开日榜、搜索作品、打开多页预览、下载原图。

## 2026-12-11

- Flutter 3.50.3 已装到 `D:\pixure-dev\flutter`，依赖可正常解析。
- Python 桥接走标准输入输出，旧版 Python 源码和专用 Edge 登录目录沿用原路径。
- 真实 Pixiv 请求已通过。日榜 50 件且可翻页，搜索「初音ミク」返回 60 件。作品 `153006759` 返回三页，前两张预览成功解码，下载的三张原图按页核对尺寸一致。下载验收用临时目录。
- Flutter 界面已接入日榜、搜索、网格与瀑布流切换、预览侧栏、多页大图、登录和原图下载。
- Dart 客户端用真实会话通过了日榜、搜索、三页预览和三张原图保存，收到四条下载进度。
- Flutter 组件测试用样例数据跑通日榜、提交搜索、打开预览、翻页和下载。
- Dart 静态分析通过。
- `flutter doctor -v` 确认 Visual Studio C++ 工具链缺失。微软签名有效的安装包在 `D:\pixure-dev\vs_BuildTools.exe`，当前执行环境拦截了提升权限安装。
- `flutter build windows --debug --no-pub` 已下载 Windows 引擎资源，停在 Visual Studio 工具链检测。桌面窗口实机验收待完成。
- Visual Studio Build Tools 2022 后续已装到 `D:\DevTools\VS2022BuildTools`，下载缓存放在 `D:\DevTools\VSCache`。`flutter doctor -v` 已识别工具链与 Windows SDK 10.0.26100.0。
- `flutter build windows --release --no-pub` 成功。发布版在 `build\windows\x64\runner\Release\pixure.exe`，随包 Python 桥接响应通过。
- Windows 实机启动时发现旧的 Pixure 无界面 Edge 进程残留。已正常关闭残留实例，并修复共用 Python 会话恢复。隔离配置实测能识别上次留下的浏览器 ID，关闭该会话并启动新的会话。
- 修复后，Windows 发布版实测显示日榜、搜索「初音ミク」、进入作品 `153006759` 并翻到第 2/3 页。下载路径输入框已改为自动选中原路径，并校验 Windows 路径格式。
- Windows 原图下载复测通过。从查看器下载作品 `153006759`，界面显示保存成功，指定目录中的三张 JPEG 均完整解码。尺寸依页为 1536 × 2188、1572 × 2200、1735 × 1319。测试使用临时目录。
- 保存路径交互回归测试、Dart 静态分析和 Windows 发布构建均通过。当前发布版已包含会话恢复和路径校验修复。

## 本地图库

- 已接入原生 Windows 文件夹选择器和本地图片扫描。Pixiv 和本地图库共用卡片、预览侧栏和大图查看器。右键或预览面板可复制图片绝对路径。
- 本地图库默认网格，Pixiv 默认瀑布流。两边的布局选择独立保存到 `pixure_flutter/layouts.json`。
- Dart 与 Python 联调已读取中文目录内的 PNG 和子目录 TIFF，确认缩略图缓存复用、PNG 透明通道和原文件字节保持正确。已验证布局设置写入后可重新读取。
- 两项 Flutter 组件测试通过，覆盖 Pixiv 旧流程和本地选目录、预览、复制路径、独立布局切换。
- Windows 发布版实测通过原生文件夹选择、中文路径扫描、缩略图、侧栏预览、大图查看和本地布局切换。此次选用样图，Pixiv 流程沿用上一轮实机验收和本轮组件回归结果。
- 原发布版窗口正在运行，本轮发布到单独目录 `build\local-gallery\windows\x64\runner\Release\pixure.exe`。

## Pixiv 登录

- Flutter 启动时检查登录状态。关闭专用 Edge 登录窗口后再次校验，游客关窗时仍显示未登录。
- 账号设置页的只读校验已用现有会话与隔离游客会话确认可区分。桥接只返回登录状态。
- 明确的登录要求会在大图或下载反馈里提供重新登录入口。登录成功后重试原作品预览或回到原作品，保留当前浏览列表。
- Dart 静态分析与三项 Flutter 组件测试通过。Windows 发布版已构建到 `build\pixiv-login\windows\x64\runner\Release\pixure.exe`。
- Windows 实机取消登录已通过。测试在隔离配置中打开真实 Edge 后直接关窗，校验仍为未登录，原作品查看器保持打开。
- 过期恢复通过。测试先为作品 `153006759` 注入明确的登录要求，再由用户在隔离 Edge 中实际登录并关窗。真实账号校验返回已登录，原查看器重新请求并取得同作品三页。过期信号为受控模拟。
- 重启通过。连续启动两个独立的 Windows 发布版进程，均从现有专用 Edge 配置校验为已登录。现有 Windows 上的正常登录资料用于只读校验。
- Python 的五项 Pixiv 核心回归测试通过。

## Pixiv 自动识别登录

- Flutter 登录入口已接入可见的专用 Edge 会话。浏览器打开期间，独立后台页面校验 Pixiv 账号状态。确认登录后关闭该登录窗口并返回原作品。
- 用户提前关闭窗口时，桥接结束等待并做一次最终校验。游客仍为未登录，查看器保留原作品。
- Windows 发布版已重新构建到 `build\pixiv-auto-login\windows\x64\runner\Release\pixure.exe`。三项 Flutter 组件测试和五项 Python Pixiv 回归通过。
- Windows 实机在隔离游客会话中直接关闭 Edge，验证取消后原作品不变。
- 已由用户在隔离 Edge 中实际登录。Pixure 在关窗前识别成功，自动关窗并重新读取原作品三页。随后重启也校验为已登录。
- 实测发现 Windows 可能把焦点交给其他窗口，已接入原生窗口激活。若系统限制激活，Pixure 会用任务栏提示。
- 最终发布版用已有专用 Edge 会话复测通过自动确认、关窗、恢复同作品三页和 Pixure 前台激活。静态分析与组件回归通过。
- 正式版日常配置复测通过。触发一次登录、确认登录窗口自动关闭，再将 Pixure 及本次启动的后台进程全部退出。重新打开正式版后，右上角显示「已登录 Pixiv」，日榜作品正常加载。重启后的 14 秒内观察到 0 个由 Pixure 启动的可见 Edge 窗口。

## 旧版封存

- Tkinter 版完整封存于工作区的 `archive/pixure-tkinter`。
- Flutter 版的 Python 桥接与运行所需模块现位于本项目的 `bridge/`，独立检出即可构建。日常数据目录仍由应用配置决定。
- [TODO.md](TODO.md) 记录了旧版本地整理、查重及维护功能的移植待办。
- 归档后重新构建 Windows 发布版，三项 Flutter 组件测试通过。

## 续做

按 [TODO.md](TODO.md) 或后续 Pixiv 企划选取一批功能继续实现。
