import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'sqlite_latest_quota_reader.dart';

final class InspectLatestCommand {
  const InspectLatestCommand();

  InspectLatestCommandResult run(List<String> arguments) {
    final _InspectLatestOptions options;
    try {
      options = _InspectLatestOptions.parse(arguments);
    } on FormatException {
      return const InspectLatestCommandResult.invalidInput();
    }

    try {
      final providers = const SqliteLatestQuotaReader().read(
        options.databasePath,
      );
      return InspectLatestCommandResult.success(providers);
    } on FormatException {
      return const InspectLatestCommandResult.inspectionFailure();
    } on FileSystemException {
      return const InspectLatestCommandResult.inspectionFailure();
    } on SqliteException {
      return const InspectLatestCommandResult.inspectionFailure();
    }
  }
}

final class InspectLatestCommandResult {
  const InspectLatestCommandResult._(this.exitCode, this.payload);

  InspectLatestCommandResult.success(Map<String, Object?> providers)
    : this._(0, {'accepted': true, 'providers': providers});

  const InspectLatestCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  const InspectLatestCommandResult.inspectionFailure()
    : this._(1, const {'accepted': false, 'error': 'inspection_failed'});

  final int exitCode;
  final Map<String, Object?> payload;
}

final class _InspectLatestOptions {
  const _InspectLatestOptions(this.databasePath);

  final String databasePath;

  factory _InspectLatestOptions.parse(List<String> arguments) {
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
    return _InspectLatestOptions(databasePath);
  }
}

String _defaultDatabasePath() {
  final homeDirectory = Platform.environment['HOME'];
  if (homeDirectory == null || homeDirectory.isEmpty) {
    throw const FormatException('HOME is required for the default database.');
  }
  return '$homeDirectory/.local/state/quota_connector/quota.sqlite3';
}
