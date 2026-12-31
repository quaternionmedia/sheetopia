/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/setlists/setlists_repository.dart';
import 'package:sheetopia/data/repositories/settings/family.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/family/family_member.dart';
import 'package:sheetopia/data/services/family/family_server.dart';

/// The score viewer on screen, as a cue reads and moves it.
abstract class FamilyViewer implements Listenable {
  String get scoreId;

  String? get title;

  String? get musicalKey;

  /// The pages on screen, counted from 0; null until the document is open.
  ({int first, int last, int totalCount})? get pages;

  /// The place in the setlist being played, counted from 0; null outside one.
  ({String name, int position, int length})? get setlist;

  List<ScoreBookmark> get bookmarks;

  /// Whether the score is being drawn on, which a cue never interrupts.
  bool get editing;

  void nextPage();

  void prevPage();

  void goToPage(int index);
}

/// Where the member is served for this run alone, whatever the settings say:
/// a show that starts the app gives it the port to bind.
typedef FamilyBinding = ({String host, int port});

/// `--family-port N` and `--family-host H` of the command line, if given.
FamilyBinding? familyBindingOf(List<String> args) {
  String? valueOf(String name) {
    for (var i = 0; i < args.length; i++) {
      if (args[i] == name && i + 1 < args.length) return args[i + 1];
      if (args[i].startsWith("$name=")) {
        return args[i].substring(name.length + 1);
      }
    }
    return null;
  }

  final port = int.tryParse(valueOf("--family-port") ?? "");
  if (port == null || port < 1 || port > 65535) return null;
  return (host: valueOf("--family-host") ?? "127.0.0.1", port: port);
}

/// Sheetopia as a member of a performing family: a show's hub opens a score
/// at a page, plays a setlist from an entry and turns pages, and is told what
/// is showing at every change, a page turned by hand included.
///
/// A cue's action is one of:
///
///     {"score": {"title": "Blue Bossa", "page": 2}}
///     {"score": {"title": "Blue Bossa", "bookmark": "Coda"}}
///     {"score": {"title": "Blue Bossa", "url": "http://...", "sha256": "..."}}
///     {"setlist": {"name": "Friday", "entry": 3}}
///     {"page": "next"}   "previous", a page number, or {"bookmark": "Coda"}
///
/// A score named with a `url` that the library does not hold is fetched from
/// it and added; with a `sha256`, the score opened is the one whose file has
/// that hash, and a fetched file that has another is refused.
class FamilyRepository extends ChangeNotifier implements FamilyStage {
  static const maxFetchBytes = 200 * 1024 * 1024;

  final ScoresRepository _scores;
  final SetlistsRepository _setlists;
  final FamilySettings _settings;
  final FamilyBinding? _binding;
  final void Function(String location) _go;
  final String Function() _location;

  late final FamilyMember member;
  late final FamilyServer _server;

  final _viewers = <FamilyViewer>[];

  ({String scoreId, int? page, String? bookmark})? _pending;

  String? _error;

  /// Where the member is answering, or why it is not; null while it is off.
  String? get status => _status;
  String? _status;

  bool _disposed = false;

  FamilyRepository({
    required this._scores,
    required this._setlists,
    required this._settings,
    required this._go,
    required this._location,
    required String version,
    this._binding,
  }) {
    member = FamilyMember(
      name: "sheetopia",
      family: "performer-display",
      version: version,
      stage: this,
    );
    _server = FamilyServer(member);
    _settings.addListener(_serve);
    _serve();
  }

  Future<void> _serving = Future.value();

  void _serve() {
    _serving = _serving.then((_) => _applySettings());
  }

