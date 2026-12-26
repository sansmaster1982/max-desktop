part of 'settings_screen.dart';

class _WindowsDownloads extends StatefulWidget {
  const _WindowsDownloads();

  @override
  State<_WindowsDownloads> createState() => _WindowsDownloadsState();
}

class _WindowsDownloadsState extends State<_WindowsDownloads> {
  WindowsDownloads? _location;
  bool? _sendTo;
  bool _setting = false;
  int _request = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
    _shortcut();
  }

  Future<void> _shortcut([bool? value]) async {
    if (_setting) return;
    _setting = true;
    try {
      final active = await incomingShareChannel.invokeMethod<bool>(
        'sendTo',
        value,
      );
      if (mounted) setState(() => _sendTo = active);
    } on MissingPluginException {
      // Older portable runners only support drag and drop.
    } catch (_) {
      if (value != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(uiText("Не удалось применить настройки."))),
        );
      }
    } finally {
      _setting = false;
    }
  }

  Future<void> _refresh() async {
    final request = ++_request;
    final location = await WindowsDownloads.read();
    if (mounted && request == _request) setState(() => _location = location);
  }

  Future<void> _change({bool reset = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      String? path;
      if (!reset) {
        path = await FilePicker.platform.getDirectoryPath(
          dialogTitle: uiText('Выбрать папку'),
          initialDirectory: _location?.folder?.path,
          lockParentWindow: true,
        );
        if (path == null || !mounted) return;
      }
      await WindowsDownloads.setPreferred(path);
      await _refresh();
    } catch (_) {
      _notice('Не удалось сохранить папку загрузок.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _refresh();
      final directory = _location?.folder;
      if (mounted &&
          directory != null &&
          await launchUrl(directory.absolute.uri)) {
        return;
      }
    } catch (_) {
      // Never expose the account name or a path in an exception.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    _notice('Не удалось открыть папку загрузок.');
  }

  void _notice(String label) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_windowsLabel(label))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final location = _location;
    final path = location?.folder?.path;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_sendTo != null)
          SwitchListTile(
            secondary: const Icon(Icons.send_outlined),
            title: Text(uiText("MAXIM в меню «Отправить» Проводника")),
            value: _sendTo!,
            onChanged: _shortcut,
          ),
        ListTile(
          leading: const Icon(Icons.folder_open_rounded),
          title: Text(uiText('Выбрать папку')),
          subtitle: path == null ? null : Text(path),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _busy ? null : _change,
        ),
        if (location?.usingFallback == true)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(
              _windowsLabel(
                'Выбранная папка недоступна. Используется системная папка.',
              ),
            ),
          ),
        const Divider(height: 1, indent: 16, endIndent: 16),
        ListTile(
          leading: const Icon(Icons.open_in_new_rounded),
          title: Text(_windowsLabel('Открыть папку загрузок')),
          subtitle: Text(
            _windowsLabel('При сохранении файла можно выбрать другую папку.'),
          ),
          onTap: _busy ? null : _open,
        ),
        if (location?.preferredPath != null)
          ListTile(
            leading: const Icon(Icons.restore_rounded),
            title: Text(_windowsLabel('Вернуть папку по умолчанию')),
            onTap: _busy ? null : () => _change(reset: true),
          ),
        if (_busy) const LinearProgressIndicator(),
      ],
    );
  }
}
