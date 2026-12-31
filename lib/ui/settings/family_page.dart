/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/family/family_repository.dart';
import 'package:sheetopia/data/repositories/settings/settings_repository.dart';

/// Settings, Show Cues: whether a show's hub may open scores and turn pages.
class FamilyPage extends StatelessWidget {
  const FamilyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.read<SettingsRepository>().family;
    final repository = context.read<FamilyRepository>();
    return Scaffold(
      appBar: AppBar(title: const Text("Show Cues")),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([settings, repository]),
          builder: (context, _) {
            return ListView(
              children: [
                SwitchListTile(
                  title: const Text("Take show cues"),
                  subtitle: Text(
                    repository.status ??
                        "A show's hub opens scores and turns pages here, and "
                            "is told what is showing",
                  ),
                  value: settings.enabled,
                  onChanged: (value) => settings.enabled = value,
                ),
                SwitchListTile(
                  title: const Text("Answer other devices"),
                  subtitle: const Text(
                    "Cues have no password: anyone on your network can then "
                    "open scores and turn pages",
                  ),
                  value: settings.otherDevices,
                  onChanged: settings.enabled
                      ? (value) => settings.otherDevices = value
                      : null,
                ),
                ListTile(
                  title: const Text("Port"),
                  trailing: SizedBox(
                    width: 96,
                    child: TextFormField(
                      key: ValueKey(settings.port),
                      initialValue: "${settings.port}",
                      textAlign: TextAlign.end,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(5),
                      ],
                      onFieldSubmitted: (text) {
                        final port = int.tryParse(text);
                        if (port != null) settings.port = port;
                      },
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
