part of 'settings_screen.dart';

class _WindowsProfile extends ConsumerWidget {
  const _WindowsProfile({required this.owner});

  final int owner;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = accountConnectionStatus(ref);
    final online =
        ref.watch(connectionStateProvider).valueOrNull ==
        MaxConnectionState.connected;
    if (!TickerMode.of(context) || !online) {
      return Center(
        child: Text(
          uiText('Ждём подключения к MAX. Изменения пока недоступны.'),
        ),
      );
    }
    final profile = ref.watch(_profileProvider(owner));
    final info = profile.valueOrNull;
    if (info == null) {
      if (profile.isLoading) return const LinearProgressIndicator();
      return Column(
        children: [
          Text(uiText('Профиль не подтверждён')),
          TextButton(
            onPressed: () => ref.invalidate(_profileProvider(owner)),
            child: Text(uiText('Повторить')),
          ),
        ],
      );
    }
    final name = info.name ?? uiText('Мой профиль');
    Widget portrait(double radius) =>
        MaxAvatar(name: name, radius: radius, seed: owner, url: info.photo);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child:
              info.photo == null
                  ? portrait(44)
                  : Tooltip(
                    message: _windowsLabel('Посмотреть фото профиля'),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap:
                          () => showDialog<void>(
                            context: context,
                            builder:
                                (context) => Dialog(
                                  backgroundColor: Colors.transparent,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: portrait(180),
                                  ),
                                ),
                          ),
                      child: portrait(44),
                    ),
                  ),
        ),
        const SizedBox(height: 8),
        Center(child: Text(status)),
        const SizedBox(height: 24),
        _WindowsProfileForm(
          key: ValueKey((info.firstName, info.lastName, info.description)),
          owner: owner,
          profile: info,
        ),
      ],
    );
  }
}

class _WindowsProfileForm extends ConsumerStatefulWidget {
  const _WindowsProfileForm({
    super.key,
    required this.owner,
    required this.profile,
  });

  final int owner;
  final _OwnerProfile profile;

  @override
  ConsumerState<_WindowsProfileForm> createState() =>
      _WindowsProfileFormState();
}

class _WindowsProfileFormState extends ConsumerState<_WindowsProfileForm> {
  late final _initialFirst = widget.profile.firstName ?? '';
  late final _initialLast = widget.profile.lastName ?? '';
  late final _initialBio = widget.profile.description;
  late String _first = _initialFirst;
  late String _last = _initialLast;
  late String _bio = _initialBio;
  bool _busy = false;
  bool get _nameChanged =>
      _first.trim() != _initialFirst || _last.trim() != _initialLast;
  bool get _valid =>
      !_busy &&
      (_nameChanged || _initialBio != _bio) &&
      (_first.trim().isNotEmpty || _first.trim() == _initialFirst) &&
      _first.trim().length <= 59 &&
      _last.trim().length <= 59 &&
      _bio.length <= 400;

