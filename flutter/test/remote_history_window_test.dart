import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:maxim_messenger/core/constants.dart';
import 'package:maxim_messenger/data/local/database.dart';
import 'package:maxim_messenger/data/local/secure_storage.dart';
import 'package:maxim_messenger/data/max/max_client.dart';
import 'package:maxim_messenger/data/max/max_codec.dart';
import 'package:maxim_messenger/data/max/max_transport.dart';
import 'package:maxim_messenger/data/max/models/chat.dart';
import 'package:maxim_messenger/data/max/models/message.dart';
import 'package:maxim_messenger/data/repositories/messages_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _owner = 7, _peer = 13, _local = 88, _server = 320301;
const _time = 1730000000000;

Map<String, Object?> _message(int n) => {
  'id': 8000 + n,
  'chatId': _server,
  'sender': n.isEven ? _owner : _peer,
  'time': _time + n * 1000,
  'text': 'message $n',
};

Map<String, Object?> _chat() => {
  'id': _server,
  'type': 'DIALOG',
  'status': 'ACTIVE',
  'participants': {'$_owner': 0, '$_peer': 0},
  'lastMessage': _message(6),
};

// Only the socket is replaced. Exercise the actual login, history frames,
// route resolution and SQLite writes, with no network or personal data.
class _Wire implements MaxTransport {
  final _input = StreamController<Uint8List>();
  final history = <Map>[];
  final info = <Map>[];
  final pages = <Map>[];
  bool wrappedId = false;
  bool includeLoginChat = true;
  bool omitChats = false;
  List<Map<String, Object?>>? loginRows;
  final pageReplies = <int, Map<String, Object?>>{};
  final replyByChat = <int, Map<String, Object?>>{};
  final replyByTime = <int, List<Map<String, Object?>>>{};
  Map<String, Object?> loginChat = _chat();
  Map<String, Object?> metadata = {
    'chats': [_chat()],
  };
  Map<String, Object?> response = {
    'chat': _chat(),
    'messages': [_message(6), _message(5), _message(4)],
  };
  Completer<void Function()>? holdNextHistory;

  @override
  Stream<Uint8List> get input => _input.stream;

  @override
  Future<void> flush() async {}

  @override
  void destroy() => unawaited(_input.close());

  void pushOwnMessage(int id, {required int cid}) {
    final frame = MaxCodec.frame(
      seq: 33,
      opcode: 128,
      payload: {
        'chatId': _server,
        'message': {
          'sender': _owner,
          'cid': cid,
          'time': _time + 8000,
          'text': 'From another MAX session',
          'id': null,
        },
      },
    );
    // Replace the trailing nil with extension 1 carrying a uint64 scalar.
    final scalar = ByteData(8)..setUint64(0, id);
    final packet = Uint8List.fromList([
      ...frame.take(frame.length - 1),
      0xc7,
      9,
      1,
      0xcf,
      ...scalar.buffer.asUint8List(),
    ]);
    ByteData.sublistView(packet).setUint32(6, packet.length - 10);
    _input.add(packet);
  }

