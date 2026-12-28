import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/tamga_ui_tokens.dart';
import '../../core/util/text.dart';
import '../../data/content_repository.dart';
import '../common/cinema.dart';
import '../common/widgets.dart';
import '../detail/detail_page.dart';
import '../player/launch.dart';
import '../player/play_queue.dart';

/// Yazdıkça filtreleyen global arama: kanal, film, dizi ve yayın rehberi.
///
/// Kumanda Geri davranışı:
/// - Arama alanı odaktaysa ilk Geri klavyeyi kapatır ve odağı serbest bırakır.
/// - Sonraki Geri HER KOŞULDA bir önceki ekrana döner; kullanıcıyı asla kilitlemez.
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key, required this.server});
  final Server server;
  @override
  ConsumerState<SearchPage> createState() => _State();
}

class _State extends ConsumerState<SearchPage> {
  late final ContentRepo repo = ref.read(repoProvider);
  final ctl = TextEditingController();
  final FocusNode _inputFocus = FocusNode(debugLabel: 'search-input');
  final FocusNode _screenFocus = FocusNode(debugLabel: 'search-screen');
  Timer? _debounce;
  Map<Section, List<MediaItem>> found = {};
  List<({EpgProgram program, MediaItem channel})> epg = [];

  @override
  void initState() {
    super.initState();
    _inputFocus.addListener(_onInputFocusChanged);
  }

  void _onInputFocusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _inputFocus.removeListener(_onInputFocusChanged);
    _inputFocus.dispose();
    _screenFocus.dispose();
    ctl.dispose();
    super.dispose();
  }

  void _releaseInputFocus() {
    _inputFocus.unfocus();
    unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
    _screenFocus.requestFocus();
    if (mounted) setState(() {});
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    // 180 ms bekleme: her tuşta değil, yazma duraklayınca sorgula.
    _debounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      final t = q.trim();
      setState(() {
        if (t.length < 2) {
          found = {};
          epg = [];
          return;
        }
        final id = widget.server.id;
        found = {
          for (final s in [Section.live, Section.movie, Section.series])
            s: repo.search(id, t, section: s),
        };
        epg = repo.epgSearch(id, t);
      });
    });
  }

  void _open(MediaItem it) {
    if (it.section == Section.movie || it.section == Section.series) {
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(server: widget.server, item: it),
        ),
      );
    } else {
      final e = PlayEntry.fromItem(
        widget.server,
        it,
        liveFmt: ref.read(settingsProvider).liveFormat,
      );
      launchPlayer(context, repo, ListQueue([e]), 0);
    }
  }

  KeyEventResult _onKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    final isBack = k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack;
    if (!isBack) return KeyEventResult.ignored;
    if (_inputFocus.hasFocus) {
      _releaseInputFocus();
      return KeyEventResult.handled;
    }
    Navigator.of(context).maybePop();
    return KeyEventResult.handled;
  }

  Widget _header(String t) => CinemaSectionTitle(t);

  @override
  Widget build(BuildContext context) {
    final empty = found.values.every((l) => l.isEmpty) && epg.isEmpty;
    return PopScope<void>(
      canPop: !_inputFocus.hasFocus,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _inputFocus.hasFocus) {
          _releaseInputFocus();
        }
      },
      child: Focus(
        focusNode: _screenFocus,
        onKeyEvent: _onKeyEvent,
        child: Scaffold(
          extendBodyBehindAppBar: true,
          appBar: AppBar(
            leading: IconButton(
              tooltip: 'Geri',
              icon: const Icon(Icons.arrow_back),
              onPressed: () {
                if (_inputFocus.hasFocus) {
                  _releaseInputFocus();
                } else {
                  Navigator.of(context).maybePop();
                }
              },
            ),
            title: TextField(
              key: const Key('search-input-field'),
              controller: ctl,
              focusNode: _inputFocus,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _releaseInputFocus(),
              onChanged: _onChanged,
              decoration: InputDecoration(
                hintText: 'Kanal, film, dizi veya program ara',
                filled: true,
                fillColor: TamgaUiTokens.glassSurface,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                suffixIcon: ctl.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Temizle',
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          ctl.clear();
                          _onChanged('');
                        },
                      ),
              ),
            ),
          ),
          body: CinemaBackdrop(
            child: SafeArea(
              child: empty
                  ? Center(
                      child: Text(
                        ctl.text.trim().length < 2
                            ? 'En az 2 harf yazın. (Geri: klavyeyi kapat / çık)'
                            : 'Sonuç bulunamadı.',
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                      children: [
                        for (final s in [Section.live, Section.movie, Section.series])
                          if ((found[s] ?? const []).isNotEmpty) ...[
                            _header(s.label),
                            for (final it in found[s]!)
                              TamgaFocusableTile(
                                leading: SizedBox(
                                  width: 40,
                                  height: 40,
                                  child: PosterImage(
                                    it.logo,
                                    size: 40,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                                title: it.name,
                                onTap: () => _open(it),
                              ),
                          ],
                        if (epg.isNotEmpty) ...[
                          _header('Yayın rehberi'),
                          for (final r in epg)
                            TamgaFocusableTile(
                              leading: const Icon(Icons.event_note),
                              title: r.program.title,
                              subtitle: '${r.channel.name} • ${fmtClock(r.program.start)}',
                              onTap: () => _open(r.channel),
                            ),
                        ],
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
