import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:cloudpavilion/api/AuthApi.dart';
import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/exception/DebugReportException.dart';
import 'package:cloudpavilion/page/login/users.dart';
import 'package:cloudpavilion/util/AuthState.dart';
import 'package:cloudpavilion/util/DownloadManager.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/TokenAutoRefresh.dart';
import 'package:cloudpavilion/util/TokenManager.dart';
import 'package:cloudpavilion/util/UploadManager.dart';
import 'package:cloudpavilion/util/WorkflowTaskManager.dart';
import 'dart:convert';
import 'dart:async';

import '../../config/SlideUpPageRoute.dart';

/// 登录页（站点绑定 + 账号密码登录合并单页）
class Login extends StatefulWidget {
  const Login({super.key, this.showBack = false});

  /// 是否为「从账户管理 / 绑定新站点等二级入口」打开：
  /// 只有这种情况才在左上角显示返回箭头；首次进入/登出后进入不显示
  final bool showBack;

  @override
  State<Login> createState() => _LoginState();
}

class _LoginState extends State<Login> {
  var _siteName = '登录';

  TextEditingController _siteAddrController = TextEditingController();
  TextEditingController _emailController = TextEditingController();
  TextEditingController _passwordController = TextEditingController();
  TextEditingController _captchaController = TextEditingController();
  String? _captchaImage;
  String? _captchaTicket;
  String? _captchaError;
  Timer? _siteDebounce;
  bool _captchaLoading = false;

  // 控件被创建的时候，会执行 initState
  @override
  void initState() {
    super.initState();
    _siteAddrController.addListener(_onSiteChanged);
    getTitle();
    _initSite();
  }

  @override
  void dispose() {
    _siteDebounce?.cancel();
    _siteAddrController.removeListener(_onSiteChanged);
    super.dispose();
  }

  /// 地址栏停止输入 800ms 后自动取一张验证码，省去用户找刷新按钮
  void _onSiteChanged() {
    _siteDebounce?.cancel();
    final site = _siteAddrController.text.trim();
    if (site.isEmpty) return;
    // 地址变了，旧 ticket 必然失效，先清掉再重新取图
    if (_captchaTicket != null && mounted) {
      setState(() {
        _captchaTicket = null;
        _captchaImage = null;
        _captchaError = null;
      });
    }
    _siteDebounce = Timer(const Duration(milliseconds: 800), _loadCaptcha);
  }

  /// 1.5.5 起首次启动强制清空站点地址（不再预置本地地址）；
  /// 之后仅恢复用户自己填过并登录成功的地址。
  Future<void> _initSite() async {
    final migrated = await SpUtils.getBool('site_blank_default_v155');
    if (!migrated) {
      await SpUtils.setString('CurrentBaseUrl', '');
      await SpUtils.setBool('site_blank_default_v155', true);
      return;
    }
    final saved = await SpUtils.getString('CurrentBaseUrl');
    if (!mounted || saved.isEmpty) return;
    // 赋值会触发 _onSiteChanged，800ms 后自动取验证码
    _siteAddrController.text = saved;
  }

