import 'dart:async';
import 'package:flutter/foundation.dart';

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:record/record.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/local/secure_storage.dart' show DesktopDraft;
import '../../data/max/models/upload_input.dart';
import '../../state/dark_chat.dart';
import 'attach_picker.dart';
import 'draft_editing.dart';
import 'voice_recorder_panel.dart';
import 'windows_chat_attachments.dart';

class ChatInput extends StatefulWidget {
  const ChatInput({
    super.key,
    required this.onSend,
    this.onAttach,
    this.onTypingChanged,
    this.onProtectedDraftChanged,
    this.onVoiceStart,
    this.protected = false,
    this.sendOnEnter = false,
    this.desktopDraft,
    this.focusNode,
    this.enabled = true,
    this.createRecorder = AudioRecorder.new,
  });
  final Future<void> Function(String text) onSend;
  final VoidCallback? onVoiceStart;
  final bool protected;
  final bool sendOnEnter;
  final DesktopDraft? desktopDraft;
  final FocusNode? focusNode;
  final bool enabled;
  final AudioRecorder Function() createRecorder;

  /// Колбэк после выбора пользователем файлов через [AttachPicker].
  /// Если null — кнопка вложений неактивна.
  final Future<void> Function(List<UploadInput> inputs)? onAttach;

  /// Колбэк, через который виджет сигналит наверх о статусе «печатает».
  /// Дергается с дебаунсом: true при первом вводе, потом каждые 4 секунды,
  /// false когда поле опустошается.
  final void Function(bool active)? onTypingChanged;

  /// Local only, with no contents. A send takes ownership of the preparation.
  final ValueChanged<bool>? onProtectedDraftChanged;

  @override
  State<ChatInput> createState() => _ChatInputState();
}

class _ChatInputState extends State<ChatInput> {
  static const _repeatInterval = Duration(seconds: 4);
  static const _holdThreshold = Duration(milliseconds: 350);

  final _ctrl = TextEditingController();
  bool _busy = false;
  int _pendingTexts = 0;
  final _unsent = <TextEditingValue>[];
  bool _typing = false;
  bool _hasText = false;
  bool _clearingForSend = false;
  bool _recording = false;
  final _voiceGesture = ValueNotifier(VoiceGesture.handsFree);
  PointerDownEvent? _voiceDown;
  Timer? _holdTimer;
  Timer? _typingTimer;

