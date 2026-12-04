import 'package:integration_test/integration_test.dart';

import '../test/people_test.dart' as people;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  people.main(native: true);
}
