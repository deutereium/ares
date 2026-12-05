import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/nextgen/ui/build_error_view.dart';

void main() {
  testWidgets('a build failure stays a compact, local card', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              NgBuildErrorView(
                details: FlutterErrorDetails(exception: StateError('boom')),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('This part could not be rendered'), findsOneWidget);
    expect(find.textContaining('Bad state: boom'), findsOneWidget);

    final size = tester.getSize(find.byType(NgBuildErrorView));
    expect(size.height, lessThan(160));
  });

  test('the summary is a single short line', () {
    final details = FlutterErrorDetails(
      exception: StateError('first line\nsecond line'),
    );
    expect(ngBuildErrorSummary(details), 'Bad state: first line second line');
  });
}
