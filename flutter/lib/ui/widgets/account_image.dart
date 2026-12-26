import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../core/attachment_uri.dart';
import '../../state/providers.dart';

// Clearing Flutter's memory cache on switch doesn't clear the disk cache.
// Use the entire URL, including its signature, without putting it in the key.
String? accountImageKey(int? owner, String url) {
  if (owner == null || owner <= 0 || trustedAttachmentUri(url) == null) {
    return null;
  }
  return sha256.convert(utf8.encode('maxim-image-v1/$owner/$url')).toString();
}

// CacheManager stores and logs its URL argument. Use only the opaque cache
// key there. Pass the signed URI as transient metadata for our FileService.
final class AccountImageFiles extends FileService {
  AccountImageFiles({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const _source = ':image-source';
  static Map<String, String> source(String url) => {_source: url};

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    final uri = trustedAttachmentUri(headers?[_source]);
    if (uri == null) throw const HttpException('Invalid image source');
    // Only revalidation goes on the wire. Never forward the metadata map.
    final request = http.Request('GET', uri)..followRedirects = false;
    final tag = headers?[HttpHeaders.ifNoneMatchHeader];
    if (tag != null) request.headers[HttpHeaders.ifNoneMatchHeader] = tag;

    final http.StreamedResponse response;
    try {
      response = await _client.send(request);
      if (response.statusCode == HttpStatus.ok ||
          response.statusCode == HttpStatus.accepted) {
        return _ImageResponse(response);
      }
      await response.stream.listen(null).cancel();
    } on Exception {
      // HTTP exceptions can include the signed URI.
      throw const HttpException('Image request failed');
    }
    if (response.statusCode != HttpStatus.notModified) {
      throw HttpExceptionWithStatus(response.statusCode, 'Image unavailable');
    }
    return _ImageResponse(response);
  }
}

final class _ImageResponse extends HttpGetResponse {
  _ImageResponse(super.response);

  @override
  Stream<List<int>> get content => super.content.handleError((Object _) {
    throw const HttpException('Image download failed');
  });
}

class AccountImage extends ConsumerWidget {
  const AccountImage({
    super.key,
    required this.imageUrl,
    required this.fit,
    required this.placeholder,
    required this.error,
    this.width,
    this.height,
  });

  final String imageUrl;
  final BoxFit fit;
  final Widget placeholder;
  final Widget error;
  final double? width;
  final double? height;

  static final _cache = CacheManager(
    Config('maximAccountImagesV1', fileService: AccountImageFiles()),
  );

  /// Use the same account-scoped download as the full-size viewer. Never
  /// pass a signed URL as the cache key, including when exporting an image.
  static Future<File> original(int owner, String url) async {
    final key = accountImageKey(owner, url);
    if (key == null) throw const HttpException('Invalid image source');
    return _cache.getSingleFile(key, headers: AccountImageFiles.source(url));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final owner = ref.watch(maxClientProvider).myProfileId;
    final id = accountImageKey(owner, imageUrl);
    if (id == null) return error;
    return CachedNetworkImage(
      key: ValueKey(id),
      cacheManager: _cache,
      cacheKey: id,
      imageUrl: id,
      httpHeaders: AccountImageFiles.source(imageUrl),
      width: width,
      height: height,
      fit: fit,
      placeholder: (_, __) => placeholder,
      errorWidget: (_, __, ___) => error,
    );
  }
}