  Future<void> _applySettings() async {
    if (_disposed) return;
    final binding = _binding;
    if (binding == null && !_settings.enabled) {
      await _server.stop();
      return _said(null);
    }
    try {
      final address = binding != null
          ? (InternetAddress.tryParse(binding.host) ??
                InternetAddress.loopbackIPv4)
          : _settings.otherDevices
          ? InternetAddress.anyIPv4
          : InternetAddress.loopbackIPv4;
      final port = binding?.port ?? _settings.port;
      if (_server.port == port && _server.address == address) return;
      await _server.start(address, port);
      Log.info("Answering show cues at ${address.address}:$port");
      _said("Answering at ${address.address}:$port");
    } catch (e, st) {
      Log.error("Failed to answer show cues", e: e, st: st);
      _said("Not answering: $e");
    }
  }

  void _said(String? status) {
    if (status == _status || _disposed) return;
    _status = status;
    notifyListeners();
  }

  // --- the viewer on screen --------------------------------------------

  FamilyViewer? get _viewer => _viewers.lastOrNull;

  void attach(FamilyViewer viewer) {
    _viewers.add(viewer);
    viewer.addListener(_onViewerChanged);
    _onViewerChanged();
  }

  void detach(FamilyViewer viewer) {
    viewer.removeListener(_onViewerChanged);
    _viewers.remove(viewer);
    // Told after the frame that removed it: a viewer goes while the tree is locked.
    scheduleMicrotask(_onViewerChanged);
  }

  String? _lastTold;

  void _onViewerChanged() {
    if (_disposed) return;
    _land();
    final now = state.toString();
    if (now == _lastTold) return;
    _lastTold = now;
    member.changed();
  }

  /// Turns to the page a cue asked a score to open at, once it is open.
  void _land() {
    final pending = _pending;
    final viewer = _viewer;
    if (pending == null || viewer == null) return;
    if (viewer.scoreId != pending.scoreId) return;
    final pages = viewer.pages;
    if (pages == null) return;
    _pending = null;
    var index = pending.page == null ? null : pending.page! - 1;
    final label = pending.bookmark;
    if (label != null) {
      index = _bookmarked(viewer.bookmarks, label);
      if (index == null) {
        _error = "${viewer.title ?? "the score"} has no bookmark $label";
        return;
      }
    }
    if (index == null) return;
    if (index >= pages.totalCount) {
      _error =
          "${viewer.title ?? "the score"} has ${pages.totalCount} pages, "
          "not a page ${index + 1}";
      return;
    }
    viewer.goToPage(index);
  }

  static int? _bookmarked(List<ScoreBookmark> bookmarks, String label) {
    final wanted = label.trim().toLowerCase();
    for (final bookmark in bookmarks) {
      if (bookmark.label?.trim().toLowerCase() == wanted) return bookmark.page;
    }
    return null;
  }

  // --- FamilyStage -----------------------------------------------------

  @override
  List<String> get verbs => const ["score", "setlist", "page"];

  @override
  Map<String, Object?> get state {
    final viewer = _viewer;
    final pages = viewer?.pages;
    final setlist = viewer?.setlist;
    return {
      "score": viewer == null
          ? null
          : {
              "id": viewer.scoreId,
              "title": viewer.title,
              "key": viewer.musicalKey,
            },
      "pages": pages == null
          ? null
          : {
              "first": pages.first + 1,
              "last": pages.last + 1,
              "of": pages.totalCount,
            },
      "setlist": setlist == null
          ? null
          : {
              "name": setlist.name,
              "entry": setlist.position + 1,
              "of": setlist.length,
            },
      "error": _error,
    };
  }

  @override
  bool finishesLater(Map<String, Object?> action) =>
      !action.containsKey("page");

  @override
  Future<Change> understand(Map<String, Object?> action) async {
    final verb = action.keys.single;
    final asked = action[verb];
    final change = switch (verb) {
      "score" => await _understandScore(asked),
      "setlist" => await _understandSetlist(asked),
      _ => _understandPage(asked),
    };
    return () async {
      // A cue does not interrupt editing.
      if (_location().contains("/edit") || (_viewer?.editing ?? false)) {
        throw StateError("a score is being edited");
      }
      _error = null;
      await change();
    };
  }