  /// 加载图形验证码：成功保存 image/ticket，失败保留上次图片并提示错误原因，
  /// 避免「点了没反应 / 空白验证码」看不出是站点不可达还是接口不返回图。
  Future<void> _loadCaptcha() async {
    if (_captchaLoading) return;
    _captchaLoading = true;
    try {
      if (mounted) setState(() => _captchaError = null);
      final site = _siteAddrController.text.trim();
      if (site.isEmpty) {
        if (mounted) setState(() => _captchaError = '请先填写站点地址');
        return;
      }
      // 验证码必须向「地址栏里当前填写的站点」请求，不能沿用上次登录保存的旧地址
      await _syncSiteAddress();
      Object? lastError;
      // 局域网首次连接可能偶发超时，自动重试一次（600ms 后）
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final result = await AuthApi.getCaptcha();
          final data = result is Map ? result['data'] : null;
          if (data is Map && data['image'] != null && data['ticket'] != null) {
            final img = data['image'].toString();
            final raw = img.contains(',') ? img.split(',').last : img;
            // 先解码再 setState：图片数据损坏时立刻在这里暴露，而不是 build 里抛错
            base64Decode(raw);
            if (!mounted) return;
            setState(() {
              _captchaImage = raw;
              _captchaTicket = data['ticket'].toString();
              _captchaError = null;
            });
            return;
          }
          lastError = '验证码接口未返回图片';
        } catch (e) {
          lastError = e;
        }
        if (attempt == 0) {
          await Future.delayed(const Duration(milliseconds: 600));
        }
      }
      if (mounted) {
        setState(() => _captchaError =
            lastError != null ? _captchaErrText(lastError) : '验证码获取失败');
      }
    } finally {
      _captchaLoading = false;
    }
  }

  /// 把地址栏内容规范化后写入 CurrentBaseUrl，供 Dio 拦截器使用。
  /// 只做补 scheme / 去尾斜杠，不校验可达性（不可达由请求报错暴露）。
  Future<void> _syncSiteAddress() async {
    var site = _siteAddrController.text.trim();
    if (site.isEmpty) return;
    if (!site.contains('://')) site = 'http://$site';
    if (site.endsWith('/')) site = site.substring(0, site.length - 1);
    await SpUtils.setString('CurrentBaseUrl', site);
  }

  /// 验证码加载失败的简短文案（针对局域网场景给出可操作提示）
  String _captchaErrText(Object e) {
    if (e is DioException) {
      switch (e.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          return '连接超时：请确认手机与服务器在同一 Wi-Fi，且服务已启动';
        case DioExceptionType.connectionError:
          return '无法连接服务器：请检查地址、端口与防火墙';
        default:
          final code = e.response?.statusCode;
          if (code != null) return '验证码获取失败：HTTP $code';
          return '验证码获取失败：${e.message ?? e.type.name}';
      }
    }
    String m = e.toString();
    if (m.length > 80) m = m.substring(0, 80);
    return '验证码获取失败：$m';
  }

  @override
  Widget build(BuildContext context) {
    // 订阅主题：深浅色切换时重建登录页配色
    Theme.of(context);
    return Scaffold(
      body: Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final padTop = MediaQuery.of(context).padding.top;
                return SingleChildScrollView(
                  // 上边距含状态栏；整体垂直居中，避免顶部过挤、底部空太多
                  padding:
                      EdgeInsets.fromLTRB(pagePad, padTop + 16, pagePad, 24),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                        minHeight: constraints.maxHeight - padTop - 40),
                    child: IntrinsicHeight(
                      child: Column(
                        children: [
                          if (widget.showBack)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: IconTile(
                                icon: Icons.arrow_back_ios_new,
                                filled: false,
                                compact: true,
                                onTap: () => Navigator.pop(context),
                              ),
                            ),
                          const Spacer(),
                          _LogoMark(size: 58),
                          const SizedBox(height: 16),
                          Text(
                            _siteName,
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              color: AppColors.ink,
                            ),
                          ),
                          const SizedBox(height: 26),
                          // 站点地址
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '站点地址',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ink2,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          _LoginField(
                            icon: Icons.public,
                            hintText: 'https://cloud.example.com',
                            controller: _siteAddrController,
                            keyboardType: TextInputType.url,
                          ),
                          const SizedBox(height: 16),
                          // 邮箱
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '邮箱',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ink2,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          _LoginField(
                            icon: Icons.email_outlined,
                            hintText: '用户邮箱',
                            controller: _emailController,
                            keyboardType: TextInputType.emailAddress,
                          ),
                          const SizedBox(height: 16),
                          // 密码
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '密码',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ink2,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          _LoginField(
                            icon: Icons.lock_outline,
                            hintText: '登录密码',
                            controller: _passwordController,
                            obscure: true,
                            keyboardType: TextInputType.visiblePassword,
                          ),
                          const SizedBox(height: 16),
                          // 验证码
                          Row(
                            children: [
                              Expanded(
                                child: _LoginField(
                                  icon: Icons.verified_user_outlined,
                                  hintText: '验证码',
                                  controller: _captchaController,
                                ),
                              ),
                              const SizedBox(width: 12),
                              GestureDetector(
                                onTap: _loadCaptcha,
                                child: Container(
                                  height: 52,
                                  width: 110,
                                  decoration: BoxDecoration(
                                    color: AppColors.surface,
                                    border: Border.all(
                                        color: AppColors.line, width: 1.5),
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: _captchaImage == null
                                      ? Icon(Icons.refresh,
                                          color: AppColors.ink3)
                                      : Image.memory(
                                          base64Decode(_captchaImage!),
                                          height: 44,
                                          width: 92,
                                          fit: BoxFit.contain,
                                          gaplessPlayback: true,
                                        ),
                                ),
                              ),
                            ],
                          ),
                          if (_captchaError != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  _captchaError!,
                                  style: TextStyle(
                                      fontSize: 12, color: Colors.red.shade400),
                                ),
                              ),
                            ),
                          const SizedBox(height: 18),
                          PillButton(
                            label: '登录',
                            onPressed: () => login(context),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              GhostButton(
                                label: '多账号管理',
                                icon: Icons.switch_account_rounded,
                                onPressed: () {
                                  Navigator.push(
                                      context, SlideUpPageRoute(Users()));
                                },
                              ),
                            ],
                          ),
                          const Spacer(),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void getTitle() async {
    var result = await SpUtils.getString('CurrentTitle');
    if (mounted && result.isNotEmpty) {
      setState(() {
        _siteName = result;
      });
    }
  }

  /// 登录（先配置站点，再账号密码登录）
  void login(BuildContext context) async {
    try {
      // 1. 校验站点地址并保存站点配置（地址为空时在这里先拦下）
      final siteUrl = await _prepareSite();

      // 2. 校验验证码已获取且已输入
      if (_captchaTicket == null ||
          _captchaTicket!.isEmpty ||
          _captchaController.text.trim().isEmpty) {
        throw DebugReportException('请先获取并输入验证码');
      }

      // 3. 校验邮箱和密码
      if (_emailController.text.isEmpty) {
        throw FormatException('邮箱不能为空');
      }
      if (_passwordController.text.isEmpty) {
        throw FormatException('密码不能为空');
      }
      // 4. 登录（V4 JWT）
      var result = await AuthApi.login(
          _emailController.text, _passwordController.text,
          captcha: _captchaController.text.trim(), ticket: _captchaTicket!);
      if (result['code'] != 0) {
        // 登录失败：刷新验证码并清空输入，服务端 msg 原样提示
        _captchaController.clear();
        _loadCaptcha();
        if (result['code'] == 203) {
          throw DebugReportException('该站点启用了两步验证，暂不支持');
        }
        throw DebugReportException(result['msg']?.toString() ?? '邮箱或密码错误');
      }

      if (!mounted || !context.mounted) return;
      await _finalizeLogin(context, result, siteUrl, _emailController.text);
    } catch (e) {
      // 登录失败：显式提示（不依赖全局异常处理器）
      if (mounted && context.mounted) _showError(context, e);
    }
  }

  /// 登录失败统一提示：解析常见异常为中文文案并用 SnackBar 显示
  void _showError(BuildContext context, Object e) {
    String msg;
    if (e is DebugReportException) {
      msg = e.message;
    } else if (e is FormatException) {
      final m = e.message.toString();
      msg = m.isEmpty ? '输入有误' : m;
    } else if (e is DioException) {
      final resp = e.response;
      if (resp != null) {
        final body = resp.data;
        if (body is Map &&
            body['msg'] != null &&
            body['msg'].toString().isNotEmpty) {
          msg = body['msg'].toString();
        } else {
          msg = '请求失败 (${resp.statusCode})';
        }
      } else {
        switch (e.type) {
          case DioExceptionType.connectionTimeout:
            msg = '连接超时，请检查网络';
          case DioExceptionType.receiveTimeout:
            msg = '响应超时，请稍后重试';
          case DioExceptionType.unknown:
            msg = '网络连接失败，请检查站点地址与网络';
          default:
            msg = '网络请求失败，请重试';
        }
      }
    } else {
      msg = '操作失败：$e';
    }
    ScaffoldMessenger.of(context).showSnackBar(appSnack(msg));
  }

  /// 校验并保存站点地址，返回去掉末尾斜杠的站点 URL
  Future<String> _prepareSite() async {
    String siteUrl = _siteAddrController.text.trim();
    if (siteUrl.isEmpty) {
      throw DebugReportException('请填写站点地址');
    }
    // 未带协议头时自动补 http://（如 192.168.1.10:5212）
    if (!siteUrl.contains('://')) {
      siteUrl = 'http://$siteUrl';
    }
    if (!Uri.parse(siteUrl).isAbsolute) {
      throw DebugReportException('站点配置错误');
    }
    if (siteUrl.endsWith('/')) {
      siteUrl = siteUrl.substring(0, siteUrl.length - 1);
    }
    SpUtils.setString('CurrentBaseUrl', siteUrl);
    final config = await AuthApi.getConfig();
    final siteTitle = config['data']['title']?.toString() ?? '';
    SpUtils.setString('CurrentTitle', siteTitle);
    if (mounted) setState(() => _siteName = siteTitle);
    return siteUrl;
  }

  /// 登录成功后的统一收尾：保存 token 对、本地账号并跳转根目录
  Future<void> _finalizeLogin(BuildContext context, Map<String, dynamic> result,
      String siteUrl, String userName) async {
    // 登录新账号：清空文件列表 / 元数据缓存，避免串用上一个账号的数据
    FileApi.clearAllCache();
    // 保存 token 对
    final token = result['data']['token'];
    await TokenManager.saveTokens(
      accessToken: token['access_token'],
      refreshToken: token['refresh_token'],
      accessExpires: DateTime.parse(token['access_expires']),
      refreshExpires: DateTime.parse(token['refresh_expires']),
    );

    // 加载本地账号
    Map<String, dynamic> userInfo = {
      'data': result['data']['user'],
      'userName': userName,
      'siteName': _siteName,
      'siteUrl': siteUrl
    };
    convertAvatar(siteUrl, userInfo['data']);

    // token 单独存入安全存储（accounts 中不再保留明文副本）
    await TokenManager.saveSnapshot(
      siteUrl: siteUrl,
      userName: userName,
      token: Map<String, dynamic>.from(token as Map),
    );

    final accountList = <String>[];
    accountList.add(json.encode(userInfo));

    List<String> localList = await SpUtils.getStringList('accounts');

    if (localList.isNotEmpty) {
      for (var value in localList) {
        Map<String, dynamic> jsonData = json.decode(value);
        if (jsonData['siteUrl'] != siteUrl ||
            jsonData['userName'] != userInfo['userName']) {
          accountList.add(value);
        }
      }
    }
    SpUtils.setString('currentUserName', userName);
    SpUtils.setStringList('accounts', accountList);
    SpUtils.setString('userInfo', json.encode(userInfo));
    SpUtils.setBool("isLogin", true);
    AuthState.isLoggedIn.value = true;
    SpUtils.setString('currentMenu', 'cloudreve://my');
    SpUtils.setString('folderStack', '');
    // 加载该账号的任务记录（下载/上传/后台任务按账号隔离）
    await DownloadManager.instance.switchAccount();
    await UploadManager.instance.switchAccount();
    await WorkflowTaskManager.instance.switchAccount();
    // 登录成功后启动 token 定时自动刷新
    TokenAutoRefresh.instance.start();

    // 跳转根目录（前面多个 await，页面可能已销毁）
    if (!context.mounted) return;
    Navigator.pushReplacementNamed(context, "/");
  }

  convertAvatar(String siteUrl, Map<String, dynamic> jsonData) {
    String avatar = siteUrl + '/api/v4/user/avatar/' + jsonData['id'];
    jsonData['avatar'] = avatar;
  }
}

