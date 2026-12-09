import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:codictionary/presentation/app.dart';

import '../fakes/json_storage_service.dart';
import '../helpers/test_dependencies.dart';

/// The visible dialog panel (Dialog itself fills the screen).
final _panel = find
    .descendant(of: find.byType(Dialog), matching: find.byType(Material))
    .first;

/// On a desktop window the explanation opens in a large dialog, and the
/// in-depth one grows larger still. A small or text-heavy window never
/// overflows.
void main() {
  JsonStorageService storage() => JsonStorageService(
    rawWords: [
      {
        'id': '1',
        'eng': 'serendipity',
        'rus': 'счастливая случайность',
        'desc': 'Удачное открытие. ' * 40,
        'addedAt': '2025-01-01T00:00:00.000Z',
      },
    ],
  );

  Future<Size> open(WidgetTester tester, Size window, double scale) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = window;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      CodictionaryApp(useCases: testUseCases(storage: storage())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('serendipity'));
    await tester.pumpAndSettle();
    return tester.getSize(_panel);
  }

  testWidgets('a desktop window gets a large dialog, larger for in depth', (
    tester,
  ) async {
    final quick = await open(tester, const Size(1600, 1100), 1.0);
    expect(quick.width, greaterThanOrEqualTo(800));
    expect(quick.height, greaterThanOrEqualTo(740));

    await tester.tap(find.text('In depth'));
    await tester.pumpAndSettle();
    final inDepth = tester.getSize(_panel);
    expect(inDepth.width, greaterThan(quick.width));
    expect(inDepth.height, greaterThan(quick.height));

    await tester.tap(find.text('Quick'));
    await tester.pumpAndSettle();
    expect(tester.getSize(_panel), quick);
  });

  for (final (window, scale) in [
    (const Size(900, 560), 1.0),
    (const Size(1000, 700), 2.0),
  ]) {
    testWidgets('fits a ${window.width.toInt()}×${window.height.toInt()} '
        'window at ${(scale * 100).toInt()}% text', (tester) async {
      final quick = await open(tester, window, scale);
      expect(quick.width, lessThanOrEqualTo(window.width));
      expect(quick.height, lessThanOrEqualTo(window.height));
      await tester.tap(find.text('In depth'));
      await tester.pumpAndSettle();
      final inDepth = tester.getSize(_panel);
      expect(inDepth.width, lessThanOrEqualTo(window.width));
      expect(inDepth.height, lessThanOrEqualTo(window.height));
    });
  }
}
