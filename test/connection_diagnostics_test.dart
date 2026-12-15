import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/core/db/app_database.dart';
import 'package:iptv_player/core/models.dart';
import 'package:iptv_player/data/content_repository.dart';
import 'package:iptv_player/features/diagnostics/connection_diagnostics_page.dart';

void main() {
  testWidgets('diagnostics do not leave a missing Xtream address checking',
      (tester) async {
    final db = AppDb.openAt(':memory:');
    addTearDown(db.dispose);
    await tester.pumpWidget(MaterialApp(
      home: ConnectionDiagnosticsPage(
        server: const Server(id: 1, name: 'Test', type: SourceType.xtream),
        repo: ContentRepo(db),
      ),
    ));
    await tester.ensureVisible(find.text('Denetimi başlat'));
    await tester.tap(find.text('Denetimi başlat'));
    await tester.pumpAndSettle();
    expect(find.text('Denetleniyor…'), findsNothing);
    expect(find.text('Bilinmiyor • geçerli adres yok'), findsNWidgets(3));
    expect(find.text('Denetimi başlat'), findsOneWidget);
  });

  testWidgets('cancelling DNS marks pending checks as cancelled', (tester) async {
    final db = AppDb.openAt(':memory:');
    final lookup = Completer<List<InternetAddress>>();
    addTearDown(db.dispose);
    await tester.pumpWidget(MaterialApp(
      home: ConnectionDiagnosticsPage(
        server: const Server(
          id: 1,
          name: 'Test',
          type: SourceType.xtream,
          url: 'https://example.invalid',
        ),
        repo: ContentRepo(db),
        lookupHost: (_) => lookup.future,
      ),
    ));
    await tester.ensureVisible(find.text('Denetimi başlat'));
    await tester.tap(find.text('Denetimi başlat'));
    await tester.pump();
    expect(find.text('Denetleniyor…'), findsNWidgets(4));
    await tester.tap(find.text('İptal et'));
    await tester.pump();
    expect(find.text('Denetleniyor…'), findsNothing);
    expect(find.text('İptal edildi'), findsNWidgets(4));
    expect(find.text('İptal ediliyor…'), findsOneWidget);
    lookup.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('Denetimi başlat'), findsOneWidget);
  });
}
