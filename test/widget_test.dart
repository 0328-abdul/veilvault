import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veilvault/features/auth/auth_service.dart';
import 'package:veilvault/features/auth/auth_ui.dart';

class TestAuth extends Fake implements AuthService {
  final bool initialized;
  TestAuth(this.initialized);

  @override
  Future<bool> isVaultInitialized() async => initialized;

  @override
  Future<String?> authenticateWithBiometrics() async => null;

  @override
  Future<bool> verifyPassword(String password) async => password == 'correct password';
}

void main() {
  for (final size in [const Size(320, 560), const Size(1200, 900)]) {
    testWidgets('Accessible unlock controls at $size and 200% text', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: size, textScaler: const TextScaler.linear(2)),
          child: AuthScreen(authService: TestAuth(true), onUnlocked: (_) {}),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Unlock Vault'));
      expect(find.text('Unlock Vault'), findsOneWidget);
      expect(find.byTooltip('Unlock with Biometrics'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Only the correct password opens an initialized vault', (tester) async {
    String? unlocked;
    await tester.pumpWidget(MaterialApp(
      home: AuthScreen(authService: TestAuth(true), onUnlocked: (value) => unlocked = value),
    ));
    await tester.pumpAndSettle();
    for (final entry in ['wrong', 'correct password']) {
      await tester.enterText(find.byType(TextField), entry);
      await tester.ensureVisible(find.text('Unlock Vault'));
      await tester.tap(find.text('Unlock Vault'));
      await tester.pump();
      if (entry == 'wrong') {
        expect(unlocked, isNull);
        expect(find.text('Incorrect Master Password'), findsOneWidget);
      }
    }
    expect(unlocked, 'correct password');
  });

  testWidgets('Setup rejects mismatched passwords', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: AuthScreen(authService: TestAuth(false), onUnlocked: (_) => fail('Unexpected unlock')),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'long passphrase');
    await tester.enterText(find.byType(TextField).last, 'different passphrase');
    await tester.ensureVisible(find.text('Initialize Vault'));
    await tester.tap(find.text('Initialize Vault'));
    await tester.pumpAndSettle();
    expect(find.text('Passwords do not match'), findsOneWidget);
  });
}
