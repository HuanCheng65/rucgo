/// 各模型的价格，把用量算成钱。
///
/// 价格表随应用带一份（`assets/model/prices.json`），更新渠道上有更新的就用那份，用户自己填的最优先。
/// 都是估算：以服务商的账单为准。
library;

import 'model_usage.dart';

/// 一个模型每百万 token 的价格，人民币元。
class ModelPrice {
  const ModelPrice({required this.input, required this.cached, required this.output, this.thinking});

  /// 没命中缓存的输入。
  final double input;

  /// 命中缓存的输入。
  final double cached;
  final double output;

  /// 思考时的输出价格，与 [output] 不同才有。
  final double? thinking;

  UsageCost _of(UsageRecord r, double times) => UsageCost(
    input: r.input * input * times / 1e6,
    cached: r.cached * cached * times / 1e6,
    output: r.output * (r.thinking ? thinking ?? output : output) * times / 1e6,
  );

  Map<String, Object> toJson() => {'input': input, 'cached': cached, 'output': output};
}

/// 各部分花了多少元。
class UsageCost {
  const UsageCost({this.input = 0, this.cached = 0, this.output = 0});

  final double input;
  final double cached;
  final double output;

  double get total => input + cached + output;

  UsageCost operator +(UsageCost other) =>
      UsageCost(input: input + other.input, cached: cached + other.cached, output: output + other.output);
}

/// 高峰时段加倍。时刻是北京时间，只在周一到周五。
class PeakHours {
  const PeakHours({required this.times, required this.hours});

  final double times;
  final List<(int, int)> hours;

  bool at(DateTime time) {
    final t = time.toUtc().add(const Duration(hours: 8));
    return t.weekday <= DateTime.friday && hours.any((h) => t.hour >= h.$1 && t.hour < h.$2);
  }
}

class _Listed {
  const _Listed({required this.host, required this.names, required this.since, this.peak});

  final String host;
  final Set<String> names;

  /// 各次调价，早的在前；头一个没有起始时刻。
  final List<({DateTime? from, ModelPrice price})> since;
  final PeakHours? peak;

  bool fits(String host, String model) =>
      (host == this.host || host.endsWith('.${this.host}')) && names.contains(model.toLowerCase());
}

class PriceBook {
  const PriceBook._(this.updated, this._listed, this._own);

  static const empty = PriceBook._('', [], {});

  /// 读价格表。格式不对时抛 [FormatException]。
  factory PriceBook.fromJson(Object? json) {
    try {
      final map = json! as Map<String, dynamic>;
      final usd = (map['usd'] as num).toDouble();
      return PriceBook._(map['updated'] as String, [
        for (final Map<String, dynamic> m in (map['models'] as List).cast())
          _Listed(
            host: m['host'] as String,
            names: {...(m['names'] as List).cast()},
            since: [
              for (final Map<String, dynamic> p in (m['since'] as List).cast())
                (
                  from: p['from'] == null ? null : DateTime.parse(p['from'] as String),
                  price: _price(p, m['currency'] == 'USD' ? usd : 1),
                ),
            ],
            peak: switch (m['peak']) {
              {'times': final num times, 'hours': final List<Object?> hours} => PeakHours(
                times: times.toDouble(),
                hours: [
                  for (final h in hours)
                    if (h case [final int from, final int until]) (from, until),
                ],
              ),
              _ => null,
            },
          ),
      ], const {});
    } on TypeError catch (error) {
      throw FormatException('价格表格式不对：$error');
    }
  }

  static ModelPrice _price(Map<String, dynamic> json, double rate) => ModelPrice(
    input: (json['input'] as num) * rate,
    cached: (json['cached'] as num) * rate,
    output: (json['output'] as num) * rate,
    thinking: json['thinking'] == null ? null : (json['thinking'] as num) * rate,
  );

  /// 用户填的：[keyOf] → 价格。
  static Map<String, ModelPrice> ownFromJson(Object? json) => {
    for (final MapEntry(:key, :value) in (json! as Map<String, dynamic>).entries)
      key: _price(value as Map<String, dynamic>, 1),
  };

  static String keyOf(String host, String model) => '$host|$model';

  /// 哪天核对的，如 2026-12-24；比新旧用。
  final String updated;
  final List<_Listed> _listed;
  final Map<String, ModelPrice> _own;

  PriceBook withOwn(Map<String, ModelPrice> own) => PriceBook._(updated, _listed, own);

  bool isOwn(String host, String model) => _own.containsKey(keyOf(host, model));

  _Listed? _find(String host, String model) => _listed.where((l) => l.fits(host, model)).firstOrNull;

  /// 价格表里有没有它，不看用户填的。
  bool lists(String host, String model) => _find(host, model) != null;

  /// 平时的价格。不知道为空。
  ModelPrice? priceOf(String host, String model, DateTime at) {
    if (_own[keyOf(host, model)] case final own?) return own;
    return _find(host, model)?.since.lastWhere((s) => s.from == null || !at.isBefore(s.from!)).price;
  }

  /// 高峰时段。用户自己填的价格不加倍。
  PeakHours? peakOf(String host, String model) => isOwn(host, model) ? null : _find(host, model)?.peak;

  /// 花了多少元。不知道价格、不按 token 算的（语音识别）为空。
  double? costOf(UsageRecord r) => partsOf(r)?.total;

  UsageCost? partsOf(UsageRecord r) {
    if (r.seconds > 0) return null;
    final price = priceOf(r.host, r.model, r.at);
    if (price == null) return null;
    final peak = peakOf(r.host, r.model);
    return price._of(r, peak != null && peak.at(r.at) ? peak.times : 1);
  }
}
