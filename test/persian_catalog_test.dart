import 'package:flutter_test/flutter_test.dart';
import 'package:gymmane/catalog/exercise_catalog.dart';
import 'package:gymmane/l10n/catalog_fa.dart';
import 'package:gymmane/l10n/l10n.dart';

void main() {
  tearDown(() => setAppLanguage('en'));

  test('every factory exercise has a Persian name', () {
    final missing = kExercises.where((e) => !kExerciseNameFa.containsKey(e.id)).map((e) => e.name);
    expect(missing, isEmpty);
  });

  test('the Persian map has no entries for exercises that do not exist', () {
    final ids = kExercises.map((e) => e.id).toSet();
    expect(kExerciseNameFa.keys.where((k) => !ids.contains(k)), isEmpty);
  });

  test('no Persian name is empty or left in English', () {
    final bad = <String>[];
    kExerciseNameFa.forEach((id, name) {
      if (name.trim().isEmpty) bad.add('$id empty');
      final en = kExercises.firstWhere((e) => e.id == id).name;
      if (name == en) bad.add('$id untranslated: "$name"');
    });
    expect(bad, isEmpty);
  });

  test('every factory exercise has Persian steps', () {
    final missing = kExercises.where((e) => !kExerciseStepsFa.containsKey(e.id)).map((e) => e.name);
    expect(missing, isEmpty);
  });

  test('Persian steps line up one-to-one with the English ones', () {
    final bad = <String>[];
    for (final e in kExercises) {
      final fa = kExerciseStepsFa[e.id];
      if (fa == null) continue;
      if (fa.length != e.steps.length) bad.add('${e.name}: ${fa.length} vs ${e.steps.length}');
      if (fa.any((s) => s.trim().isEmpty)) bad.add('${e.name}: empty step');
    }
    expect(bad, isEmpty);
  });

  test('no step was left in English', () {
    final bad = <String>[];
    for (final e in kExercises) {
      final fa = kExerciseStepsFa[e.id];
      if (fa == null) continue;
      for (var i = 0; i < fa.length && i < e.steps.length; i++) {
        if (fa[i] == e.steps[i]) bad.add('${e.name}: "${fa[i]}"');
      }
    }
    expect(bad, isEmpty);
  });

  test('names and steps follow the active language', () {
    final bench = kExercises.firstWhere((e) => e.id == 'EIeI8Vf');
    setAppLanguage('en');
    expect(t.catalogName(bench.id, bench.name), 'Barbell Bench Press');
    setAppLanguage('fa');
    expect(t.catalogName(bench.id, bench.name), 'پرس سینه با هالتر');
    expect(t.catalogSteps(bench.id, bench.steps), isNot(bench.steps));
    expect(t.catalogSteps(bench.id, bench.steps).first, contains('نیمکت'));
  });
}
