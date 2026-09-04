import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Where each provider publishes its component statuses.
///
/// `status.anthropic.com` answers 301 to `status.claude.com`; the Claude host
/// is used directly so no poll depends on the redirect.
const providerStatusFeeds = <String, String>{
  'codex': 'https://status.openai.com/api/v2/components.json',
  'claude': 'https://status.claude.com/api/v2/components.json',
};

/// The components each capture depends on, matched by exact name.
///
/// Names rather than ids because names are what the status page shows and
/// what a person would search for; both providers' ids are opaque.
const watchedProviderComponents = <String, List<String>>{
  'codex': ['Codex API', 'CLI'],
  'claude': ['Claude Code', 'Claude API (api.anthropic.com)'],
};

enum ProviderStatusPollStatus { complete, degraded, failed }

typedef ProviderStatusComponent = ({String name, String status});

/// One poll of one provider's feed.
final class ProviderStatusPoll {
  const ProviderStatusPoll({
    required this.provider,
    required this.observedAt,
    required this.status,
    required this.errorCategory,
    required this.components,
  });

  final String provider;
  final DateTime observedAt;
  final ProviderStatusPollStatus status;
  final String? errorCategory;
  final List<ProviderStatusComponent> components;
}

/// A poll that produced no components, under one of the spec's categories.
final class ProviderStatusFailure implements Exception {
  const ProviderStatusFailure(this.category);

  final String category;

  @override
  String toString() => 'ProviderStatusFailure($category)';
}

/// Returns the response body for a 200, or throws [ProviderStatusFailure].
typedef ProviderStatusFetch = Future<String> Function(Uri url);

final class ProviderStatusFeedClient {
  ProviderStatusFeedClient({
    ProviderStatusFetch? fetch,
    DateTime Function()? clock,
  }) : _fetch = fetch ?? fetchProviderStatusFeed,
       _clock = clock ?? _utcNow;

  final ProviderStatusFetch _fetch;
  final DateTime Function() _clock;

  Future<ProviderStatusPoll> read(String provider) async {
    final feed = providerStatusFeeds[provider];
    final watched = watchedProviderComponents[provider];
    if (feed == null || watched == null) {
      throw ArgumentError.value(provider, 'provider', 'has no status feed');
    }

    final body = await _fetch(Uri.parse(feed));
    final observedAt = _clock().toUtc();
    final published = _parseComponents(body);

    // The first component carrying a watched name wins; a status page may
    // list a name twice, and the watched names are not among those.
    final found = <ProviderStatusComponent>[];
    for (final name in watched) {
      for (final component in published) {
        if (component.name == name) {
          found.add(component);
          break;
        }
      }
    }

    final missing = found.length < watched.length;
    return ProviderStatusPoll(
      provider: provider,
      observedAt: observedAt,
      status: missing
          ? ProviderStatusPollStatus.degraded
          : ProviderStatusPollStatus.complete,
      errorCategory: missing ? 'watched_component_missing' : null,
      components: found,
    );
  }
}

/// Every component the feed published, or a malformed failure.
///
/// A status value outside Statuspage's documented set is kept as sent: a new
/// status is information, and refusing it would discard the poll that carried
/// it.
List<ProviderStatusComponent> _parseComponents(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw const ProviderStatusFailure('status_feed_malformed');
  }
  if (decoded is! Map || decoded['components'] is! List) {
    throw const ProviderStatusFailure('status_feed_malformed');
  }
  final components = <ProviderStatusComponent>[];
  for (final entry in decoded['components'] as List) {
    if (entry is! Map) {
      throw const ProviderStatusFailure('status_feed_malformed');
    }
    final name = entry['name'];
    final status = entry['status'];
    if (name is! String || status is! String) {
      throw const ProviderStatusFailure('status_feed_malformed');
    }
    components.add((name: name, status: status));
  }
  return components;
}

/// The default fetch: one anonymous GET through `dart:io`.
///
/// `HttpClient` follows redirects by default, which was verified against the
/// old `status.anthropic.com` host on 2026-09-04. Nothing is added to the
/// request: no credential, no cookie, no header beyond what `dart:io` sends.
Future<String> fetchProviderStatusFeed(
  Uri url, {
  Duration connectionTimeout = const Duration(seconds: 5),
  Duration deadline = const Duration(seconds: 10),
}) async {
  final client = HttpClient()..connectionTimeout = connectionTimeout;
  try {
    return await _get(client, url).timeout(deadline);
  } on ProviderStatusFailure {
    rethrow;
  } on TimeoutException {
    throw const ProviderStatusFailure('status_feed_unreachable');
  } on IOException {
    // SocketException, HandshakeException, HttpException, and the connection
    // timeout all arrive here.
    throw const ProviderStatusFailure('status_feed_unreachable');
  } on FormatException {
    // The response body could not be decoded as UTF-8.
    throw const ProviderStatusFailure('status_feed_malformed');
  } finally {
    client.close(force: true);
  }
}

Future<String> _get(HttpClient client, Uri url) async {
  final request = await client.getUrl(url);
  final response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    throw const ProviderStatusFailure('status_feed_http_error');
  }
  return response.transform(utf8.decoder).join();
}

DateTime _utcNow() => DateTime.now().toUtc();
