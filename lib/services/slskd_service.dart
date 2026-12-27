import 'dart:async';
import 'dart:convert';

import 'package:finamp/services/finamp_user_helper.dart';
import 'package:get_it/get_it.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;

class SlskdRemoteFile {
  const SlskdRemoteFile({
    required this.username,
    required this.filename,
    required this.size,
    this.bitRate,
    this.sampleRate,
    this.lengthSeconds,
  });

  final String username;
  final String filename;
  final int size;
  final int? bitRate;
  final int? sampleRate;
  final int? lengthSeconds;

  String get displayName {
    final name = filename.split(RegExp(r'[/\\]')).last;
    return name.isEmpty ? filename : name;
  }

  String get key => '$username\u0000$filename';

  factory SlskdRemoteFile.fromJson(String username, Map<String, dynamic> json) {
    return SlskdRemoteFile(
      username: username,
      filename: json['filename'] as String? ?? '',
      size: (json['size'] as num?)?.toInt() ?? 0,
      bitRate: (json['bitRate'] as num?)?.toInt(),
      sampleRate: (json['sampleRate'] as num?)?.toInt(),
      lengthSeconds: (json['length'] as num?)?.toInt(),
    );
  }
}

class SlskdDownload {
  const SlskdDownload({
    required this.id,
    required this.username,
    required this.filename,
    required this.size,
    required this.state,
    required this.bytesTransferred,
    required this.approved,
  });

  final String id;
  final String username;
  final String filename;
  final int size;
  final String state;
  final int bytesTransferred;
  final bool approved;

  bool get succeeded => state == 'Completed, Succeeded';

  factory SlskdDownload.fromJson(Map<String, dynamic> json) {
    return SlskdDownload(
      id: json['id'] as String? ?? '',
      username: json['username'] as String? ?? '',
      filename: json['filename'] as String? ?? '',
      size: (json['size'] as num?)?.toInt() ?? 0,
      state: json['state'] as String? ?? 'Unknown',
      bytesTransferred: (json['bytesTransferred'] as num?)?.toInt() ?? 0,
      approved: json['approved'] as bool? ?? false,
    );
  }
}

class SlskdService {
  SlskdService._();

  static final SlskdService instance = SlskdService._();
  static const String boxName = 'SlskdConnection';

  final http.Client _client = http.Client();

  Box<String> get _box => Hive.box<String>(boxName);
  String get serverUrl => (_box.get('serverUrl') ?? '').trim().replaceAll(RegExp(r'/+$'), '');
  String? get _token => _box.get('token');
  bool get isConnected => serverUrl.isNotEmpty && (_token?.isNotEmpty ?? false);

  Future<void> connect({required String serverUrl, required String username, required String password}) async {
    final normalizedUrl = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalizedUrl);
    if (uri == null || !{'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) {
      throw const FormatException('Enter a valid slskd server URL.');
    }

    final response = await _client.post(
      uri.replace(path: '/api/v0/session'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'username': username, 'password': password}),
    );
    if (response.statusCode != 200) {
      throw Exception(
        response.statusCode == 401
            ? 'slskd rejected that username or password.'
            : 'Could not connect to slskd (${response.statusCode}).',
      );
    }

    final token = (jsonDecode(response.body) as Map<String, dynamic>)['token'] as String?;
    if (token == null || token.isEmpty) {
      throw const FormatException('slskd did not return an access token.');
    }

