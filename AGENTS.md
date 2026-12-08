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