  void _notice(String text) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_windowsLabel(text))));
    }
  }

  Future<void> _save() async {
    if (!_valid) return;
    final client = ref.read(maxClientProvider);
    final session = client.callSession;
    final owner = widget.owner;
    if (session == null || client.myProfileId != owner) {
      _notice('Ждём подключения к MAX. Изменения пока недоступны.');
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await client.updateOwnProfile(
        owner: owner,
        session: session,
        firstName: _first.trim() == _initialFirst ? null : _first.trim(),
        lastName: _last.trim() == _initialLast ? null : _last.trim(),
        description: _bio == _initialBio ? null : _bio,
      );
      if (!mounted ||
          client.myProfileId != owner ||
          !identical(session, client.callSession)) {
        return;
      }
      final profile = _ownerProfile(result, owner);
      if (profile == null) throw const FormatException();
      if (_nameChanged && profile.name != null) {
        await _rememberAccountLabel(context, ref, owner, profile.name!);
      }
      if (mounted) ref.invalidate(_profileProvider(owner));
    } catch (_) {
      _notice('Изменения не подтверждены. Обновите профиль перед повтором.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choosePhoto() async {
    if (_busy) return;
    final client = ref.read(maxClientProvider);
    final session = client.callSession;
    final owner = widget.owner;
    bool current() =>
        mounted &&
        TickerMode.of(context) &&
        identical(client, ref.read(maxClientProvider)) &&
        client.myProfileId == owner &&
        identical(session, client.callSession);
    if (session == null || !current()) {
      _notice('Ждём подключения к MAX. Изменения пока недоступны.');
      return;
    }
    setState(() => _busy = true);
    bool uploading = false;
    try {
      final selected = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
        lockParentWindow: true,
        allowCompression: false,
      );
      final path = selected?.files.single.path;
      if (path == null || !current()) return;
      final png = await _readPortrait(path);
      if (!mounted || !current()) return;
      final accepted = await showDialog<bool>(
        context: context,
        builder:
            (dialog) => AlertDialog(
              scrollable: true,
              title: Text(_windowsLabel('Изменить фото профиля?')),
              content: SizedBox.square(
                dimension: 240,
                child: Image.memory(png, fit: BoxFit.contain),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(uiText('Отмена')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(uiText('Сохранить')),
                ),
              ],
            ),
      );
      if (accepted != true || !current()) return;
      uploading = true;
      await setOwnPhoto(
        client,
        owner: owner,
        session: session,
        png: png,
        active: current,
      );
      if (current()) ref.invalidate(_profileProvider(owner));
    } catch (_) {
      _notice(
        uploading
            ? 'Изменения не подтверждены. Обновите профиль перед повтором.'
            : 'Не удалось открыть фото. Выберите JPG, PNG или WebP до 16 МиБ.',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget field(
      String label,
      String initial,
      ValueChanged<String> change, {
      bool multiline = false,
    }) => TextFormField(
      initialValue: initial,
      enabled: !_busy,
      textCapitalization:
          multiline ? TextCapitalization.sentences : TextCapitalization.words,
      maxLength: multiline ? 400 : 59,
      minLines: multiline ? 3 : 1,
      maxLines: multiline ? 4 : 1,
      decoration: InputDecoration(
        labelText: label,
        fillColor: colors.surface,
        alignLabelWithHint: multiline,
      ),
      onChanged: (value) => setState(() => change(value)),
      onFieldSubmitted: !multiline && _valid ? (_) => _save() : null,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: TextButton.icon(
            icon: const Icon(Icons.add_a_photo_outlined, size: 18),
            label: Text(_windowsLabel('Загрузить фото профиля')),
            onPressed: _busy ? null : _choosePhoto,
          ),
        ),
        const SizedBox(height: 12),
        field(uiText('Имя'), _initialFirst, (text) => _first = text),
        const SizedBox(height: 8),
        field(_windowsLabel('Фамилия'), _initialLast, (text) => _last = text),
        const SizedBox(height: 8),
        field(
          _windowsLabel('О себе'),
          _initialBio,
          (text) => _bio = text,
          multiline: true,
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_nameChanged || _initialBio != _bio) ...[
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _valid ? _save : null,
            child: Text(_windowsLabel('Сохранить изменения')),
          ),
        ],
      ],
    );
  }
}

// Send only the decoded image shown for confirmation. This also strips EXIF,
// local filenames and appended data before any upload request is made.
Future<Uint8List> _readPortrait(String path) async {
  final input = await File(path).open();
  final Uint8List bytes;
  try {
    final length = await input.length();
    if (length < 12 || length > 16 * 1024 * 1024) throw const FormatException();
    bytes = await input.read(length);
    if (bytes.length != length) throw const FormatException();
  } finally {
    await input.close();
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (width, height) {
      if (width < 1 || height < 1 || width * height > 50000000) {
        throw const FormatException();
      }
      if (width >= height && width > 1024) {
        return const ui.TargetImageSize(width: 1024);
      }
      if (height > 1024) return const ui.TargetImageSize(height: 1024);
      return const ui.TargetImageSize();
    },
  );
  try {
    if (codec.frameCount != 1) throw const FormatException();
    final image = (await codec.getNextFrame()).image;
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) throw const FormatException();
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
