import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymmane/theme/app_theme.dart';
import 'package:gymmane/widgets/ui_kit.dart';

Widget frame({required TextDirection direction, required List<SegOption> options}) => MaterialApp(
      theme: AppTheme.dark,
      home: Scaffold(
        body: Directionality(
          textDirection: direction,
          child: Center(child: SegToggle(options)),
        ),
      ),
    );

void main() {
  testWidgets('the highlight sits on the selected label in both directions', (tester) async {
    await tester.pumpWidget(frame(
      direction: TextDirection.rtl,
      options: [SegOption('مرد', true, () {}), SegOption('زن', false, () {})],
    ));
    final highlight = tester.widget<AnimatedAlign>(find.descendant(
      of: find.byType(SegToggle),
      matching: find.byType(AnimatedAlign),
    ));
    final alignment = highlight.alignment;
    expect(alignment, isA<AlignmentDirectional>());
    expect(alignment.resolve(TextDirection.rtl).x, 1.0, reason: 'the first label is on the right');
    expect(alignment.resolve(TextDirection.ltr).x, -1.0);

    await tester.pumpWidget(frame(
      direction: TextDirection.rtl,
      options: [SegOption('مرد', false, () {}), SegOption('زن', true, () {})],
    ));
    final second = tester.widget<AnimatedAlign>(find.descendant(
      of: find.byType(SegToggle),
      matching: find.byType(AnimatedAlign),
    ));
    expect(second.alignment.resolve(TextDirection.rtl).x, -1.0);
  });

  testWidgets('tapping a label runs that label, not its mirror', (tester) async {
    String? tapped;
    await tester.pumpWidget(frame(
      direction: TextDirection.rtl,
      options: [
        SegOption('مرد', true, () => tapped = 'male'),
        SegOption('زن', false, () => tapped = 'female'),
      ],
    ));
    await tester.tap(find.text('زن'));
    await tester.pump();
    expect(tapped, 'female');
    await tester.tap(find.text('مرد'));
    await tester.pump();
    expect(tapped, 'male');
  });
}
