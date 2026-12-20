import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_unified_map/src/map/error/map_error.dart';
import 'package:flutter_unified_map/src/map/error/map_error_view.dart';

void main() {
  const error = MapError(MapErrorCode.loadFailed, 'The operation couldn’t be completed. (MKErrorDomain error 4.)');

  Future<void> pump(WidgetTester tester, double height) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 372,
            height: height,
            child: const MapErrorView(error: error),
          ),
        ),
      ),
    ),
  );

  for (final height in [60.0, 122.0, 170.0]) {
    testWidgets('a small map shows only the title without overflowing ($height px)', (tester) async {
      await pump(tester, height);
      expect(tester.takeException(), isNull);
      expect(find.text(error.title), findsOneWidget);
      expect(find.text(error.hint), findsNothing);
    });
  }

  testWidgets('a large map shows the message and the hint', (tester) async {
    await pump(tester, 600);
    expect(tester.takeException(), isNull);
    expect(find.text(error.message), findsOneWidget);
    expect(find.text(error.hint), findsOneWidget);
  });
}
