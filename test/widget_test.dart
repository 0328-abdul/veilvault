import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:veilvault/app.dart';

void main() {
  testWidgets('App smoke test', (WidgetTester tester) async {
    // Build our app and trigger a frame.
    await tester.pumpWidget(const ProviderScope(child: VeilVaultApp()));

    // Verify that VeilVaultApp is built.
    expect(find.byType(VeilVaultApp), findsOneWidget);
  });
}
