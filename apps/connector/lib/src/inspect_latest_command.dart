import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'inspect_options.dart';
import 'sqlite_latest_quota_reader.dart';

final class InspectLatestCommand {
  const InspectLatestCommand();

  InspectLatestCommandResult run(List<String> arguments) {
    final InspectOptions options;
    try {
      options = InspectOptions.parse(arguments);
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
