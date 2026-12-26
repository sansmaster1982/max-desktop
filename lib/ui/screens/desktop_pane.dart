import 'package:flutter/material.dart';

class DesktopPane extends InheritedWidget {
  const DesktopPane({
    super.key,
    required this.selectedChat,
    required this.filter,
    required this.searchRequest,
    required this.selectChat,
    required this.selectFilter,
    required this.newChat,
    required super.child,
  });

  final int? selectedChat;
  final String filter;
  final int searchRequest;
  final void Function(int id, String? title) selectChat;
  final ValueChanged<String> selectFilter;
  final VoidCallback newChat;

  static DesktopPane? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DesktopPane>();

  @override
  bool updateShouldNotify(DesktopPane oldWidget) =>
      selectedChat != oldWidget.selectedChat ||
      filter != oldWidget.filter ||
      searchRequest != oldWidget.searchRequest;
}
