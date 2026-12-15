# Pixure Flutter 版

Pixure 的独立 Windows 客户端，支持 Pixiv 在线浏览和本地图库。

## Windows 测试版

从 [GitHub Releases](https://github.com/Ainatsumi/Pixure/releases) 下载 Windows x64 ZIP 并完整解压，在解压目录运行 `pixure.exe`。运行需要本机安装 Microsoft Edge、Python 3.10 或更新版本，以及 Pillow。可在解压目录运行 `python -m pip install -r requirements.txt` 安装 Pillow。

各版本的功能变更和验证记录见[更新报告](CHANGELOG.md)。

## 运行与构建

需要 Flutter 3.50.3、Visual Studio 的「使用 C++ 的桌面开发」工作负载、Python 3.10 或更新版本、Pillow，以及 Microsoft Edge。

将 Flutter 和 Python 加入 PATH，在项目根目录运行以下命令。

```powershell
python -m pip install -r requirements.txt
flutter pub get
flutter run -d windows
```

生成 Windows 发布版时运行以下命令。可执行文件及其 DLL 和数据位于 `build/windows/x64/runner/Release/`。

```powershell
flutter build windows --release
```

程序会查找本机的 Python，可用环境变量 `PIXURE_PYTHON` 指向已有 Pillow 的 `python.exe`。

## 使用

- 启动打开日榜，左侧栏的「榜单」按钮可切换周榜、月榜、新人榜、原创榜、男性向、女性向和 R-18 榜。各榜与最近一次搜索分别保留已加载的作品和滚动位置。R-18 榜遵循当前 Pixiv 账号的显示权限。
- 按 `Ctrl+F` 聚焦搜索框，输入关键词、Pixiv 作品链接或作品 ID 后按回车。输入至少两个字符并停顿 350 毫秒后，默认向 Pixiv 请求候选标签。链接和纯数字 ID 跳过联想。可在「发现」关闭在线建议。
- 「发现」分别显示 Pixiv 热门标签和本机探索标签。最近 30 个搜索词保存在本机，可逐条删除或清空。同一 Windows 用户的不同 Pixiv 账号共用这些记录和屏蔽设置。
- 在「发现」点「标签屏蔽」添加或移除完整标签，忽略英文大小写。只隐藏列表中带有匹配标签的作品，缺少标签的数据、作品直达和本地图库不受影响。整页被隐藏时可点「加载更多」。
- 搜索框旁的「筛选」支持作品类型、发布时间、精确标签、仅全年龄、排除 AI 生成、从旧到新和最小宽度。筛选由 Pixiv 执行。
- 向下滚动接近底部时，Pixiv 自动请求下一页。可在「设置」关闭「接近底部时自动加载」，也可随时点列表末尾的「加载更多」。
- 向下滚动一屏后，点右下角「回到顶部」，再点同一位置的「返回刚才位置」可回到原处。手动滚动后取消这次返回。本地图库也支持这两个操作。
- 刷新或加载更多失败时，图库保留已有作品。用标题区的「重试刷新」或「重试加载更多」继续刚才的操作。
- 单击作品在右侧预览，点工具栏的「固定预览栏」让它常驻，按 `Esc` 收起。双击进入大图，宽窗口可展开或收起作品信息。多页作品可以点底部缩略图跳页，也可用左右方向键或按钮翻页。点击作品信息中的作者名、「相似作品」或标签，可在图库中继续浏览，接近底部时自动翻页。用「返回作品」或 `Esc` 回到之前看的一页。
- 单页看图时滚轮缩放，放大后拖拽。顶部百分比以适应窗口为 100%，点击百分比或按 `0` 复位。Pixiv 作品可点「原图」切换至原始文件，单页翻页沿用该清晰度。图片进入预览缓存，保存文件仍需点「下载原图」。超过 32 MiB 的图片请直接下载。
- 多页作品按 `M` 或点右上角「连续阅读」切换为纵向阅读，使用滚轮或鼠标拖动。页码按视口顶部所在页计算，缩略图、左右方向键和下载当前页仍可使用。切换阅读模式保留页码，恢复常规预览清晰度。
- 启动时会校验专用 Edge 的 Pixiv 登录状态。确认登录成功后，Pixure 会自动收起登录窗口、更新状态并回到原作品或列表。提前关闭登录窗口可取消。
- 左侧栏可直接点击「我的收藏」或「我的关注」，各自切换公开与私密。收藏作品沿用图库的预览与下载，关注列表点击作者可打开作品图库。右上角账号菜单的「在 Edge 登录」可打开专用登录窗口。
- 点击左侧栏的「为你推荐」查看登录账号的推荐作品。精选横幅展示列表中的横向作品，点击「查看作品」打开大图。向下滚动可追加新作品，刷新会重新获取一批推荐。点击「关注动态」查看已关注作者的新作品。
- 从作品详情点击作者名，或者从「我的关注」点击作者，打开作者主页。点「简介」查看全文。点「关注」选择公开或私密，点「已关注」可以确认取消。
- 点卡片的爱心或查看器里的「收藏」，可选公开或私密。点击「已收藏」可取消收藏，结果会同步到图库的「我的收藏」。
- 从左侧栏打开「最近浏览」。双击多页作品可接着看上次停留的页。最多保留 100 部作品的本机记录，可从列表清空。
- 在多页大图里点击「下载原图」，可选「下载当前页」或「下载全部」。下载期间可以继续浏览，底部显示进度、保存位置和重试入口。重试会校验并复用已经保存的页。默认保存到 `%LOCALAPPDATA%\ImageOrganizer\pixiv\<作品ID>`，工具栏可调整本次会话的保存位置。
- 切到「本地图库」并打开文件夹，或按 `Ctrl+O` 直接选目录。图库会扫描所选文件夹及其子文件夹。单击图片在右侧预览，双击看大图，右键菜单和预览面板都可以复制图片的完整路径。
- 左下角「设置」可切换星紫、樱粉和薄荷主题，调整排列密度、标题与作者、精选横幅及看图信息栏。
- 本地图库默认网格，Pixiv 默认瀑布流。工具栏可切换两种布局，应用会分别保存每个图库的选择。

## 开发与续做

- `lib/` 是 Flutter 界面和 Dart 客户端。进程间通信使用标准输入输出。
- `bridge/` 包含桥接和 Pixiv、本地图片扫描所需的 Python 核心，Windows 构建会随应用打包这部分源码。运行需要本机 Python 和 Pillow。
- [PROGRESS.md](PROGRESS.md) 记录已验证的流程，[PIXIV_GOALS.md](PIXIV_GOALS.md) 记录 Pixiv 迭代目标，[TODO.md](TODO.md) 记录旧版待移植功能。
- 每次更新递增 `pubspec.yaml` 的版本号和构建号，并在 [CHANGELOG.md](CHANGELOG.md) 记录用户可见变更、验证结果和已知限制。发布时以该版本的报告作为 GitHub Release 说明。

```powershell
flutter analyze
flutter test test/widget_test.dart
```

### 开发参考

后续各批开发都可以对照这两个客户端的相关流程，并结合 Pixure 的 Windows 交互、现有图库和 Edge 登录方式取舍。

- 作品浏览、发现、画师页和下载交互。 [Pixiv-Shaft](https://github.com/CeuiLiSA/Pixiv-Shaft)
- Flutter 桌面布局、账号入口、收藏和关注。 [pixez-flutter](https://github.com/Notsfsssf/pixez-flutter)
- 收藏请求和作品收藏状态字段。 [PixivNow Web API 参考](https://github.com/FreeNowOrg/PixivNow/blob/master/docs/pixiv-web-api.md#9-bookmarks)
