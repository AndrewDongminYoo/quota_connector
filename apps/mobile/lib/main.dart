import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'src/quota_screen.dart';
import 'src/quota_state_source.dart';

/// The filename the connector's `export-state` writes.
const quotaStateFilename = 'quota-state.json';

void main() {
  runApp(QuotaApp(source: FileQuotaStateSource(_documentPath)));
}

/// Where the document lives until the iCloud container exists.
///
/// The app's own documents directory, which a simulator run can be handed a
/// real exported document through. Moving to the container replaces this
/// function and nothing else.
Future<String> _documentPath() async {
  final directory = await getApplicationDocumentsDirectory();
  return '${directory.path}/$quotaStateFilename';
}

/// The client half of the connector.
///
/// It reads the document `quota_connector export-state` writes rather than the
/// SQLite database: the boundary classification and the projection are settled
/// on the Mac so this app never re-derives them.
class QuotaApp extends StatelessWidget {
  const QuotaApp({required this.source, super.key});

  final QuotaStateSource source;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Quota',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
      ),
      home: QuotaScreen(source: source),
    );
  }
}
