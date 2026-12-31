/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter/foundation.dart';
import 'package:sheetopia/data/repositories/family/family_repository.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/ui/score/annotation_mode.dart';
import 'package:sheetopia/ui/score/pdf_viewmodel.dart';
import 'package:sheetopia/ui/score/score_viewmodel.dart';
import 'package:sheetopia/ui/setlists/setlist_navigation_viewmodel.dart';

/// The score viewer as a show's cue reads and moves it.
class ScoreFamilyViewer implements FamilyViewer {
  final ScoreViewModel _score;
  final AnnotationMode _annotation;
  late final Listenable _changes = Listenable.merge([
    _score,
    _score.fileView,
    _annotation,
    ?_score.sequence,
  ]);

  ScoreFamilyViewer(this._score, this._annotation);

  PdfViewModel? get _pdf {
    final view = _score.fileView.view;
    return view is PdfViewModel ? view : null;
  }

  @override
  String get scoreId => _score.scoreId;

  @override
  String? get title => _score.title;

  @override
  String? get musicalKey => _score.musicalKey?.name;

  @override
  ({int first, int last, int totalCount})? get pages => _score.fileView.pages;

  @override
  ({String name, int position, int length})? get setlist {
    final sequence = _score.sequence;
    if (sequence is! SetlistNavigationViewModel) return null;
    return (
      name: sequence.name,
      position: sequence.position,
      length: sequence.length,
    );
  }

  @override
  List<ScoreBookmark> get bookmarks => _pdf?.documentBookmarks ?? const [];

  @override
  bool get editing => _annotation.viewModel != null;

  @override
  void nextPage() => _score.nextPage();

  @override
  void prevPage() => _score.prevPage();

  @override
  void goToPage(int index) => _pdf?.goToPage(index);

  @override
  void addListener(VoidCallback listener) => _changes.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _changes.removeListener(listener);
}
