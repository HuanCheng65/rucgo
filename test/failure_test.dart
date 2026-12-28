import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/ui/failure.dart';

Widget _host(Widget child) => MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(body: child),
    );

DioException _offline() => DioException.connectionError(
      requestOptions: RequestOptions(path: '/'),
      reason: "Failed host lookup: 'yjs2.ruc.edu.cn'",
    );

void main() {
  testWidgets('原始报错不出现在界面上', (tester) async {
    // 这是这个组件存在的理由。用户每次没网都要读四行 DioException，而那四行对他
    // 没有任何意义。
    await tester.pumpWidget(_host(RucFailure(error: _offline())));

    expect(find.textContaining('DioException'), findsNothing);
    expect(find.textContaining('yjs2'), findsNothing);
  });

  testWidgets('学校说现在不办理：照原话显示，不说加载失败', (tester) async {
    // 校园卡深夜不在缴费时段，2026-12-03 真机上被报成「加载失败」。
    final closed = SystemClosed('不在缴费期间，请稍后重试',
        Uri.parse('https://smartcard.ruc.edu.cn/noPayTime?openid=abc'));
    await tester.pumpWidget(_host(RucFailure(error: closed, onRetry: () {})));

    expect(find.text('不在缴费期间，请稍后重试'), findsOneWidget);
    expect(find.text('加载失败'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
    expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
  });

  testWidgets('没网与出错分开说', (tester) async {
    // 说反了两头都糟：没网时说「加载失败」，人会以为应用坏了；真出错时说没网，
    // 人会去反复检查信号。
    await tester.pumpWidget(_host(RucFailure(error: _offline())));
    expect(find.text('网络不可用'), findsOneWidget);

    await tester.pumpWidget(_host(RucFailure(error: const FormatException('字段变了'))));
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('网络不可用'), findsNothing);
  });

  testWidgets('原文复制得走', (tester) async {
    // 界面上不显示，不等于拿不到——查问题要的就是这一段。
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(_host(RucFailure(error: _offline())));
    await tester.tap(find.text('复制错误信息'));
    await tester.pump();

    expect(copied, contains('yjs2.ruc.edu.cn'));
    expect(find.text('已复制错误信息'), findsOneWidget);
  });

  testWidgets('没给重试就不摆重试', (tester) async {
    // 分页那一处的失败只能等下一次滚动，摆一个按不动的「重试」是骗人。
    await tester.pumpWidget(_host(RucFailure(error: _offline())));
    expect(find.text('重试'), findsNothing);

    await tester.pumpWidget(_host(RucFailure(error: _offline(), onRetry: () {})));
    expect(find.text('重试'), findsOneWidget);
  });

  group('连接半路断了', () {
    DioException dropped() => DioException(
          requestOptions: RequestOptions(path: '/'),
          error: const HttpException('Software caused connection abort'),
        );

    test('认得安卓的原话，也不把没网和别的错算进来', () {
      expect(isConnectionDropped(dropped()), isTrue);
      expect(isConnectionDropped(DioException(
        requestOptions: RequestOptions(path: '/'),
        error: const SocketException('Connection reset by peer', osError: OSError('', 104)),
      )), isTrue);
      expect(isConnectionDropped(_offline()), isFalse);
      expect(isConnectionDropped(const FormatException('字段变了')), isFalse);
      expect(isConnectionDropped(DioException(
        requestOptions: RequestOptions(path: '/'),
        error: const FormatException('Unexpected character'),
      )), isFalse);
    });

    testWidgets('界面上说连接中断，不说加载失败', (tester) async {
      await tester.pumpWidget(_host(RucFailure(error: dropped(), onRetry: () {})));
      expect(find.text('连接中断了，再试一次'), findsOneWidget);
      expect(find.text('加载失败'), findsNothing);
    });
  });

  testWidgets('「…失败：{原因}」里的网络异常写成人话，不带英文原文与地址', (tester) async {
    late L10n l10n;
    await tester.pumpWidget(_host(Builder(builder: (context) {
      l10n = L10n.of(context);
      return const SizedBox();
    })));
    DioException dio(DioExceptionType type, {int? status, Object? error}) {
      final options = RequestOptions(path: 'https://yjs2.ruc.edu.cn/a');
      return DioException(
        requestOptions: options,
        type: type,
        error: error,
        response: status == null ? null : Response(requestOptions: options, statusCode: status),
      );
    }

    expect(errorReason(l10n, _offline()), '网络不可用');
    expect(errorReason(l10n, SessionExpired(smartcardSystem, smartcardEntry, smartcardEntry)), endsWith('登录已过期'));
    expect(errorReason(l10n, dio(DioExceptionType.receiveTimeout)), '服务器长时间没有回应');
    expect(errorReason(l10n, TimeoutException('x')), '服务器长时间没有回应');
    expect(errorReason(l10n, dio(DioExceptionType.badResponse, status: 502)), '服务器返回 502');
    expect(errorReason(l10n, dio(DioExceptionType.unknown, error: const FormatException('x'))), '连接出错');
    expect(errorReason(l10n, dio(DioExceptionType.unknown, error: const HttpException('Software caused connection abort'))),
        '连接中断');
  });

  test('没等到回应的才算结果不明；没连上的一定没交上', () {
    DioException dio(DioExceptionType type, [Object? error]) =>
        DioException(requestOptions: RequestOptions(), type: type, error: error);
    expect(outcomeUnknown(TimeoutException('')), isTrue);
    expect(outcomeUnknown(dio(DioExceptionType.receiveTimeout)), isTrue);
    expect(outcomeUnknown(dio(DioExceptionType.unknown, const HttpException('Connection reset by peer'))), isTrue);
    expect(outcomeUnknown(dio(DioExceptionType.connectionTimeout)), isFalse);
    expect(outcomeUnknown(dio(DioExceptionType.connectionError, const SocketException('Failed host lookup'))), isFalse);
    expect(outcomeUnknown(const FormatException('')), isFalse);
  });
}
