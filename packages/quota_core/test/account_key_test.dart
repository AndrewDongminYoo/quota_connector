import 'package:quota_core/quota_core.dart';
import 'package:test/test.dart';

void main() {
  test('keys separate users, organizations, providers and installations', () {
    final first = accountKey([1], 'codex', 'user', 'team');
    expect(first, accountKey([1], 'codex', 'user', 'team'));
    expect({
      first,
      accountKey([1], 'codex', 'other', 'team'),
      accountKey([1], 'codex', 'user', null),
      accountKey([1], 'claude', 'user', 'team'),
      accountKey([2], 'codex', 'user', 'team'),
    }, hasLength(5));
  });
}
