import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'sqlite_client_state_reader.dart';

/// Writes the client-facing state document to a file the client can read.
///
/// The path is an argument rather than a constant: the connector hardcodes no
/// iCloud container, exactly as it hardcodes no database location.
final class ExportStateCommand {
  const ExportStateCommand({DateTime Function()? clock}) : _clock = clock;

  final DateTime Function()? _clock;

  ExportStateCommandResult run(List<String> arguments) {
    final _Options options;
    try {
      options = _Options.parse(arguments);
    } on FormatException {
      return const ExportStateCommandResult.invalidInput();
    }

    final Map<String, Object?> document;
    try {
      document = const SqliteClientStateReader().read(
        options.databasePath,
        now: (_clock ?? _utcNow)().toUtc(),
      );
    } on FormatException {
      return const ExportStateCommandResult.exportFailure();
    } on FileSystemException {
      return const ExportStateCommandResult.exportFailure();
    } on SqliteException {
      return const ExportStateCommandResult.exportFailure();
    }

    try {
      _writeAtomically(options.outputPath, '${jsonEncode(document)}\n');
    } on FileSystemException {
      return const ExportStateCommandResult.exportFailure();
    }

    final providers = (document['providers']! as List).length;
    return ExportStateCommandResult.success(providers);
  }
}

/// Replaces the file whole, so a reader sees the previous document or the new
/// one and never a partial one.
///
/// The temporary file shares the destination directory, which keeps the rename
/// on one filesystem and is what makes it atomic. A failure before the rename
/// leaves the existing document byte-identical.
void _writeAtomically(String outputPath, String contents) {
  final destination = File(outputPath).parent;
  final temporary = File(
    '${destination.path}/.${DateTime.now().microsecondsSinceEpoch}.quota-state.tmp',
  );
  try {
    temporary.writeAsStringSync(contents, flush: true);
    temporary.renameSync(outputPath);
  } on Object {
    if (temporary.existsSync()) {
      try {
        temporary.deleteSync();
      } on FileSystemException {
        // The document is what matters; a stray temporary file is not.
      }
    }
    rethrow;
  }
}

final class _Options {
  const _Options({required this.databasePath, required this.outputPath});

  final String databasePath;
  final String outputPath;

  factory _Options.parse(List<String> arguments) {
    String? databasePath;
    String? outputPath;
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
      if (argument == '--output') {
        if (outputPath != null || index + 1 >= arguments.length) {
          throw const FormatException('A single output path is allowed.');
        }
        outputPath = arguments[++index];
        continue;
      }
      throw const FormatException('Unknown export argument.');
    }

    if (!jsonRequested) {
      throw const FormatException('The JSON output flag is required.');
    }
    if (databasePath == null || outputPath == null) {
      throw const FormatException('A database and an output path are needed.');
    }
    return _Options(
      databasePath: _absolute(databasePath),
      outputPath: _absolute(outputPath),
    );
  }
}

String _absolute(String path) {
  if (path.isEmpty || File(path).absolute.path != path) {
    throw const FormatException('The path must be absolute.');
  }
  return path;
}

DateTime _utcNow() => DateTime.now().toUtc();

final class ExportStateCommandResult {
  const ExportStateCommandResult._(this.exitCode, this.payload);

  ExportStateCommandResult.success(int providers)
    : this._(0, {'accepted': true, 'providers': providers});

  const ExportStateCommandResult.invalidInput()
    : this._(64, const {'accepted': false, 'error': 'invalid_input'});

  const ExportStateCommandResult.exportFailure()
    : this._(1, const {'accepted': false, 'error': 'export_failed'});

  final int exitCode;
  final Map<String, Object?> payload;
}
