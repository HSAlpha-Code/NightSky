import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'models.dart';
import 'image_disk_cache.dart';

/// Answer to a conditional GET: [json] is null when the server said 304 (unchanged).
class ConditionalJson {
  const ConditionalJson(this.json, this.etag);

  final Map<String, dynamic>? json;
  final String? etag;
}

/// Thin client for the Django backend.
class ApiClient {
  ApiClient(String baseUrl, {Dio? dio, ImageDiskCache? imageCache})
      : _cache = imageCache ?? ImageDiskCache.shared,
        _server = normaliseBaseUrl(baseUrl),
        _dio = dio ??
            Dio(BaseOptions(
              baseUrl: normaliseBaseUrl(baseUrl),
              connectTimeout: const Duration(seconds: 10),
              sendTimeout: const Duration(seconds: 60),
              // Plate solving plus provider fallbacks can take a while on the server.
              receiveTimeout: const Duration(seconds: 90),
            ));

  final Dio _dio;
  final ImageDiskCache _cache;
  final String _server;

  /// "http://host:8000", ".../", ".../api" and ".../api/" all become "http://host:8000/api".
  static String normaliseBaseUrl(String url) {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u.endsWith('/api') ? u : '$u/api';
  }

  Future<ProviderCatalog> getProviders() => _guard(() async {
        final key = jsonEncode(['providers-v2', _server]);
        final cached = await _readJson(key);
        final savedAt = cached?['saved_at'] as int? ?? 0;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (cached != null && now - savedAt < const Duration(days: 1).inMilliseconds) {
          return ProviderCatalog.fromJson(cached);
        }
        try {
          final resp = await _dio.get<Map<String, dynamic>>('/providers');
          final catalog = ProviderCatalog.fromJson(resp.data!);
          await _writeJson(key, {...resp.data!, 'saved_at': now});
          return catalog;
        } on DioException {
          if (cached != null) return ProviderCatalog.fromJson(cached);
          rethrow;
        }
      });

  Future<Map<String, dynamic>?> _readJson(String key) async {
    final bytes = await _cache.read(key);
    if (bytes == null) return null;
    try {
      return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } catch (_) {
      await _cache.remove(key);
      return null;
    }
  }

  Future<void> _writeJson(String key, Map<String, dynamic> value) =>
      _cache.write(key, utf8.encode(jsonEncode(value)));

  Future<SolveResult> solve(Uint8List jpeg, CaptureMetadata meta) => _guard(() async {
        final form = FormData.fromMap({
          'image': MultipartFile.fromBytes(jpeg,
              filename: 'sky.jpg', contentType: DioMediaType('image', 'jpeg')),
          'metadata': jsonEncode(meta.toJson()),
        });
        final resp = await _dio.post<Map<String, dynamic>>('/solve', data: form);
        return SolveResult.fromJson(resp.data!);
      });

  Future<SkyImage> skyImage({
    required SolveResult pointing,
    required String? providerKey,
    required int width,
    required int height,
    CancelToken? cancelToken,
  }) =>
      _guard(() async {
        String cacheKey(String? provider) => jsonEncode([
          'field-v1', _server, provider, pointing.ra, pointing.dec, pointing.fov,
          pointing.rotation, width, height,
        ]);
        final key = cacheKey(providerKey);
        final cached = await _readJson(key);
        if (cached != null) {
          try {
            return _decodeField(cached);
          } catch (_) {
            await _cache.remove(key);
          }
        }
        final resp = await _dio.post<List<int>>(
          '/sky-image',
          data: {
            'ra': pointing.ra,
            'dec': pointing.dec,
            'fov': pointing.fov,
            'rotation': pointing.rotation,
            'width': width,
            'height': height,
            if (providerKey != null) 'provider': providerKey,
          },
          options: Options(responseType: ResponseType.bytes),
          cancelToken: cancelToken,
        );
        final h = resp.headers;
        final actualKey = h.value('x-provider') ?? providerKey ?? '';
        final data = {
          'bytes': base64Encode(resp.data!),
          'provider': actualKey,
          'name': h.value('x-provider-name') ?? '',
          'credit': h.value('x-credit') ?? '',
          'fallback': h.value('x-fallback-used') == 'true',
          'reason': h.value('x-fallback-reason'),
          'message': h.value('x-fallback-message'),
        };
        final image = _decodeField(data);
        // A temporary outage must not pin the replacement under the requested key.
        if (!image.fallbackUsed ||
            (image.fallbackReason == 'NO_COVERAGE' && actualKey == 'unwise')) {
          await _writeJson(key, data);
        }
        if (actualKey.isNotEmpty && actualKey != providerKey) {
          await _writeJson(cacheKey(actualKey), {...data, 'fallback': false, 'reason': null, 'message': null});
        }
        return image;
      });

  SkyImage _decodeField(Map<String, dynamic> j) => SkyImage(
        bytes: base64Decode(j['bytes'] as String),
        providerKey: j['provider'] as String,
        providerName: j['name'] as String,
        credit: j['credit'] as String,
        fallbackUsed: j['fallback'] as bool,
        fallbackReason: j['reason'] as String?,
        fallbackMessage: j['message'] as String?,
      );

