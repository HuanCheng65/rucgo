import 'package:dio/dio.dart';

import '../agent/campus/outline.dart' show clean;
import '../net/traffic.dart';
import 'engine.dart';
import 'open_web.dart';
import 'search.dart';

/// DeepSeek 的搜索与读网页接口，和模型用同一个 Key，按次计费。
///
/// 照 https://api-docs.deepseek.com/zh-cn/guides/search/ （2026-12-25）写，没有实际调用过。
class DeepSeekWeb implements WebSearch {
  DeepSeekWeb({required this.apiKey, Dio? dio})
    : _dio = dio ?? (Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 30)))
        ..httpClientAdapter = MeteredAdapter(TrafficUse.web));

  final String apiKey;
  final Dio _dio;

  /// 地址写死：Key 只发给 DeepSeek，不跟着模型设置里填的地址走。
  static final _base = Uri.parse('https://api.deepseek.com/v1/tools/');

  @override
  Future<WebResults> search(WebQuery query) async {
    final since = query.since;
    final Map<String, dynamic> data;
    try {
      data = await _post('search', {
        'query': since == null ? query.words : '${query.words} after:${since.toIso8601String().substring(0, 10)}',
        'count': WebSearcher.limit,
      });
    } on DioException catch (error) {
      throw WebSearchUnavailable(_reason(error));
    }
    return WebResults([
      for (final item in data['results'] as List)
        if (item case {'url': final String address, 'title': final String title})
          if (webAddress(address) case final Uri url)
            WebHit(
              url: url,
              title: clean(title),
              site: url.host.toLowerCase(),
              // summary 按关键词写过，比 snippet 长，给模型读的是它。
              snippet: clean(switch (item) {
                {'summary': final String s} when s.isNotEmpty => s,
                {'snippet': final String s} => s,
                _ => '',
              }),
              date: switch (item['date']) {
                final String date => DateTime.tryParse(date)?.toLocal(),
                _ => null,
              },
            ),
    ]);
  }

  /// 读一个校外的公开网页，正文是 Markdown。学校网站和内部地址不交给它。
  Future<({String title, String content})> fetch(Uri url) async {
    if (OpenWeb.refusal(url) case final String reason) throw WebPageRefused(url, reason);
    try {
      final data = await _post('fetch', {'url': '$url'});
      return (title: data['title'] as String, content: data['content'] as String);
    } on DioException catch (error) {
      throw WebPageRefused(url, _reason(error));
    }
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, Object?> body) async {
    final response = await _dio.postUri<Map<String, dynamic>>(
      _base.resolve(path),
      data: body,
      options: Options(headers: {'Authorization': 'Bearer $apiKey'}, followRedirects: false),
    );
    return response.data!;
  }

  static String _reason(DioException error) => switch (error.response?.statusCode) {
    401 => 'DeepSeek 的 API Key 无效',
    402 => 'DeepSeek 账号余额不足',
    403 || 404 => 'DeepSeek 读不到这个网页',
    429 => 'DeepSeek 请求过于频繁',
    final int status => 'DeepSeek 返回 HTTP $status',
    null => '连不上 DeepSeek',
  };
}
