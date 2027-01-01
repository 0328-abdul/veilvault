import 'package:integration_test/integration_test.dart';
import '../test/backup_test.dart' as backup;
import '../test/merge_test.dart' as merge;
import '../test/portable_test.dart' as portable;
import '../test/widget_test.dart' as auth;
import 'stability_test.dart' as stability;
import 'storage_cleanup_test.dart' as storage;
import 'library_scenarios.dart' as scenarios;
import 'gallery_filters_test.dart' as filters;
import 'vault_test.dart' as vault;
import 'reliability_test.dart' as reliability;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  backup.main();
  merge.main();
  portable.main();
  auth.main();
  stability.main();
  storage.main();
  vault.main();
  scenarios.main();
  filters.main();
  if (const bool.fromEnvironment('VEILVAULT_BENCHMARKS')) reliability.main();
}
