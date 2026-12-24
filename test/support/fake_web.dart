// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// 没有网页内核的替身：记下创建用的设置、网页的内容与执行过的脚本，加载完与滚动由测试来。
///
/// 看信那一页的 `update({slots, tasks, open, title, translate})` 会照着改 [document]，好对着内容断言。
/// 有版式的信在它自己的 iframe 里，这里不管。
class FakeWeb extends InAppWebViewPlatform {
  FakeWeb({this.picture});

  /// 网页那一块画什么，存图用。
  ui.Image? picture;
  late VoidCallback _repaint;

  void show(ui.Image image) {
    picture = image;
    _repaint();
  }

  late InAppWebViewSettings settings;
  late String page;
  late dom.Document document;
  final handlers = <String, Function>{};
  late VoidCallback loaded;
  late void Function(double y) scroll;
  final scripts = <String>[];
  final _parts = <String, Map<String, dynamic>>{};
  final _sources = Expando<String>();

  /// 看得到的字，收起来的不算。
  String get text {
    final body = document.body!.clone(true);
    for (final e in body.querySelectorAll('[hidden], script')) {
      e.remove();
    }
    for (final e in body.querySelectorAll('.card')) {
      e.querySelector(e.classes.contains('open') ? '.preview' : '.to')?.remove();
    }
    return body.text;
  }

  /// 点写着 [label] 的那一处。
  void tap(String label) {
    final el = document.querySelectorAll('[data-do]').lastWhere((e) => e.text.contains(label));
    handlers['act']!([el.attributes['data-do'], el.attributes['data-at']]);
  }

  void _run(String source) {
    scripts.add(source);
    final change = RegExp(r'^update\((.*)\)$', dotAll: true).firstMatch(source)?[1];
    if (change == null) return;
    final {'slots': Map<String, dynamic> slots, 'open': Map<String, dynamic> open} = jsonDecode(change) as Map<String, dynamic>;
    for (final MapEntry(:key, :value) in slots.entries) {
      document.getElementById(key)!.innerHtml = value as String;
    }
    for (final MapEntry(:key, :value) in open.entries) {
      final card = document.getElementById('card$key')!;
      value as bool ? card.classes.add('open') : card.classes.remove('open');
      value ? card.children.last.attributes.remove('hidden') : card.children.last.attributes['hidden'] = '';
    }
    final {'translate': Map<String, dynamic> translate} = jsonDecode(change) as Map<String, dynamic>;
    for (final MapEntry(:key, :value) in translate.entries) {
      final body = document.getElementById('body$key')!;
      final parts = _parts[key] = {if (value['clear'] != true) ...?_parts[key], ...value['parts'] as Map<String, dynamic>};
      for (final e in body.querySelectorAll('[data-t]')) {
        final source = _sources[e] ??= e.innerHtml;
        final part = value['view'] == 'original' ? null : parts[e.attributes['data-t']] as String?;
        e.innerHtml = part == null ? source : '$part${value['view'] == 'both' ? '<span class="t-source">$source</span>' : ''}';
      }
    }
    if ((jsonDecode(change) as Map)['title'] case final String title) document.querySelector('h1')!.text = title;
    if ((jsonDecode(change) as Map)['tasks'] case final List<dynamic> tasks) {
      document.getElementById('tasks')!.innerHtml = [for (final t in tasks) (t as List)[1]].join();
    }
  }

  void install() => InAppWebViewPlatform.instance = this;

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(PlatformInAppWebViewWidgetCreationParams params) =>
      _View(params, this);
}

class _View extends PlatformInAppWebViewWidget {
  _View(super.params, this.web) : super.implementation();

  final FakeWeb web;

  @override
  Widget build(BuildContext context) => _Body(key: params.key, web: web, params: params);

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      params.controllerFromPlatform!(controller) as T;

  @override
  void dispose() {}
}

class _Body extends StatefulWidget {
  const _Body({super.key, required this.web, required this.params});

  final FakeWeb web;
  final PlatformInAppWebViewWidgetCreationParams params;

  @override
  State<_Body> createState() => _BodyState();
}

class _BodyState extends State<_Body> {
  @override
  void initState() {
    super.initState();
    final _Body(:web, :params) = widget;
    web
      ..settings = params.initialSettings!
      ..page = params.initialData!.data
      ..document = html.parse(params.initialData!.data)
      ..handlers.clear()
      ..scripts.clear()
      .._parts.clear();
    final controller = _Controller(web);
    final outer = params.controllerFromPlatform?.call(controller) ?? controller;
    params.onWebViewCreated?.call(outer);
    web
      .._repaint = (() => setState(() {}))
      ..loaded = (() => params.onLoadStop?.call(outer, null))
      ..scroll = (y) => params.onScrollChanged?.call(outer, 0, (y * MediaQuery.devicePixelRatioOf(context)).round());
  }

  @override
  Widget build(BuildContext context) => widget.web.picture == null
      ? const SizedBox.expand()
      : RawImage(image: widget.web.picture, fit: BoxFit.fill);
}

class _Controller extends Fake with MockPlatformInterfaceMixin implements PlatformInAppWebViewController {
  _Controller(this.web);

  final FakeWeb web;

  @override
  void addJavaScriptHandler({required String handlerName, required Function callback}) => web.handlers[handlerName] = callback;

  @override
  Future<dynamic> evaluateJavascript({required String source, ContentWorld? contentWorld}) async =>
      web._run(source);
}