  /// Markers for the field. [aspect] = image height / width.
  Future<LandmarkField> landmarks(SolveResult pointing,
          {required double aspect, CancelToken? cancelToken}) =>
      _guard(() async {
        final resp = await _dio.get<Map<String, dynamic>>('/landmarks',
            queryParameters: {
              'ra': pointing.ra,
              'dec': pointing.dec,
              'fov': pointing.fov,
              'rotation': pointing.rotation,
              'aspect': aspect,
            },
            cancelToken: cancelToken);
        return LandmarkField.fromJson(resp.data!);
      });

  /// [view]: "auto" (best available), "jwst", "hst" or "survey".
  Future<LandmarkDetail> landmarkDetail(String id,
          {String? providerKey, String view = 'auto', CancelToken? cancelToken}) =>
      _guard(() async {
        final key = jsonEncode(['detail-v2', _server, id, view, providerKey]);
        final cached = await _cache.read(key);
        if (cached != null) {
          try {
            return _decodeDetail(jsonDecode(utf8.decode(cached)) as Map<String, dynamic>);
          } catch (_) {
            await _cache.remove(key);
          }
        }
        final resp = await _dio.get<Map<String, dynamic>>(
          '/landmark-detail',
          queryParameters: {
            'id': id,
            'view': view,
            if (providerKey != null) 'provider': providerKey,
          },
          // Stitching a Hubble/Webb mosaic the first time can take a minute.
          options: Options(receiveTimeout: const Duration(seconds: 150)),
          cancelToken: cancelToken,
        );
        final j = resp.data!;
        final detail = _decodeDetail(j);
        await _cache.write(key, utf8.encode(jsonEncode(j)));
        // Reuse auto's result when the screen switches to its resolved source.
        if (view == 'auto') {
          await _cache.write(
            jsonEncode(['detail-v2', _server, id, detail.imageSource, detail.surveyKey ?? providerKey]),
            utf8.encode(jsonEncode(j)),
          );
        }
        return detail;
      });

  LandmarkDetail _decodeDetail(Map<String, dynamic> j) => LandmarkDetail(
        image: base64Decode(j['image_jpeg_base64'] as String),
        imageSource: (j['image_source'] ?? '') as String,
        credit: (j['credit'] ?? '') as String,
        surveyKey: j['survey_key'] as String?,
        caption: (j['caption'] ?? '') as String,
        fovDeg: (j['fov'] as num?)?.toDouble(),
        availableViews: (j['available_views'] as List?)?.map((e) => e as String).toList(),
      );

  /// `GET /api/curated/index/`: bodies that have curated highlights. Pass the stored [etag]
  /// to avoid downloading an unchanged index.
  Future<ConditionalJson> curatedIndex({String? etag}) => _conditional('/curated/index/', etag);

  /// `GET /api/curated/<id>/`: the highlights (image URLs, captions, credit) of one body.
  Future<ConditionalJson> curatedBody(String bodyId, {String? etag}) =>
      _conditional('/curated/${Uri.encodeComponent(bodyId)}/', etag);

  Future<ConditionalJson> _conditional(String path, String? etag) => _guard(() async {
        final resp = await _dio.get<Map<String, dynamic>>(
          path,
          options: Options(
            headers: {if (etag != null) 'If-None-Match': etag},
            validateStatus: (s) => s == 200 || s == 304,
          ),
        );
        if (resp.statusCode == 304) return ConditionalJson(null, etag);
        return ConditionalJson(resp.data, resp.headers.value('etag'));
      });

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on DioException catch (e) {
      throw toApiException(e);
    }
  }
}

/// Map a dio error to a user-facing [ApiException].
ApiException toApiException(DioException e) {
  switch (e.type) {
    case DioExceptionType.cancel:
      return const ApiException('CANCELLED', 'Cancelled.');
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.connectionError:
      return const ApiException('NETWORK',
          'Cannot reach the server. Check your connection and the server address in Settings.');
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
      return const ApiException('TIMEOUT', 'The server took too long to answer. Please try again.');
    default:
      break;
  }
  final error = _errorBody(e.response?.data);
  if (error != null) {
    return ApiException(error['code']?.toString() ?? 'ERROR',
        error['message']?.toString() ?? 'Something went wrong.');
  }
  final status = e.response?.statusCode;
  return ApiException('HTTP_${status ?? 0}',
      status == null ? 'Network error. Please try again.' : 'Server error ($status).');
}

Map<String, dynamic>? _errorBody(Object? data) {
  try {
    Object? decoded = data;
    if (data is List<int>) decoded = jsonDecode(utf8.decode(data));
    if (data is String) decoded = jsonDecode(data);
    if (decoded is Map && decoded['error'] is Map) {
      return Map<String, dynamic>.from(decoded['error'] as Map);
    }
  } catch (_) {
    // Not a JSON error body.
  }
  return null;
}
