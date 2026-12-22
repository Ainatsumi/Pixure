# Windows 构建、安装与验证

Pixure 的 Windows ZIP 保留直接解压运行的方式，也可安装到当前用户的程序目录。安装不需要 Flutter、Visual Studio 或管理员权限。若没有随包 Python，浏览和本地图库需要可用的 Python 3.10+ 与 Pillow；在线操作还需要 Microsoft Edge。安装不会修改系统 PATH、注册表或快捷方式，不会替用户安装依赖。

## 安装和修复

1. 对照 ZIP 旁的 .sha256 文件，用 Get-FileHash -Algorithm SHA256 -LiteralPath '<ZIP 路径>' 检查摘要，再完整解压。
2. 在解压目录运行 .\PixureSetup.ps1 -Action Verify。需要安装时运行 .\PixureSetup.ps1 -Action Install；也可直接运行解压目录的 pixure.exe。
3. 安装版在 %LOCALAPPDATA%\Programs\Pixure\pixure.exe。升级前先退出 Pixure，从新的解压目录执行 Install。安装器不会覆盖运行中、被修改过或含有未知文件的程序目录。
4. 在安装目录之外卸载。卸载不删除原图、下载、历史、缓存或登录资料（默认资料位置 %LOCALAPPDATA%\ImageOrganizer）。
5. 在「设置 → 运行环境」或启动错误旁点「检查运行环境」。没有可用 Pillow 时，将它装到选中的同一个 Python，例如 C:\Path\To\Python\python.exe -m pip install -r requirements.txt。必要时让 PIXURE_PYTHON 指向此解释器的完整路径，再重新检查。程序不会自动打开微软商店或登录 Edge。

```powershell
& "$env:LOCALAPPDATA\Programs\Pixure\PixureSetup.ps1" -Action Uninstall
```

如果脚本被执行策略阻止，请按 Windows 或组织的规则处理，不要更改系统策略来绕过限制。只需试用时，可直接运行已核验的解压目录里的 pixure.exe。

## 从源码生成附件

开发机需要 Flutter、Windows C++ 工具和 Python。在没有旧产物的源码目录先跑回归，再生成 Windows x64 Release。以下命令只在本地打包。

```powershell
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
python -B -m unittest discover -s test -p 'test_*.py'
flutter build windows --release --no-pub
python -B scripts/release.py package --release build/windows/x64/runner/Release --output build/local-pixure.zip
python -B scripts/release.py verify --archive build/local-pixure.zip --extract-to build/check-unpacked
```

可选 --vcrt 指向经授权的 Visual Studio x64 Microsoft.VC143.CRT 可再分发目录，以便随应用部署 C++ 运行库。未随包时需在目标机安装微软的 x64 Visual C++ Redistributable。见 [微软的许可和部署指引](https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files/)。可选 --embedded-python 指定合法的 CPython Windows embeddable distribution，其中须已有匹配架构的 Pillow，并保留 Python 和 Pillow 的许可证；不要打包开发环境、账号资料或第三方助手运行时。没有这些可选参数时，工具不会下载或安装第三方内容。

本轮独立试用包内置 CPython 3.14.11 和 Pillow 13.0.0。数据分别来自 [Python.org x64 embeddable ZIP](https://www.python.org/downloads/release/python-31411/) 和 [PyPI 的 CPython 3.14 Windows x64 wheel](https://pypi.org/project/pillow/13.0.0/#files)。随附 CPython 的 PSF 许可与 Pillow 的 MIT-CMU 和原始通知，见 runtime/python/LICENSE.txt、runtime/python/packages/pillow-13.0.0.dist-info/licenses/LICENSE 和 runtime/python/ORIGINS.json。

本机独立试用包曾用 Visual Studio 2022 的应用本地 C++ 运行库；公开 ZIP 使用 --system-vcrt，不附带微软 C++ DLL（包括官方 Python 压缩包中重复附带的 DLL）。目标机无该运行库时，从 [微软官方站点](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist?view=msvc-170) 安装 x64 版。Flutter 和 Dart 的第三方通知在 data/flutter_assets/NOTICES.Z。

先按上游发布页核对两个下载文件的 SHA-256，再在一次性位置用 python -B scripts/prepare_runtime.py --python-zip <ZIP> --pillow-wheel <WHL> --output <新目录> 离线展开。这一步保持 _pth 隔离，只加入包内 packages 路径；没有运行 pip 或修改系统。CPython ZIP 的 SHA-256 为 52b9775fe08eb7344068fb2ea161482cd78fdccbbe921603271cd60aaaec5964，Pillow wheel 为 f7cbb7a64e7ec664775195e4f81923bc8a93d9451b963f844e59118f63147a7a。随后将新目录传给打包器的 --embedded-python；验证器会使用 ZIP 中同一解释器做桥接握手。

## 生成标准发布附件（离线，不上传）

本地试用版保留 `+构建号` 的 ZIP 名，例如 `Pixure-0.1.0-beta.12+25-windows-x64.zip`。准备标准发布附件时，传入试用 ZIP 和同目录下现有的校验旁车。阶段命令核对源旁车与 ZIP、验证内容，然后在尚不存在的目录生成 `Pixure-0.1.0-beta.12-windows-x64.zip`、同名 `.sha256` 和 `pixure-release-plan.json`。复制前后 ZIP 字节一致，包内原生版本仍带构建号。标签与附件名从包内版本推导，不能为别的版本复用。

```powershell
python -B scripts/release.py stage-distribution --archive "build/Pixure-0.1.0-beta.12+25-windows-x64.zip" --output-directory build/pixure-distribution --expected-tag v0.1.0-beta.12
python -B scripts/release.py preflight-distribution --directory build/pixure-distribution --expected-tag v0.1.0-beta.12
```

预检会比对实际文件名、旁车内容、预计的官方附件 URL、大小、摘要和包内文件，并用客户端的只读核验规则再检查一次。仅 ZIP 和旁车是候选发布附件；本地清单明确标记未发布。两个命令都不访问 GitHub、不解压、不运行程序、不签名或上传。实际发布仍需另行核对远程附件与 GitHub 提供的摘要。

## 干净 Windows 验收

使用没有 Flutter、Visual Studio 的 Windows 10/11 x64 虚拟机或实体机，配置应用依赖或使用含运行时的包。核对两个版本的 ZIP 摘要并分别解压。从仓库复制 scripts/check_install.ps1 和 scripts/smoke_windows.py 到同一目录，以 -BeforeBundle、-AfterBundle、-ProbeRoot、-Python 指定两个解压文件夹、一个尚不存在的临时目录和一个可用 Python 完整路径。用 -RequireBundledAfter 还能验证新版在无外部 Python 指定时确实启动包内解释器。测试会使用隔离资料，验收启动、升级、未知文件保护、卸载和资料哈希。

另以普通用户权限用低版本 Python 和缺 Pillow 的 Python 核对提示；卸载后重装，验证合成数据留存。记录 Windows 版本、构建号、ZIP SHA-256、依赖情况、未通过用例和对应 Git 提交。清空已有系统的开发工具 PATH，不等于在从未安装开发工具的新系统上验收。
