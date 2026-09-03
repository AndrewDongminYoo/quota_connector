import 'package:flutter_test/flutter_test.dart';
import 'package:quota_mobile/main.dart';
import 'package:quota_mobile/src/quota_state_source.dart';

void main() {
  testWidgets('says nothing is exported when no document exists', (
    tester,
  ) async {
    await tester.pumpWidget(const QuotaApp(source: _EmptySource()));
    await tester.pumpAndSettle();

    expect(find.textContaining('Nothing exported yet'), findsOneWidget);
  });
}

final class _EmptySource implements QuotaStateSource {
  const _EmptySource();

  @override
  Future<String?> read() async => null;
}
