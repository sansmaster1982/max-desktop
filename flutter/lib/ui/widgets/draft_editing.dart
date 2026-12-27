import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';

/// Preserve caret gestures and selection handles in a protected draft, while
/// keeping its contents out of clipboard and external lookup menu actions.
Widget privateDraftToolbar(BuildContext context, EditableTextState editor) {
  final items =
      editor.contextMenuButtonItems
          .where(
            (item) =>
                item.type == ContextMenuButtonType.selectAll ||
                item.type == ContextMenuButtonType.paste,
          )
          .toList();
  if (items.isEmpty) return const SizedBox.shrink();
  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: editor.contextMenuAnchors,
    buttonItems: items,
  );
}

Widget draftToolbar(BuildContext context, EditableTextState editor) =>
    AdaptiveTextSelectionToolbar.editableText(editableTextState: editor);

class DraftEditing extends StatefulWidget {
  const DraftEditing({
    super.key,
    required this.protected,
    required this.builder,
  });
  final bool protected;
  final Widget Function(VoidCallback? onTap) builder;

  @override
  State<DraftEditing> createState() => _DraftEditingState();
}

class _DraftEditingState extends State<DraftEditing> {
  Offset? _touch;

  // Flutter on iOS normally snaps a touch to the closest word boundary.
  // Use its own glyph hit testing after a recognized single tap. Neither
  // drag nor long-press events should be converted into caret movements.
  void _placeCaret() {
    final point = _touch;
    _touch = null;
    if (point == null) return;
    void visit(Element element) {
      if (element is StatefulElement && element.state is EditableTextState) {
        final editor = element.state as EditableTextState;
        if (editor.textEditingValue.selection.isCollapsed) {
          editor.renderEditable.selectPositionAt(
            from: point,
            cause: SelectionChangedCause.tap,
          );
        }
        return;
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
  }

  @override
  Widget build(BuildContext context) {
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    return Actions(
      actions: {
        if (widget.protected)
          CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
            onInvoke: (_) => null,
          ),
      },
      child: Listener(
        onPointerDown:
            ios
                ? (event) {
                  _touch =
                      event.kind == PointerDeviceKind.touch
                          ? event.position
                          : null;
                }
                : null,
        child: widget.builder(ios ? _placeCaret : null),
      ),
    );
  }
}
