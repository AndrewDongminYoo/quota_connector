import 'dart:async';
import 'dart:io';

import 'package:quota_connector/src/provider_status_feed_client.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.parse('2026-09-04T01:00:00Z');

  test('keeps the watched components and drops the rest', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => _feed({
        'Images': 'operational',
        'Codex API': 'degraded_performance',
        'CLI': 'degraded_performance',
      }),
      clock: () => now,
    );

    final poll = await client.read('codex');

    expect(poll.provider, 'codex');
    expect(poll.observedAt, now);
    expect(poll.status, ProviderStatusPollStatus.complete);
    expect(poll.errorCategory, isNull);
    expect(poll.components, [
      (name: 'Codex API', status: 'degraded_performance'),
      (name: 'CLI', status: 'degraded_performance'),
    ]);
  });

  test('fetches the feed of the provider it was asked for', () async {
    final requested = <Uri>[];
    final client = ProviderStatusFeedClient(
      fetch: (url) async {
        requested.add(url);
        return _feed({
          'Claude Code': 'operational',
          'Claude API (api.anthropic.com)': 'operational',
        });
      },
      clock: () => now,
    );

    await client.read('claude');

    expect(requested, [
      Uri.parse('https://status.claude.com/api/v2/components.json'),
    ]);
  });

  test('reports a missing watched component as degraded', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => _feed({'Codex API': 'operational'}),
      clock: () => now,
    );

    final poll = await client.read('codex');

    expect(poll.status, ProviderStatusPollStatus.degraded);
    expect(poll.errorCategory, 'watched_component_missing');
    expect(poll.components, [(name: 'Codex API', status: 'operational')]);
  });

  test('stores a status outside the documented set unchanged', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async =>
          _feed({'Codex API': 'brownout', 'CLI': 'operational'}),
      clock: () => now,
    );

    final poll = await client.read('codex');

    expect(poll.components.first.status, 'brownout');
  });

  test('passes a fetch failure through with its category', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async =>
          throw const ProviderStatusFailure('status_feed_unreachable'),
      clock: () => now,
    );

    await expectLater(
      client.read('codex'),
      throwsA(
        isA<ProviderStatusFailure>().having(
          (failure) => failure.category,
          'category',
          'status_feed_unreachable',
        ),
      ),
    );
  });

  test('classifies a body that is not JSON as malformed', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => '<!DOCTYPE html><html></html>',
      clock: () => now,
    );

    await expectLater(
      client.read('codex'),
      _throwsCategory('status_feed_malformed'),
    );
  });

  test('classifies JSON without a components list as malformed', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => '{"page":{"name":"OpenAI"}}',
      clock: () => now,
    );

    await expectLater(
      client.read('codex'),
      _throwsCategory('status_feed_malformed'),
    );
  });

  test('classifies a component without a status string as malformed', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => '{"components":[{"name":"Codex API","status":3}]}',
      clock: () => now,
    );

    await expectLater(
      client.read('codex'),
      _throwsCategory('status_feed_malformed'),
    );
  });

  test('rejects a provider it has no feed for', () async {
    final client = ProviderStatusFeedClient(
      fetch: (_) async => _feed({}),
      clock: () => now,
    );

    expect(() => client.read('gemini'), throwsArgumentError);
  });

  test('classifies an undecodable response body as malformed', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);

    server.listen((request) {
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.set('content-type', 'application/json');
      request.response.add([0xff, 0xfe]);
      unawaited(request.response.close());
    });

    final url = Uri.http('127.0.0.1:${server.port}', '/');

    await expectLater(
      fetchProviderStatusFeed(url),
      _throwsCategory('status_feed_malformed'),
    );
  });
}

Matcher _throwsCategory(String category) => throwsA(
  isA<ProviderStatusFailure>().having(
    (failure) => failure.category,
    'category',
    category,
  ),
);

/// A Statuspage components response carrying the given names and statuses,
/// with the unrelated fields a real response also carries.
String _feed(Map<String, String> statuses) {
  final components = statuses.entries
      .map(
        (entry) =>
            '{"id":"x","name":"${entry.key}","status":"${entry.value}",'
            '"created_at":"2026-01-01T00:00:00Z","position":1}',
      )
      .join(',');
  return '{"components":[$components]}';
}
