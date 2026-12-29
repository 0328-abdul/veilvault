import 'package:integration_test/integration_test.dart';
import '../test/backup_test.dart' as backup;
import '../test/merge_test.dart' as merge;
import '../test/portable_test.dart' as portable;
import '../test/widget_test.dart' as auth;
import 'library_scenarios.dart' as scenarios;
import 'vault_test.dart' as vault;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  backup.main();
  merge.main();
  portable.main();
  auth.main();
  vault.main();
  scenarios.main();
}
