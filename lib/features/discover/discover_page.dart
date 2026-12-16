import 'package:flutter/material.dart';

import '../common/cinema.dart';

/// Türkiye platform rows. No licensed, verified ranking source is wired in,
/// so every row states that honestly instead of inventing rankings, and no
/// provider content is attributed to a platform.
const discoverTurkeyPlatforms = <String>[
  'Amazon Prime Video TR',
  'Netflix TR',
  'HBO Max TR',
  'Disney+ TR',
  'Apple TV+ TR',
];

class DiscoverPage extends StatelessWidget {
  const DiscoverPage({super.key, this.verifiedRows = const {}});

  /// Platform name → titles from a verified source. Empty by default.
  final Map<String, List<String>> verifiedRows;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: const Text('Keşfet • Türkiye')),
      body: CinemaBackdrop(
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  'Platform sıralamaları yalnızca doğrulanmış ve lisanslı bir '
                  'kaynak bağlandığında gösterilir. Sağlayıcı içeriği hiçbir '
                  'platforma atfedilmez.',
                ),
              ),
              for (final platform in discoverTurkeyPlatforms) ...[
                CinemaSectionTitle(platform),
                _row(platform),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(String platform) {
    final titles = verifiedRows[platform];
    if (titles == null || titles.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Card(
          child: ListTile(
            key: ValueKey('discover-empty-$platform'),
            leading: const Icon(Icons.info_outline),
            title: const Text('Kullanılabilir değil'),
            subtitle: Text('$platform için doğrulanmış Türkiye sıralama '
                'kaynağı bağlı değil.'),
          ),
        ),
      );
    }
    return SizedBox(
      height: 56,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (var i = 0; i < titles.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Chip(label: Text('${i + 1}. ${titles[i]}')),
            ),
        ],
      ),
    );
  }
}
