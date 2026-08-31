import 'dart:io';

/// Argument parsing shared by the read-only `inspect-*` commands.
final class InspectOptions {
  const InspectOptions(this.databasePath);

  final String databasePath;

  factory InspectOptions.parse(List<String> arguments) {
    String? databasePath;
    var jsonRequested = false;

    for (var index = 0; index < arguments.length; index++) {
      final argument = arguments[index];
      if (argument == '--json') {
        if (jsonRequested) {
          throw const FormatException('The JSON flag may appear once.');
        }
        jsonRequested = true;
        continue;
      }
      if (argument == '--database') {
        if (databasePath != null || index + 1 >= arguments.length) {
          throw const FormatException('A single database path is allowed.');
        }
        databasePath = arguments[++index];
        continue;
      }
      throw const FormatException('Unknown inspection argument.');
    }

    if (!jsonRequested) {
      throw const FormatException('The JSON output flag is required.');
    }
    databasePath ??= _defaultDatabasePath();
    if (databasePath.isEmpty ||
        File(databasePath).absolute.path != databasePath) {
      throw const FormatException('The database path must be absolute.');
    }
    return InspectOptions(databasePath);
  }
}

String _defaultDatabasePath() {
  final homeDirectory = Platform.environment['HOME'];
  if (homeDirectory == null || homeDirectory.isEmpty) {
    throw const FormatException('HOME is required for the default database.');
  }
  return '$homeDirectory/.local/state/quota_connector/quota.sqlite3';
}
