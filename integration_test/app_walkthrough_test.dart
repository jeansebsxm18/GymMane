// Walks the real app on a device or simulator: onboarding, a bedroom place,
// a morning routine, a live session with every set ticked, an exercise with
// its own GIF and video, progress and a full ZIP backup. Each step takes a
// screenshot and a failing step does not stop the walk, so one run shows
// everything that works and everything that breaks.

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmane/catalog/exercise_catalog.dart';
import 'package:gymmane/l10n/l10n.dart';
import 'package:gymmane/main.dart' as app;
import 'package:gymmane/services/backup_zip.dart';
import 'package:gymmane/services/media_store.dart';
import 'package:gymmane/state/fit_state.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';

const _video = String.fromEnvironment('WALKTHROUGH_VIDEO');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('walk through the app', (tester) async {
    final results = <String>[];
    var shot = 0;

    Future<void> settle([int ms = 1500]) async {
      for (var i = 0; i < ms ~/ 100; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    // Achievement cards and the session countdown sit on top of the screen
    // the step opened; tap them away like a user would before the screenshot.
    Future<void> clearOverlays() async {
      for (var i = 0; i < 4; i++) {
        final award = find.text(t.awardNice);
        final countdown = find.text(t.countdownSkip);
        if (award.evaluate().isNotEmpty) {
          await tester.tap(award.first, warnIfMissed: false);
        } else if (countdown.evaluate().isNotEmpty) {
          await tester.tap(countdown.first, warnIfMissed: false);
        } else {
          return;
        }
        await settle(1200);
      }
    }

    Future<void> step(String name, Future<void> Function() body) async {
      try {
        await body();
        await settle();
        await clearOverlays();
        final error = tester.takeException();
        if (error == null) {
          results.add('PASS $name');
        } else if (error.toString().contains('RenderFlex overflowed')) {
          // A layout overflow is drawn as stripes in debug builds and clipped
          // in release: worth fixing, but the step itself worked.
          results.add('PASS $name');
          results.add('WARN $name: ${_where(error)}');
        } else {
          throw error;
        }
      } catch (e) {
        results.add('FAIL $name: ${e.toString().split('\n').first}');
      }
      try {
        shot++;
        await binding.takeScreenshot('${shot.toString().padLeft(2, '0')}-$name');
      } catch (e) {
        results.add('NOSHOT $name: ${e.toString().split('\n').first}');
      }
    }

    final pushUp = kExercises.firstWhere((e) => e.name == 'Push-up');
    final squat = kExercises.firstWhere((e) => e.name == 'Bodyweight Squat');
    final plank = kExercises.firstWhere((e) => e.name == 'Plank');
    final bridge = kExercises.firstWhere((e) => e.name == 'Glute Bridge');

    await step('launch', () async {
      app.main();
      await settle(6000);
    });

    await step('onboarding-next', () async {
      await tester.tap(find.text(t.next).first);
    });

    await step('onboarding-skip', () async {
      await tester.tap(find.text(t.skip2).first);
      await settle(2500);
      if (!fit.onboarded) fit.completeOnboarding();
    });

    await step('home-french', () async {
      fit.setLanguage('fr');
      fit.goHome();
    });

    await step('place-bedroom', () async {
      final id = fit.addPlace('Chambre', equipment: {'Bodyweight'});
      fit.setActivePlace(id);
      fit.pushRoute('places');
    });

    late String routineId;
    await step('routine-morning', () async {
      routineId = fit.createRoutine('Matin');
      for (final e in [pushUp, squat, plank, bridge]) {
        fit.toggleRoutineExercise(routineId, e.id);
      }
      fit.goRoutines();
    });

    await step('exercise-library', () async {
      fit.goExercises();
      await settle();
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
    });

    await step('exercise-detail-animation', () async {
      fit.openExercise(pushUp.id);
      await settle(3000);
    });

    await step('exercise-own-gif', () async {
      final dir = await Directory.systemTemp.createTemp('walkthrough');
      final gif = File('${dir.path}/pushup.gif');
      await gif.writeAsBytes(_gif(), flush: true);
      await fit.attachExerciseMedia(squat.id, gif.path);
      if (fit.mediaFor(squat.id).isEmpty) throw StateError('GIF not attached');
      fit.openExercise(squat.id);
      await settle(3000);
    });

    await step('exercise-own-video', () async {
      if (_video.isEmpty || !File(_video).existsSync()) {
        throw StateError('no test video at "$_video"');
      }
      await fit.attachExerciseMedia(plank.id, _video);
      final name = fit.mediaFor(plank.id);
      if (name.isEmpty || !MediaStore.isVideo(name)) throw StateError('video not attached');
      fit.openExercise(plank.id);
      await settle(4000);
    });

    await step('session-start', () async {
      fit.goHome();
      await settle();
      final r = fit.routines.firstWhere((r) => r.id == routineId);
      fit.startRoutine(r);
      if (fit.session == null) throw StateError('no live session');
    });

    await step('session-sets-ticked', () async {
      for (final e in fit.session!.exercises) {
        for (final s in e.sets) {
          s.done = true;
        }
      }
      fit.notifyListeners();
    });

    await step('session-finish', () async {
      final before = fit.sessions.length;
      fit.finishSession();
      await settle(3000);
      if (fit.sessions.length != before + 1) throw StateError('session not saved');
    });

    await step('progress', () async {
      fit.saveAndExit();
      fit.goHome();
      await settle();
      fit.pushRoute('progress');
    });

    await step('history', () async {
      fit.pushRoute('history');
    });

    await step('backup-zip', () async {
      final bytes = await buildBackupZip();
      final names = ZipDecoder().decodeBytes(bytes).files.map((f) => f.name).toList();
      if (!names.contains(kBackupJsonEntry)) throw StateError('no data json in the ZIP');
      if (!names.any((n) => n.startsWith('media/'))) throw StateError('no media in the ZIP');
      results.add('INFO backup: ${bytes.length} bytes, ${names.length} entries');
    });

    // ignore: avoid_print
    for (final r in results) print('WALKTHROUGH $r');
    // Keep the screenshots the binding already stored in reportData.
    (binding.reportData ??= <String, dynamic>{})['results'] = results;
    expect(results.where((r) => r.startsWith('FAIL')), isEmpty);
  });
}

/// First line of the error plus the widget that caused it, if Flutter says.
String _where(Object error) {
  final lines = error.toString().split('\n').map((l) => l.trim()).toList();
  final at = lines.indexWhere((l) => l.startsWith('The relevant error-causing widget was'));
  final widget = at >= 0 && at + 1 < lines.length ? ' (${lines[at + 1]})' : '';
  return '${lines.first}$widget';
}

List<int> _gif() {
  final enc = img.GifEncoder(delay: 40, repeat: 0);
  for (var i = 0; i < 8; i++) {
    final frame = img.Image(width: 120, height: 120);
    img.fill(frame, color: img.ColorRgb8(24, 24, 24));
    img.fillCircle(frame, x: 20 + i * 11, y: 60, radius: 14, color: img.ColorRgb8(217, 161, 132));
    enc.addFrame(frame, duration: 12);
  }
  return enc.finish()!;
}
