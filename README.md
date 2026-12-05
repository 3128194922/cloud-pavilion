<div align="center">

# ☁️ 云阁 CloudPavilion

基于 **CloudReve V4 API** 的自托管云存储客户端，使用 Flutter 构建。

[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![platform](https://img.shields.io/badge/platform-Android-green.svg)]()

</div>

云阁是 CloudReve 的第三方移动客户端，支持浏览、预览、播放、传输云端文件，
兼容标准认证头与自定义认证头的 Cloudreve 站点，多站点 / 多账号自由切换。

## 功能特性

- **文件管理**：目录浏览（列表 / 网格）、排序、面包屑导航、文件详情
- **批量操作**：多选下载、分享、删除、重命名、移动 / 复制
- **分类视图**：图片 / 视频 / 音乐 / 文档 四类快捷筛选
- **在线预览**：图片、视频、音频、文档在线预览
- **音乐播放**：后台播放、系统媒体通知栏控制、循环模式、封面缓存
- **传输管理**：上传 / 下载后台任务，失败可重试（中断任务重启后标记为失败）
- **回收站**：软删除、恢复、彻底删除、一键清空
- **我的分享**：创建 / 编辑 / 删除分享链接，复制分享地址
- **登录安全**：密码登录、指纹登录、多账号管理、token 自动续期
- **隐私安全**：修改密码、指纹登录账号管理
- **体验细节**：深色 / 浅色主题、缓存自动清理、版本更新检查

## 界面预览

| 存储页                       | 分类页                       | 传输页                       |
| ---------------------------- | ---------------------------- | ---------------------------- |
| ![存储页](images/存储页.jpg) | ![分类页](images/分类页.jpg) | ![传输页](images/传输页.jpg) |

| 登录页                       | 用户页                       | 账户管理                         |
| ---------------------------- | ---------------------------- | -------------------------------- |
| ![登录页](images/登录页.jpg) | ![用户页](images/用户页.jpg) | ![账户管理](images/账户管理.jpg) |

| 图片预览                             | 音乐播放器                           |
| ------------------------------------ | ------------------------------------ |
| ![图片预览](images/图片预览效果.jpg) | ![音乐播放器](images/音乐播放器.jpg) |

## 技术栈

- **框架**：Flutter / Dart
- **后端**：CloudReve V4 API（需自建 Cloudreve 服务）
- **音频**：just_audio + audio_service（后台音乐播放与媒体通知栏）
- **缓存**：flutter_cache_manager（缩略图 / 封面磁盘缓存）
- **安全**：flutter_secure_storage（凭据加密存储）、local_auth（生物识别登录）
- **网络**：dio（统一请求拦截、token 自动刷新）

## 环境要求

- Flutter 3.16+ / Dart 3.2+
- Android 7.0（API 24）及以上
- 自建的 Cloudreve 站点（V4 版本）

## 快速开始

```bash
git clone https://github.com/Miriy-been/cloud-pavilion.git
cd cloud-pavilion
flutter pub get
flutter run
```

在登录页输入站点地址、邮箱与密码即可使用；也可通过「多账号管理」在多个站点 / 账号间快速切换。

## 构建

```bash
flutter build apk --release
```

APK 输出于 `build/app/outputs/flutter-apk/`。

## 更新与发布

新版本通过 GitHub Releases 分发，用户可直接从 Releases 页面下载最新版本的 APK 文件。

## 已知限制

- 登录页暂不支持两步验证（2FA）
- 在线预览支持的文件类型有限

## 免责声明

- 本项目为 CloudReve 的**第三方客户端**，与 CloudReve 官方无任何关联，也不代表 CloudReve 官方的立场。
- 部分界面素材、图标、示例图片等可能来源于网络，版权归原作者所有；本项目仅用于学习交流，不用于任何商业用途。
- 如相关素材涉及侵权，请联系 [2126925013@qq.com](mailto:2126925013@qq.com)，我们将在核实后第一时间处理。
- 使用本项目连接任何站点所产生的数据与后果，由使用者自行承担；请遵守所连接站点的服务条款与当地法律法规。

## 开源协议

[MIT](LICENSE)

## 本 fork 的改动（个人自建 Cloudreve）

- 默认站点改为 `http://192.168.10.210:5212`；登录页站点地址支持不带 `http://` 自动补全。
- 登录页新增 Cloudreve v4 图形验证码（`/api/v4/site/captcha` + `captcha`/`ticket` 登录参数），适配开启 `captcha_type=normal` 的实例。
- 更新检查指向本 fork，避免提示升级到上游未含验证码适配的版本。
- 构建环境：Flutter 3.44.9（Dart 3.12.2）、Android SDK 36、Gradle 8.9、JDK 21。
- 构建命令：`flutter build apk --release`（项目已限定 armeabi-v7a/arm64-v8a，无需再 `--split-per-abi`）。
- Windows 若遇到 `ninja: error: mkdir(...)` 路径过长，把 `PUB_CACHE` 指到短路径（如 `D:\pubcache`）后重新 `flutter pub get` 再构建。

本 fork 仅用于个人局域网访问自建 Cloudreve，未上架应用商店。
