import 'dart:io';

/// Supplies the exported document's contents, or null when there is none yet.
///
/// An interface rather than a call inside the screen, because moving to the
/// iCloud container replaces the path resolution and nothing else.
abstract interface class QuotaStateSource {
  /// Returns the document, or null when no document exists.
  ///
  /// A read that fails for any other reason throws, so an absent document and
  /// an unreadable one stay distinguishable.
  Future<String?> read();
}

/// Reads the document from a file on this device.
final class FileQuotaStateSource implements QuotaStateSource {
  const FileQuotaStateSource(this.resolvePath);

  /// Resolves the document's location.
  ///
  /// Until the iCloud container exists this is the app's documents directory,
  /// which a simulator run can be handed a real document through.
  final Future<String> Function() resolvePath;

  @override
  Future<String?> read() async {
    final file = File(await resolvePath());
    if (!file.existsSync()) {
      return null;
    }
    return file.readAsString();
  }
}