/// 登录输入框（白底圆角 + 前缀图标）
class _LoginField extends StatelessWidget {
  final IconData icon;
  final String hintText;
  final TextEditingController controller;
  final bool obscure;
  final TextInputType keyboardType;

  const _LoginField({
    required this.icon,
    required this.hintText,
    required this.controller,
    this.obscure = false,
    this.keyboardType = TextInputType.text,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 52,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.line, width: 1.5),
        borderRadius: BorderRadius.circular(16),
      ),
      child: TextField(
        controller: controller,
        obscureText: obscure,
        keyboardType: keyboardType,
        style: TextStyle(fontSize: 15, color: AppColors.ink),
        decoration: InputDecoration(
          hintText: hintText,
          hintStyle: TextStyle(color: AppColors.ink3),
          border: InputBorder.none,
          prefixIcon: Icon(icon, color: AppColors.ink3, size: 22),
          contentPadding:
              const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
        ),
      ),
    );
  }
}

/// 品牌 Logo 标记（渐变圆角方块 + 云图标）
class _LogoMark extends StatelessWidget {
  final double size;

  const _LogoMark({required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: AppColors.brandGradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(size * 0.32),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: .3),
            blurRadius: 26,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Icon(
        Icons.cloud,
        size: size * 0.52,
        color: Colors.white,
      ),
    );
  }
}
