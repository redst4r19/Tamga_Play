import '../common/cinema.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../core/models.dart';
import '../../data/api/xtream_client.dart';
import '../../data/content_repository.dart';
import '../../data/paged_source.dart';
import '../../features/player/play_queue.dart';

class ConnectionDiagnosticsPage extends StatefulWidget {
  const ConnectionDiagnosticsPage({
    super.key,
    required this.server,
    required this.repo,
    this.lookupHost,
  });

  final Server server;
  final ContentRepo repo;
  @visibleForTesting
  final Future<List<InternetAddress>> Function(String)? lookupHost;

  @override
  State<ConnectionDiagnosticsPage> createState() => _ConnectionDiagnosticsPageState();
}

class _ConnectionDiagnosticsPageState extends State<ConnectionDiagnosticsPage> {
  static const _sampleLimit = 1024 * 1024;
  final _results = <String, String>{
    'DNS çözümlemesi': 'Bilinmiyor',
    'HTTP/TLS': 'Bilinmiyor',
    'Xtream API': 'Bilinmiyor',
    'Akış örneği indirme': 'Bilinmiyor',
  };

  HttpClient? _activeClient;
  http.Client? _activeApiClient;
  StreamSubscription<List<int>>? _activeSubscription;
  Completer<void>? _sampleFinished;
  bool _running = false, _cancelled = false, _cancelling = false;

  Future<void> _run() async {
    setState(() {
      _running = true;
      _cancelled = false;
      _cancelling = false;
      for (final key in _results.keys.toList()) {
        _results[key] = 'Denetleniyor…';
      }
    });

    final entry = _firstLiveEntry();
    final probeUri = entry == null ? _serverUri() : Uri.tryParse(entry.url);
    if (probeUri == null || probeUri.host.isEmpty) {
      _set('DNS çözümlemesi', 'Bilinmiyor • geçerli adres yok');
      _set('HTTP/TLS', 'Bilinmiyor • geçerli adres yok');
      _set(
        'Xtream API',
        widget.server.type == SourceType.xtream
            ? 'Bilinmiyor • geçerli adres yok'
            : 'Uygulanamaz • bu kaynak Xtream değil',
      );
      _set('Akış örneği indirme', 'Bilinmiyor • canlı akış bulunamadı');
      if (mounted) setState(() => _running = false);
      return;
    }

    final dnsWatch = Stopwatch()..start();
    try {
      final addresses = await (widget.lookupHost?.call(probeUri.host) ??
              InternetAddress.lookup(probeUri.host))
          .timeout(const Duration(seconds: 5));
      dnsWatch.stop();
      _set('DNS çözümlemesi',
          addresses.isEmpty ? 'Başarısız' : '${dnsWatch.elapsedMilliseconds} ms • ${addresses.length} adres');
    } on TimeoutException {
      _set('DNS çözümlemesi', 'Zaman aşımı');
    } catch (_) {
      _set('DNS çözümlemesi', 'Başarısız');
    }
    if (!_cancelled) {
      if (widget.server.type == SourceType.xtream) {
        final apiWatch = Stopwatch()..start();
        final client = http.Client();
        _activeApiClient = client;
        try {
          await XtreamClient(
            widget.server.url ?? '',
            widget.server.username ?? '',
            widget.server.password ?? '',
            client: client,
          ).authenticate(
            timeout: const Duration(seconds: 12),
          );
          apiWatch.stop();
          _set('Xtream API', 'Yanıt verdi • ${apiWatch.elapsedMilliseconds} ms');
        } catch (_) {
          _set('Xtream API', 'Yanıt alınamadı • adres, bağlantı veya hesap bilgilerini denetleyin');
        } finally {
          client.close();
          _activeApiClient = null;
        }
      } else {
        _set('Xtream API', 'Uygulanamaz • bu kaynak Xtream değil');
      }
    }
    if (!_cancelled && entry != null) {
      await _measureStream(entry);
    } else if (!_cancelled && entry == null) {
      await _probeEndpoint(probeUri);
      _set('Akış örneği indirme', 'Bilinmiyor • canlı akış bulunamadı');
    }
    if (mounted) setState(() {
      _running = false;
      _cancelling = false;
    });
  }

  Uri? _serverUri() {
    final raw = widget.server.url;
    if (raw == null || raw.trim().isEmpty) return null;
    return Uri.tryParse(raw.contains('://') ? raw : 'http://$raw');
  }

  PlayEntry? _firstLiveEntry() {
    final categories = widget.repo.categories(widget.server.id, Section.live);
    for (final category in categories) {
      final source = PagedSource(
        widget.repo,
        ListSpec(widget.server.id, Section.live, ListKind.category, category.id),
      );
      if (source.total > 0) {
        final item = source.at(0);
        if (item != null) {
          return PlayEntry.fromItem(widget.server, item);
        }
      }
    }
    return null;
  }