  static Map<String, Object?> _object(
    Object? asked,
    String verb,
    Set<String> known,
  ) {
    if (asked is! Map<String, Object?>) {
      throw Refused("$verb must be an object");
    }
    final unknown = asked.keys.where((k) => !known.contains(k)).toList()
      ..sort();
    if (unknown.isNotEmpty) {
      throw Refused("$verb has keys sheetopia does not know: $unknown");
    }
    return asked;
  }

  static String _words(Map<String, Object?> asked, String verb, String key) {
    final value = asked[key];
    if (value is! String || value.trim().isEmpty) {
      throw Refused("$verb.$key must be words");
    }
    return value.trim();
  }

  static int? _count(Map<String, Object?> asked, String verb, String key) {
    if (!asked.containsKey(key)) return null;
    final value = asked[key];
    if (value is! int || value < 1) {
      throw Refused("$verb.$key must be a whole number from 1");
    }
    return value;
  }

  Future<Change> _understandScore(Object? sent) async {
    final asked = _object(sent, "score", {
      "title",
      "page",
      "bookmark",
      "url",
      "sha256",
    });
    final title = _words(asked, "score", "title");
    final page = _count(asked, "score", "page");
    final bookmark = asked.containsKey("bookmark")
        ? _words(asked, "score", "bookmark")
        : null;
    if (page != null && bookmark != null) {
      throw const Refused("score takes a page or a bookmark, not both");
    }
    final hash = asked.containsKey("sha256")
        ? _words(asked, "score", "sha256").toLowerCase()
        : null;
    if (hash != null && !RegExp(r"^[0-9a-f]{64}$").hasMatch(hash)) {
      throw const Refused("score.sha256 must be 64 hexadecimal digits");
    }
    Uri? url;
    if (asked.containsKey("url")) {
      url = Uri.tryParse(_words(asked, "score", "url"));
      if (url == null || !(url.isScheme("http") || url.isScheme("https"))) {
        throw const Refused("score.url must be an http or https address");
      }
    }

    final held = await _held(title);
    Score? score;
    if (hash == null) {
      score = held.firstOrNull;
    } else {
      for (final one in held) {
        if (await _hashOf(one.file!) == hash) {
          score = one;
          break;
        }
      }
    }
    if (score == null && url == null) {
      throw Refused(
        hash == null || held.isEmpty
            ? "sheetopia has no score titled '$title'"
            : "sheetopia's '$title' is not the file with that sha256",
      );
    }
    if (score != null && bookmark != null) {
      final bookmarks = await _scores.getBookmarks(score.id);
      if (_bookmarked(bookmarks, bookmark) == null) {
        throw Refused("'$title' has no bookmark '$bookmark'");
      }
    }

    return () async {
      final id = score?.id ?? await _fetch(title, url!, hash);
      final viewer = _viewer;
      if (viewer != null &&
          viewer.scoreId == id &&
          viewer.setlist == null &&
          viewer.pages != null) {
        _pending = (scoreId: id, page: page, bookmark: bookmark);
        _land();
        return;
      }
      _pending = (scoreId: id, page: page, bookmark: bookmark);
      _go("/scores/$id");
    };
  }

  /// The playable scores of the library with exactly this title.
  Future<List<Score>> _held(String title) async {
    final wanted = title.toLowerCase();
    final found = await _scores.getScores(
      size: 200,
      filter: title,
      type: ScoreType.score,
    );
    return [
      for (final score in found)
        if (score.playable && score.title.trim().toLowerCase() == wanted) score,
    ];
  }

