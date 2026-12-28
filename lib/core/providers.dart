import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/content_repository.dart';
import 'db/app_database.dart';
import 'dvr_service.dart';
import 'settings.dart';

/// Aktif Tamga Family profil kimliği (varsayılan 1 = Ana Profil).
final tamgaActiveProfileId = ValueNotifier<int>(1);

/// main() içinde gerçek veritabanıyla override edilir.
final dbProvider = Provider<AppDb>(
    (ref) => throw UnimplementedError('main() içinde override edilmeli'));

final repoProvider =
    Provider<ContentRepo>((ref) => ContentRepo(ref.watch(dbProvider).db));

final settingsProvider =
    Provider<SettingsStore>((ref) => SettingsStore(ref.watch(dbProvider).db));

final pinProvider =
    Provider<PinService>((ref) => PinService(ref.watch(settingsProvider)));

final dvrProvider = Provider<DvrService>((ref) => DvrService(
      db: ref.watch(dbProvider).db,
      settings: ref.watch(settingsProvider),
    ));
