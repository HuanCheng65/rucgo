/// 全部要交的，连同怎么写成 JSON。
library;

import '../agenda/agenda.dart';
import '../agenda/book_json.dart' show decodeDue, encodeDue;
import '../mail/mail_account.dart' show MailPerson;
import 'handin.dart';

/// 不可变，改一次交回新的一份。
class HandinBook {
  const HandinBook({this.nextId = 1, this.handins = const {}});

  final int nextId;

  /// 按编号，依添加的先后。
  final Map<String, Handin> handins;

  /// 加一件，编号由这里给。
  HandinBook add(Handin Function(String id) make) {
    final handin = make('hd_$nextId');
    return HandinBook(nextId: nextId + 1, handins: {...handins, handin.id: handin});
  }

  /// 放回 [handin]：改过的，或撤销删除。
  HandinBook put(Handin handin) => HandinBook(nextId: nextId, handins: {...handins, handin.id: handin});

  HandinBook remove(String id) => HandinBook(nextId: nextId, handins: {...handins}..remove(id));
}

typedef _Json = Map<String, Object?>;

const _version = 1;

Map<String, Object?> encodeHandins(HandinBook book) => {
      'v': _version,
      'nextId': book.nextId,
      'handins': [for (final h in book.handins.values) _handin(h)],
    };

/// 读不懂就抛，不当成空的：当成空的，下一次存会盖掉原来的。
HandinBook decodeHandins(Object? json) {
  final m = _map(json);
  if (m['v'] != _version) throw FormatException('要交的材料的格式号是 ${m['v']}，这里只认 $_version');
  final all = [for (final h in _list(m['handins'])) _handinOf(_map(h))];
  return HandinBook(nextId: m['nextId']! as int, handins: {for (final h in all) h.id: h});
}

_Json _map(Object? v) => (v! as Map).cast<String, Object?>();
List<Object?> _list(Object? v) => v == null ? const [] : v as List<Object?>;
List<String> _texts(Object? v) => _list(v).cast<String>();

/// 空的不写。
_Json _tidy(_Json m) => {
      for (final MapEntry(:key, :value) in m.entries)
        if (value != null && !(value is List && value.isEmpty) && !(value is Map && value.isEmpty)) key: value,
    };

List<_Json>? _people(List<MailPerson>? all) => all == null ? null : [for (final p in all) p.toJson()];
List<MailPerson> _peopleOf(Object? v) => [for (final p in _list(v)) MailPerson.fromJson(_map(p))];

_Json _handin(Handin h) => _tidy({
      'id': h.id,
      'title': h.title,
      if (h.course case final c?) 'course': {'to': c.to, 'title': c.title},
      if (h.due case final d?) 'due': encodeDue(d),
      'need': _tidy({
        'to': _people(h.need.to),
        'cc': _people(h.need.cc),
        'slots': [
          for (final s in h.need.slots) _tidy({'name': s.name, 'formats': s.formats, 'rename': s.rename}),
        ],
        'subject': h.need.subject,
        'body': h.need.body,
        'asks': h.need.asks,
      }),
      if (h.origin case final o?) 'origin': _tidy({'kind': o.kind, 'id': o.id, 'quote': o.quote, 'from': o.from}),
      'fill': _tidy({
        'values': h.fill.values,
        'files': {for (final MapEntry(:key, :value) in h.fill.files.entries) '$key': _file(value)},
        'extra': [for (final f in h.fill.extra) _file(f)],
        // 清空过与没改过不一样，空的也要写。
        if (h.fill.to case final to?) 'mail.to': {'all': _people(to)},
        if (h.fill.cc case final cc?) 'mail.cc': {'all': _people(cc)},
        'subject': h.fill.subject,
        'body': h.fill.body,
        'account': h.fill.account,
      }),
      'records': [
        for (final r in h.records)
          _tidy({
            'at': r.at.toIso8601String(),
            'account': r.account,
            'to': _people(r.to),
            'cc': _people(r.cc),
            'subject': r.subject,
            'files': [for (final f in r.files) {'name': f.name, 'size': f.size}],
          }),
      ],
    });

_Json _file(HandinFile f) => _tidy({'path': f.path, 'name': f.name, 'size': f.size, 'rename': f.rename});
HandinFile _fileOf(Object? v) {
  final m = _map(v);
  return HandinFile(
    path: m['path']! as String,
    name: m['name']! as String,
    size: m['size']! as int,
    rename: m['rename'] as String?,
  );
}

Handin _handinOf(_Json m) {
  final need = m['need'] == null ? const <String, Object?>{} : _map(m['need']);
  final fill = m['fill'] == null ? const <String, Object?>{} : _map(m['fill']);
  final course = m['course'] == null ? null : _map(m['course']);
  final origin = m['origin'] == null ? null : _map(m['origin']);
  return Handin(
    id: m['id']! as String,
    title: m['title']! as String,
    course: course == null ? null : AgendaLink(to: course['to']! as String, title: course['title']! as String),
    due: m['due'] == null ? null : decodeDue(m['due']),
    need: HandinNeed(
      to: _peopleOf(need['to']),
      cc: _peopleOf(need['cc']),
      slots: [
        for (final s in _list(need['slots']).map(_map))
          HandinSlot(name: s['name']! as String, formats: _texts(s['formats']), rename: s['rename'] as String?),
      ],
      subject: need['subject'] as String?,
      body: need['body'] as String?,
      asks: _texts(need['asks']),
    ),
    origin: origin == null
        ? null
        : TodoOrigin(
            kind: origin['kind']! as String,
            id: origin['id'] as String?,
            quote: origin['quote'] as String?,
            from: origin['from'] as String?,
          ),
    fill: HandinFill(
      values: fill['values'] == null ? const {} : _map(fill['values']).cast<String, String>(),
      files: {
        if (fill['files'] != null)
          for (final MapEntry(:key, :value) in _map(fill['files']).entries) int.parse(key): _fileOf(value),
      },
      extra: [for (final f in _list(fill['extra'])) _fileOf(f)],
      to: fill['mail.to'] == null ? null : _peopleOf(_map(fill['mail.to'])['all']),
      cc: fill['mail.cc'] == null ? null : _peopleOf(_map(fill['mail.cc'])['all']),
      subject: fill['subject'] as String?,
      body: fill['body'] as String?,
      account: fill['account'] as String?,
    ),
    records: [
      for (final r in _list(m['records']).map(_map))
        HandinRecord(
          at: DateTime.parse(r['at']! as String),
          account: r['account']! as String,
          to: _peopleOf(r['to']),
          cc: _peopleOf(r['cc']),
          subject: r['subject']! as String,
          files: [
            for (final f in _list(r['files']).map(_map)) (name: f['name']! as String, size: f['size']! as int),
          ],
        ),
    ],
  );
}
