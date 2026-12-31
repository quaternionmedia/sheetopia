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
import 'dart:math';

/// The wire generation of the family contract this member answers.
const familyContract = "family/1";

/// The version of the contract's vector set this member is held to with
/// `hearth check` (quaternionmedia/hearth, conformance/vectors.json).
const familyConformance = "0.0.3";

/// A cue this member does not understand: answered 422 in the member's words.
class Refused implements Exception {
  final String message;

  const Refused(this.message);

  @override
  String toString() => message;
}

/// What a cue's action does once nothing is left to refuse.
typedef Change = FutureOr<void> Function();

/// What a member's cues act on: here, the score on screen.
abstract class FamilyStage {
  /// The action keys this stage takes.
  List<String> get verbs;

  /// What is showing now, as a JSON object.
  Map<String, Object?> get state;

  /// The change [action] makes, unmade; or [Refused] saying why not.
  /// [action] holds exactly one of [verbs].
  Future<Change> understand(Map<String, Object?> action);

  /// Whether [action]'s work finishes after its answer, which is then 202
  /// and the state says when.
  bool finishesLater(Map<String, Object?> action);
}

/// One member of a family, as the contract `family/1` describes it:
/// what a hub's cue does to it, and what it says it is.
///
/// A refused or failed cue changes nothing, the record of the last cue
/// included: [FamilyStage.understand] returns the change without making it.
class FamilyMember {
  final String name;
  final String family;
  final String version;
  final FamilyStage stage;

  /// This running member, new at every start: each answer to a cue carries
  /// it, so a hub never credits a delivery to the member before a restart.
  final String instance = _newInstance();

  Map<String, Object?>? _cue;

  final _followers = <void Function(Map<String, Object?>)>{};

  Future<void> _turn = Future.value();

  FamilyMember({
    required this.name,
    required this.family,
    required this.version,
    required this.stage,
  });

  static String _newInstance() {
    final random = Random.secure();
    return [for (var i = 0; i < 12; i++) random.nextInt(16).toRadixString(16)]
        .join();
  }

  Map<String, Object?> identity() => {
    "member": name,
    "family": family,
    "version": version,
    "contract": familyContract,
    "conformance": familyConformance,
    "verbs": stage.verbs,
    "instance": instance,
    "pid": pid,
  };

  Map<String, Object?> snapshot() => {
    "member": name,
    "cue": _cue,
    "state": stage.state,
  };

  /// Calls [follower] with the snapshot at every change; returns what stops it.
  void Function() follow(void Function(Map<String, Object?>) follower) {
    _followers.add(follower);
    return () => _followers.remove(follower);
  }

  /// Tells every follower the state now. A cue calls this itself; the stage
  /// calls it when what is showing moves on its own, such as a page turned
  /// by hand.
  void changed() {
    final snapshot = this.snapshot();
    for (final follower in _followers.toList()) {
      try {
        follower(snapshot);
      } catch (_) {
        // a follower gone is not the member's fault
      }
    }
  }

  /// Acts on one cue's body, as it was sent: the HTTP status and the answer.
  /// Never throws. Cues are taken one at a time, in the order they came.
  Future<(int, Map<String, Object?>)> receive(String body) {
    final answer = _turn.then((_) => _receive(body));
    _turn = answer.then((_) {}, onError: (_) {});
    return answer;
  }

  Future<(int, Map<String, Object?>)> _receive(String body) async {
    final Map<String, Object?> cue;
    final Change change;
    final bool later;
    try {
      final Object? decoded;
      try {
        decoded = jsonDecode(body);
      } on FormatException {
        throw const Refused("the body is not JSON");
      }
      if (decoded is! Map<String, Object?>) {
        throw const Refused(
          "the body must be a JSON object with a cue and an action",
        );
      }
      final sentCue = decoded["cue"];
      if (sentCue is! Map<String, Object?>) {
        throw const Refused("cue must be an object: {number, name, fired_at}");
      }
      cue = sentCue;
      final action = decoded["action"];
      final taking = stage.verbs.join(", ");
      if (action is! Map<String, Object?> || action.isEmpty) {
        throw Refused(
          "$name takes an action object ($taking), not ${_shown(action)}",
        );
      }
      final unknown = action.keys.where((k) => !stage.verbs.contains(k));
      if (unknown.isNotEmpty) {
        final named = (unknown.toList()..sort()).map((k) => "'$k'").join(", ");
        throw Refused("$name does not take $named ($taking)");
      }
      if (action.length != 1) {
        throw Refused("$name takes one action at a time ($taking)");
      }
      change = await stage.understand(action);
      later = stage.finishesLater(action);
    } on Refused catch (refusal) {
      return (422, {"ok": false, "error": refusal.message});
    } catch (e) {
      return (500, _failed(e));
    }
    final previous = _cue;
    _cue = cue;
    try {
      await change();
    } catch (e) {
      _cue = previous;
      return (500, _failed(e));
    }
    final state = stage.state;
    changed();
    return (
      later ? 202 : 200,
      {"ok": true, "state": state, "instance": instance},
    );
  }

  Map<String, Object?> _failed(Object e) => {
    "ok": false,
    "error": "$name failed acting on the cue: $e",
  };

  static String _shown(Object? value) {
    String text;
    try {
      text = jsonEncode(value);
    } catch (_) {
      text = "$value";
    }
    return text.length <= 80 ? text : "${text.substring(0, 77)}...";
  }
}
