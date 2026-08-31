import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'inspect_options.dart';
import 'sqlite_quota_reset_reader.dart';

final class InspectResetsCommand {
  const InspectResetsCommand();

  InspectResetsCommandResult run(List<String> arguments) {
    final InspectOptions options;
    try {
      options = InspectOptions.parse(arguments);
    } on FormatException {
      return const InspectResetsCommandResult.invalidInput();
    }

    try {
      final resets = const SqliteQuotaResetReader().read(options.databasePath);
      return InspectResetsCommandResult.success(resets);
    } on FormatException {
      return const InspectResetsCommandResult.inspectionFailure();
    } on FileSystemException {
      return const InspectResetsCommandResult.inspectionFailure();
    } on SqliteException {
      return const InspectResetsCommandResult.inspectionFailure();
    }
  }
}

final class InspectResetsCommandResult {
  const InspectResetsCommandResult._(this.exitCode, this.payload);

  InspectResetsCommandResult.success(Map<String, Object?> resets)
    : this._(0, {'accepted': true, 'resets': resets});

  const InspectResetsCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  const InspectResetsCommandResult.inspectionFailure()
    : this._(1, const {'accepted': false, 'error': 'inspection_failed'});

  final int exitCode;
  final Map<String, Object?> payload;
}