  @override
  void initState() {
    super.initState();
    if (!widget.protected && widget.desktopDraft != null) {
      _ctrl.text = widget.desktopDraft!.text;
      _hasText = _ctrl.text.trim().isNotEmpty;
    }
    _ctrl.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onTextChanged);
    if (widget.protected && _hasText) {
      widget.onProtectedDraftChanged?.call(false);
    }
    _forgetPointer();
    _voiceGesture.dispose();
    _typingTimer?.cancel();
    if (_typing) {
      widget.onTypingChanged?.call(false);
    }
    _ctrl.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (!widget.protected) widget.desktopDraft?.text = _ctrl.text;
    final hasText = _ctrl.text.trim().isNotEmpty;
    if (_hasText != hasText) {
      setState(() => _hasText = hasText);
      if (widget.protected && widget.enabled && !_clearingForSend) {
        widget.onProtectedDraftChanged?.call(hasText);
      }
    }
    if (widget.protected || !widget.enabled || widget.onTypingChanged == null) {
      return;
    }
    if (hasText) {
      if (!_typing) {
        _typing = true;
        widget.onTypingChanged?.call(true);
        _typingTimer?.cancel();
        _typingTimer = Timer.periodic(_repeatInterval, (_) {
          if (_typing) widget.onTypingChanged?.call(true);
        });
      }
    } else if (_typing) {
      _stopTyping();
    }
  }

  void _stopTyping() {
    _typingTimer?.cancel();
    _typingTimer = null;
    if (_typing) {
      _typing = false;
      widget.onTypingChanged?.call(false);
    }
  }

  Future<void> _send() async {
    final original = _ctrl.value.copyWith(composing: TextRange.empty);
    final text = original.text.trim();
    if (text.isEmpty || _busy || !widget.enabled || _recording) return;
    final protected = widget.protected;
    final draft = protected ? null : widget.desktopDraft;
    // Snapshot on tap. The chat serializes delivery; a completed request
    // must never clear the next draft, even when the text is identical.
    setState(() => _pendingTexts++);
    _clearingForSend = true;
    try {
      _ctrl.clear();
    } finally {
      _clearingForSend = false;
    }
    try {
      await widget.onSend(text);
      if (draft != null) await draft.settled;
    } catch (e) {
      if (!mounted || !widget.enabled || widget.protected != protected) return;
      if (_ctrl.text.isEmpty) {
        _ctrl.value = original;
      } else {
        _unsent.add(original);
      }
      _error(e);
    } finally {
      if (mounted) setState(() => _pendingTexts--);
    }
  }

  void _restoreUnsent() {
    if (_unsent.isEmpty || !widget.enabled || _busy) return;
    final value = _unsent.removeAt(0);
    if (_ctrl.text.isNotEmpty) {
      _unsent.add(_ctrl.value.copyWith(composing: TextRange.empty));
    }
    setState(() => _ctrl.value = value);
    widget.focusNode?.requestFocus();
  }

  Future<void> _attach({
    bool camera = false,
    List<XFile>? dropped,
    ClipboardImageInput? confirmed,
  }) async {
    final send = widget.onAttach;
    if (_busy ||
        _pendingTexts > 0 ||
        _recording ||
        send == null ||
        !widget.enabled ||
        (confirmed != null && widget.protected != confirmed.protected)) {
      return;
    }
    final protected = widget.protected;
    FocusScope.of(context).unfocus();
    _stopTyping();
    setState(() => _busy = true);
    try {
      final inputs =
          confirmed != null
              ? <UploadInput>[confirmed]
              : await AttachPicker.show(
                context,
                protected: protected,
                camera: camera,
                dropped: dropped,
              );
      if (mounted &&
          widget.enabled &&
          widget.onAttach != null &&
          widget.protected == protected &&
          inputs.isNotEmpty) {
        await send(inputs);
      }
    } catch (e) {
      _error(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _emoji() async {
    const symbols =
        '😀 😂 🥰 😉 😊 😍 😘 😎 😅 🤔 😏 😢 😭 🙈 😮 😡 '
        '👍 👎 👏 🙏 👌 🤝 👋 💪 ❤️ 💔 🔥 🎉 💯 ☀️ 🌷 ✅';
    final symbol = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder:
          (sheet) => SafeArea(
            top: false,
            child: GridView.count(
              shrinkWrap: true,
              crossAxisCount: (MediaQuery.sizeOf(sheet).width ~/ 48).clamp(
                4,
                8,
              ),
              children: [
                for (final emoji in symbols.split(' '))
                  InkWell(
                    onTap: () => Navigator.pop(sheet, emoji),
                    child: Center(
                      child: Text(emoji, style: const TextStyle(fontSize: 26)),
                    ),
                  ),
              ],
            ),
          ),
    );
    if (!mounted || !widget.enabled || symbol == null) return;
    _replaceSelection(symbol);
  }

  void _replaceSelection(String symbol) {
    final selection = _ctrl.selection;
    final start = selection.isValid ? selection.start : _ctrl.text.length;
    final end = selection.isValid ? selection.end : start;
    _ctrl.value = TextEditingValue(
      text: _ctrl.text.replaceRange(start, end, symbol),
      selection: TextSelection.collapsed(offset: start + symbol.length),
    );
  }

  @override
  void didUpdateWidget(ChatInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || widget.protected != oldWidget.protected) {
      _unsent.clear();
    }
    if (widget.protected || !widget.enabled || widget.onTypingChanged == null) {
      _typingTimer?.cancel();
      _typingTimer = null;
      _typing = false;
    }
    if (!widget.enabled ||
        widget.onAttach == null ||
        widget.protected != oldWidget.protected) {
      _forgetPointer();
      _recording = false;
    }
  }

  void _forgetPointer() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _voiceDown = null;
  }

  void _voice([PointerDownEvent? event]) {
    if (_busy ||
        _recording ||
        (event != null && event.buttons != kPrimaryButton) ||
        widget.onAttach == null ||
        !widget.enabled ||
        _hasText) {
      return;
    }
    FocusScope.of(context).unfocus();
    widget.onVoiceStart?.call();
    _voiceDown = event;
    _voiceGesture.value =
        event == null ? VoiceGesture.handsFree : VoiceGesture.pressed;
    if (event != null) {
      _holdTimer = Timer(_holdThreshold, () => _holdTimer = null);
    }
    setState(() => _recording = true);
  }

  // The mic itself goes away on press. Its ancestor stays in the original
  // hit-test path, even when the finger drifts outside of the input bar.
  void _voicePointer(PointerEvent event) {
    final down = _voiceDown;
    if (down == null || event.pointer != down.pointer) return;
    final delta = event.position - down.position;
    if (event is PointerCancelEvent || delta.dx <= -64) {
      _forgetPointer();
      _voiceGesture.value = VoiceGesture.cancel;
    } else if (event is PointerUpEvent) {
      final held =
          _holdTimer == null ||
          event.timeStamp - down.timeStamp >= _holdThreshold;
      _forgetPointer();
      _voiceGesture.value =
          held ? VoiceGesture.release : VoiceGesture.handsFree;
    }
  }

  Future<void> _finishVoice(VoiceInput? clip) async {
    if (!mounted || !_recording) {
      clip?.bytes.fillRange(0, clip.bytes.length, 0);
      return;
    }
    _forgetPointer();
    setState(() => _recording = false);
    if (clip == null) return;
    final send = widget.onAttach;
    setState(() => _busy = true);
    try {
      if (send != null &&
          widget.enabled &&
          widget.protected == clip.protected) {
        await send([clip]);
      }
    } catch (error) {
      _error(error);
    } finally {
      clip.bytes.fillRange(0, clip.bytes.length, 0);
      if (mounted) setState(() => _busy = false);
    }
  }

  void _error(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          error is DarkChatError
              ? error.message
              : uiText("Не удалось отправить сообщение."),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final voice =
        !_hasText &&
        _pendingTexts == 0 &&
        widget.onAttach != null &&
        widget.enabled;
    final scheme = Theme.of(context).colorScheme;
    final editor = Material(
      color: scheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(2, 6, 8, 6),
          child: Listener(
            onPointerMove: _voicePointer,
            onPointerUp: _voicePointer,
            onPointerCancel: _voicePointer,
            child:
                _recording
                    ? VoiceRecorderPanel(
                      protected: widget.protected,
                      gesture: _voiceGesture,
                      createRecorder: widget.createRecorder,
                      onDone: _finishVoice,
                    )
                    : _composer(voice, scheme),
          ),
        ),
      ),
    );
    if (defaultTargetPlatform != TargetPlatform.windows) return editor;
    return WindowsChatAttachments(
      enabled:
          widget.enabled &&
          !_busy &&
          _pendingTexts == 0 &&
          !_recording &&
          widget.onAttach != null,
      protected: widget.protected,
      onFiles: (files) => _attach(dropped: files),
      onPhoto: (image) => _attach(confirmed: image),
      child: editor,
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    if ((event.logicalKey != LogicalKeyboardKey.enter &&
            event.logicalKey != LogicalKeyboardKey.numpadEnter) ||
        (keyboard.isControlPressed && !windows) ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        !_ctrl.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (keyboard.isShiftPressed) {
      if (!windows || keyboard.isControlPressed) return KeyEventResult.ignored;
      if (event is KeyDownEvent && widget.enabled && !_busy && !_recording) {
        _replaceSelection('\n');
      }
      return KeyEventResult.handled;
    }
    if (!widget.sendOnEnter && !keyboard.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) unawaited(_send());
    return KeyEventResult.handled;
  }

  Widget _composer(bool voice, ColorScheme scheme) {
    final canAttach =
        widget.onAttach != null &&
        !_busy &&
        _pendingTexts == 0 &&
        widget.enabled;
    final waiting = _pendingTexts > 0 && !_hasText;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (widget.enabled && _unsent.isNotEmpty)
          IconButton(
            onPressed: _busy ? null : _restoreUnsent,
            color: scheme.error,
            icon: Badge.count(
              count: _unsent.length,
              child: const Icon(Icons.restore),
            ),
            tooltip: uiText("Вернуть неотправленный текст"),
          )
        else if (widget.enabled)
          IconButton(
            onPressed: _busy ? null : _emoji,
            color: scheme.onSurfaceVariant,
            icon: const Icon(Icons.emoji_emotions_outlined, size: 27),
            tooltip: uiText("Эмодзи"),
          ),
        Expanded(
          child: Focus(
            canRequestFocus: false,
            onKeyEvent: _onKey,
            child: DraftEditing(
              protected: widget.protected,
              builder:
                  (onTap) => TextField(
                    onTap: onTap,
                    controller: _ctrl,
                    focusNode: widget.focusNode,
                    enabled: widget.enabled,
                    enableIMEPersonalizedLearning: !widget.protected,
                    enableSuggestions: !widget.protected,
                    autocorrect: !widget.protected,
                    contextMenuBuilder:
                        widget.protected ? privateDraftToolbar : draftToolbar,
                    minLines: 1,
                    maxLines: 5,
                    style: TextStyle(
                      fontSize: 16,
                      height: 1.32,
                      color: scheme.onSurface,
                    ),
                    // On Windows the physical shortcut is handled above.
                    // Keep unhandled keys (including IME confirmation) local.
                    textInputAction:
                        widget.sendOnEnter &&
                                defaultTargetPlatform != TargetPlatform.windows
                            ? TextInputAction.send
                            : TextInputAction.newline,
                    onEditingComplete:
                        widget.sendOnEnter ? _ctrl.clearComposing : null,
                    onSubmitted: widget.sendOnEnter ? (_) => _send() : null,
                    decoration: InputDecoration(
                      filled: false,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      hintStyle: TextStyle(
                        fontSize: 17,
                        color: scheme.onSurfaceVariant,
                      ),
                      hintText:
                          !widget.enabled
                              ? uiText("Отправка заблокирована")
                              : widget.protected
                              ? uiText("Зашифрованное сообщение")
                              : uiText("Сообщение"),
                      hintMaxLines: 1,
                    ),
                  ),
            ),
          ),
        ),
        IconButton(
          onPressed: canAttach ? _attach : null,
          color: scheme.onSurfaceVariant,
          icon: const Icon(Icons.attach_file_rounded, size: 27),
          tooltip:
              widget.protected
                  ? uiText("Зашифровать файл без подписи")
                  : uiText("Прикрепить"),
        ),
        if (voice && defaultTargetPlatform != TargetPlatform.windows)
          IconButton(
            onPressed: canAttach ? () => _attach(camera: true) : null,
            color: scheme.onSurfaceVariant,
            icon: const Icon(Icons.camera_alt_outlined, size: 27),
            tooltip: uiText("Снять фото"),
          ),
        Listener(
          onPointerDown: voice && !_busy ? _voice : null,
          child: FilledButton(
            onPressed:
                _busy || waiting || !widget.enabled
                    ? null
                    : voice
                    ? () => _voice()
                    : _send,
            style: FilledButton.styleFrom(
              shape: const CircleBorder(),
              minimumSize: const Size.square(48),
              padding: const EdgeInsets.all(10),
              foregroundColor: voice ? scheme.onSurfaceVariant : Colors.white,
              backgroundColor: voice ? Colors.transparent : scheme.primary,
            ),
            child:
                (_busy || waiting) && ModalRoute.isCurrentOf(context) == true
                    ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                    : voice
                    ? Tooltip(
                      message: uiText("Голосовое сообщение"),
                      triggerMode: TooltipTriggerMode.manual,
                      child: Icon(Icons.mic_none_rounded, size: 28),
                    )
                    : Icon(
                      widget.protected ? Icons.lock : Icons.send,
                      semanticLabel:
                          widget.protected
                              ? uiText("Зашифровать и отправить")
                              : uiText("Отправить"),
                    ),
          ),
        ),
      ],
    );
  }
}
