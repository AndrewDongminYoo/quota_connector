enum QuotaWindowSlot { primary, secondary }

final class AccountQuotaWindowSnapshot {
  const AccountQuotaWindowSnapshot({
    required this.provider,
    required this.bucketKey,
    required this.windowSlot,
    required this.usedPercent,
    required this.observedAt,
    this.limitId,
    this.limitName,
    this.windowDurationMins,
    this.resetsAt,
    this.sourceVersion,
  });

  final String provider;
  final String bucketKey;
  final String? limitId;
  final String? limitName;
  final QuotaWindowSlot windowSlot;
  final double usedPercent;
  final int? windowDurationMins;
  final DateTime? resetsAt;
  final DateTime observedAt;
  final String? sourceVersion;
}