  @override
  void add(Uint8List data) {
    final head = ByteData.sublistView(data);
    final op = head.getUint16(4);
    if (data[1] != 0 || op == 1) return;
    Map request() => MaxCodec.tryUnpack(Uint8List.sublistView(data, 10)) as Map;
    var reply = <String, Object?>{};
    switch (op) {
      case MaxOp.login:
        reply['profile'] = {
          'contact': {'id': _owner},
        };
        if (!omitChats) {
          reply['chats'] = loginRows ?? [if (includeLoginChat) loginChat];
        }
        reply['contacts'] = [];
      case MaxOp.chatInfo:
        info.add(request());
        reply = metadata;
      case MaxOp.chatsList:
        pages.add(request());
        reply =
            pageReplies[pages.last['marker']] ??
            {
              'marker': 0,
              'chats': [_chat()],
            };
      case MaxOp.chatHistory:
        history.add(request());
        final window = replyByTime[history.last['from']];
        reply =
            window != null
                ? {'messages': window}
                : replyByChat[history.last['chatId']] ?? response;
    }
    var packet = MaxCodec.frame(
      seq: head.getUint16(2),
      opcode: op,
      payload: reply,
    )..[1] = 1;
    if (wrappedId && op == MaxOp.chatHistory) {
      // A real MessagePack extension 1 containing a uint64 scalar, above
      // the exact range of a double. It must survive the normal (non-QR) path.
      final body = [
        0x81,
        0xa8,
        ...'messages'.codeUnits,
        0x91,
        0x84,
        0xa2,
        ...'id'.codeUnits,
        0xc7,
        9,
        1,
        0xcf,
        0,
        0x20,
        0,
        0,
        0,
        0,
        0,
        1,
        0xa6,
        ...'sender'.codeUnits,
        _peer,
        0xa4,
        ...'time'.codeUnits,
        100,
        0xa4,
        ...'text'.codeUnits,
        0xa2,
        ...'ok'.codeUnits,
      ];
      packet = Uint8List.fromList([...packet.take(10), ...body]);
      ByteData.sublistView(packet).setUint32(6, body.length);
    }
    final gate = holdNextHistory;
    if (op == MaxOp.chatHistory && gate != null) {
      holdNextHistory = null;
      gate.complete(() => _input.add(packet));
      return;
    }
    _input.add(packet);
  }
}

