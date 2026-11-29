import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/topology.dart';
import '../state/dependencies.dart';
import 'login_page.dart';

/// 唤起该子系统所属认证方的登录界面，返回用户是否完成了登录。
///
/// 页面里要用的是 `signIn`（见 async_view.dart）：它在登录完成后还让各处数据一
/// 起重取。这里只管登录本身。
Future<bool> presentLogin(
  BuildContext context,
  WidgetRef ref,
  RemoteSystem system,
) async {
  final done = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => LoginPage(
        provider: system.provider,
        entry: system.loginEntry,
        // 用这个系统自己的探针确认：同一认证方下各系统的会话是分别签发的，
        // 拿别的系统去验，验过了也不代表这个系统能用。
        verifyWith: system,
        store: ref.read(sessionStoreProvider),
        manager: ref.read(sessionManagerProvider),
      ),
    ),
  );
  return done ?? false;
}
