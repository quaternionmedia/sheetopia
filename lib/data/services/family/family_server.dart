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

import 'package:sheetopia/data/services/family/family_member.dart';

/// The four routes of the family contract, `family/1`, served for one member:
///
///     POST /family/cue       one cue's action
///     GET  /family/state     the last cue taken and what is showing
///     GET  /family/events    that answer as server-sent events, at every change
///     GET  /family/identity  what this member is
///
/// The contract has no account, so whoever reaches the port can act on the
/// member. It binds the address it is given and no other.
class FamilyServer {
  final FamilyMember member;

  /// How often a quiet stream is sent a comment, which keeps it open.
  final Duration heartbeat;

  HttpServer? _server;

  final _streams = <HttpResponse>{};

  FamilyServer(this.member, {this.heartbeat = const Duration(seconds: 15)});

  int? get port => _server?.port;

  InternetAddress? get address => _server?.address;

  Future<void> start(InternetAddress address, int port) async {
    await stop();
    final server = await HttpServer.bind(address, port);
    _server = server;
    server.listen(
      (request) => _answer(request).catchError((_) {}),
      onError: (_) {},
    );
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    for (final stream in _streams.toList()) {
      stream.close().ignore();
    }
    _streams.clear();
    await server?.close(force: true);
  }

  Future<void> _answer(HttpRequest request) async {
    final path = request.uri.path;
    final method = request.method;
    if (path == "/family/cue" && method == "POST") {
      final body = await utf8.decoder
          .bind(request)
          .join()
          .catchError((_) => "\u0000");
      final (status, answer) = await member.receive(body);
      return _json(request, status, answer);
    }
    if (method != "GET") return _json(request, 404, {"detail": "Not Found"});
    switch (path) {
      case "/family/state":
        return _json(request, 200, member.snapshot(), anyOrigin: true);
      case "/family/identity":
        return _json(request, 200, member.identity(), anyOrigin: true);
      case "/family/events":
        return _events(request);
      default:
        return _json(request, 404, {"detail": "Not Found"});
    }
  }

  Future<void> _json(
    HttpRequest request,
    int status,
    Map<String, Object?> body, {
    bool anyOrigin = false,
  }) async {
    final response = request.response;
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    // A follower is often a page served elsewhere.
    if (anyOrigin) response.headers.set("Access-Control-Allow-Origin", "*");
    response.write(jsonEncode(body));
    await response.close();
  }

  /// The state at once, then at every change: the newest each time, never a
  /// backlog, since each event is the whole state.
  Future<void> _events(HttpRequest request) async {
    final response = request.response;
    response.bufferOutput = false;
    response.headers
      ..contentType = ContentType("text", "event-stream", charset: "utf-8")
      ..set("Cache-Control", "no-cache")
      ..set("Access-Control-Allow-Origin", "*");
    _streams.add(response);
    void send(Map<String, Object?> snapshot) {
      response.write("event: state\ndata: ${jsonEncode(snapshot)}\n\n");
    }

    send(member.snapshot());
    final unfollow = member.follow(send);
    final beat = Timer.periodic(
      heartbeat,
      (_) => response.write(": still here\n\n"),
    );
    try {
      await response.done;
    } catch (_) {
      // the follower went away
    } finally {
      beat.cancel();
      unfollow();
      _streams.remove(response);
    }
  }
}