class _Client extends MaxClient {
  _Client(this.wire) : super(logger: Logger(level: Level.off));
  final _Wire wire;
  @override
  Future<MaxTransport> openSocket() async => wire;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late AppDatabase db;
  late SecureStorage storage;
  late _Wire wire;
  late _Client client;
  late MessagesRepository repo;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    storage = SecureStorage();
    await storage.writeMyUserId(_owner);
    db = await AppDatabase.openAt(inMemoryDatabasePath);
    await db.upsertChat(
      const MaxChat(
        id: _local,
        serverChatId: _server,
        peerUserId: _peer,
        nameLocked: true,
      ),
    );
    wire = _Wire();
    client = _Client(wire);
    repo = MessagesRepository(
      client: client,
      db: db,
      storage: storage,
      logger: Logger(level: Level.off),
    );
  });

  Future<void> start({
    bool restore = false,
    bool archive = false,
    String type = 'WEB',
  }) async {
    await client.connect(deviceType: type);
    await client.login('fixture');
    await repo.start(restoreHistory: restore, syncArchive: archive);
  }

  tearDown(() async {
    await repo.stop();
    repo.uploader.close();
    await client.close();
    await db.close();
  });

  Map<String, Object?> window(int n) => {
    'chatId': _server,
    'from': _time + n * 1000,
    'forward': 0,
    'backward': 3,
    'getMessages': true,
    'getChat': true,
  };

  for (final type in ['WEB', 'ANDROID', 'IOS']) {
    test(
      'silent send check uses fresh metadata and no preview text on $type',
      () async {
        await start(type: type);
        final remote = {..._message(8), 'cid': 23};
        final updated = {
          ..._chat(),
          'lastMessage': {...remote, 'text': 'short…'},
        };
        wire.metadata = {
          'chats': [updated],
        };
        wire.response = {
          'chat': updated,
          'messages': [remote, _message(6)],
        };
        final head = await repo.latestRemoteMessage(_local);
        expect(head, (id: 8008, time: _time + 8000, ahead: true));
        expect(wire.history, isEmpty);
        expect(await db.messageById(8008), isNull);
        await repo.syncHistory(_local, count: 3);
        expect(wire.history.single, window(8));
        expect((await db.messageById(8008))?.text, 'message 8');
        expect(
          (await db.messageById(8008))?.direction,
          MessageDirection.outgoing,
        );
        expect(await repo.latestRemoteMessage(_local), (
          id: 8008,
          time: _time + 8000,
          ahead: false,
        ));
        expect(wire.history, hasLength(1));
      },
    );

    test(
      'refresh restores another client’s send without a push on $type',
      () async {
        await start(type: type);
        await db.insertMessage(
          const MaxMessage(
            chatId: _local,
            senderId: _owner,
            direction: MessageDirection.outgoing,
            timeMs: _time + 7000,
            text: 'Local draft',
            localId: 'local-only',
            status: MessageStatus.pending,
          ),
          cid: 17,
        );
        final remote = {..._message(8), if (type != 'IOS') 'cid': 23};
        final preview = {
          ..._chat(),
          'lastMessage': {...remote, 'text': 'short…'},
        };
        wire.metadata = {
          'chats': [preview],
        };
        wire.response = {
          'chat': preview,
          'messages': [remote],
        };
        await repo.refreshChats();
        await repo.refreshChats();
        expect(wire.history.single, {...window(8), 'backward': 50});
        final rows = await db.messages(_local);
        expect(rows.map((m) => m.id), [null, 8008]);
        expect(rows.first.status, MessageStatus.pending);
        expect(rows.last.direction, MessageDirection.outgoing);
        expect(rows.last.text, 'message 8');
        expect((await db.chat(_local))!.unreadCount, 0);
      },
    );

    test(
      'complete archive on $type, including own messages from another client',
      () async {
        wire.loginChat = {
          ..._chat(),
          'lastMessage': {..._message(122), 'text': 'short…', 'cid': 444},
          'newMessages': 3,
        };
        for (final n in [122, 73, 24, 1]) {
          wire.replyByTime[_time + n * 1000] = [
            for (int i = n; i > 0 && i > n - 50; i--)
              {..._message(i), if (i == 122) 'cid': 444},
          ];
        }
        await start(restore: true, archive: true, type: type);
        await repo.restoreLoginHistory();
        expect((await db.messages(_local)).map((m) => m.id), [
          for (var i = 1; i <= 122; i++) 8000 + i,
        ]);
        expect(wire.history.map((m) => m['from']), [
          for (final n in [122, 73, 24, 1]) _time + n * 1000,
        ]);
        expect(repo.hasEarlier(_local), isFalse);
        expect((await db.chat(_local))!.unreadCount, 3);
        expect((await db.chat(_local))!.lastMessagePreview, 'message 122');
        await repo.stop();
        repo.uploader.close();
        repo = MessagesRepository(
          client: client,
          db: db,
          storage: storage,
          logger: Logger(level: Level.off),
        );
        await repo.start(restoreHistory: true, syncArchive: true);
        await repo.restoreLoginHistory();
        expect(
          wire.history,
          hasLength(5),
          reason: 'a new session only checks the latest page',
        );
        expect(repo.hasEarlier(_local), isFalse);
        await repo.clearLocalHistory(_local);
        await repo.restoreLoginHistory();
        expect(await db.messages(_local), isEmpty);
        expect(await db.raw.query('history_ranges'), isEmpty);
      },
    );

    test('login restores old text before opening a chat on $type', () async {
      wire.loginChat = {
        ..._chat(),
        'newMessages': 2,
        'lastMessage': {..._message(6), 'text': 'short…'},
      };
      final gate = Completer<void Function()>();
      wire.holdNextHistory = gate;
      await start(restore: true, type: type);
      final release = await gate.future.timeout(const Duration(seconds: 3));
      expect((await db.chat(_local))!.lastMessagePreview, 'short…');
      expect(await db.messages(_local), isEmpty);
      final done = repo.restoreLoginHistory();
      release();
      await done;
      expect(wire.history.single, {...window(6), 'backward': 50});
      expect((await db.messages(_local)).map((m) => m.text), [
        'message 4',
        'message 5',
        'message 6',
      ]);
      final chat = (await db.chat(_local))!;
      expect(chat.unreadCount, 2);
      expect(chat.lastMessagePreview, 'message 6');
      await repo.restoreLoginHistory();
      expect(wire.history, hasLength(1));
    });
  }

  test(
    'no chat snapshot and no local data still restore the previous dialog',
    () async {
      await db.raw.delete('chats');
      wire.omitChats = true;
      await start(restore: true);
      await repo.restoreLoginHistory();
      expect(wire.pages.single, {'marker': 0, 'count': 40});
      expect((await db.chatByServerId(_server))!.peerUserId, _peer);
      expect((await db.messages(_server)).map((m) => m.id), [8004, 8005, 8006]);
      expect(repo.canLoadMoreChats, isFalse);
    },
  );

  test(
    'empty login after a network error can retry from an empty database',
    () async {
      await db.raw.delete('chats');
      wire.includeLoginChat = false;
      wire.pageReplies[0] = {'error': 'offline'};
      await start(restore: true);
      await repo.restoreLoginHistory();
      expect(await db.chats(), isEmpty);
      expect(repo.canLoadMoreChats, isTrue);
      wire.pageReplies.clear();
      await repo.refreshChats();
      await repo.restoreLoginHistory();
      expect(wire.pages.map((p) => p['marker']), [0, 0]);
      expect((await db.messages(_server)).map((m) => m.id), [8004, 8005, 8006]);
    },
  );

  test(
    'login lists 93 conversations including a repeated first page and a final partial page',
    () async {
      await db.raw.delete('chats');
      Map<String, Object?> group(int id) => {
        'id': id,
        'type': 'CHAT',
        'title': 'Group $id',
      };
      wire.loginRows = [for (var i = 1; i <= 40; i++) group(i)];
      wire.pageReplies[0] = {'chats': wire.loginRows, 'marker': 924};
      wire.pageReplies[924] = {
        'chats': [for (var i = 41; i <= 80; i++) group(i)],
        'marker': 751,
      };
      wire.pageReplies[751] = {
        'chats': [for (var i = 81; i <= 93; i++) group(i)],
      };
      await start(restore: true);
      await repo.restoreLoginHistory();
      expect(wire.pages.map((p) => p['marker']), [0, 924, 751]);
      expect((await db.chats()).map((c) => c.id).toSet(), {
        for (var i = 1; i <= 93; i++) i,
      });
      expect(repo.canLoadMoreChats, isFalse);
      expect(wire.history, isEmpty);
    },
  );

  test(
    'clearing a chat during automatic restore discards the reply and prevents refilling',
    () async {
      final gate = Completer<void Function()>();
      wire.holdNextHistory = gate;
      await start(restore: true);
      final release = await gate.future.timeout(const Duration(seconds: 3));
      final done = repo.restoreLoginHistory();
      await repo.clearLocalHistory(_local);
      release();
      await done;
      await repo.restoreLoginHistory();
      expect(await db.messages(_local), isEmpty);
      expect(wire.history, hasLength(1));
    },
  );

  test(
    'all 29 login dialogs are warmed sequentially without marking them read',
    () async {
      await db.raw.delete('chats');
      wire.loginRows = [];
      for (var i = 0; i < 29; i++) {
        final id = _server + i;
        final row = {..._message(i), 'chatId': id, 'sender': _peer + i};
        final dialog = {
          ..._chat(),
          'id': id,
          'participants': {'$_owner': 0, '${_peer + i}': 0},
          'lastMessage': row,
          'newMessages': 1,
        };
        wire.loginRows!.add(dialog);
        wire.replyByChat[id] = {
          'chat': dialog,
          'messages': [row],
        };
      }
      await start(restore: true);
      await repo.restoreLoginHistory();
      expect(wire.history.map((r) => r['chatId']), [
        for (var i = 28; i >= 0; i--) _server + i,
      ]);
      final chats = await db.chats();
      expect(chats, hasLength(29));
      expect(chats.every((c) => c.unreadCount == 1), isTrue);
      expect(chats.last.lastMessagePreview, 'message 0');
      expect((await db.messages(_server + 11)).single.text, 'message 11');
      expect((await db.messages(_server)).single.text, 'message 0');
      await repo.restoreLoginHistory();
      expect(wire.history, hasLength(29));
    },
  );

  test(
    'automatic login history pauses offscreen and continues on return',
    () async {
      await start();
      client.setForeground(false);
      await repo.restoreLoginHistory();
      expect(wire.history, isEmpty);
      client.setForeground(true);
      final restored = repo.changedChats.firstWhere((id) => id == _local);
      repo.resumeLoginHistory();
      await restored.timeout(const Duration(seconds: 3));
      await repo.restoreLoginHistory();
      expect((await db.messages(_local)).map((m) => m.id), [8004, 8005, 8006]);
      expect(wire.history, hasLength(1));
    },
  );

  test(
    'a stale list response never imports a conversation into another account',
    () async {
      await db.raw.delete('chats');
      wire.omitChats = true;
      await storage.writeMyUserId(_owner + 1);
      await start(restore: true);
      await repo.restoreLoginHistory();
      expect(wire.pages, isEmpty);
      expect(wire.history, isEmpty);
      expect(await db.chats(), isEmpty);
    },
  );

  test(
    'first open reads messages preceding login using the server clock',
    () async {
      await start();
      await repo.syncHistory(_local, count: 3);
      expect(wire.history.single, window(6));
      final rows = await db.messages(_local);
      expect(rows.map((m) => m.id), [8004, 8005, 8006]);
      expect(rows.first.direction, MessageDirection.outgoing);
      expect(rows[1].direction, MessageDirection.incoming);
      expect(await db.messages(_server), isEmpty);
    },
  );

  test(
    'chat outside the login page uses metadata of the confirmed route',
    () async {
      wire.includeLoginChat = false;
      await start();
      await repo.syncHistory(_local, count: 3);
      expect(wire.info.single['chatIds'], [_server]);
      expect(wire.history.single, window(6));
      expect((await db.messages(_local)).first.text, 'message 4');
    },
  );

  test('missing matching metadata never invents a history cursor', () async {
    wire.includeLoginChat = false;
    wire.metadata = {
      'chats': [
        {..._chat(), 'id': _server + 1},
      ],
    };
    await start();
    await repo.syncHistory(_local, count: 3);
    expect(wire.info.single['chatIds'], [_server]);
    expect(wire.history, isEmpty);
    expect(await db.messages(_local), isEmpty);
  });

  test(
    'old cached outlier cannot skip a gap between overlapping pages',
    () async {
      await start();
      await db.insertMessage(
        const MaxMessage(
          id: 8001,
          senderId: _peer,
          chatId: _local,
          timeMs: _time + 1000,
          text: 'message 1',
          direction: MessageDirection.incoming,
        ),
      );
      await repo.syncHistory(_local, count: 3);
      wire.response['messages'] = [_message(4), _message(3), _message(2)];
      await repo.loadOlder(_local, count: 3);
      expect(wire.history, [window(6), window(4)]);
      expect((await db.messages(_local)).map((m) => m.id), [
        8001,
        8002,
        8003,
        8004,
        8005,
        8006,
      ]);
      expect((await db.chat(_local))!.lastMessagePreview, 'message 6');
    },
  );

  test(
    'an all-service or deleted page can lead to earlier visible messages',
    () async {
      await start();
      await repo.syncHistory(_local, count: 3);
      wire.response['messages'] = [
        {
          'chatId': _server,
          'id': 8003,
          'time': _time + 3000,
          'status': 'REMOVED',
        },
      ];
      expect(await repo.loadOlder(_local, count: 3), isEmpty);
      expect(repo.hasEarlier(_local), isTrue);
      wire.response['messages'] = [
        {
          'chatId': _server,
          'sender': _peer,
          'time': _time + 2000,
          'attaches': [
            {'_type': 'CONTROL', 'event': 'system', 'message': 'Notice'},
          ],
        },
      ];
      expect(await repo.loadOlder(_local, count: 3), isEmpty);
      expect(repo.hasEarlier(_local), isTrue);
      wire.response['messages'] = [_message(1)];
      await repo.loadOlder(_local, count: 3);
      expect(wire.history, [window(6), window(4), window(3), window(2)]);
      expect((await db.messages(_local)).map((m) => m.id), [
        8001,
        8004,
        8005,
        8006,
      ]);
      expect((await db.chat(_local))!.lastMessagePreview, 'message 6');
    },
  );

  test(
    'foreign, malformed or unbound rows cannot skip a history interval',
    () async {
      await start();
      final deleted = {..._message(1), 'deleted': true}..remove('sender');
      wire.response['messages'] = [
        _message(6),
        _message(4),
        {...deleted, 'sender': 999},
        {...deleted, 'sender': 'bad'},
        {...deleted, 'sender': null},
        {...deleted, 'sender': 0},
        {...deleted, 'id': 'bad'},
        {...deleted, 'id': 0},
        {...deleted, 'chatId': _server + 1},
        {...deleted, 'chatId': null},
        Map.of(deleted)..remove('chatId'),
        _message(1)..remove('sender'),
        _message(1)..remove('id'),
      ];
      await repo.syncHistory(_local, count: 15);
      wire.response['messages'] = [_message(3), _message(2)];
      await repo.loadOlder(_local, count: 3);
      expect(wire.history.last, window(4));
      expect((await db.messages(_local)).map((m) => m.id), [
        8002,
        8003,
        8004,
        8006,
      ]);
    },
  );

  test('partial rows never advance a Saved Messages cursor', () async {
    final note = {..._message(6), 'chatId': 0};
    wire.loginChat = {
      ..._chat(),
      'id': 0,
      'participants': {'$_owner': 1},
      'lastMessage': note,
    };
    await start();
    final savedId = (await db.chatByServerId(0))!.id;
    final deleted = {..._message(2), 'chatId': 0, 'removed': true};
    wire.response = {
      'chat': wire.loginChat,
      'messages': [
        note,
        Map.of(deleted)..remove('sender'),
        Map.of(deleted)..remove('id'),
        {...deleted, 'sender': _peer},
      ],
    };
    await repo.syncHistory(savedId);
    wire.response['messages'] = [];
    await repo.loadOlder(savedId, count: 3);
    expect(wire.history.last, {...window(6), 'chatId': 0});
    expect((await db.messages(savedId)).single.id, 8006);
    expect(repo.hasEarlier(savedId), isFalse);
  });

  test(
    'all 321 messages survive overlapping pages and the local view limit',
    () async {
      wire.loginChat = {..._chat(), 'lastMessage': _message(321)};
      wire.response['chat'] = wire.loginChat;
      await start();
      // The server repeats the boundary on each page and returns only the
      // oldest message when there is no earlier history.
      for (final from in [321, 272, 223, 174, 125, 76, 27, 1]) {
        wire.response['messages'] = [
          for (var i = from; i > 0 && i > from - 50; --i) _message(i),
        ];
        if (from == 321) {
          await repo.syncHistory(_local);
        } else {
          await repo.loadOlder(_local);
        }
        expect(wire.history.last, {...window(from), 'backward': 50});
        expect(repo.hasEarlier(_local), from != 1);
      }
      await repo.loadOlder(_local);
      expect(wire.history, hasLength(8));
      final rows = await repo.localHistory(_local, limit: 400);
      expect(rows.map((m) => m.id), List.generate(321, (i) => i + 8001));
      expect((await db.chat(_local))!.lastMessagePreview, 'message 321');
    },
  );

  test('local clear resets the cursor before reopening an old page', () async {
    await start();
    final first = wire.response['messages'];
    await repo.syncHistory(_local, count: 3);
    wire.response['messages'] = [_message(4), _message(3), _message(2)];
    await repo.loadOlder(_local, count: 3);
    expect(await db.messages(_local), hasLength(5));
    await repo.clearLocalHistory(_local);
    expect(await db.messages(_local), isEmpty);
    wire.response['messages'] = first;
    await repo.syncHistory(_local, count: 3);
    wire.response['messages'] = [_message(4), _message(3), _message(2)];
    await repo.loadOlder(_local, count: 3);
    expect(wire.history.last, window(4));
    expect(await db.messages(_local), hasLength(5));
  });

  test('local clear rejects a late history response', () async {
    await start();
    final gate = Completer<void Function()>();
    wire.holdNextHistory = gate;
    final pending = repo.syncHistory(_local, count: 3);
    final release = await gate.future.timeout(const Duration(seconds: 3));
    await repo.clearLocalHistory(_local);
    release();
    await pending;
    expect(await db.messages(_local), isEmpty);
    expect(repo.hasEarlier(_local), isFalse);
  });

  test(
    'an older request cannot swallow a newer message during backfill',
    () async {
      await start();
      await repo.syncHistory(_local, count: 3);
      final gate = Completer<void Function()>();
      wire.holdNextHistory = gate;
      wire.response['messages'] = [_message(4), _message(3), _message(2)];
      final older = repo.loadOlder(_local, count: 3);
      final release = await gate.future.timeout(const Duration(seconds: 3));
      wire.metadata = {
        'chats': [
          {..._chat(), 'lastMessage': _message(8)},
        ],
      };
      wire.response['messages'] = [_message(8), _message(7), _message(6)];
      final recent = repo.syncHistory(_local, count: 3);
      release();
      await older;
      expect((await recent).first.text, 'message 8');
      expect(wire.history, [window(6), window(4), window(8)]);
      expect(await db.messages(_local), hasLength(7));
    },
  );

  test('a conflicting response chat invalidates the whole window', () async {
    await start();
    wire.response['chat'] = {..._chat(), 'id': _server + 1};
    await repo.syncHistory(_local, count: 3);
    expect(wire.history, hasLength(1));
    expect(await db.messages(_local), isEmpty);
  });

  test('request earlier dialogs with the exact marker and count', () async {
    await start();
    final page = await client.chatPage(marker: 8300125);
    expect(wire.pages.single, {'marker': 8300125, 'count': 40});
    expect(page['marker'], 0);
    expect(page['chats'], [_chat()]);
  });

  test(
    'refresh links a known local echo and does not request removed or unrelated rows',
    () async {
      await start();
      await db.insertMessage(
        const MaxMessage(
          chatId: _local,
          senderId: _owner,
          direction: MessageDirection.outgoing,
          timeMs: _time + 8000,
          text: 'Local send',
          localId: 'local-only',
          status: MessageStatus.pending,
        ),
        cid: 17,
      );
      for (final hint in [
        {..._message(8), 'cid': 17},
        {..._message(10), 'removed': true},
        {..._message(12), 'chatId': _server + 1},
      ]) {
        wire.metadata = {
          'chats': [
            {..._chat(), 'lastMessage': hint},
          ],
        };
        await repo.refreshChats();
      }
      expect(wire.history, isEmpty);
      final row = (await db.messages(_local)).single;
      expect(row.id, 8008);
      expect(row.text, 'Local send');
      expect(row.status, MessageStatus.sent);
    },
  );

  test(
    'refresh bounds missing-message repairs across multiple dialogs',
    () async {
      await start();
      final chats = <Map<String, Object?>>[];
      for (var i = 0; i < 5; i++) {
        final id = _server + i;
        final peer = _peer + i;
        if (i > 0) {
          await db.upsertChat(
            MaxChat(
              id: _local + i,
              serverChatId: id,
              peerUserId: peer,
              nameLocked: true,
            ),
          );
        }
        final row = {..._message(8 + i * 2), 'chatId': id};
        final chat = {
          ..._chat(),
          'id': id,
          'participants': {'$_owner': 0, '$peer': 0},
          'lastMessage': row,
        };
        chats.add(chat);
        wire.replyByChat[id] = {
          'chat': chat,
          'messages': [row],
        };
      }
      wire.metadata = {'chats': chats};
      await repo.refreshChats();
      expect(wire.history, hasLength(3));
      await repo.refreshChats();
      expect(wire.history, hasLength(5));
      for (var i = 0; i < 5; i++) {
        expect((await db.messages(_local + i)).single.id, 8008 + i * 2);
      }
    },
  );

  test(
    'partial optional lastMessage never discards a valid message history',
    () async {
      await start();
      wire.response['chat'] = {
        ..._chat(),
        'lastMessage': {..._message(8), 'time': 'bad'},
      };
      await repo.syncHistory(_local, count: 3);
      expect(wire.history, [window(6)]);
      expect((await db.messages(_local)).last.text, 'message 6');
      expect(repo.historyFailed(_local), isFalse);
    },
  );

  test(
    'a fresh history snapshot supersedes the LOGIN cursor only for the latest page',
    () async {
      await start();
      wire.response['chat'] = {..._chat(), 'lastMessage': _message(8)};
      wire.replyByTime[_time + 8000] = [_message(8), _message(7), _message(6)];
      await repo.syncHistory(_local, count: 3);
      expect(wire.history, [window(6), window(8)]);
      expect((await db.messages(_local)).last.text, 'message 8');
      await repo.loadOlder(_local, count: 3);
      expect(wire.history, [window(6), window(8), window(6)]);
      expect((await db.messages(_local)).map((m) => m.id), [
        8004,
        8005,
        8006,
        8007,
        8008,
      ]);
    },
  );

  test(
    'a repeated WEB push from another session keeps its ID and local draft',
    () async {
      await start();
      await db.insertMessage(
        const MaxMessage(
          chatId: _local,
          senderId: _owner,
          direction: MessageDirection.outgoing,
          timeMs: _time + 7000,
          text: 'Local message',
          localId: 'local-only',
          status: MessageStatus.pending,
        ),
        cid: 17,
      );
      const id = 9007199254740993;
      final pushes = client.incomingStream.take(2).toList();
      wire.pushOwnMessage(id, cid: 23);
      wire.pushOwnMessage(id, cid: 23);
      final received = await pushes.timeout(const Duration(seconds: 3));
      expect(received.map((m) => m.messageId), [id, id]);
      // Queue an empty snapshot behind both pushes to await SQLite writes.
      wire.metadata = {'chats': <Map>[]};
      await repo.refreshChats();
      final rows = await db.messages(_local);
      expect(rows.map((m) => m.id), [null, id]);
      expect(rows.first.localId, 'local-only');
      expect(rows.first.status, MessageStatus.pending);
      expect(rows.last.direction, MessageDirection.outgoing);
      expect(rows.last.text, 'From another MAX session');
      final chat = (await db.chat(_local))!;
      expect(chat.lastMessagePreview, rows.last.text);
      expect(chat.unreadCount, 0);
      expect(wire.history, isEmpty);
    },
  );

  test(
    'WEB integer extension in a history reply preserves the whole ID',
    () async {
      wire.wrappedId = true;
      await start();
      await repo.syncHistory(_local);
      expect((await db.messages(_local)).single.id, 9007199254740993);
    },
  );

  test(
    'missing messages is retryable, a preview is not message history',
    () async {
      await start();
      wire.response.remove('messages');
      await repo.syncHistory(_local);
      expect(repo.historyFailed(_local), isTrue);
      expect(await db.messages(_local), isEmpty);
      wire.response['messages'] = [_message(6)];
      await repo.syncHistory(_local);
      expect(repo.historyFailed(_local), isFalse);
      expect((await db.messages(_local)).single.id, 8006);
    },
  );

  test(
    'a repeated boundary stops paging without duplicating messages',
    () async {
      await start();
      await repo.syncHistory(_local, count: 3);
      wire.response['messages'] = [_message(4)];
      await repo.loadOlder(_local, count: 3);
      await repo.loadOlder(_local, count: 3);
      expect(wire.history, [window(6), window(4)]);
      expect(repo.hasEarlier(_local), isFalse);
      expect(await db.messages(_local), hasLength(3));
    },
  );

  test(
    'a hidden dialog cannot be refilled by a late history response',
    () async {
      await start();
      final gate = Completer<void Function()>();
      wire.holdNextHistory = gate;
      final pending = repo.syncHistory(_local, count: 3);
      final release = await gate.future.timeout(const Duration(seconds: 3));
      await db.hideServerChat(_server);
      release();
      await pending;
      expect(await db.messages(_local), isEmpty);
    },
  );

  test('a profile change before the history reply prevents writes', () async {
    await start();
    final gate = Completer<void Function()>();
    wire.holdNextHistory = gate;
    final pending = repo.syncHistory(_local, count: 3);
    final release = await gate.future.timeout(const Duration(seconds: 3));
    await storage.writeMyUserId(_owner + 1);
    release();
    await pending;
    expect(await db.messages(_local), isEmpty);
  });

  test(
    'invalid, removed and foreign records do not obscure valid rows',
    () async {
      await start();
      wire.response['messages'] = [
        _message(6),
        {..._message(5), 'deleted': true},
        {..._message(4), 'removed': true},
        {..._message(3), 'status': 'REMOVED'},
        {..._message(2), 'chatId': _server + 1},
        {..._message(1), 'id': 0},
        {..._message(1), 'time': 'bad'},
        _message(1)..remove('time'),
        _message(1)..remove('id'),
        _message(0),
      ];
      await repo.syncHistory(_local, count: 10);
      expect((await db.messages(_local)).map((m) => m.id), [8000, 8006]);
    },
  );
}
