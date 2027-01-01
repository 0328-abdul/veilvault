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
  Future<bool> isBiometricsEnabled() async => true;

  @override
  Future<AuthService?> match(String password) async =>
      await verifyPassword(password) ? this : null;

  @override
  Future<String?> authenticateWithBiometrics() async => 'correct password';

  @override
  Future<bool> verifyPassword(String password) async => password == 'correct password';
}

void main() {
  testWidgets('Manual biometric unlock opens the primary vault', (tester) async {
    String? unlocked;
    await tester.pumpWidget(MaterialApp(home: AuthScreen(authService: TestAuth(true),
        onUnlocked: (password, _, _) async { unlocked = password; })));
    await tester.pumpAndSettle();
    expect(unlocked, isNull);
    await tester.ensureVisible(find.text('Unlock with biometrics'));
    await tester.tap(find.text('Unlock with biometrics'));
    await tester.pumpAndSettle();
    expect(unlocked, 'correct password');
  });

  for (final size in [const Size(320, 560), const Size(1200, 900)]) {
    for (final brightness in Brightness.values) {
      testWidgets('Accessible unlock controls at $size and 200% text in $brightness', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: MediaQuery(
          data: MediaQueryData(size: size, textScaler: const TextScaler.linear(2)),
          child: AuthScreen(authService: TestAuth(true), onUnlocked: (_, _, _) async {}),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Unlock vault'));
      expect(find.text('Unlock vault'), findsOneWidget);
      expect(find.text('Unlock with biometrics'), findsOneWidget);
      expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('Only the correct password opens an initialized vault', (tester) async {
    String? unlocked;
    await tester.pumpWidget(MaterialApp(
      home: AuthScreen(authService: TestAuth(true), onUnlocked: (value, _, _) async { unlocked = value; }),
    ));
    await tester.pumpAndSettle();
    for (final entry in ['wrong', 'correct password']) {
      await tester.enterText(find.byType(TextField), entry);
      await tester.ensureVisible(find.text('Unlock vault'));
      await tester.tap(find.text('Unlock vault'));
      await tester.pump();
      if (entry == 'wrong') {
        expect(unlocked, isNull);
        expect(find.text('Incorrect master password'), findsOneWidget);
      }
    }
    expect(unlocked, 'correct password');
  });

  testWidgets('Setup rejects mismatched passwords', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: AuthScreen(authService: TestAuth(false), onUnlocked: (_, _, _) async => fail('Unexpected unlock')),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create new vault'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'long passphrase');
    await tester.enterText(find.byType(TextField).last, 'different passphrase');
    await tester.ensureVisible(find.text('Create my vault'));
    await tester.tap(find.text('Create my vault'));
    await tester.pumpAndSettle();
    expect(find.text('Passwords do not match'), findsOneWidget);
  });
}
