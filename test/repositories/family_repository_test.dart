/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sheetopia/data/repositories/family/family_repository.dart';
import 'package:sheetopia/data/repositories/keyvalue/key_value_repository.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/logger/log_repository.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/setlists/setlists_repository.dart';
import 'package:sheetopia/data/repositories/settings/family.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final String root;

  _FakePathProvider(this.root);

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;
}

// The real check opens the file with the PDF engine, which a test has not got.
class _AnyPdf implements PdfValidationService {
  const _AnyPdf();

  @override
  Future<PdfValidity> validate(String path) async => PdfValidity.valid;
}

class _Viewer extends ChangeNotifier implements FamilyViewer {
  @override
  String scoreId;

  @override
  String? title;

  @override
  String? musicalKey;

  int page = 0;

  int count = 4;

  @override
  ({String name, int position, int length})? setlist;

  @override
  List<ScoreBookmark> bookmarks;

  @override
  bool editing = false;

  _Viewer(this.scoreId, {this.title, this.bookmarks = const []});

  @override
  ({int first, int last, int totalCount})? get pages =>
      (first: page, last: page, totalCount: count);

  @override
  void nextPage() => goToPage(page + 1);

  @override
  void prevPage() => goToPage(page - 1);

  @override
  void goToPage(int index) {
    page = index.clamp(0, count - 1);
    notifyListeners();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  Log.init(LogRepository());
  // The member's server and its fetch are real: the binding's stand-in answers 400.
  HttpOverrides.global = null;

  late Directory tempDir;
  late Database db;
  late ScoresRepository scores;
  late SetlistsRepository setlists;
  late FamilySettings settings;
  late FamilyRepository family;
  late List<String> went;
  late String location;

  Future<void> insertScore(
    String id,
    String title, {
    String pdf = "%PDF-1.4",
  }) async {
    await db.managers.scoresTable.create(
      (o) => o(
        id: id,
        title: title,
        searchText: " ${title.toLowerCase()} ",
        fileDownloaded: true,
        fileType: FileType.pdf,
      ),
    );
    await scores.createScoreDir(id);
    await (await scores.scoreFile(id, FileType.pdf)).writeAsString(pdf);
  }

  Future<(int, Map<String, Object?>)> send(Object? action) =>
      family.member.receive(
        jsonEncode({
          "cue": {"number": 1, "name": "one", "fired_at": "now"},
          "action": action,
        }),
      );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp("family_test");
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    db = Database(NativeDatabase.memory());
    await db.customStatement("PRAGMA foreign_keys = ON");
    scores = ScoresRepository(
      db: db,
      thumbnailService: ThumbnailService(),
      pdfValidationService: const _AnyPdf(),
    );
    setlists = SetlistsRepository(db: db, scoresRepo: scores);
    settings = FamilySettings(
      keyValueRepository: KeyValueRepository(database: db),
    );
    went = [];
    location = "/";
    family = FamilyRepository(
      scores: scores,
      setlists: setlists,
      settings: settings,
      go: went.add,
      location: () => location,
      version: "1.2.3",
    );
  });

  tearDown(() async {
    family.dispose();
    await db.close();
    await tempDir.delete(recursive: true);
  });

  test("the member says what it is", () {
    final identity = family.member.identity();
    expect(identity["member"], "sheetopia");
    expect(identity["contract"], "family/1");
    expect(identity["version"], "1.2.3");
    expect(identity["verbs"], ["score", "setlist", "page"]);
  });

  test("it answers nobody until it is switched on", () {
    expect(family.status, isNull);
  });

  test("a score cue opens the score with that title", () async {
    await insertScore("a", "Blue Bossa");
    final (status, answer) = await send({
      "score": {"title": "blue bossa"},
    });
    expect(status, 202);
    expect(answer["ok"], true);
    expect(went, ["/scores/a"]);
    expect(family.member.snapshot()["cue"], isNotNull);
  });

  test("an unknown title is refused and changes nothing", () async {
    final (status, answer) = await send({
      "score": {"title": "Nothing"},
    });
    expect(status, 422);
    expect(answer["error"], contains("no score titled 'Nothing'"));
    expect(went, isEmpty);
    expect(family.member.snapshot()["cue"], isNull);
  });

  test("an action the member does not take is refused", () async {
    expect((await send({"dance": 1})).$1, 422);
    expect((await send("next")).$1, 422);
    expect(
      (await send({
        "page": "next",
        "score": {"title": "x"},
      })).$1,
      422,
    );
    expect(
      (await send({
        "score": {"title": "x", "pages": 2},
      })).$1,
      422,
    );
    expect(
      (await send({
        "score": {"title": "x", "page": 0},
      })).$1,
      422,
    );
  });

  test("a score cue turns to its page once the score is open", () async {
    await insertScore("a", "Blue Bossa");
    await send({
      "score": {"title": "Blue Bossa", "page": 3},
    });
    final viewer = _Viewer("a", title: "Blue Bossa");
    family.attach(viewer);
    expect(viewer.page, 2);
    final state = family.member.snapshot()["state"] as Map;
    expect(state["score"], {"id": "a", "title": "Blue Bossa", "key": null});
    expect(state["pages"], {"first": 3, "last": 3, "of": 4});
    expect(state["error"], isNull);
  });

  test("a page the opened score does not have is said in the state", () async {
    await insertScore("a", "Blue Bossa");
    await send({
      "score": {"title": "Blue Bossa", "page": 9},
    });
    final viewer = _Viewer("a", title: "Blue Bossa");
    family.attach(viewer);
    expect(viewer.page, 0);
    final state = family.member.snapshot()["state"] as Map;
    expect(state["error"], contains("4 pages"));
  });

  test("page cues turn the open score and need one", () async {
    expect((await send({"page": "next"})).$1, 422);
    final viewer = _Viewer(
      "a",
      title: "Blue Bossa",
      bookmarks: const [ScoreBookmark(page: 3, label: "Coda")],
    );
    family.attach(viewer);
    expect((await send({"page": "next"})).$1, 200);
    expect(viewer.page, 1);
    expect((await send({"page": "previous"})).$1, 200);
    expect(viewer.page, 0);
    expect((await send({"page": 3})).$1, 200);
    expect(viewer.page, 2);
    expect(
      (await send({
        "page": {"bookmark": "coda"},
      })).$1,
      200,
    );
    expect(viewer.page, 3);
    expect((await send({"page": 5})).$1, 422);
    expect(
      (await send({
        "page": {"bookmark": "Intro"},
      })).$1,
      422,
    );
    expect((await send({"page": "sideways"})).$1, 422);
    expect(viewer.page, 3);
  });

  test("a page turned by hand is told to followers", () async {
    final viewer = _Viewer("a", title: "Blue Bossa");
    family.attach(viewer);
    final told = <Map<String, Object?>>[];
    family.member.follow(told.add);
    viewer.nextPage();
    expect(told, hasLength(1));
    expect((told.single["state"] as Map)["pages"], {
      "first": 2,
      "last": 2,
      "of": 4,
    });
  });

  test("a cue does not interrupt editing", () async {
    await insertScore("a", "Blue Bossa");
    final viewer = _Viewer("a", title: "Blue Bossa")..editing = true;
    family.attach(viewer);
    final (status, answer) = await send({"page": "next"});
    expect(status, 500);
    expect(answer["error"], contains("being edited"));
    expect(viewer.page, 0);
    expect(family.member.snapshot()["cue"], isNull);

    viewer.editing = false;
    location = "/scores/a/edit";
    expect(
      (await send({
        "score": {"title": "Blue Bossa"},
      })).$1,
      500,
    );
    expect(went, isEmpty);
  });

  test("a setlist cue plays the setlist from an entry", () async {
    await insertScore("a", "One");
    await insertScore("b", "Two");
    final setlist = await setlists.createSetlist(name: "Friday");
    await setlists.addScores(setlist.id, ["a", "b"]);

    expect(
      (await send({
        "setlist": {"name": "friday", "entry": 2},
      })).$1,
      202,
    );
    expect(went, ["/setlists/${setlist.id}/play?startIndex=1"]);
    expect(
      (await send({
        "setlist": {"name": "Friday"},
      })).$1,
      202,
    );
    expect(went.last, "/setlists/${setlist.id}/play");

    expect(
      (await send({
        "setlist": {"name": "Friday", "entry": 3},
      })).$1,
      422,
    );
    expect(
      (await send({
        "setlist": {"name": "Saturday"},
      })).$1,
      422,
    );
    expect(went, hasLength(2));
  });

  test("the state says the place in the setlist", () {
    final viewer = _Viewer("a", title: "One")
      ..setlist = (name: "Friday", position: 1, length: 3);
    family.attach(viewer);
    final state = family.member.snapshot()["state"] as Map;
    expect(state["setlist"], {"name": "Friday", "entry": 2, "of": 3});
  });

  group("a score named with where it is served", () {
    late HttpServer origin;
    const pdf = "%PDF-1.4 the chart";
    final hash = sha256.convert(utf8.encode(pdf)).toString();

    setUp(() async {
      origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin.listen((request) {
        if (request.uri.path == "/joe.pdf") {
          request.response.write(pdf);
        } else {
          request.response.statusCode = 404;
        }
        request.response.close();
      });
    });

    tearDown(() => origin.close(force: true));

    String url(String file) => "http://127.0.0.1:${origin.port}/$file";

    test("is fetched, added under its title and opened", () async {
      final (status, answer) = await send({
        "score": {"title": "Blue Bossa", "url": url("joe.pdf"), "sha256": hash},
      });
      expect(status, 202, reason: "$answer");
      final added = (await scores.getScores(size: 10)).single;
      expect(added.title, "Blue Bossa");
      expect(await added.file!.readAsString(), pdf);
      expect(went, ["/scores/${added.id}"]);
    });

    test("is not fetched again when the library holds that file", () async {
      await insertScore("a", "Blue Bossa", pdf: pdf);
      await send({
        "score": {
          "title": "Blue Bossa",
          "url": url("gone.pdf"),
          "sha256": hash,
        },
      });
      expect(went, ["/scores/a"]);
      expect(await scores.getScores(size: 10), hasLength(1));
    });

    test("is added beside a score of that title with another file", () async {
      await insertScore("a", "Blue Bossa", pdf: "%PDF-1.4 an older chart");
      await send({
        "score": {"title": "Blue Bossa", "url": url("joe.pdf"), "sha256": hash},
      });
      expect(await scores.getScores(size: 10), hasLength(2));
      expect(went.single, isNot("/scores/a"));
    });

    test("fails, adding nothing, when the file has another hash", () async {
      final (status, answer) = await send({
        "score": {
          "title": "Blue Bossa",
          "url": url("joe.pdf"),
          "sha256": "0" * 64,
        },
      });
      expect(status, 500);
      expect(answer["error"], contains("sha256"));
      expect(await scores.getScores(size: 10), isEmpty);
      expect(went, isEmpty);
      expect(family.member.snapshot()["cue"], isNull);
    });

    test("is refused when the address is not http", () async {
      final (status, _) = await send({
        "score": {"title": "Blue Bossa", "url": "file:///etc/passwd"},
      });
      expect(status, 422);
    });
  });

  group("served", () {
    late HttpClient client;

    setUp(() => client = HttpClient());
    tearDown(() => client.close(force: true));

    Future<int> portOf() async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      return port;
    }

    Future<void> answering() async {
      for (var i = 0; i < 100 && family.status == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test("the four routes answer once it is switched on", () async {
      final port = await portOf();
      settings.port = port;
      settings.enabled = true;
      await answering();
      expect(family.status, "Answering at 127.0.0.1:$port");

      Future<(int, Object?, HttpHeaders)> get(String path) async {
        final request = await client.get("127.0.0.1", port, path);
        final response = await request.close();
        final body = await utf8.decoder.bind(response).join();
        return (response.statusCode, jsonDecode(body), response.headers);
      }

      final (status, identity, headers) = await get("/family/identity");
      expect(status, 200);
      expect((identity as Map)["member"], "sheetopia");
      expect(headers.value("access-control-allow-origin"), "*");
      expect(((await get("/family/state")).$2 as Map)["cue"], isNull);
      expect((await get("/family/nothing")).$1, 404);

      final request = await client.post("127.0.0.1", port, "/family/cue");
      request.write("not json");
      final refused = await request.close();
      expect(refused.statusCode, 422);
      await refused.drain<void>();

      final events = await (await client.get(
        "127.0.0.1",
        port,
        "/family/events",
      )).close();
      expect(events.headers.contentType?.mimeType, "text/event-stream");
      final lines = utf8.decoder.bind(events).transform(const LineSplitter());
      final seen = <String>[];
      final two = Completer<void>();
      final sub = lines.listen((line) {
        if (line.startsWith("data: ")) seen.add(line.substring(6));
        if (seen.length == 2 && !two.isCompleted) two.complete();
      });
      family.attach(_Viewer("a", title: "Blue Bossa"));
      await two.future.timeout(const Duration(seconds: 5));
      await sub.cancel();
      expect((jsonDecode(seen[0]) as Map)["state"]["score"], isNull);
      expect(
        (jsonDecode(seen[1]) as Map)["state"]["score"]["title"],
        "Blue Bossa",
      );

      settings.enabled = false;
      for (var i = 0; i < 100 && family.status != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(family.status, isNull);
      await expectLater(get("/family/identity"), throwsA(anything));
    });

    test(
      "a port given at the start is bound whatever the settings say",
      () async {
        final port = await portOf();
        final given = FamilyRepository(
          scores: scores,
          setlists: setlists,
          settings: settings,
          go: went.add,
          location: () => location,
          version: "1.2.3",
          binding: familyBindingOf(["--family-port", "$port"]),
        );
        addTearDown(given.dispose);
        for (var i = 0; i < 100 && given.status == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(given.status, "Answering at 127.0.0.1:$port");
      },
    );
  });

  // hearth's own check of a member, the family contract's test:
  //   HEARTH=<a hearth checkout> flutter test test/repositories/family_repository_test.dart
  final hearth = Platform.environment["HEARTH"];
  test(
    "hearth check finds nothing failed",
    skip: hearth == null ? "set HEARTH to a hearth checkout" : null,
    timeout: const Timeout(Duration(minutes: 3)),
    () async {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      settings.port = port;
      settings.enabled = true;
      for (var i = 0; i < 100 && family.status == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      family.attach(_Viewer("a", title: "Blue Bossa"));
      final result = await Process.run("uv", [
        "run",
        "--frozen",
        "--project",
        hearth!,
        "hearth",
        "check",
        "http://127.0.0.1:$port",
        "--action",
        jsonEncode({"page": "next"}),
      ]);
      printOnFailure("${result.stdout}\n${result.stderr}");
      // ignore: avoid_print
      print(result.stdout);
      expect(result.exitCode, 0);
    },
  );

  test("the port and host of the command line", () {
    expect(familyBindingOf([]), isNull);
    expect(familyBindingOf(["--family-port", "x"]), isNull);
    expect(familyBindingOf(["--family-port=8701"]), (
      host: "127.0.0.1",
      port: 8701,
    ));
    expect(
      familyBindingOf(["--family-host", "0.0.0.0", "--family-port", "8701"]),
      (host: "0.0.0.0", port: 8701),
    );
  });
}