  static Future<String> _hashOf(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  /// Adds the score at [url] to the library under [title]; its id.
  Future<String> _fetch(String title, Uri url, String? hash) async {
    final dir = await Directory.systemTemp.createTemp("sheetopia-cue-");
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(url);
      final response = await request.close();
      if (response.statusCode != 200) {
        throw StateError("$url answered ${response.statusCode}");
      }
      final name = path.basename(url.path);
      final extension = path.extension(name).isEmpty
          ? ".pdf"
          : path.extension(name);
      final file = File(path.join(dir.path, "score$extension"));
      final sink = file.openWrite();
      var size = 0;
      try {
        await for (final chunk in response) {
          size += chunk.length;
          if (size > maxFetchBytes) {
            throw StateError("$url is larger than a score may be");
          }
          sink.add(chunk);
        }
      } finally {
        await sink.close();
      }
      if (hash != null && await _hashOf(file) != hash) {
        throw StateError("$url is not the file with that sha256");
      }
      final imported = await _scores.importAll([
        XFile(file.path, name: "score$extension"),
      ], status: ScoreStatus.created);
      final id = imported.single.id;
      await _scores.updateScoreTitle(id, title);
      Log.info("Added '$title' from $url on a show cue");
      return id;
    } finally {
      client.close(force: true);
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  Future<Change> _understandSetlist(Object? sent) async {
    final asked = _object(sent, "setlist", {"name", "entry"});
    final name = _words(asked, "setlist", "name");
    final entry = _count(asked, "setlist", "entry");
    final wanted = name.toLowerCase();
    final found = (await _setlists.getSetlists(filter: name))
        .where((s) => s.name.trim().toLowerCase() == wanted)
        .firstOrNull;
    final setlist = found == null ? null : await _setlists.getSetlist(found.id);
    if (setlist == null) {
      throw Refused("sheetopia has no setlist named '$name'");
    }
    if (entry != null) {
      if (entry > setlist.entries.length) {
        throw Refused(
          "'$name' has ${setlist.entries.length} entries, not an entry $entry",
        );
      }
      if (!setlist.entries[entry - 1].playable) {
        throw Refused("entry $entry of '$name' has no file to show");
      }
    } else if (!setlist.entries.any((e) => e.playable)) {
      throw Refused("'$name' has nothing to show");
    }
    return () {
      _pending = null;
      final from = entry == null ? "" : "?startIndex=${entry - 1}";
      _go("/setlists/${setlist.id}/play$from");
    };
  }

  Change _understandPage(Object? asked) {
    final viewer = _viewer;
    if (viewer == null) throw const Refused("no score is open to turn");
    if (asked == "next") return () => _turned(viewer, viewer.nextPage);
    if (asked == "previous") return () => _turned(viewer, viewer.prevPage);
    final pages = viewer.pages;
    if (pages == null) {
      throw const Refused("the score is still opening");
    }
    if (asked is int) {
      if (asked < 1 || asked > pages.totalCount) {
        throw Refused(
          "the open score has ${pages.totalCount} pages, not a page $asked",
        );
      }
      return () => _turned(viewer, () => viewer.goToPage(asked - 1));
    }
    if (asked is Map<String, Object?>) {
      final object = _object(asked, "page", {"bookmark"});
      final label = _words(object, "page", "bookmark");
      final index = _bookmarked(viewer.bookmarks, label);
      if (index == null || index >= pages.totalCount) {
        throw Refused("the open score has no bookmark '$label'");
      }
      return () => _turned(viewer, () => viewer.goToPage(index));
    }
    throw const Refused(
      'page must be "next", "previous", a page number or {"bookmark": "..."}',
    );
  }

  /// Makes [turn] and waits for the viewer to say what it shows now, so the
  /// cue's answer carries the page turned to. A turn that moves nothing, such
  /// as `next` on a last page, is not waited for long.
  Future<void> _turned(FamilyViewer viewer, void Function() turn) async {
    final said = Completer<void>();
    void listener() {
      if (!said.isCompleted) said.complete();
    }

    viewer.addListener(listener);
    try {
      turn();
      await said.future.timeout(
        const Duration(milliseconds: 400),
        onTimeout: () {},
      );
    } finally {
      viewer.removeListener(listener);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _settings.removeListener(_serve);
    for (final viewer in _viewers) {
      viewer.removeListener(_onViewerChanged);
    }
    _viewers.clear();
    _server.stop().ignore();
    super.dispose();
  }
}
