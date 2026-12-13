import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/engine.dart';
import 'package:rucgo/net/gb18030.dart';

final _runtime = File('assets/miniapp/runtime.js').readAsStringSync();

/// 跑一段应用顶层代码，等它把结果 console.log 出来。
Future<List<String>> _run(String code, CapabilityHandler capabilities) async {
  final logs = <String>[];
  final host = await MiniAppHost.start(
    runtime: _runtime,
    bundle: code,
    capabilities: capabilities,
    onLog: (level, text) => logs.add(level == 'log' ? text : '$level $text'),
    mount: false,
  );
  addTearDown(host.dispose);
  await host.whenIdle(timeout: const Duration(seconds: 10));
  expect(host.error, isNull, reason: logs.join('\n'));
  return logs;
}

void main() {
  test('fetch 照标准：Request 打包、Response 读回、url 与 redirected', () async {
    Object? sent;
    final logs = await _run(r'''
      (async () => {
        const r = await fetch('https://api.example.com/a?x=1', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-A': '1' },
          body: JSON.stringify({ q: '中' }),
        });
        console.log(r.status, r.ok, r.statusText, r.url, r.redirected, r.headers.get('content-type'));
        const c = r.clone();
        console.log(JSON.stringify(await r.json()), c.url, await c.text());
        const u = new URL('https://a.b/c?d=1');
        u.searchParams.append('e', '空 格');
        console.log(u.toString(), new URLSearchParams({ k: 'v' }).toString());
      })().catch((e) => console.log('fail', e && e.stack || e));
    ''', (name, args) async {
      expect(name, 'net.fetch@1');
      sent = args;
      return {
        'status': 201,
        'statusText': 'Created',
        'headers': [
          ['content-type', 'application/json'],
        ],
        'url': 'https://api.example.com/b',
        'redirected': true,
        'text': '{"ok":true}',
      };
    });
    final a = sent! as Map;
    expect(a['method'], 'POST');
    expect(a['url'], 'https://api.example.com/a?x=1');
    expect(utf8.decode(base64Decode(a['body'] as String)), '{"q":"中"}');
    expect(a['headers'], containsAll([
      ['content-type', 'application/json'],
      ['x-a', '1'],
    ]));
    expect(logs, [
      '201 true Created https://api.example.com/b true application/json',
      '{"ok":true} https://api.example.com/b {"ok":true}',
      'https://a.b/c?d=1&e=%E7%A9%BA+%E6%A0%BC k=v',
    ]);
  });

  test('二进制响应、没有 content-type 时不补、错误码与 TypeError', () async {
    final logs = await _run(r'''
      (async () => {
        const r = await fetch('https://a.example.com/bin');
        const b = new Uint8Array(await r.arrayBuffer());
        console.log(b.length, b[0], b[3], r.headers.has('content-type'));
        try { await fetch('https://no.example.com/'); } catch (e) { console.log(e.name, e.code); }
        try { await fetch('https://down.example.com/'); } catch (e) { console.log(e instanceof TypeError, e.code); }
        try { await fetch('https://a.example.com/r', { redirect: 'error' }); } catch (e) { console.log(e instanceof TypeError); }
        const m = await fetch('https://a.example.com/r', { redirect: 'manual' });
        console.log(m.status, m.headers.get('location'));
      })().catch((e) => console.log('fail', e && e.stack || e));
    ''', (name, args) async {
      final url = (args! as Map)['url'] as String;
      if (url.contains('no.example.com')) throw const CapabilityError(CapabilityError.denied, '没声明');
      if (url.contains('down.example.com')) throw const CapabilityError(CapabilityError.network, '连接超时');
      if (url.endsWith('/r')) {
        return {
          'status': 302,
          'statusText': 'Found',
          'headers': [
            ['location', '/x'],
          ],
          'url': url,
          'redirected': false,
          'text': '',
        };
      }
      return {
        'status': 200,
        'statusText': 'OK',
        'headers': <Object>[],
        'url': url,
        'redirected': false,
        'base64': base64Encode([0xff, 1, 2, 0xfe]),
      };
    });
    expect(logs, ['4 255 254 false', 'Error denied', 'true network', 'true', '302 /x']);
  });

  test('AbortController 与 AbortSignal.timeout', () async {
    final logs = await _run(r'''
      (async () => {
        const c = new AbortController();
        const p = fetch('https://a.example.com/slow', { signal: c.signal });
        c.abort();
        try { await p; } catch (e) { console.log(e.name); }
        try { await fetch('https://a.example.com/slow', { signal: AbortSignal.timeout(20) }); } catch (e) { console.log(e.name); }
      })().catch((e) => console.log('fail', e && e.stack || e));
    ''', (name, args) async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return {'status': 200, 'statusText': 'OK', 'headers': <Object>[], 'url': '', 'redirected': false, 'text': 'late'};
    });
    expect(logs, ['AbortError', 'TimeoutError']);
  });

  test('TextDecoder 解 GBK，可以流式', () async {
    final logs = await _run(r'''
      const bytes = new Uint8Array([0xc4, 0xe3, 0xba, 0xc3, 0x41, 0x81, 0x30, 0x81, 0x30, 0x80]);
      const d = new TextDecoder('GBK');
      console.log(d.encoding, d.decode(bytes) === '你好A\u0080€', new TextDecoder('gb2312').encoding, new TextDecoder().encoding);
      const s = new TextDecoder('gbk');
      console.log(s.decode(bytes.subarray(0, 3), { stream: true }) + s.decode(bytes.subarray(3)));
      try { new TextDecoder('gbk', { fatal: true }).decode(new Uint8Array([0xff])); } catch (e) { console.log(e.name); }
      console.log(new TextDecoder('utf-8').decode(new TextEncoder().encode('é')), new TextDecoder() instanceof TextDecoder);
    ''', (name, args) async => null);
    expect(logs, ['gbk true gbk utf-8', '你好A\u0080€', 'TypeError', 'é true']);
  });

  test('Dart 这边的 GB18030 解码', () {
    expect(decodeGb18030([0xc4, 0xe3, 0xba, 0xc3]).text, '你好');
    expect(decodeGb18030([0x95, 0x32, 0x82, 0x36]).text, '\u{20000}');
    expect(decodeGb18030([0x81, 0x30, 0x81, 0x30]).text, '\u0080');
    expect(decodeGb18030([0x81, 0x40]).text, '丂');
    expect(decodeGb18030([0x81, 0x80]).text, '亐');
    expect(decodeGb18030([0xa1, 0xa1]).text, '\u3000');
    // 第二字节是 ASCII 的坏序列：ASCII 留下来。
    expect(decodeGb18030([0x81, 0x20]).text, '� ');
    final partial = decodeGb18030([0x41, 0xc4], stream: true);
    expect((partial.text, partial.pending), ('A', 1));
    expect(() => decodeGb18030([0xff], fatal: true), throwsFormatException);
  });
}
