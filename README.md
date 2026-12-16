# buildQt

[![build-qt-android](https://github.com/PotatsoX/buildQt/actions/workflows/build-qt-android.yml/badge.svg?branch=main)](https://github.com/PotatsoX/buildQt/actions/workflows/build-qt-android.yml)
[![build-qt-desktop](https://github.com/PotatsoX/buildQt/actions/workflows/build-qt-desktop.yml/badge.svg?branch=main)](https://github.com/PotatsoX/buildQt/actions/workflows/build-qt-desktop.yml)

在 GitHub 托管的 **Windows runner** 上从源码构建 Qt，产物直接可用：

| 流水线 | 内容 | 产物 |
|---|---|---|
| `build-qt-android` | Android 版 Qt（NDK 交叉编译）+ 同轮自建的 Windows host 工具 | `qt-<ver>-android-<abi>-windows-host.7z`（target + host 双前缀 + manifest） |
| `build-qt-desktop` | Windows 桌面版 Qt，Qt5/Qt6 × MSVC/MinGW 共 4 个组合；Qt6 另起独立 job 并行生成 HTML + QCH 文档，也可用 `docs_only` 单独只生成文档 | `Qt_<ver>-<linkage>_<compiler>.7z`；`Qt_<ver>-docs_<compiler>.7z` |

> 本仓库只构建 Qt 前缀，不构建、不签名 APK；APK 打包属于使用方的 `androiddeployqt + Gradle` 流程。

## 工具链版本

依据 [Qt 6.12 Tools and Versions](https://wiki.qt.io/Qt_6.12_Tools_and_Versions) 的 Windows 11 24H2 x86_64 列，全部在 workflow 里钉死版本，不使用 runner 预装。

| 组件 | 版本 | 备注 |
|---|---|---|
| Qt 源码 | 6.12.1 | Android 与桌面共用 |
| Android NDK | r30 | 官方 zip |
| SDK Platform / Build Tools | android-37.0 / 37.0.0 | |
| SDK Command-line Tools | 19.0 | |
| CMake / Ninja | 4.3.2 / 1.10.2 | 固定下载 |
| JDK | Temurin 21.0.9 | `actions/setup-java` |
| MinGW-w64 | 15.1.0（posix-seh, msvcrt, rt_v12） | Android 侧作为 host 工具链；桌面侧为 `qt6-mingw1510_64` |
| Python / Perl | 3.11.9 / Strawberry 5.42.2.1 | 官方列 3.8.1 / 5.32.0.1，均已无可用便携资产 |
| OpenSSL | 3.5.4（仅头文件） | runtime SSL，不编译、不分发库 |
| WebView2 SDK | 1.0.4370.26 | 仅 MSVC 目标；QtWebView 的 Windows 后端，解压 nuget 包即用 |
| libclang | 20.1.0 | 仅桌面文档 job；qdoc 依赖，使用 Qt CI 同款预编译包（MSVC/MinGW 各一份，SHA1 校验） |

官方文档的 Android 构建页写 MinGW-w64 **13.1**，版本页写 **15.1.0**；本仓库以版本页为准（与 Qt 6.12 官方 Windows 构建一致）。文档同时明确 “Qt for Android does not support building from source with MSVC”，所以 host 工具链只能用 MinGW，target 一律用 NDK clang。

## Android 流水线

`.github/workflows/build-qt-android.yml`，单 job，`windows-2022`，`timeout-minutes: 360`。

### 参数

| 参数 | 默认值 | 说明 |
|---|---|---|
| `qt_version` | `6.12.1` | 必须是 `x.y.z` |
| `skip_modules` | 见下 | 空格/逗号分隔；模块名走 `-skip`，`-` 开头的原样传给 configure |
| `abi` | `arm64-v8a` | 可选 `armeabi-v7a` |
| `host_only` | `false` | 只编 host 工具，调试用（不发 Release） |
| `host_linkage` | `static` | `static` 时工具静态链接、前缀自包含；`shared` 时依赖 `Qt6*.dll` |
| `ltcg` | `enabled` | target Release 追加 `-ltcg`（ThinLTO + `-O2`/`-O3`）；`disabled` 可缩短构建或排查链接问题；host 始终不启用 |

其余（runner、OpenSSL 版本、host 模块集、host 工具裁剪口径）固定在 workflow 的 `env:` 里，改需编辑文件。

### 模块选择

Qt 顶层 `configure` 不做自动选择：源码树里有哪个模块就编哪个。缩小范围只有两种手段 —— `-skip <模块>` 删整个模块，`-no-feature-<feature>` 关模块内特性。**不采用删源码**：省不了 configure 时间，还多一轮十几万文件的删除写。

默认值：

```text
qtwebengine qtgrpc qtserialbus qtopcua qtremoteobjects qtactiveqt qtwayland qttasktree qtcoap qtwebchannel
-no-feature-spatialaudio -no-feature-tiff
```

即：跳过 WebEngine 与 9 个模块，关闭空间音频与 TIFF。**PrintSupport 保留**（`QtPrintSupport` 完整编译），**qtscxml 保留**（QtScxml + QtStateMachine + StateMachine QML 类型；QtStateMachine 源码就在 `qtscxml/src/statemachine/`，跳过 qtscxml 会连带丢失）。

解析规则：不以 `-` 开头的 token 转成 `-skip <token>`；以 `-` 开头的原样下发。host 阶段只消费模块名，不下发 feature 参数，避免 host 未编该模块时报 unknown feature。源码里不存在的模块名自动忽略。

图像格式：只关 `tiff`，保留 `png / jpeg / webp / svg / ico / gif`。`bmp`/`ppm`/`xbm`/`xpm` 内建在 QtGui、`tga`/`wbmp`/`icns` 插件没有独立 feature，这 7 个无法用 configure 关闭。

### 流程

1. 恢复缓存（SDK/NDK、源码归档、OpenSSL 头文件、host 前缀、Gradle home）。
2. 安装 JDK / Python / CMake / Ninja / Perl / Android SDK、NDK；MinGW 15.1.0 在 host 构建步骤内下载。
3. **OpenSSL 头文件**：下载 3.5.4 源码 → `Configure` + `util/dofile.pl` 生成实体 `.h`（源码包里 `ssl.h` 等 28 个只有 `.h.in` 模板）→ 只留 `include/openssl` 并缓存。不编译库。
4. 下载官方 zip 源码（md5 取自 `md5sums.txt`），7-Zip 全量解压。
5. **host 工具（源码自建）**：MinGW `configure -skip <host 模块>` → build → `install --strip` 到 `D:\qt\host`，写 `.cache-ok`；命中缓存则整段跳过（这是最贵的一步，全模块实测约 2 小时 40 分）。
6. **Gradle 离线缓存**：Qt 在 configure 阶段就校验 `~/.gradle` 里有没有 `Qt6Android.jar` 的依赖，缺失直接 `FATAL_ERROR`，所以先按报错给出的命令填充。
7. **target 构建**：`configure.bat -qt-host-path D:\qt\host -android-abis <abi> ... -openssl-runtime`（`ltcg=enabled` 时追加 `-ltcg`，并断言 CMakeCache 中 Release IPO 为 ON）→ 安装到 `D:\qt\android_<abi>`。
8. `scripts/verify-android-prefix.py` 校验 ABI/关键库/host 工具/`Qt6Android.jar`/Gradle wrapper 与 SSL 三条断言，输出 `manifest.json`。
9. **裁剪 host 前缀**：顶层只留 `bin`/`lib`/`mkspecs`/`metatypes`，`bin` 按导入目标 `IMPORTED_LOCATION` + 必需工具白名单裁剪，删减清单写 `prune-report.txt`。
10. **重定位**：把构建机绝对路径改写成相对表达式（`target/bin/qmake*.bat` → `%~dp0..\..\host\bin\…`、`Qt6Dependencies.cmake` → `${Qt6_DIR}/../../../../host` 等），末尾硬校验整个前缀内 `D:\qt` 命中为 0。
11. **冒烟**：用裁剪后的 host 对最小 Widgets+Quick 工程跑 `cmake` 配置，并**不传** `-DQT_HOST_PATH` 再配一次，证明相对路径真的生效；`androiddeployqt --help` 能打印即依赖齐全。
12. 写 `BUILD-INFO.txt`（configure 原文、工具链版本、阶段耗时、裁剪记录、自检输出）。
13. `7z a -t7z -mx=9 -ms=on` 把 target + host + `BUILD-INFO.txt` + `manifest.json` 打成**单个 7z**；artifact 用 `archive: false` 原样上传，Release 也直接发同一个 7z（只有一层，不再套外层 zip）。

### host 模块集（`HOST_MODULES=auto`）

依据各模块 `Qt6<Module>Dependencies.cmake` 的 `__qt_<Module>_tool_deps`（交叉编译时要从 host 前缀取哪些工具包）反推。白名单 14 个：

```text
qtbase qtsvg qtdeclarative qtshadertools qttools qtscxml qtremoteobjects qtgrpc
qtquick3d qtquick3dphysics qtquicktimeline qtopcua qtlottie qtcanvaspainter
```

按默认 `skip_modules` 过滤掉 `qtgrpc` / `qtremoteobjects` / `qtopcua` 后，实际编译 **11 个**。`qtcanvaspainter` 是 6.12 新增且默认不跳过，必须常驻。工程用到白名单外模块的工具时，configure 会报找不到工具，把模块加进 `HOST_MODULES` 重跑即可。

`host_tools=android` 时 `bin` 再做一层裁剪；怀疑裁得太狠就把 `HOST_TOOLS` 临时改成 `full` 复跑对比。

### 缓存

| 缓存 | key |
|---|---|
| Android SDK/NDK（约 3 GB） | `android-<ndk>-<platform>-<build-tools>-<cmdline>-v1` |
| 源码归档（约 605 MB） | `qt-src-zip-<qt_version>-v1` |
| OpenSSL 头文件 | `openssl-headers-<ver>-<hashFiles(workflow)>` |
| host 前缀 | `qt-host-build-<ver>-<skip_key>-<linkage>-hostset<host_set>-mingw<ver>-cmake<ver>-v3` |
| Gradle home | `gradle-qt<ver>-bt<build-tools>-v1` |

`host_set` 在 `auto` 模式下取白名单内容的 SHA-256 前 8 位，白名单一变缓存即失效。缓存里存的是**已裁剪**的前缀：裁剪口径变化后必须手动 bump 末尾 `-vN`，否则会还原缺文件的前缀（命中时也会逐个 `Test-Path` 校验导入目标，缺失直接报错）。桌面 `build-qt6-config` 的单配置前缀缓存 key 为 `qt-desktop-prefix-<ver>-<compiler>-<config>-<sha>-v6`（v6 已去掉历史 ltcg 维度）。

仓库缓存配额 10 GB，host 前缀是最贵的一项，命中即省掉约 2 小时 40 分的编译。

## 桌面流水线

`.github/workflows/build-qt-desktop.yml`，host = target，非交叉编译。

| target | Qt | 编译器 | runner | 构建系统 |
|---|---|---|---|---|
| `qt5-mingw810_64` | 5.15.19 | MinGW-w64 8.1.0 | `windows-2022` | qmake + mingw32-make |
| `qt5-msvc2026_64` | 5.15.19 | MSVC 2026 | `windows-2025-vs2026` | qmake + nmake |
| `qt6-mingw1510_64` | 6.12.1 | MinGW-w64 15.1.0 | `windows-2022` | CMake + Ninja |
| `qt6-msvc2026_64` | 6.12.1 | MSVC 2026 | `windows-2025-vs2026` | CMake + Ninja |

### 参数

| 参数 | 默认值 | 说明 |
|---|---|---|
| `build_all` | `false` | `true` 时构建全部 4 个组合（`fail-fast: false`）；推 `qt-desktop-*` tag 时自动全量 |
| `docs_only` | `false` | `true` 时只运行 `build-qt6-docs`，生成并打包 HTML + qch 文档，跳过所有二进制构建/打包；仅支持 Qt6 目标（选 Qt5 目标会在 `prepare` 报错），与 `build_all=true` 同用时只生成两个 Qt6 目标的文档 |
| `target` | `qt6-msvc2026_64` | 单个组合；`build_all=true` 时忽略 |
| `linkage` | `shared-debug-and-release` | Qt5 用 `-shared -debug-and-release`；Qt6 拆成 Debug/Release 两个并行 job；`static-release` 走单 job |
| `skip_modules` | 见下 | 仅 Qt6 生效；默认值沿用 Android 的调优集合。注意 6.12.1 官方未发布 qtwebengine 源码包，该模块实际不会参与构建 |
| `make_examples_tests` | `false` | 默认加 `-nomake examples -nomake tests` |

```text
qtgrpc qtserialbus qtopcua qtremoteobjects qtactiveqt qtwayland qttasktree qtcoap qtwebchannel
-no-feature-spatialaudio -no-feature-tiff
-no-feature-sql-psql -no-feature-sql-mysql -no-feature-sql-odbc -no-feature-sql-oci
-no-feature-sql-db2 -no-feature-sql-ibase -no-feature-sql-mimer -no-feature-cups -no-feature-pkg-config
```

### 流程

`prepare`（ubuntu-latest）算出矩阵，然后：

- **Qt6 shared**：`build-qt6-config` 对每个 Qt6 目标生成 Debug / Release 两个 job，**并行**在各自 runner 上跑：复合 action `.github/actions/setup-qt-toolchain` 装工具链（MSVC 目标额外装 WebView2 SDK）→ `configure -debug` 或 `-release`（单配置；桌面不启用 LTCG，`skip_modules` 里的 `-ltcg`/`-no-ltcg` 一律忽略）→ build → `cmake --install` 到 `D:\qt-desktop\install\<compiler>` → `scripts/verify-pe-reloc.ps1` 断言 → 存缓存 `qt-desktop-prefix-<ver>-<compiler>-<config>-<sha>-v6`。随后 `package-qt6` 把两份缓存还原到同一前缀，校验 `Qt6Core.dll` / `Qt6Cored.dll` 双存在，写 `qt.conf` 与合并的 `BUILD-INFO.txt`，用 `7z a -t7z -mx=5` 打成单个 7z；artifact 用 `archive: false` 原样上传，Release 直接发这个 7z。
- **Qt6 文档**：`build-qt6-docs` 与二进制构建**并行**（`shared-debug-and-release` 或 `docs_only=true` 时触发，每个 Qt6 目标一个 job）：安装工具链与源码 → 下载并 SHA1 校验 Qt CI 同款预编译 libclang 20.1.0（MSVC 用 `windows-vs2022_64`，MinGW 用 `windows-mingw_64`），设 `LLVM_INSTALL_DIR` 并把 `libclang\bin` 加入 PATH → 在独立构建树 `D:\qt-desktop\docs-build` 以 `-release` 重新 configure，硬断言 `QT_FEATURE_qdoc=ON` → `cmake --build . --target html_docs qch_docs --parallel`（Ninja 会自动编译 qdoc / qhelpgenerator 及其依赖的少量 Qt 库；qdoc 为所有已启用模块生成 HTML，qhelpgenerator 再把各模块的 `.qhp` 转成 `.qch`）→ 断言 `doc\qtdoc\index.html`、`doc\qtdoc.qch` 及根目录至少一个 `.qch` → 移出 `doc\`（含各模块 HTML 子目录与根目录 `*.qch`）并清理构建树/源码/libclang → `7z a -t7z -mx=5` 打包 `doc\` 与 `BUILD-INFO.txt` 为 `Qt_<ver>-docs_<compiler>.7z`，artifact 用 `archive: false` 上传，tag 时同样发布到 Release。`docs_only=true` 时 `build-qt6-config` / `package-qt6` / `build` 全部跳过，只跑这一个 job。
- **Qt5 与 `static-release`**：单 job 走 legacy 流程（qmake 或 CMake → build → install → 清理 → 打包），Qt6 static 用 `cmake --build . --parallel` + `ninja install` 并写 `bin/qt.conf`。

拆 job 的理由：6 小时限制按 **job** 计而不是按 workflow 计。`-debug-and-release` 在多配置生成器下只是把两个配置塞进同一个构建树，总工作量不变，4 vCPU 上仍会超时；两个 runner 各编一个配置，墙钟降到约 3 小时。前缀用 `actions/cache` 在 job 间传递（artifact 免费额度 500 MB 装不下）。

### 注意事项

- **MSVC 目标绝不能用 `cmake --install --strip`**。PATH 里的 GNU strip（由 Strawberry Perl 的 `c\bin` 提供，MSVC job 并不装 MinGW）会重写 PE 头，把 `DataDirectory[BASERELOC].Size` 从精确块长度改成 `.reloc` 节的 `VirtualSize`。Debug 默认 `/INCREMENTAL`，该节尾部有零填充，加载器把填充当重定位块继续解析，走出镜像即 `LoadLibrary` 998 / 进程 `0xc0000005`；Release 因 `/INCREMENTAL:NO` 下两者相等而不受影响。所以 install 只在 `TOOLCHAIN=mingw` 时带 `--strip`，并用 `verify-pe-reloc.ps1` 在存缓存前、打包前各断言一次。
- **MSVC configure 必须传 `-platform win32-msvc`**，Qt 靠它推导编译器为 `cl`；用 `-DCMAKE_CXX_COMPILER=cl.exe` 会被 configure.bat 当成编译宏，CMake 转而探测 PATH 里的 clang（vcvars 会加入），触发 STL1009。
- **MSVC Debug 构建期要跑 Debug 版 `rcc`/`moc`**：除 vcvars 外还需把 VS 的 `debug_nonredist` 与 SDK 的 `ucrtbased.dll` 目录放进 PATH，否则 `0xc0000135`。
- **Qt 6.12.1 + Ninja Multi-Config 已知缺陷**：部分 QML 工具模块（如 `qmltime`）的 `.qmltypes` 未纳入构建图但 install 规则仍引用，报 `file(INSTALL) cannot find ...: File exists`（`File exists` 是残留 errno）。install 前用 `scripts/ensure-qmltypes.ps1` 补占位文件。
- **MinGW 目标强制 `-skip qtwebengine -skip qtwebview`**：WebEngine 基于 Chromium，Windows 上要 MSVC；WebView 的 Windows 后端只有 WebView2（条件 `WIN32 AND MSVC`）和依赖 WebEngine 的插件，MinGW 编出来没有可用后端。
- **Qt 6.12.1 未发布 qtwebengine 源码包**：`official_releases/qt/6.12/6.12.1/submodules/` 和 `qt-everywhere-src-6.12.1.zip` 里都没有 `qtwebengine/` 目录（6.10.1、6.11.0 有）。skip 解析的 `Test-Path` 不通过会静默 `continue`，所以 configure 既不报错也不加 `-skip`，容易误判成“已保留”。因此 QtWebView 在 Windows 上只剩 WebView2 后端：MSVC 目标由复合 action 下载 nuget 包、设 `WEBVIEW2_SDK_ROOT`，install 后断言 `qtwebview-config.h` 里 `webview2_plugin` 为 `1`。
- QtWebView 是精简封装（`url`/`loadHtml`/`runJavaScript`/4 个 settings），WebView2 只是补后端，不提供 `QWebEngineView` 的请求拦截、JS 注入、DevTools 等能力；要这些仍需 QtWebEngine。
- Qt 5.15.19 + MSVC 2026 不是官方支持组合（Qt 5.15 官方到 MSVC 2019），遇编译错误请改用 `qt5-mingw810_64`。
- **桌面不启用 LTCG**：MSVC 14.52 + Qt 6.12.1 开启后 `particleshadergen.exe` 运行期 0xC0000005；MinGW 15.1 + CMake 4.3.2 下编译带 `-flto=auto -fno-fat-lto-objects` 但链接行缺少 `-flto`，`syncqt.exe` 等工具报 `plugin needed to handle lto object` / `undefined reference to WinMain`。因此桌面工作流完全移除了 `ltcg` 输入与相关逻辑，`skip_modules` 里的 `-ltcg`/`-no-ltcg` 也会被忽略。
- **文档 job 依赖 libclang**：Qt 6.8+ 的 qdoc 需要 libclang >= 17，且 Windows 上 libclang 只能配合 Release 构建（`build-qt6-docs` 固定 `-release`）。该 job 会重新 configure 并编译 qdoc / qhelpgenerator 依赖的少量 Qt 库（不是完整构建），生成全部已启用模块的 HTML 文档与 qch（qch 是在 HTML 生成后由 qhelpgenerator 逐个转换 `.qhp`，通常只多几分钟），整体耗时通常在 1.5–3 小时，独立于二进制构建并行执行；用 `docs_only=true` 可以单独重跑文档而不重编二进制。
- 所有可选 `curl` 下载后都清零 `$LASTEXITCODE`，避免 404（如缺失的 md5sums）让步骤误判失败。

## 发布 Release

两条流水线的发布逻辑对称，只有 tag 前缀不同：

| | build-qt-desktop | build-qt-android |
|---|---|---|
| tag | `qt-desktop-*` | `qt-android-*` |
| 条件 | `startsWith(github.ref, 'refs/tags/')` | 同上，且 `HOST_ONLY != 'true'` |
| action | `softprops/action-gh-release@v3` | 同 |
| 说明 | `generate_release_notes: true` | 同 |

```bash
git tag qt-desktop-2026.12.08 && git push origin qt-desktop-2026.12.08   # 4 个组合全量构建 + 发布
git tag qt-android-2026.12.08 && git push origin qt-android-2026.12.08   # 单 ABI 构建 + 发布
```

`workflow_dispatch` 只产出 artifact，不创建 Release。补发附件用 `gh release upload <tag> <file>`（同名覆盖）。artifact 与 Release 附件是同一个单层 7z：`upload-artifact` 使用 `archive: false` 原样上传，不再生成外层 zip（artifact 名称取 7z 文件名）。

首次发版前确认仓库 Settings → Actions → General 的 Workflow permissions 是 *Read and write*，否则发布步骤 403。单个附件上限 2 GB。

## 使用方法

### Android 产物

7z 解压到一个目录，得到两个**同级**目录 `android_<abi>\` 与 `host\`，以及根目录的 `manifest.json` / `BUILD-INFO.txt`；两个目录保持同级且不改名：

```powershell
cmake -S <your-app> -B build `
  -DCMAKE_TOOLCHAIN_FILE="D:\qt\android_<abi>\lib\cmake\Qt6\qt.toolchain.cmake" `
  -DANDROID_NDK_ROOT="C:\android\ndk\android-ndk-r30" `
  -DANDROID_SDK_ROOT="C:\android\sdk" `
  -DCMAKE_PREFIX_PATH="D:\qt\android_<abi>"
```

`qt.toolchain.cmake` 内置了 `/opt/android/...` 的默认路径，必须显式传 NDK/SDK。**`QT_HOST_PATH` 可省略**：重定位步骤已把 target 前缀里的路径改成相对表达式，`find_package(Qt6)` 会按同级目录自己找到 `host\`；显式传仍有效（优先级更高），用于 host 放在别处。

host 前缀只提供工具，按 Android 构建链路白名单裁剪过（`designer`/`linguist` 等桌面工具不在其中），不能当桌面 SDK 用。

### 桌面产物

7z 解压即得完整安装前缀（`bin`/`lib`/`include`/`plugins`/`qml`/`mkspecs`）。`shared-debug-and-release` 的 `bin` 里同时有 `Qt6Core.dll` 与 `Qt6Cored.dll`；`static-release` 只有 `.lib`/`.a`。

### 桌面文档产物

`Qt_<ver>-docs_<compiler>.7z` 解压得到 `doc\` 与 `BUILD-INFO.txt`：

- **HTML**：`doc\<模块>\` 下为各已启用模块的 HTML 文档，浏览器打开 `doc\qtdoc\index.html` 即可离线浏览。
- **QCH**：`doc\*.qch`（与模块子目录并列，如 `doc\qtdoc.qch`、`doc\qtcore.qch`）为 Qt Help 文档，由 `qch_docs` 目标用 `qhelpgenerator` 从各模块 `.qhp` 生成。在 Qt Creator 中「工具 → 选项 → 帮助 → 文档」添加这些 qch，或在 Qt Assistant 中打开，即可按索引/目录搜索阅读；`doc\<模块>\*.qhp` 只是生成 qch 的中间工程文件，不能单独当文档用。

### 下游如何用 TLS

产物把 SSL **能力编入**（`-openssl-runtime`），但不链接、不分发 OpenSSL，`libQt6Network` 与 `plugins/tls/*qopensslbackend*` 在运行期才加载库。

- App 要自己把 OpenSSL 3.x 的 `libssl_3.so` / `libcrypto_3.so` 打进 APK：CMake 用 `QT_ANDROID_EXTRA_LIBS`，qmake 用 `ANDROID_EXTRA_LIBS`。这两个变量**只负责塞进 APK，不改名**。
- Qt 6.12 在 Android 上按 `libssl.so` + `"_" QT_OPENSSL_VERSION` 加载，即 `libssl_3.so`。库名不是这个后缀时，启动前 `qputenv("ANDROID_OPENSSL_SUFFIX", "<后缀>")`。
- 不提供库时 `QSslSocket::supportsSsl()` 返回 `false`，HTTPS 不可用但不崩溃。

## 验证与自检

- `scripts/verify-android-prefix.py`：按 ABI 校验 ELF class/machine、关键库、host 工具、`Qt6Android.jar`、Gradle wrapper，以及 SSL 三条断言（`QT_FEATURE_ssl=1`、`libQt6Network` 的 `NEEDED` 不含 `libssl`/`libcrypto`、前缀内无 `libssl*.so`）。
- `scripts/verify-pe-reloc.ps1`：解析 PE 的 `DataDirectory[5]`，按 `SizeOfBlock` 游走实际块，与目录 `Size` 比对；剩余 ≥ 8 字节即判损坏（不足 8 字节视为对齐填充放行）。
- `scripts/ensure-qmltypes.ps1`：为 install 规则引用但未生成的 `.qmltypes` 补最小占位文件。
- 打包前各步骤自带自检：`qmake -query QT_VERSION`、`moc --version`、`androiddeployqt --help` 等，只看是否出现 `STATUS_DLL_NOT_FOUND`（`-1073741515`）或 `STATUS_ENTRYPOINT_NOT_FOUND`（`-1073741511`）。

本机只做静态校验（YAML、PowerShell/Python 语法），Qt 编译由 CI 执行。

## 故障排查

| 现象 | 原因 | 处置 |
|---|---|---|
| host 工具退出码 `-1073741511` / 缺 `libstdc++-6.dll` | host 是 MinGW 共享构建，DLL 只在 exe 同目录与 PATH 里找；PATH 里其他 MinGW 的同名 DLL 版本不符也会触发 | 把 `libstdc++-6.dll`/`libgcc_s_seh-1.dll`/`libwinpthread-1.dll` 补进 `host\bin`；自检时避开其他 MinGW |
| `find_package(Qt6)` 报 imported target references the file ... does not exist | 删掉了被 `Qt6*Targets*.cmake` 引用的 exe；或 `QT_HOST_PATH` 指错 | 先 `HOST_TOOLS=full` 复跑确认是否裁得太狠；确需该工具就加进白名单 |
| `find_package(Qt6 COMPONENTS <Module>)` 找不到 `Qt6<Module>Tools` | host 未编该模块；`Qt6<Module>Dependencies.cmake` 末尾无条件 `set(..._FOUND TRUE)` 把失败延后了 | 把模块加进 `HOST_MODULES` 重跑 |
| target configure 报 `The offline Gradle check failed` | `~/.gradle` 缺 `Qt6Android.jar` 依赖，或 `build-tools/<rev>` 缺失 | 看日志里打印的 wrapper 属性与 `gradlew --version`；SDK 缓存过期就删 `android-*` 缓存 |
| 打包（7z）报 `There is not enough space on the disk` | D: 盘约 14 GB，debug+release 会接近上限 | 工作流已在打包前清理 build 目录与源码树并做空间预检；仍不足就加长 `skip_modules` |
| 文档 job 报 `QDoc 未启用：CMakeCache 缺少 QT_FEATURE_qdoc=ON` | libclang 未下载/解压成功、SHA1 不匹配，或版本低于 17 | 看 `Install prebuilt libclang` 步骤日志；确认 `D:\qt-desktop\tools\libclang\lib\cmake\clang\ClangConfig.cmake` 存在 |
| job 显示 `cancelled` 且耗时正好 6 小时 | 托管 runner 的 job 硬上限，不是被取消 | 见下方“已知限制”，靠拆 job 或加长 skip 列表解决 |

## 已知限制

- **6 小时 job 硬上限**（`timeout-minutes: 360` 已到顶）。Android 单 job 无法再拆（host 必须先于 target），只能靠 `skip_modules` 与缓存压缩时间；桌面的 Qt6 shared 已拆成 Debug/Release 两个并行 job，文档也拆成独立的 `build-qt6-docs` job 并行执行。
- **host 每轮必编**（Android 侧）：全模块实测约 2 小时 40 分，只有前缀缓存命中才跳过。
- **未在本机编译验证**：Qt 6.12 + MinGW 15.1.0 + CMake 4.3.2 的组合以官方版本页为准，差异以 CI 结果为准。
- **SSL 为 runtime 模式**：不含 TLS 库，缺库时 https 不可用（见上）。
- **裁剪风险**：host 前缀按导入目标白名单裁剪，工程用到白名单外的工具时 configure 会失败；`HOST_TOOLS=full` 可跳过 `bin` 裁剪。
- artifact 是未签名的 Qt 前缀，不含 APK 与签名材料；`arm64-v8a`/`armeabi-v7a` 之外的 ABI（`x86_64`、`x86`）未提供。
- 产物为单层 7z（LZMA2），需使用 7-Zip 等支持 7z 的工具解压；Release 仍受单个附件 2 GB 上限约束。

## 编译优化

Release 默认按「-O2/-O3 + 链接期优化 + strip」平衡体积与速度，不全局压成 `-Oz`，也不盲目上 `-O3` 或本机 CPU 指令集：

| 适用范围 | 默认行为 | 说明 |
|---|---|---|
| Android target Release | `-ltcg` | Qt configure 转成 `CMAKE_INTERPROCEDURAL_OPTIMIZATION_RELEASE=ON`，NDK Clang 走 ThinLTO；Qt 的 Android Clang 配置同时由 `-Oz` 切到 `-O2`（标记为 optimize_full 的热点模块用 `-O3`）。安装时 `--strip` 去掉 `.symtab/.strtab`，只保留运行时需要的 `.dynsym`。 |
| 桌面 Qt6 shared Release | 已取消（不启用） | 曾尝试 CMake IPO（MSVC `/GL` + `/LTCG`；MinGW GCC `-flto=auto -fno-fat-lto-objects`），实测均不可用：MSVC 14.52 + Qt 6.12.1 开启后 `particleshadergen.exe` 运行期 0xC0000005（本机单独给该工具加 `/GL+/LTCG` 不崩，问题在 LTCG 编译出的 Qt 库）；MinGW 15.1 下编译带 LTO 但链接行缺 `-flto`，`syncqt.exe` 链接失败。桌面工作流已完全移除 LTCG。 |
| Debug 配置 | 不变 | Android 仅构建 Release；桌面 Qt6 Debug 保留调试信息与可调试性，不开 LTO。 |
| 桌面 Qt6 static-release | 不启用 | 静态库若带 LTO 对象，会把链接时的优化要求传给下游（Qt 在 GCC 路径还会为静态库补 `-ffat-lto-objects`，`.a` 反而变大）。保持常规静态库更稳妥，Release 默认优化不变。 |
| 桌面 Qt5、Android 自建 host 工具 | 不启用 | Qt5 是旧工具链兼容路径；host 只在构建机运行，开 LTCG 只会拖慢最贵的 host 阶段并增大缓存。两者维持原有 Release 优化与 strip。 |

- 没有全局加 `-O3`、`-march=native`、`-mcpu=native`：前者明显增大代码体积与编译时间；后者要求编译机与运行机 CPU 指令集一致，分发的 SDK 在旧设备或不同 runner 上会触发非法指令。
- 不手动叠 `-ffunction-sections`/`--gc-sections`：共享库主要靠 Qt 已启用的导出裁剪（`reduce_exports`）与 strip；静态链接的裁剪由 Qt 的 `gc_binaries` 管理。
- 生效校验：Android 启用 LTCG 时在 configure 后硬断言 `CMakeCache.txt` 含 `CMAKE_INTERPROCEDURAL_OPTIMIZATION_RELEASE=ON`，避免参数拼错被静默忽略；`BUILD-INFO.txt` 的 configure 命令与 `LTCG` 字段记录本次选择。`skip_modules` 里的 `-ltcg`/`-no-ltcg` 会被忽略，是否启用只看 `ltcg` 输入。桌面已完全取消 LTCG，`skip_modules` 里的 `-ltcg`/`-no-ltcg` 同样忽略。
- 代价与回退：LTCG 会增加编译/链接时间与内存占用。Android 的 `ltcg` 默认 `enabled`，若 CI 逼近 6 小时上限或链接失败可设为 `disabled`；桌面不提供该开关。真实提速幅度需在目标 Android 设备与实际应用上测量，本仓库只构建 Qt 前缀。

## 参考与取舍

- 参数基线取自 [yuanpeirong/buildQt](https://github.com/yuanpeirong/buildQt)（全量解压 + `-nomake examples -nomake tests` + `-skip qtwebengine`），Qt6 的 `cmake --build . --parallel` + `ninja install` 也来自其 `shared-debug-and-release` 分支。
- 工作流组织（`workflow_dispatch`、7z artifact、tag release）参考 [PotatsoX/buildQt](https://github.com/PotatsoX/buildQt)，但那是 Qt 5.15 + MinGW 8.1 的桌面构建，配置不沿用。
- 不采纳 [Fs-scripts](https://github.com/Fsu0413/Fs-scripts) 的三点：直调 CMake 取代 `configure.bat`（丢掉 feature 推导）、自建静态 OpenSSL 链进 `libQt6Network`（多一条交叉编译链，且 prefix 被绑死版本）、把 host 复制进 target 前缀（会让 target 出现 PE 文件，破坏“纯 Android 前缀”的校验口径，且依赖 Qt 未承诺可重定位的内部变量）。
- 不做 ccache/sccache：Windows 下 MSVC 与 NDK clang 两套工具链的缓存隔离配置成本高，Qt 官方 CI 也不用，收益靠 host 前缀缓存已覆盖。

## 文件

```text
.github/workflows/build-qt-android.yml        # Android：host 自建 + target 交叉编译
.github/workflows/build-qt-desktop.yml        # 桌面：Qt5/Qt6 × MSVC/MinGW
.github/actions/setup-qt-toolchain/action.yml # 复合 action：工具链安装 / MSVC 初始化 / 源码下载解压
scripts/fetch-qt-source.ps1                   # 源码下载（md5 校验，双地址回退）与全量解压
scripts/verify-android-prefix.py              # target 产物结构与 ABI 校验 + manifest
scripts/ensure-qmltypes.ps1                   # 补齐 install 规则引用的 .qmltypes
scripts/verify-pe-reloc.ps1                   # 校验 PE 重定位目录未被外部工具改写
```
