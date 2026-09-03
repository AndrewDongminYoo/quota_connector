import 'package:flutter_test/flutter_test.dart';
import 'package:quota_mobile/main.dart';

void main() {
  testWidgets('the scaffold says it has no state source yet', (tester) async {
    await tester.pumpWidget(const QuotaApp());

    expect(find.text('No state source configured'), findsOneWidget);
  });
}
