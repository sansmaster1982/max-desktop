import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/message.dart';
import '../../state/chats_controller.dart';
import '../../state/dark_chat.dart';
import '../../state/providers.dart';
import '../widgets/date_divider.dart';

// Acknowledging a locally queued message adds a server ID. Keep the already
// rendered bubble (including any unlocked text) mounted across that change.
Key chatRowKey(MaxMessage m) => ValueKey((
  m.chatId,
  m.localId,
  m.localId?.isNotEmpty == true ? null : m.id,
  m.timeMs,
));

/// Возвращаем в чат только позицию, без поискового запроса и текста.
typedef ChatSearchHit = ({Key row, int depth, Object revision});
typedef _Line = ({ChatSearchHit hit, String text, int timeMs, bool outgoing});

Future<ChatSearchHit?> openChatSearch(
  BuildContext context,
  WidgetRef ref,
  int chatId,
) async {
  final dark = ref.read(darkChatProvider(chatId));
  if (!dark.available || dark.enabled) return null;
  final revision = dark.revision;
  return Navigator.of(context).push<ChatSearchHit>(
    MaterialPageRoute(
      builder:
          (_) => Consumer(
            builder: (_, ref, _) {
              final current = ref.watch(darkChatProvider(chatId));
              if (!current.current(revision) || current.enabled) {
                return Scaffold(
                  appBar: AppBar(),
                  body: Center(child: Text(uiText("Поиск недоступен"))),
                );
              }
              return _Search(chatId: chatId, revision: revision);
            },
          ),
    ),
  );
}

class _Search extends ConsumerStatefulWidget {
  const _Search({required this.chatId, required this.revision});
  final int chatId;
  final Object revision;

  @override
  ConsumerState<_Search> createState() => _SearchState();
}

class _SearchState extends ConsumerState<_Search> {
  final _input = TextEditingController();
  Key _resultsKey = UniqueKey();
  late Future<List<_Line>> _lines;

  @override
  void initState() {
    super.initState();
    _lines = _read();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  bool get _allowed {
    if (!mounted) return false;
    final dark = ref.read(darkChatProvider(widget.chatId));
    return dark.current(widget.revision) && !dark.enabled;
  }

  Future<List<_Line>> _read() async {
    final db = await ref.read(appDatabaseProvider.future);
    if (!_allowed) return const [];
    final chat = await db.chat(widget.chatId);
    if (!_allowed || chat == null || chat.isHidden) {
      return const [];
    }
    // SQLite LIMIT -1 охватывает и старые страницы. Запрос пользователя
    // остаётся в этом виджете, без FTS, сетевых запросов и расшифровки.
    final messages = await db.messages(widget.chatId, limit: -1);
    if (!_allowed) return const [];
    final lines = <_Line>[];
    for (var i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      if (m.chatId != widget.chatId || m.text.isEmpty || isDarkMessage(m)) {
        continue;
      }
      lines.add((
        hit: (
          row: chatRowKey(m),
          depth: messages.length - i,
          revision: widget.revision,
        ),
        text: m.text,
        timeMs: m.timeMs,
        outgoing: m.direction == MessageDirection.outgoing,
      ));
    }
    return lines;
  }

  @override
  Widget build(BuildContext context) {
    final query = _input.text.trim();
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextField(
            autofocus: true,
            controller: _input,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() => _resultsKey = UniqueKey()),
            decoration: InputDecoration(
              hintText: uiText("Поиск в чате"),
              prefixIcon: const Icon(Icons.search),
              suffixIcon:
                  _input.text.isEmpty
                      ? null
                      : IconButton(
                        tooltip: uiText("Очистить поиск"),
                        icon: const Icon(Icons.cancel_outlined),
                        onPressed: () => setState(_input.clear),
                      ),
            ),
          ),
        ),
      ),
      body: FutureBuilder<List<_Line>>(
        future: _lines,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: TextButton(
                onPressed:
                    () => setState(() {
                      _lines = _read();
                    }),
                child: Text(uiText("Загрузить историю ещё раз")),
              ),
            );
          }
          if (query.isEmpty) {
            return Center(
              child: Text(uiText("Поиск по сообщениям на устройстве")),
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final pattern = RegExp(
            RegExp.escape(query),
            caseSensitive: false,
            unicode: true,
          );
          final hits = [
            if (!isDarkText(query))
              for (final line in snapshot.requireData)
                if (pattern.firstMatch(line.text) case final match?)
                  (line, match),
          ];
          if (hits.isEmpty) {
            return Center(child: Text(uiText("Ничего не найдено")));
          }
          final scheme = Theme.of(context).colorScheme;
          return ListView.separated(
            key: _resultsKey,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            itemCount: hits.length,
            separatorBuilder: (_, _) => const Divider(height: 1, indent: 16),
            itemBuilder: (context, index) {
              final (line, match) = hits[index];
              final date = DateTime.fromMillisecondsSinceEpoch(line.timeMs);
              final before = line.text.substring(0, match.start).characters;
              final after = line.text.substring(match.end).characters;
              final time =
                  '${DateDivider.formatLabel(date)}, ${DateFormat.Hm().format(date)}';
              return ListTile(
                title: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text:
                            before.length > 20
                                ? '…${before.takeLast(20)}'
                                : before.toString(),
                      ),
                      TextSpan(
                        text: match.group(0),
                        style: TextStyle(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      TextSpan(text: after.take(100).toString()),
                    ],
                  ),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  line.outgoing ? uiText("Вы · {0}", [time]) : time,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  if (_allowed) Navigator.of(context).pop(line.hit);
                },
              );
            },
          );
        },
      ),
    );
  }
}
