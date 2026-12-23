/// 常用地点：用户起了名字的地方（宿舍、实验室、住处……）。
///
/// 每一项分三块，各管各的：
/// - 外观：名字、图标、颜色，只给人看。
/// - 地点 [SavedSpot]：在哪。校内的记地点表编号，校外的记高德的编号、名字与坐标。路线、
///   远近只用这一份。
/// - 备注：楼层、房间号这类，给人看、Remi 说话时用，不参与算路线。
///
/// 宿舍那一项不存地点：始终跟着校园卡里绑定的电费房间走，见 [SavedPlace.dormId]。只存
/// 在本机。Remi 只看到名字、地点名与备注（[savedPlacesFacts]），坐标留在本机，只在规划
/// 路线时发给高德。
library;

import 'dart:convert';

import 'campus_places.dart';

/// 可选的图标，存的是这里的名字。
enum PlaceIcon { home, lab, book, ball, work, cafe, star, pin }

/// 可选的颜色，存的是序号。界面上的色值见设置页。
const placeHueCount = 8;

/// 在哪。
class SavedSpot {
  const SavedSpot({required this.name, required this.location, this.campusId, this.poiId});

  factory SavedSpot.fromJson(Map<String, dynamic> json) {
    final at = json['at'] as List<dynamic>;
    return SavedSpot(
      name: json['name'] as String,
      location: LngLat((at[0] as num).toDouble(), (at[1] as num).toDouble()),
      campusId: json['campus'] as String?,
      poiId: json['poi'] as String?,
    );
  }

  final String name;
  final LngLat location;

  /// 校内地点表的编号。
  final String? campusId;

  /// 高德的地点编号。
  final String? poiId;

  Map<String, Object?> toJson() => {
        'name': name,
        'at': [location.lng, location.lat],
        'campus': ?campusId,
        'poi': ?poiId,
      };
}

class SavedPlace {
  const SavedPlace({
    required this.id,
    required this.label,
    required this.icon,
    required this.hue,
    this.spot,
    this.note,
  });

  factory SavedPlace.fromJson(Map<String, dynamic> json) => SavedPlace(
        id: json['id'] as String,
        label: json['label'] as String,
        icon: PlaceIcon.values.asNameMap()[json['icon']] ?? PlaceIcon.pin,
        hue: ((json['hue'] as num?)?.toInt() ?? 0).clamp(0, placeHueCount - 1),
        spot: json['spot'] == null ? null : SavedSpot.fromJson(json['spot'] as Map<String, dynamic>),
        note: json['note'] as String?,
      );

  /// 宿舍那一项的编号。它只存外观；地点与备注由绑定的电费房间填上。
  static const dormId = 'dorm';

  /// 宿舍那一项的名字，也是默认外观。
  static const dormLabel = '宿舍';
  static const dormDefault = SavedPlace(id: dormId, label: dormLabel, icon: PlaceIcon.home, hue: 0);

  final String id;
  final String label;
  final PlaceIcon icon;
  final int hue;

  /// 在哪。宿舍那一项存的时候为空，用时由绑定的房间填上；没绑定也为空。
  final SavedSpot? spot;
  final String? note;

  bool get isDorm => id == dormId;

  SavedPlace copyWithId(String id) => SavedPlace(id: id, label: label, icon: icon, hue: hue, spot: spot, note: note);

  SavedPlace copyWith({String? label, PlaceIcon? icon, int? hue, SavedSpot? spot, String? note, bool clearNote = false}) =>
      SavedPlace(
        id: id,
        label: label ?? this.label,
        icon: icon ?? this.icon,
        hue: hue ?? this.hue,
        spot: spot ?? this.spot,
        note: clearNote ? null : note ?? this.note,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'icon': icon.name,
        'hue': hue,
        if (!isDorm) 'spot': ?spot?.toJson(),
        if (!isDorm) 'note': ?note,
      };
}

String encodeSavedPlaces(List<SavedPlace> places) => jsonEncode([for (final p in places) p.toJson()]);

List<SavedPlace> decodeSavedPlaces(String? text) {
  if (text == null || text.isEmpty) return const [];
  try {
    return [for (final e in jsonDecode(text) as List<dynamic>) SavedPlace.fromJson(e as Map<String, dynamic>)];
  } on FormatException {
    return const [];
  } on TypeError {
    return const [];
  }
}

/// 新名字照名字的意思给默认外观：宿舍、住处是房子，实验室是烧瓶，其余是定位针。
(PlaceIcon, int) defaultLook(String label) => switch (label) {
      final l when l.contains('宿舍') => (PlaceIcon.home, 0),
      final l when l.contains('住') || l.contains('家') => (PlaceIcon.home, 3),
      final l when l.contains('实验') || l.contains('课题组') => (PlaceIcon.lab, 5),
      final l when l.contains('图书') || l.contains('自习') => (PlaceIcon.book, 6),
      final l when l.contains('球') || l.contains('健身') || l.contains('体育') => (PlaceIcon.ball, 3),
      final l when l.contains('办公') || l.contains('实习') || l.contains('公司') => (PlaceIcon.work, 7),
      final l when l.contains('咖啡') || l.contains('食堂') => (PlaceIcon.cafe, 2),
      _ => (PlaceIcon.pin, 5),
    };

/// 宿舍那一项：外观取存下的（没存过用默认），地点取绑定房间所在的楼，房间号当备注。
/// [building] 是电费绑定里的楼名（「知行3号楼」），[room] 是房间短号。楼在地点表里认
/// 不出时没有地点。
SavedPlace dormPlace(SavedPlace? look, {required String building, required String room, required CampusPlaces table}) {
  final base = look ?? SavedPlace.dormDefault;
  final hit = table.match(building, limit: 1).firstOrNull;
  return SavedPlace(
    id: SavedPlace.dormId,
    label: SavedPlace.dormLabel,
    icon: base.icon,
    hue: base.hue,
    spot: hit == null ? null : SavedSpot(name: hit.name, location: hit.location, campusId: hit.id),
    note: room,
  );
}

/// 用户说的话里指的是哪一项常用地点：名字本身，或「我的实验室」「宿舍那儿」「家里」这类。
SavedPlace? findSaved(Iterable<SavedPlace> places, String text) {
  var t = text.trim();
  for (final head in const ['我的', '我']) {
    if (t.startsWith(head) && t.length > head.length) t = t.substring(head.length);
  }
  for (final tail in const ['那儿', '那边', '那里', '附近', '里']) {
    if (t.endsWith(tail) && t.length > tail.length) t = t.substring(0, t.length - tail.length);
  }
  for (final p in places) {
    if (p.spot != null && (p.label == t || p.label == text.trim())) return p;
  }
  return null;
}

/// 给模型看的常用地点：名字 → 在哪，如「宿舍 → 知行3号楼（532）」。
Map<String, String> savedPlacesFacts(Iterable<SavedPlace> places) => {
      for (final p in places)
        if (p.spot case final spot?) p.label: placeFact(spot.name, p.note),
    };

/// 一个常用地点在哪的写法。
String placeFact(String name, String? note) => '$name${note == null || note.isEmpty ? '' : '（$note）'}';
