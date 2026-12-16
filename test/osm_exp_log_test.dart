// OSM 判定記錄：檔名跟資料夾同名、只保留 3 天（2026-12-16）
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_exp_log.dart';

void main() {
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('osm_logs'));
  tearDown(() async => root.delete(recursive: true));

  Future<Directory> session(String name, String file, [String body = '{}\n']) async {
    final d = await Directory('${root.path}/$name').create();
    await File('${d.path}/$file').writeAsString(body);
    return d;
  }

  test('file is named after its folder; share entry is <name>.jsonl', () {
    expect(OsmExpLog.fileNameFor('20261216-113000'), '20261216-113000.jsonl');
    const s = OsmLogSession('20261216-113000', '/x/20261216-113000', 10);
    expect(s.filePath, '/x/20261216-113000/20261216-113000.jsonl');
    expect(s.shareName, '20261216-113000.jsonl');
    const old = OsmLogSession('20261212-162700', '/x/20261212-162700', 10, fileName: 'exp.jsonl');
    expect(old.filePath, '/x/20261212-162700/exp.jsonl');
    expect(old.shareName, '20261212-162700.jsonl');
  });

  test('list finds new and legacy files, newest first, skips folders without a log', () async {
    await session('20261216-113000', '20261216-113000.jsonl', 'abc');
    await session('20261212-162700', 'exp.jsonl', 'abcdef');
    await Directory('${root.path}/20261215-090000').create();
    final active = '${root.path}/20261216-113000';
    final l = await OsmExpLog.list(root, activePath: active);
    expect([for (final x in l) x.name], ['20261216-113000', '20261212-162700']);
    expect([for (final x in l) x.fileName], ['20261216-113000.jsonl', 'exp.jsonl']);
    expect([for (final x in l) x.bytes], [3, 6]);
    expect([for (final x in l) x.active], [true, false]);
  });

  test('prune keeps 3 days by folder start time and never deletes the active session', () async {
    expect(OsmExpLog.retention, const Duration(days: 3));
    await session('20261213-113001', 'exp.jsonl');               // 2 天 23:59:59 前 → 留
    await session('20261213-112959', '20261213-112959.jsonl');   // 3 天又 1 秒前 → 刪
    await session('20261201-080000', 'exp.jsonl');               // 很舊 → 刪
    final act = await session('20261210-080000', '20261210-080000.jsonl'); // 很舊但記錄中 → 留
    final removed = await OsmExpLog.prune(root, DateTime(2026, 12, 16, 11, 30), keepPath: act.path);
    expect(removed.toSet(), {'20261213-112959', '20261201-080000'});
    final left = (await root.list().toList()).map((e) => e.uri.pathSegments.where((x) => x.isNotEmpty).last).toSet();
    expect(left, {'20261213-113001', '20261210-080000'});
  });

  test('startTimeOf parses folder names only', () {
    expect(OsmExpLog.startTimeOf('20261216-113000'), DateTime(2026, 12, 16, 11, 30));
    expect(OsmExpLog.startTimeOf('misc'), isNull);
  });
}
