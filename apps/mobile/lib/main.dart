import 'package:flutter/material.dart';

void main() {
  runApp(const QuotaApp());
}

/// The client half of the connector.
///
/// It reads the document `quota_connector export-state` writes, rather than the
/// SQLite database: the boundary classification and the projection are settled
/// on the Mac so this app never re-derives them.
class QuotaApp extends StatelessWidget {
  const QuotaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Quota',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
      ),
      home: const QuotaHomePage(),
    );
  }
}

class QuotaHomePage extends StatelessWidget {
  const QuotaHomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Quota')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                'No state source configured',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              Text(
                'This build is the scaffold. Reading the exported document '
                'needs the iCloud container, which is set up with the app '
                'signing configuration.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
