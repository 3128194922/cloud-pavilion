# AGENTS.md — cloudreve-app

## 构建（本机 Windows + 国内网络）

构建命令（必须带镜像环境变量，否则 Flutter 引擎产物与 Maven 依赖会卡在慢速境外源）：

```bash
cd D:/work/cloudreve-app/android
export JAVA_HOME="C:/APP/jdk21/jdk-21.0.13.1+2"
export FLUTTER_STORAGE_BASE_URL="https://storage.flutter-io.cn"
export PUB_HOSTED_PATH_UNUSED=""
export PUB_HOSTED_URL="https://pub.flutter-io.cn"
./gradlew.bat assembleRelease --info
```

产物：`build/app/outputs/flutter-apk/app-release.apk`

### 已做的环境修补（勿随意回滚）

1. `%GRADLE_USER_HOME%/init.d/mirrors.gradle`（本机路径 `C:\Windows\System32\config\systemprofile\.gradle\init.d\`）：向 `pluginManagement`、`dependencyResolutionManagement`、顶层 project/buildscript 注入阿里云镜像（google / central / gradle-plugin），官方源保留兜底。
2. Flutter SDK `packages/flutter_tools/gradle/settings.gradle.kts`：included build 自带 `FAIL_ON_PROJECT_REPOS`，只能改它的 settings 加镜像；原始文件备份为 `settings.gradle.kts.bak-hermes`。
3. `android/gradle.properties`：追加 `systemProp.org.gradle.internal.http.socketTimeout=15000` / `connectionTimeout=8000` / `max.tentatives=3` / `org.gradle.workers.max=2`。原始备份 `gradle.properties.bak-hermes`。
4. Gradle 发行版缓存：`gradle-8.9-bin/90cnw93cvbtalezasaz0blq0a` 由 `D:\Android\gradle\gradle-8.9-bin.zip` 填充，wrapper 无需联网。

### 常见故障

- **构建长时间无输出、java CPU 不动**：`jcmd <pid> Thread.print` 看线程栈，若卡在 `SSLSocketImpl.readApplicationRecord`，说明在等下不动的仓库连接；先确认镜像环境变量是否生效。
- **`storage.googleapis.com` 只有 0.8MB/s**：引擎 jar 共约 100MB+，必用 `FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`（实测 10MB/s）。
- **改了 `gradle.properties` 后 daemon 仍无超时**：`GRADLE_OPTS` 只影响 launcher，必须用 `systemProp.*` 写进 `gradle.properties` 才能作用到 daemon。
- **PowerShell 5.1 中文脚本解析失败**：脚本存为带 BOM 的 UTF-8，或改用纯 ASCII。

## 代码约定

- 包名前缀 `package:cloudpavilion/...`。
- 云端根目录 URI 用 `FileApi.myRootUri`（`cloudreve://my`），不要用 `/`。
- 视频全屏页 `lib/page/preview/VideoFullscreenPage.dart`；普通预览页 `lib/page/preview/PreviewPage.dart`。
- 应用默认竖屏在 `main.dart` 的 `bootstrap()` 锁定；`AndroidManifest.xml` 里不要再加 `screenOrientation="portrait"`，否则全屏页无法旋转。

## 代码同步到 GitHub（强制规则）

本仓库远端：`https://github.com/3128194922/cloud-pavilion`（默认分支 `main`）。
**每次改动源码后必须立即提交并推送**，不允许长期留在工作区。

```bash
cd D:/work/cloudreve-app
git config core.quotepath false      # 必需：仓库内有中文文件名（assets/icon/云阁.png）
git add -A
git commit -m "<scope>: <描述>"
REPO=3128194922/cloud-pavilion BRANCH=main node tools/push_api.js "<提交说明>"
```

注意：
- 本机 `git push` 走 HTTPS 常被 reset（exit 128），一律用 `tools/push_api.js` 走 REST API。
- 推送后必须看输出里的 `verify: files=N mismatch=0`；mismatch 不为 0 说明没同步干净。
- 本地分支名必须与远端一致（`main`），否则脚本取 ref 会 404。
- `*.bak-hermes` 是本机备份，已加入 `.gitignore`，不要提交。

## 构建坑（必看）

`flutter build apk` 必须带镜像变量，否则 Gradle 会直连 `download.flutter.io`（64.233.x.x:443）拉 engine 依赖并**无限期卡住**（日志停在 "Font asset tree-shaken" 之后，java 进程 CPU 不再增长）：

```bash
export JAVA_HOME="C:/APP/jdk21/jdk-21.0.13.1+2"
export FLUTTER_STORAGE_BASE_URL="https://storage.flutter-io.cn"
export PUB_HOSTED_URL="https://pub.flutter-io.cn"
/d/Android/flutter344-sdk/flutter/bin/flutter.bat build apk --release --no-pub
```

诊断方法：卡住时 `netstat -ano | grep <java_pid>` 若看到 64.233.*:443 就是这个问题；用 `jstack` 会看到 Execution worker 阻塞在 `NioSocketImpl.timedRead`。

不能用 `gradlew assembleRelease --offline` 绕过：离线态拿不到 `io.flutter:*-release` 的 engine 产物（flutter 工具负责铺这些依赖），会报 `No cached version available for offline mode`。

## 片源兼容

- 10bit 片源（H.264 High 10 / HEVC Main 10 / yuv420p10le、p010）安卓硬解不了，MediaCodec 初始化直接失败（logcat：`Video player had error 10.k`）。
- 服务端 `qualities` 已返回 `source_playable` / `source_reason`，客户端在原画初始化失败或运行中 `hasError` 时自动切到最高可播转码档（`InitialQualityPlan.bestPlayable`），只重试一次。
- 字幕轨 id 是字符串（`s<流索引>` / `e<序号>`），**不能**按 num 强转，否则 `type 'String' is not a subtype of type 'num?'`。

## pub 缓存路径坑（rive_common 原生编译）

Hermes 以 SYSTEM 运行，默认 `PUB_CACHE` 在 `C:\Windows\system32\config\systemprofile\AppData\Local\Pub\Cache`。`rive_common` 的 CMake 工程目录会拼出超长路径，ninja 报：

```
ninja: error: mkdir(CMakeFiles/rive_text.dir/C_/Windows/System32/config/systemprofile/AppData/Local/Pub/Cache/hosted/pub.flutter-io.cn): No such file or directory
```

解决办法：把 pub 缓存放到短路径，`pub get` 与 `build` 都要带同一变量：

```bash
export PUB_CACHE="D:/pubcache"
flutter pub get
flutter build apk --release
```

（不要用 junction `mklink /J C:\pubcache ...` 糊弄，dart 会报 `OS Error 123`。首次编译 rive 的 C++ 约 8 分钟，之后走缓存。）

另：如果 `GeneratedPluginRegistrant.java` 报某个插件包不存在（如 `app.rive.rive.RivePlugin`），说明插件注册文件与 pub 解析结果不一致，跑一次 `flutter pub get` 即可。
