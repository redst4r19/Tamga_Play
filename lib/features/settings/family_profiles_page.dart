import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/tamga_themes.dart';
import '../../data/content_repository.dart';
import '../common/cinema.dart';
import '../common/widgets.dart';

/// Tamga Family profil yönetimi ve hızlı profil değiştirme ekranı.
/// Zorunlu değildir: uygulama her zaman son aktif profille açılır.
class FamilyProfilesPage extends ConsumerStatefulWidget {
  const FamilyProfilesPage({super.key});

  @override
  ConsumerState<FamilyProfilesPage> createState() => _FamilyProfilesPageState();
}

class _FamilyProfilesPageState extends ConsumerState<FamilyProfilesPage> {
  ContentRepo get _repo => ref.read(repoProvider);

  void _selectProfile(UserProfile profile) {
    final switched = _repo.switchProfile(profile.id);
    tamgaActiveProfileId.value = switched.id;
    tamgaThemeIndex.value =
        switched.themeIndex.clamp(0, tamgaPalettes.length - 1).toInt();
    if (mounted) {
      setState(() {});
      snack(context, 'Aktif profil: ${switched.name}');
    }
  }

  Future<void> _editOrCreate({UserProfile? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    var role = existing?.role ?? ProfileRole.guest;
    var kidsRestricted = existing?.kidsRestricted ?? (role == ProfileRole.kids);
    var themeIndex = existing?.themeIndex ?? tamgaThemeIndex.value;
    final isPrimary = existing?.isPrimary ?? false;

    final saved = await showDialog<UserProfile?>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'Yeni profil oluştur' : 'Profili düzenle'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'Profil adı'),
                  ),
                  const SizedBox(height: 12),
                  if (!isPrimary)
                    DropdownButtonFormField<ProfileRole>(
                      value: role == ProfileRole.primary ? ProfileRole.guest : role,
                      decoration: const InputDecoration(labelText: 'Profil türü'),
                      items: const [
                        DropdownMenuItem(
                          value: ProfileRole.kids,
                          child: Text('Çocuk Profili'),
                        ),
                        DropdownMenuItem(
                          value: ProfileRole.guest,
                          child: Text('Misafir'),
                        ),
                      ],
                      onChanged: (value) {
                        if (value == null) return;
                        setDialogState(() {
                          role = value;
                          if (value == ProfileRole.kids) kidsRestricted = true;
                        });
                      },
                    ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    value: themeIndex.clamp(0, tamgaPalettes.length - 1).toInt(),
                    decoration: const InputDecoration(labelText: 'Profil teması'),
                    items: [
                      for (var i = 0; i < tamgaPalettes.length; i++)
                        DropdownMenuItem(
                          value: i,
                          child: Text(tamgaPalettes[i].name),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) setDialogState(() => themeIndex = value);
                    },
                  ),
                  if (!isPrimary) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Çocuk içerik kısıtlaması'),
                      subtitle: const Text(
                        'Kilitli ve yetişkin kategorilerini bu profilde gizler.',
                      ),
                      value: kidsRestricted,
                      onChanged: (v) => setDialogState(() => kidsRestricted = v),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('İptal'),
            ),
            FilledButton(
              onPressed: () {
                final name = nameCtrl.text.trim();
                if (name.isEmpty) return;
                Navigator.pop(
                  dialogContext,
                  UserProfile(
                    id: existing?.id ?? 0,
                    name: name,
                    role: isPrimary ? ProfileRole.primary : role,
                    themeIndex: themeIndex,
                    kidsRestricted: isPrimary ? false : kidsRestricted,
                  ),
                );
              },
              child: const Text('Kaydet'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    if (saved == null || !mounted) return;
    try {
      final persisted = _repo.saveProfile(saved);
      if (persisted.id == _repo.activeProfileId) {
        tamgaThemeIndex.value =
            persisted.themeIndex.clamp(0, tamgaPalettes.length - 1).toInt();
      }
      setState(() {});
      snack(context, 'Profil kaydedildi: ${persisted.name}');
    } catch (e) {
      snack(context, '$e');
    }
  }

  Future<void> _delete(UserProfile profile) async {
    if (profile.isPrimary) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Profili sil'),
        content: Text(
          '"${profile.name}" profili ile bu profile ait favoriler ve izleme ilerlemesi silinecek.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('İptal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _repo.deleteProfile(profile.id);
    final active = _repo.activeProfile();
    tamgaActiveProfileId.value = active.id;
    tamgaThemeIndex.value =
        active.themeIndex.clamp(0, tamgaPalettes.length - 1).toInt();
    setState(() {});
    snack(context, 'Profil silindi.');
  }

  IconData _iconFor(ProfileRole role) => switch (role) {
        ProfileRole.primary => Icons.person,
        ProfileRole.kids => Icons.child_care,
        ProfileRole.guest => Icons.person_outline,
      };

  @override
  Widget build(BuildContext context) {
    final profiles = _repo.profiles();
    final activeId = _repo.activeProfileId;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Tamga Family Profilleri'),
        actions: [
          IconButton(
            tooltip: 'Yeni profil',
            icon: const Icon(Icons.person_add_alt_1),
            onPressed: profiles.length >= ContentRepo.maxProfiles
                ? null
                : () => _editOrCreate(),
          ),
        ],
      ),
      body: CinemaBackdrop(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  const Card(
                    child: ListTile(
                      leading: Icon(Icons.groups_outlined),
                      title: Text('İsteğe bağlı profil ayrımı'),
                      subtitle: Text(
                        'Her profilin favorileri, izleme geçmişi, izlemeye devam listesi ve '
                        'tema tercihi ayrı tutulur. Açılışta zorunlu profil ekranı gösterilmez.',
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  for (var i = 0; i < profiles.length; i++)
                    Card(
                      child: ListTile(
                        autofocus: profiles[i].id == activeId,
                        leading: CircleAvatar(
                          backgroundColor: tamgaPalettes[profiles[i]
                                  .themeIndex
                                  .clamp(0, tamgaPalettes.length - 1)
                                  .toInt()]
                              .background,
                          child: Icon(
                            _iconFor(profiles[i].role),
                            color: tamgaPalettes[profiles[i]
                                    .themeIndex
                                    .clamp(0, tamgaPalettes.length - 1)
                                    .toInt()]
                                .accent,
                          ),
                        ),
                        title: Text(profiles[i].name),
                        subtitle: Text(
                          '${profiles[i].role.label}'
                          ' • ${tamgaPalettes[profiles[i].themeIndex.clamp(0, tamgaPalettes.length - 1).toInt()].name}'
                          '${profiles[i].kidsRestricted ? ' • Çocuk filtresi açık' : ''}',
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (profiles[i].id == activeId)
                              Icon(
                                Icons.check_circle,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            IconButton(
                              tooltip: 'Düzenle',
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () => _editOrCreate(existing: profiles[i]),
                            ),
                            if (!profiles[i].isPrimary)
                              IconButton(
                                tooltip: 'Sil',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _delete(profiles[i]),
                              ),
                          ],
                        ),
                        onTap: () => _selectProfile(profiles[i]),
                      ),
                    ),
                  const SizedBox(height: 12),
                  if (profiles.length < ContentRepo.maxProfiles)
                    OutlinedButton.icon(
                      onPressed: () => _editOrCreate(),
                      icon: const Icon(Icons.person_add_alt_1),
                      label: const Text('Yeni profil ekle'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
