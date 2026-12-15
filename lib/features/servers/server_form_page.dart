import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/device_profile.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../data/api/xtream_client.dart';
import '../common/sync_ui.dart';
import '../home/home_page.dart';

/// Sunucu ekleme/düzenleme (ve ilk kurulum sihirbazı).
/// Kaynaklar: yerel M3U dosyası, M3U URL'si, Xtream Codes API.
class ServerFormPage extends ConsumerStatefulWidget {
  const ServerFormPage({
    super.key,
    this.server,
    this.firstRun = false,
    this.detectTvMode,
  });
  final Server? server;
  final bool firstRun;
  @visibleForTesting
  final Future<bool> Function()? detectTvMode;
  @override
  ConsumerState<ServerFormPage> createState() => _State();
}

class _State extends ConsumerState<ServerFormPage> {
  late SourceType type = widget.server?.type ?? SourceType.xtream;
  late final name = TextEditingController(text: widget.server?.name);
  late final url = TextEditingController(text: widget.server?.url);
  late final user = TextEditingController(text: widget.server?.username);
  late final pass = TextEditingController(text: widget.server?.password);
  String? pickedPath, error;
  XtreamAccountStatus? accountStatus;
  bool busy = false;
  bool _tvMode = Platform.isAndroid;
  TextEditingController? _focusedField;
  TextEditingController? _armedEditor;
  LogicalKeyboardKey? _armedConfirmKey;
  final Map<TextEditingController, FocusNode> _fieldFocuses = {};

  FocusNode _focusFor(TextEditingController controller) =>
      _fieldFocuses.putIfAbsent(
        controller,
        () => FocusNode(debugLabel: 'server-field-${controller.hashCode}'),
      );

