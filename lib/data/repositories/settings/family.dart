/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/data/repositories/keyvalue/key_value_repository.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';

/// Whether a show's hub may open scores and turn pages here, and where it
/// reaches this app (the family contract, `family/1`).
class FamilySettings extends ChangeNotifier {
  final KeyValueRepository _repo;

  static const String _enabledKey = "family.enabled";
  bool _enabled = false;
  bool get enabled => _enabled;

  static const String _portKey = "family.port";
  static const int portDefault = 8717;
  int _port = portDefault;
  int get port => _port;

  // The contract has no password: with this on, anyone on the network can
  // open scores and turn pages.
  static const String _otherDevicesKey = "family.other_devices";
  bool _otherDevices = false;
  bool get otherDevices => _otherDevices;

  FamilySettings({required KeyValueRepository keyValueRepository})
    : _repo = keyValueRepository;

  Future<void> load() async {
    Log.trace("loading show cue settings");
    _enabled = (await _repo.loadBool(_enabledKey)) ?? false;
    _port = (await _repo.loadInt(_portKey)) ?? portDefault;
    _otherDevices = (await _repo.loadBool(_otherDevicesKey)) ?? false;
    notifyListeners();
  }

  set enabled(bool value) {
    if (value == _enabled) return;
    Log.debug("show cues: $value");
    _enabled = value;
    notifyListeners();
    _repo.store(_enabledKey, value);
  }

  set port(int value) {
    if (value == _port || value < 1 || value > 65535) return;
    Log.debug("show cues port: $value");
    _port = value;
    notifyListeners();
    _repo.store(_portKey, value);
  }

  set otherDevices(bool value) {
    if (value == _otherDevices) return;
    Log.debug("show cues from other devices: $value");
    _otherDevices = value;
    notifyListeners();
    _repo.store(_otherDevicesKey, value);
  }
}