    await _box.put('serverUrl', normalizedUrl);
    await _box.put('token', token);
  }

  Future<void> disconnect() async {
    await _box.delete('token');
    await _box.delete('serverUrl');
  }

  Uri _uri(String path) => Uri.parse('$serverUrl/api/v0$path');

  Future<dynamic> _get(String path) async {
    final response = await _client.get(_uri(path), headers: _headers);
    return _decode(response);
  }

  Future<dynamic> _post(String path, Object body) async {
    final response = await _client.post(_uri(path), headers: _headers, body: jsonEncode(body));
    return _decode(response);
  }

  Future<void> _delete(String path) async {
    final response = await _client.delete(_uri(path), headers: _headers);
    _decode(response);
  }

  Map<String, String> get _headers => {'Content-Type': 'application/json', 'Authorization': 'Bearer $_token'};

  dynamic _decode(http.Response response) {
    if (response.statusCode == 401) {
      _box.delete('token');
      throw Exception('Your slskd sign-in expired. Reconnect in Finamp settings.');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = response.body.trim();
      throw Exception(message.isEmpty ? 'slskd request failed (${response.statusCode}).' : message);
    }
    return response.body.isEmpty ? null : jsonDecode(response.body);
  }

  Future<List<SlskdRemoteFile>> search(String query) async {
    // Let slskd apply its normal search limits and filters, matching the web UI.
    final search = await _post('/searches', {'searchText': query}) as Map<String, dynamic>;
    final id = search['id'] as String?;
    if (id == null) {
      throw const FormatException('slskd did not return a search ID.');
    }

    final startedAt = DateTime.now();
    final filesByKey = <String, SlskdRemoteFile>{};
    var complete = false;
    do {
      final responses = await _get('/searches/$id/responses') as List<dynamic>;
      for (final rawResponse in responses) {
        final response = rawResponse as Map<String, dynamic>;
        final username = response['username'] as String? ?? '';
        final files = response['files'] as List<dynamic>? ?? const [];
        for (final rawFile in files) {
          final file = SlskdRemoteFile.fromJson(username, rawFile as Map<String, dynamic>);
          if (file.username.isNotEmpty && file.filename.isNotEmpty && _isAudio(file.filename)) {
            filesByKey[file.key] = file;
          }
        }
      }

      final currentSearch = await _get('/searches/$id') as Map<String, dynamic>;
      complete = currentSearch['isComplete'] as bool? ?? false;
      if (!complete && DateTime.now().difference(startedAt) < const Duration(seconds: 30)) {
        await Future<void>.delayed(const Duration(milliseconds: 900));
      } else {
        break;
      }
    } while (true);

    final results = filesByKey.values.toList()..sort((a, b) => b.size.compareTo(a.size));
    return results.take(40).toList();
  }

  bool _isAudio(String filename) {
    final extension = filename.split('.').last.toLowerCase();
    return const {'flac', 'mp3', 'm4a', 'aac', 'ogg', 'opus', 'wav', 'wma', 'aiff', 'alac'}.contains(extension);
  }

  Future<SlskdDownload> enqueue(SlskdRemoteFile file) async {
    final response =
        await _post('/transfers/downloads/${Uri.encodeComponent(file.username)}', [
              {'filename': file.filename, 'size': file.size},
            ])
            as Map<String, dynamic>;
    final enqueued = response['enqueued'] as List<dynamic>? ?? const [];
    if (enqueued.isEmpty) {
      final failed = response['failed'] as List<dynamic>? ?? const [];
      final reason = failed.isEmpty ? 'slskd did not enqueue this file.' : failed.first.toString();
      throw Exception(reason);
    }
    return SlskdDownload.fromJson(enqueued.first as Map<String, dynamic>);
  }

  Future<SlskdDownload> getDownload(String username, String id) async {
    final result = await _get('/transfers/downloads/${Uri.encodeComponent(username)}/$id');
    return SlskdDownload.fromJson(result as Map<String, dynamic>);
  }

  Uri previewUri(String id) => _uri('/files/downloads/$id/preview');
  Map<String, String> get previewHeaders => _headers;

  Future<void> approve(String id) async {
    await _post('/files/downloads/$id/approve', const {});
  }

  Future<void> deleteDownload(String id) async {
    await _delete('/files/downloads/$id');
  }

  Future<void> refreshJellyfinLibrary() async {
    final userHelper = GetIt.instance<FinampUserHelper>();
    final user = userHelper.currentUser;
    if (user == null) {
      throw StateError('Sign in to Jellyfin before refreshing its library.');
    }
    final serverUrl = user.baseURL.replaceAll(RegExp(r'/+$'), '');
    final response = await _client.post(
      Uri.parse('$serverUrl/Library/Refresh'),
      headers: userHelper.authorizationHeaders,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Jellyfin did not accept the library refresh request (${response.statusCode}).');
    }
  }
}
