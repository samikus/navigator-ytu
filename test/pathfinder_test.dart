import 'dart:convert';
import 'dart:io';

import 'package:faculty_navigation/core/models/graph_models.dart';
import 'package:faculty_navigation/core/services/graph_validator.dart';
import 'package:faculty_navigation/core/services/pathfinder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late BuildingData realBuilding;
  late Pathfinder pathfinder;

  setUpAll(() {
    final raw = File('assets/data/graph_data.json').readAsStringSync();
    realBuilding = BuildingData.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    pathfinder = Pathfinder(realBuilding);
  });

  group('Kesin Bina Mimarisi Doğrulaması (assets/data/graph_data.json)', () {
    test('Veri şeması sıfır uyarı ile doğrulanır ve yasak terimler içermez', () {
      expect(realBuilding.buildingName, 'Elektrik-Elektronik Fakültesi');
      expect(realBuilding.floors.map((f) => f.floorId).toList(), [-1, 0, 1, 2, 3]);
      expect(const GraphValidator().validate(realBuilding), isEmpty);

      // Kantin ve staffElevator hiçbir yerde olmamalı
      final rawJson = File('assets/data/graph_data.json').readAsStringSync().toLowerCase();
      expect(rawJson.contains('kantin'), isFalse);
      expect(rawJson.contains('staffelevator'), isFalse);

      // Fakülte Ana Girişi Bodrum (-1) katında olmalı
      final anaGiris = realBuilding.getNodeById('F_M1_ANA_GIRIS');
      expect(anaGiris, isNotNull);
      expect(anaGiris!.floorId, -1);
      expect(anaGiris.qrCode, 'QR_F_M1_ANA_GIRIS');

      // 4 Blok girişi yalnızca Zemin (0) katında olmalı
      for (final id in ['D_0_GIRIS', 'C_0_GIRIS', 'B_0_GIRIS', 'A_0_GIRIS']) {
        final node = realBuilding.getNodeById(id);
        expect(node, isNotNull);
        expect(node!.floorId, 0);
      }
    });

    test('Normal modda Fakülte Ana Girişi (-1) -> C-334 (Kat 3) merdiven kullanır', () {
      final route = pathfinder.findRoute(
        startId: 'F_M1_ANA_GIRIS',
        endId: 'C_3_C_334',
        accessibleOnly: false,
      );

      expect(route, isNotNull);
      expect(route!.path.first.id, 'F_M1_ANA_GIRIS');
      expect(route.path.last.id, 'C_3_C_334');
      expect(route.path.any((n) => n.type == NodeType.stairs), isTrue);
      expect(route.pathByFloor.keys, containsAll([-1, 0, 1, 2, 3]));
    });

    test('Engelsiz modda (accessibleOnly: true) merdiven kullanmadan asansörle çıkar', () {
      final route = pathfinder.findRoute(
        startId: 'F_M1_ANA_GIRIS',
        endId: 'C_3_C_334',
        accessibleOnly: true,
      );

      expect(route, isNotNull);
      expect(route!.path.any((n) => n.type == NodeType.stairs), isFalse);
      expect(route.path.any((n) => n.type == NodeType.elevator), isTrue);
      expect(
        route.steps.any((s) => s.isFloorChange && s.instruction.contains('Asansör')),
        isTrue,
      );
    });

    test('D Blok -> A Blok geçişi ortak ana galeri üzerinden çalışır', () {
      final route = pathfinder.findRoute(
        startId: 'D_0_D_006',
        endId: 'A_0_A_010',
        accessibleOnly: true,
      );

      expect(route, isNotNull);
      expect(route!.path.first.block, BlockId.D);
      expect(route.path.last.block, BlockId.A);
    });

    test('Geçersiz düğüm ID verildiğinde null döndürür', () {
      expect(
        pathfinder.findRoute(startId: 'F_M1_ANA_GIRIS', endId: 'YOK_BOYLE_ODA'),
        isNull,
      );
    });
  });

  group('GraphValidator hata tespiti', () {
    test('Eksik kenar ucu, izole düğüm ve aralık dışı koordinatları yakalar', () {
      final bad = BuildingData(
        floors: const [
          FloorInfo(
            floorId: 0,
            floorName: 'Zemin Kat (0)',
            imageAsset: 'assets/maps/floor_0.png',
            width: 2400,
            height: 1600,
          ),
        ],
        nodes: const [
          MapNode(
            id: 'N1',
            floorId: 0,
            x: 0.5,
            y: 0.5,
            type: NodeType.room,
            label: 'N1',
          ),
          MapNode(
            id: 'N2',
            floorId: 0,
            x: 1.4,
            y: -0.2,
            type: NodeType.room,
            label: 'N2',
          ),
        ],
        edges: const [
          MapEdge(
            from: 'N1',
            to: 'GHOST',
            weight: 10,
            isAccessible: true,
            transitionType: TransitionType.corridor,
          ),
        ],
      );

      final warnings = const GraphValidator().validate(bad);
      expect(warnings.any((w) => w.contains('GHOST')), isTrue);
      expect(warnings.any((w) => w.contains('Koordinat aralığı dışında')), isTrue);
      expect(warnings.any((w) => w.contains('İzole')), isTrue);
    });
  });

  group('En kısa rota garantisi', () {
    // Rotanın maliyetini bağımsız, basit bir Dijkstra ile karşılaştırır.
    double referenceCost(String start, String end) {
      final adjacency = <String, List<MapEdge>>{};
      for (final e in realBuilding.edges) {
        adjacency.putIfAbsent(e.from, () => []).add(e);
        adjacency.putIfAbsent(e.to, () => []).add(MapEdge(
              from: e.to,
              to: e.from,
              weight: e.weight,
              isAccessible: e.isAccessible,
              transitionType: e.transitionType,
            ));
      }
      final dist = <String, double>{start: 0};
      final done = <String>{};
      while (true) {
        String? current;
        for (final entry in dist.entries) {
          if (done.contains(entry.key)) continue;
          if (current == null || entry.value < dist[current]!) {
            current = entry.key;
          }
        }
        if (current == null) return double.infinity;
        if (current == end) return dist[end]!;
        done.add(current);
        for (final e in adjacency[current] ?? const <MapEdge>[]) {
          final candidate = dist[current]! + e.weight;
          if (candidate < (dist[e.to] ?? double.infinity)) {
            dist[e.to] = candidate;
          }
        }
      }
    }

    test('farklı katlar arasındaki rotalar en kısa maliyeti verir', () {
      final places = realBuilding.nodes
          .where((n) => n.type != NodeType.corridor)
          .toList();
      var checked = 0;
      for (var i = 0; i < places.length; i += 23) {
        for (var j = 11; j < places.length; j += 29) {
          final start = places[i].id;
          final end = places[j].id;
          if (start == end) continue;
          final route = pathfinder.findRoute(startId: start, endId: end);
          expect(route, isNotNull, reason: '$start -> $end');
          expect(
            route!.totalCost,
            closeTo(referenceCost(start, end), 1e-6),
            reason: '$start -> $end en kısa rota değil',
          );
          checked++;
        }
      }
      expect(checked, greaterThan(100));
    });
  });
}
