import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../core/attachment_uri.dart';

/// No disk cache or redirects. Keep the signed URL inside the active account.
final _portrait = FutureProvider.autoDispose.family<Uint8List?, Uri>((
  ref,
  uri,
) async {
  const limit = 2 * 1024 * 1024;
  final client = http.Client();
  ref.onDispose(client.close);
  try {
    final response = await client
        .send(http.Request('GET', uri)..followRedirects = false)
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200 || (response.contentLength ?? 0) > limit) {
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final data in response.stream.timeout(
      const Duration(seconds: 8),
    )) {
      if (bytes.length + data.length > limit) return null;
      bytes.add(data);
    }
    return bytes.isEmpty ? null : bytes.takeBytes();
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
});

class MaxAvatar extends ConsumerWidget {
  const MaxAvatar({
    super.key,
    required this.name,
    this.saved = false,
    this.url,
    this.radius = 28,
    this.seed,
  });
  final String name;
  final bool saved;
  final String? url;
  final double radius;
  final int? seed;

  static const _tones = [
    [0xff49bdff, 0xff2575df],
    [0xfffa9d66, 0xffea545d],
    [0xff6ddabd, 0xff0a9788],
    [0xffc689f2, 0xff8746cf],
    [0xfffa91bf, 0xffdb448d],
    [0xff9aabff, 0xff515ada],
    [0xff6ed093, 0xff36a052],
    [0xffffbd55, 0xfff18138],
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (saved) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: Theme.of(context).colorScheme.primary,
        child: Icon(
          Icons.bookmark_border_rounded,
          color: Colors.white,
          size: radius * 1.15,
        ),
      );
    }
    final parts =
        name.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    final initials =
        parts.isEmpty
            ? '?'
            : (parts.first.characters.first +
                    (parts.length > 1 ? parts.last.characters.first : ''))
                .toUpperCase();
    final colors = _tones[(seed ?? name.hashCode) % _tones.length];
    final uri = trustedAttachmentUri(url);
    final photo = uri == null ? null : ref.watch(_portrait(uri)).valueOrNull;
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors.map(Color.new).toList(),
        ),
      ),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            initials,
            style: TextStyle(
              color: Colors.white,
              fontSize: radius * .73,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: radius * 2,
        child: ClipOval(
          child:
              photo == null
                  ? fallback
                  : Image.memory(
                    photo,
                    fit: BoxFit.cover,
                    cacheWidth: 256,
                    cacheHeight: 256,
                    errorBuilder: (_, __, ___) => fallback,
                  ),
        ),
      ),
    );
  }
}

/// Compact header button with a full-sized touch target.
class MaxAction extends StatelessWidget {
  const MaxAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.primary = false,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Container(
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color:
              primary
                  ? scheme.primary
                  : dark
                  ? const Color(0xff424454)
                  : const Color(0xffedf0f5),
        ),
        child: Icon(
          icon,
          size: primary ? 24 : 20,
          color:
              onPressed == null
                  ? Theme.of(context).disabledColor
                  : primary || dark
                  ? Colors.white
                  : scheme.onSurface,
        ),
      ),
    );
  }
}
