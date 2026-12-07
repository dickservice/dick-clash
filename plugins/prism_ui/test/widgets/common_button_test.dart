import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';

import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';

void main() {
  testWidgets('updating enabled state while the parent builds is safe', (
    tester,
  ) async {
    var enabled = false;
    await tester.pumpWidget(
      HostApp(
        home: StatefulBuilder(
          builder: (context, setState) => HostScaffold(
            body: Column(
              children: [
                FilledButton(
                  onPressed: enabled ? () {} : null,
                  child: const Text('Action'),
                ),
                TextButton(
                  onPressed: () => setState(() => enabled = true),
                  child: const Text('Enable'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Enable'));
    await tester.pump();

    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });
}
