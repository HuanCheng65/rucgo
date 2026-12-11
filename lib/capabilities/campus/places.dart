/// places.search：校内地点表（查表优先，不联网）。
library;

import '../../agent/places/campus_places.dart';
import '../capability.dart';

List<Capability> placeCapabilities(Future<CampusPlaces> Function() table) => [
      Capability(
        name: 'places.search',
        version: 1,
        consequence: Consequence.read,
        scope: 'places:read',
        description: '按名字或别名查校内地点：{id, name, category, lng, lat}，坐标是 GCJ-02。',
        run: (caller, a) async {
          final query = a.need<String>('query').trim();
          if (query.isEmpty) return const [];
          final limit = (a.maybe<num>('limit') ?? 8).toInt().clamp(1, 20);
          return [
            for (final p in (await table()).match(query, limit: limit))
              {'id': p.id, 'name': p.name, 'category': p.category, 'lng': p.location.lng, 'lat': p.location.lat},
          ];
        },
      ),
    ];