  Future<void> _measureStream(PlayEntry entry) async {
    final uri = Uri.tryParse(entry.url);
    if (uri == null) {
      _set('HTTP/TLS', 'Başarısız • geçersiz akış adresi');
      _set('Akış örneği indirme', 'Bilinmiyor');
      return;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    _activeClient = client;
    final watch = Stopwatch();
    final responseWatch = Stopwatch()..start();
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 8));
      for (final header in entry.httpHeaders.entries) {
        request.headers.set(header.key, header.value);
      }
      if (!entry.httpHeaders.keys.any((key) => key.toLowerCase() == 'user-agent')) {
        request.headers.set('User-Agent', 'TamgaPlay/1.5.1');
      }
      final response = await request.close().timeout(const Duration(seconds: 8));
      responseWatch.stop();
      _set('HTTP/TLS', 'HTTP ${response.statusCode} • ilk yanıt ${responseWatch.elapsedMilliseconds} ms');
      if (response.statusCode < 200 || response.statusCode >= 300) {
        _set('Akış örneği indirme', 'Bilinmiyor • HTTP ${response.statusCode}');
        return;
      }

      var bytes = 0;
      var reachedLimit = false;
      final finished = Completer<void>();
      _sampleFinished = finished;
      watch.start();
      _activeSubscription = response.listen(
        (chunk) {
          bytes += chunk.length;
          if (bytes >= _sampleLimit && !reachedLimit) {
            reachedLimit = true;
            unawaited(_activeSubscription?.cancel());
            if (!finished.isCompleted) finished.complete();
          }
        },
        onError: (Object _) {
          if (!finished.isCompleted) finished.completeError(StateError('Stream read failed'));
        },
        onDone: () {
          if (!finished.isCompleted) finished.complete();
        },
        cancelOnError: true,
      );
      try {
        await finished.future.timeout(const Duration(seconds: 15));
      } on TimeoutException {
        await _activeSubscription?.cancel();
        _set('Akış örneği indirme', 'Zaman aşımı • 15 sn, yaklaşık 1 MiB eşiği');
        return;
      } catch (_) {
        _set('Akış örneği indirme', 'Akış okunamadı');
        return;
      } finally {
        watch.stop();
        _activeSubscription = null;
        _sampleFinished = null;
      }
      if (_cancelled) return;
      if (bytes < 64 * 1024 || watch.elapsedMilliseconds == 0) {
        _set('Akış örneği indirme', 'Bilinmiyor • örnek veri yetersiz ($bytes bayt)');
      } else {
        final mibPerSecond = bytes / (1024 * 1024) / watch.elapsedMicroseconds * 1000000;
        final cap = reachedLimit ? ' • 1 MiB eşiğine ulaşıldı' : '';
        _set('Akış örneği indirme', '${mibPerSecond.toStringAsFixed(2)} MiB/sn • $bytes bayt$cap');
      }
    } on TimeoutException {
      _set('HTTP/TLS', 'Zaman aşımı');
      _set('Akış örneği indirme', 'Bilinmiyor • bağlantı zaman aşımı');
    } catch (_) {
      _set('HTTP/TLS', 'Bağlantı kurulamadı');
      _set('Akış örneği indirme', 'Bilinmiyor');
    } finally {
      _activeClient = null;
      client.close(force: true);
    }
  }

  Future<void> _probeEndpoint(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    _activeClient = client;
    final watch = Stopwatch()..start();
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 8));
      request.headers.set('User-Agent', 'TamgaPlay/1.5.1');
      final response = await request.close().timeout(const Duration(seconds: 8));
      watch.stop();
      _set('HTTP/TLS', 'HTTP ${response.statusCode} • ilk yanıt ${watch.elapsedMilliseconds} ms');
    } on TimeoutException {
      _set('HTTP/TLS', 'Zaman aşımı');
    } catch (_) {
      _set('HTTP/TLS', 'Bağlantı kurulamadı');
    } finally {
      _activeClient = null;
      client.close(force: true);
    }
  }

  void _set(String key, String value) {
    if (!mounted || _cancelled) return;
    setState(() => _results[key] = value);
  }

  Future<void> _cancel() async {
    _cancelled = true;
    if (mounted) {
      setState(() {
        _cancelling = true;
        for (final key in _results.keys.toList()) {
          if (_results[key] == 'Denetleniyor…') {
            _results[key] = 'İptal edildi';
          }
        }
      });
    }
    final subscription = _activeSubscription;
    final sampleFinished = _sampleFinished;
    _activeClient?.close(force: true);
    _activeApiClient?.close();
    _activeApiClient = null;
    if (!(sampleFinished?.isCompleted ?? true)) sampleFinished?.complete();
    await subscription?.cancel();
  }

  @override
  void dispose() {
    _activeSubscription?.cancel();
    _activeClient?.close(force: true);
    _activeApiClient?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(title: const Text('Bağlantı tanılama')),
        body: CinemaBackdrop(child: SafeArea(child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'DNS süresi indirme hızı değildir. HTTP/TLS ölçümü ilk yanıt süresidir; akış örneği 15 saniyeyle sınırlıdır ve 1 MiB eşiğine ulaşınca durur. Son veri parçası eşiği aşabilir.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            for (final result in _results.entries)
              Card(child: ListTile(
                leading: Icon(switch (result.key) {
                  'DNS çözümlemesi' => Icons.dns,
                  'HTTP/TLS' => Icons.cloud_outlined,
                  'Xtream API' => Icons.cloud,
                  _ => Icons.speed,
                }),
                title: Text(result.key),
                subtitle: Text(result.value),
              )),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _running ? (_cancelling ? null : _cancel) : _run,
              icon: Icon(_running ? Icons.stop : Icons.play_arrow),
              label: Text(_cancelling
                  ? 'İptal ediliyor…'
                  : _running
                      ? 'İptal et'
                      : 'Denetimi başlat'),
            ),
          ],
        ))),
      );
}
