part of 'settings_screen.dart';

class _InviteFriends extends ConsumerWidget {
  const _InviteFriends({required this.owner});

  final int? owner;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(maxClientProvider);
    final online =
        ref.watch(connectionStateProvider).valueOrNull ==
        MaxConnectionState.connected;
    final id = owner;
    if (!online || id == null || id <= 0 || client.myProfileId != id) {
      return ListTile(
        title: Text(
          uiText('Нет связи с MAX. Дождитесь подключения и попробуйте снова.'),
        ),
      );
    }

    // Show exactly what MAX supplied. Users can select it like ordinary text.
    // Clear the selection when a new session or CONFIG changes the invitation.
    return StreamBuilder<void>(
      stream: client.inviteChanges,
      builder: (context, _) {
        final session = client.callSession;
        final text = client.invitationText;
        if (session == null || text == null) {
          return ListTile(
            leading: const Icon(Icons.link_off_rounded),
            title: Text(
              _windowsLabel(
                'MAX пока не передал приглашение для этого профиля.',
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SelectableText(
                text,
                key: ValueKey((session, text)),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 18),
              Text(
                _windowsLabel(
                  'Чтобы скопировать приглашение, выделите текст и нажмите Ctrl+C.',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _OwnStories extends ConsumerWidget {
  const _OwnStories({required this.owner});

  final int owner;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(maxClientProvider);
    final connected =
        ref.watch(connectionStateProvider).valueOrNull ==
        MaxConnectionState.connected;
    final session = client.callSession;
    if (!connected ||
        owner != client.myProfileId ||
        session == null ||
        !TickerMode.of(context)) {
      return Center(
        child: Text(
          uiText('Нет связи с MAX. Дождитесь подключения и попробуйте снова.'),
        ),
      );
    }
    return _StoryArchive(
      key: ObjectKey(session),
      client: client,
      owner: owner,
      session: session,
    );
  }
}

class _StoryArchive extends StatefulWidget {
  const _StoryArchive({
    super.key,
    required this.client,
    required this.owner,
    required this.session,
  });
  final MaxClient client;
  final int owner;
  final Object session;

  @override
  State<_StoryArchive> createState() => _StoryArchiveState();
}

class _StoryArchiveState extends State<_StoryArchive> {
  final _stories = <OwnStory>[];
  final _ids = <int>{};
  final _markers = <int>{};
  int? _next;
  bool _loading = false;
  int? _failedMarker;

  @override
  void initState() {
    super.initState();
    _load(0);
  }

  bool get _current =>
      mounted &&
      widget.owner == widget.client.myProfileId &&
      identical(widget.session, widget.client.callSession);

  Future<void> _load(int marker) async {
    if (!_current || _loading) return;
    setState(() {
      _loading = true;
      _failedMarker = null;
    });
    try {
      final page = await widget.client.ownStories(
        owner: widget.owner,
        session: widget.session,
        marker: marker,
      );
      if (!_current) return;
      if (page.marker == marker ||
          (marker != 0 && _markers.contains(page.marker))) {
        throw const FormatException('Story archive pagination did not advance');
      }
      if (marker == 0) {
        _stories.clear();
        _ids.clear();
        _markers.clear();
      }
      _markers.add(marker);
      _stories.addAll(page.stories.where((item) => _ids.add(item.id)));
      _next = page.marker;
    } catch (_) {
      if (_current) _failedMarker = marker;
    } finally {
      if (_current) setState(() => _loading = false);
    }
  }

  Widget _item(OwnStory story) {
    final strings = MaterialLocalizations.of(context);
    String? stamp;
    if (story.time > 0 && story.time < 8640000000000000) {
      final time = DateTime.fromMillisecondsSinceEpoch(story.time);
      stamp =
          '${strings.formatShortDate(time)} · ${strings.formatTimeOfDay(TimeOfDay.fromDateTime(time), alwaysUse24HourFormat: true)}';
    }
    final counts = [
      if (story.views >= 0) '${_windowsLabel('Просмотры')} — ${story.views}',
      if (story.reactions >= 0)
        '${_windowsLabel('Реакции')} — ${story.reactions}',
    ];
    return Card(
      color: Theme.of(context).colorScheme.surface,
      elevation: 0,
      child: ListTile(
        leading: Icon(
          story.video ? Icons.videocam_outlined : Icons.photo_outlined,
        ),
        title: Text(
          [
            uiText(story.video ? 'Видео' : 'Фото'),
            if (stamp != null) stamp,
          ].join(' · '),
        ),
        subtitle: counts.isEmpty ? null : Text(counts.join(' · ')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final retry = _failedMarker;
    final next = _next;
    return ListView.builder(
      padding: const EdgeInsets.all(20),
      itemCount: _stories.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return ListTile(
            title: Text(_windowsLabel('Архив историй')),
            subtitle: Text(
              _windowsLabel('Открыть фото и видео можно в приложении MAX.'),
            ),
            trailing: IconButton(
              tooltip: uiText('Обновить'),
              onPressed: _loading ? null : () => _load(0),
              icon: const Icon(Icons.refresh_rounded),
            ),
          );
        }
        if (index <= _stories.length) return _item(_stories[index - 1]);
        if (_loading) return const LinearProgressIndicator();
        if (retry != null) {
          return Column(
            children: [
              Text(_windowsLabel('Не удалось загрузить архив историй.')),
              TextButton(
                onPressed: () => _load(retry),
                child: Text(uiText('Повторить')),
              ),
            ],
          );
        }
        if (next != null) {
          return TextButton(
            onPressed: () => _load(next),
            child: Text(_windowsLabel('Загрузить ещё')),
          );
        }
        if (_stories.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(_windowsLabel('В архиве пока нет историй.')),
            ),
          );
        }
        return const SizedBox.shrink();
      },
    );
  }
}