  @override
  void dispose() {
    for (final c in [name, url, user, pass]) {
      c.dispose();
    }
    for (final focus in _fieldFocuses.values) {
      focus.dispose();
    }
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_detectTvMode());
  }

  Future<void> _detectTvMode() async {
    final isTv = await (widget.detectTvMode?.call() ?? isAndroidTvDevice());
    if (mounted) setState(() => _tvMode = isTv);
  }

  Future<void> _pick() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = r?.files.single.path;
    if (path != null) {
      setState(() {
        pickedPath = path;
        if (name.text.isEmpty) name.text = p.basenameWithoutExtension(path);
      });
    }
  }

  /// Seçilen M3U dosyasını uygulama dizinine kopyalar (önbellek temizlenirse kaybolmasın).
  Future<String> _import(String src) async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'm3u'))..createSync(recursive: true);
    final dest = p.join(dir.path, '${DateTime.now().millisecondsSinceEpoch}.m3u');
    await File(src).copy(dest);
    return dest;
  }

  Future<void> _save() async {
    final repo = ref.read(repoProvider);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (name.text.trim().isEmpty) throw Exception('Bir ad girin.');
      String? path = widget.server?.filePath;
      switch (type) {
        case SourceType.xtream:
          if (url.text.trim().isEmpty || user.text.isEmpty) {
            throw Exception('Sunucu adresi ve kullanıcı adı gerekli.');
          }
          accountStatus = await XtreamClient(url.text, user.text, pass.text).authenticate();
        case SourceType.m3uUrl:
          if (!url.text.trim().startsWith('http')) {
            throw Exception('http:// veya https:// ile başlayan bir adres girin.');
          }
        case SourceType.m3uFile:
          if (pickedPath != null) path = await _import(pickedPath!);
          if (path == null) throw Exception('Bir M3U/M3U8 dosyası seçin.');
      }
      final saved = repo.saveServer(Server(
        id: widget.server?.id ?? 0,
        name: name.text.trim(),
        type: type,
        url: type == SourceType.m3uFile ? null : url.text.trim(),
        username: type == SourceType.xtream ? user.text : null,
        password: type == SourceType.xtream ? pass.text : null,
        filePath: type == SourceType.m3uFile ? path : null,
        epgUrl: widget.server?.epgUrl,
      ));
      if (!mounted) return;
      await syncWithDialog(context, ref, saved);
      if (!mounted) return;
      if (widget.firstRun) {
        Navigator.pushReplacement(
            context, MaterialPageRoute<void>(builder: (_) => HomePage(server: saved)));
      } else {
        Navigator.pop(context, saved);
      }
    } on StateError catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (e) {
      if (mounted) setState(() => error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _checkXtreamStatus() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      accountStatus = await XtreamClient(url.text, user.text, pass.text).authenticate();
    } catch (e) {
      error = '$e'.replaceFirst('Exception: ', '');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _editOnTv(TextEditingController target, String label,
      {bool secret = false}) async {
    final value = await showDialog<String>(
      context: context,
      builder: (_) => _TvTextEditorDialog(
        initialText: target.text,
        label: label,
        secret: secret,
      ),
    );
    if (value != null && mounted) setState(() => target.text = value);
  }

  class _TvTextEditorDialog extends StatefulWidget {
    const _TvTextEditorDialog({
      required this.initialText,
      required this.label,
      required this.secret,
    });

    final String initialText;
    final String label;
    final bool secret;

    @override
    State<_TvTextEditorDialog> createState() => _TvTextEditorDialogState();
  }

  class _TvTextEditorDialogState extends State<_TvTextEditorDialog> {
    late final _draft = TextEditingController(text: widget.initialText);

    @override
    void dispose() {
      _draft.dispose();
      super.dispose();
    }

    @override
    Widget build(BuildContext context) {
      return AlertDialog(
        title: Text(widget.label),
        content: TextField(
          controller: _draft,
          autofocus: true,
          obscureText: widget.secret,
          textInputAction: TextInputAction.done,
          onSubmitted: (text) => Navigator.pop(context, text),
          decoration: InputDecoration(labelText: widget.label),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')),
          FilledButton(
            onPressed: () => Navigator.pop(context, _draft.text),
            child: const Text('Tamam'),
          ),
        ],
      );
    }
  }

  Widget _entry(TextEditingController controller, String label,
      {bool secret = false, TextInputType? keyboardType}) {
    if (!_tvMode) {
      return TextField(controller: controller, obscureText: secret,
        keyboardType: keyboardType, textInputAction: TextInputAction.next,
        decoration: InputDecoration(labelText: label));
    }
    final focus = _focusFor(controller);
    BuildContext? fieldContext;
    Future<void> edit() async {
      await _editOnTv(controller, label, secret: secret);
      if (mounted) focus.requestFocus();
    }

    return Focus(
      focusNode: focus,
      autofocus: controller == name,
      onFocusChange: (focused) {
        if (!focused && identical(_armedEditor, controller)) {
          _armedEditor = null;
          _armedConfirmKey = null;
        }
        if (mounted) {
          setState(() => _focusedField = focused ? controller : null);
          if (focused) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final currentContext = fieldContext;
              if (mounted && currentContext != null) {
                unawaited(Scrollable.ensureVisible(
                  currentContext,
                  alignment: .5,
                  duration: const Duration(milliseconds: 120),
                ));
              }
            });
          }
        }
      },
      onKeyEvent: (_, event) {
        final key = event.logicalKey;
        if (key != LogicalKeyboardKey.select &&
            key != LogicalKeyboardKey.enter &&
            key != LogicalKeyboardKey.numpadEnter) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) {
          if (_armedConfirmKey == null) {
            _armedEditor = controller;
            _armedConfirmKey = key;
          }
        } else if (event is KeyUpEvent) {
          final shouldEdit = identical(_armedEditor, controller) &&
              _armedConfirmKey == key;
          _armedEditor = null;
          _armedConfirmKey = null;
          if (shouldEdit) unawaited(edit());
        } else if (event is KeyRepeatEvent) {
          return KeyEventResult.handled;
        }
        return KeyEventResult.handled;
      },
      child: Builder(builder: (currentContext) {
        fieldContext = currentContext;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 100),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _focusedField == controller
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.outline,
                width: _focusedField == controller ? 3 : 1,
              ),
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                canRequestFocus: false,
                borderRadius: BorderRadius.circular(8),
                onTap: edit,
                child: ListTile(
                  title: Text(label),
                  subtitle: Text(secret
                      ? (controller.text.isEmpty ? 'Girmek için OK' : '••••••••')
                      : (controller.text.isEmpty ? 'Girmek için OK' : controller.text)),
                  trailing: const Icon(Icons.edit_outlined),
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.server != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.firstRun ? 'Kaynak ekleyin' : editing ? 'Sunucuyu düzenle' : 'Sunucu ekle'),
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SegmentedButton<SourceType>(
          segments: const [
            ButtonSegment(value: SourceType.xtream, label: Text('Xtream'), icon: Icon(Icons.cloud_outlined)),
            ButtonSegment(value: SourceType.m3uUrl, label: Text('M3U adresi'), icon: Icon(Icons.link)),
            ButtonSegment(value: SourceType.m3uFile, label: Text('M3U dosyası'), icon: Icon(Icons.folder_open)),
          ],
          selected: {type},
          onSelectionChanged: (s) => setState(() => type = s.first),
        ),
        const SizedBox(height: 16),
        _entry(name, 'Ad'),
        if (type != SourceType.m3uFile)
          _entry(url, type == SourceType.xtream ? 'Sunucu adresi (http://host:port)' : 'M3U adresi', keyboardType: TextInputType.url),
        if (type == SourceType.xtream) ...[
          _entry(user, 'Kullanıcı adı'),
          _entry(pass, 'Şifre', secret: true),
          OutlinedButton.icon(
            onPressed: busy || url.text.trim().isEmpty || user.text.isEmpty
                ? null
                : _checkXtreamStatus,
            icon: const Icon(Icons.verified_outlined),
            label: const Text('Aboneliği denetle'),
          ),
          if (accountStatus != null)
            ListTile(
              leading: const Icon(Icons.event_available_outlined),
              title: Text(accountStatus!.summary(DateTime.now())),
            ),
        ],
        if (type == SourceType.m3uFile)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.attach_file),
            title: Text(pickedPath == null ? 'Dosya seç' : p.basename(pickedPath!)),
            subtitle: editing && pickedPath == null ? const Text('Mevcut dosya korunur') : null,
            onTap: _pick,
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: busy ? null : _save,
          icon: busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.check),
          label: const Text('Kaydet ve içeriği yükle'),
        ),
      ]),
    );
  }
}
