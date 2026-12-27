import 'dart:async';

import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/screens/slskd_settings_screen.dart';
import 'package:finamp/services/music_providers.dart';
import 'package:finamp/services/slskd_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

class SlskdSearchFallback extends ConsumerWidget {
  const SlskdSearchFallback({super.key, required this.searchTerm});

  final String searchTerm;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final localResults = ref.watch(globalSearchProvider(searchTerm, includeTracks: true));
    if (localResults.isLoading || localResults.hasError) {
      return const SizedBox.shrink();
    }

    final hasTracks =
        localResults.value?.any((item) => BaseItemDtoType.fromItem(item) == BaseItemDtoType.track) ?? false;
    if (hasTracks) return const SizedBox.shrink();

    return SlskdSearchPanel(searchTerm: searchTerm);
  }
}

class SlskdSearchPanel extends ConsumerStatefulWidget {
  const SlskdSearchPanel({super.key, required this.searchTerm});

  final String searchTerm;

  @override
  ConsumerState<SlskdSearchPanel> createState() => _SlskdSearchPanelState();
}

class _SlskdSearchPanelState extends ConsumerState<SlskdSearchPanel> {
  final _service = SlskdService.instance;
  final Map<String, SlskdDownload> _downloads = {};
  final Map<String, Timer> _pollTimers = {};
  List<SlskdRemoteFile> _results = [];
  bool _searching = false;
  String? _error;

  @override
  void dispose() {
    for (final timer in _pollTimers.values) {
      timer.cancel();
    }
    super.dispose();
  }

  Future<void> _search() async {
    setState(() {
      _searching = true;
      _error = null;
      _results = [];
    });
    try {
      final results = await _service.search(widget.searchTerm);
      if (!mounted) return;
      setState(() => _results = results);
      if (results.isEmpty) {
        setState(() => _error = 'No audio files were found on Soulseek.');
      }
    } catch (error) {
      if (mounted) setState(() => _error = _errorMessage(error));
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _download(SlskdRemoteFile file) async {
    try {
      final download = await _service.enqueue(file);
      if (!mounted) return;
      setState(() => _downloads[file.key] = download);
      _startPolling(file.key, download);
    } catch (error) {
      if (mounted) setState(() => _error = _errorMessage(error));
    }
  }

  void _startPolling(String key, SlskdDownload download) {
    _pollTimers.remove(key)?.cancel();
    _pollTimers[key] = Timer.periodic(const Duration(seconds: 2), (timer) async {
      try {
        final latest = await _service.getDownload(download.username, download.id);
        if (!mounted) return timer.cancel();
        setState(() => _downloads[key] = latest);
        if (latest.succeeded || _failed(latest.state)) {
          timer.cancel();
          _pollTimers.remove(key);
        }
      } catch (error) {
        if (!mounted) return timer.cancel();
        setState(() => _error = _errorMessage(error));
        timer.cancel();
        _pollTimers.remove(key);
      }
    });
  }

  bool _failed(String state) {
    final value = state.toLowerCase();
    return value.contains('errored') || value.contains('cancelled');
  }

  Future<void> _approve(SlskdDownload download) async {
    try {
      await _service.approve(download.id);
      if (!mounted) return;
      setState(() {
        final key = '${download.username}\u0000${download.filename}';
        _downloads[key] = SlskdDownload(
          id: download.id,
          username: download.username,
          filename: download.filename,
          size: download.size,
          state: download.state,
          bytesTransferred: download.bytesTransferred,
          approved: true,
        );
      });
      ref.invalidate(globalSearchProvider(widget.searchTerm, includeTracks: true));
      var refreshMessage = 'Approved into your music folder.';
      try {
        await _service.refreshJellyfinLibrary();
        refreshMessage += ' Jellyfin library refresh requested.';
      } catch (_) {
        refreshMessage += ' Jellyfin could not refresh automatically; you can scan the library from Jellyfin.';
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(refreshMessage)));
    } catch (error) {
      if (mounted) setState(() => _error = _errorMessage(error));
    }
  }

  Future<void> _deleteDownload(String key, SlskdDownload download) async {
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete downloaded file?'),
        content: Text('This permanently deletes “${download.filename.split(RegExp(r'[/\\]')).last}” from slskd.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton.tonal(onPressed: () => Navigator.of(context).pop(true), child: const Text('Delete')),
        ],
      ),
    );
    if (shouldDelete != true) return;

    try {
      await _service.deleteDownload(download.id);
      if (!mounted) return;
      setState(() {
        _downloads.remove(key);
        _results.removeWhere((file) => file.key == key);
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Downloaded file deleted.')));
    } catch (error) {
      if (mounted) setState(() => _error = _errorMessage(error));
    }
  }

  Future<void> _preview(SlskdDownload download) async {
    await showDialog<void>(
      context: context,
      builder: (context) => _SlskdPreviewDialog(download: download, service: _service),
    );
  }

  String _formatSize(int size) {
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(0)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _formatTrackDuration(int seconds) {
    final duration = Duration(seconds: seconds);
    return '${duration.inMinutes}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  String _errorMessage(Object error) => error.toString().replaceFirst('Exception: ', '');

  @override
  Widget build(BuildContext context) {
    final connected = _service.isConnected;
    return Card(
      margin: const EdgeInsets.only(top: 12, bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Not in your Jellyfin library?', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text('Search Soulseek for “${widget.searchTerm}” and review it here.'),
            const SizedBox(height: 8),
            if (!connected)
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).pushNamed(SlskdSettingsScreen.routeName),
                icon: const Icon(Icons.settings_ethernet),
                label: const Text('Connect to slskd'),
              )
            else
              OutlinedButton.icon(
                onPressed: _searching ? null : _search,
                icon: _searching
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.search),
                label: Text(_searching ? 'Searching Soulseek…' : 'Search Soulseek'),
              ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            if (_results.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _results.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final file = _results[index];
                    final download = _downloads[file.key];
                    return ListTile(
                      dense: true,
                      title: Text(file.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        '${file.username} · ${_formatSize(file.size)}'
                        '${file.lengthSeconds == null ? '' : ' · ${_formatTrackDuration(file.lengthSeconds!)}'}'
                        '${file.bitRate == null ? '' : ' · ${file.bitRate} kbps'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: _buildActions(file, download),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildActions(SlskdRemoteFile file, SlskdDownload? download) {
    if (download == null) {
      return IconButton(tooltip: 'Download', onPressed: () => _download(file), icon: const Icon(Icons.download));
    }
    if (download.succeeded) {
      return Wrap(
        spacing: 0,
        children: [
          IconButton(
            tooltip: 'Listen before approving',
            onPressed: () => _preview(download),
            icon: const Icon(Icons.play_circle_outline),
          ),
          if (!download.approved) ...[
            IconButton(
              tooltip: 'Delete downloaded file',
              onPressed: () => _deleteDownload(file.key, download),
              icon: const Icon(Icons.delete_outline),
            ),
            IconButton(
              tooltip: 'Approve into Jellyfin music',
              onPressed: () => _approve(download),
              icon: const Icon(Icons.library_add_check),
            ),
          ] else
            const Icon(Icons.check_circle, size: 20),
        ],
      );
    }
    if (download.size > 0 && download.bytesTransferred > 0) {
      return SizedBox(
        width: 110,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(download.state, style: const TextStyle(fontSize: 11)),
            LinearProgressIndicator(value: (download.bytesTransferred / download.size).clamp(0, 1)),
          ],
        ),
      );
    }
    return SizedBox(width: 92, child: Text(download.state, textAlign: TextAlign.end, maxLines: 2));
  }
}

class _SlskdPreviewDialog extends StatefulWidget {
  const _SlskdPreviewDialog({required this.download, required this.service});

  final SlskdDownload download;
  final SlskdService service;

  @override
  State<_SlskdPreviewDialog> createState() => _SlskdPreviewDialogState();
}

class _SlskdPreviewDialogState extends State<_SlskdPreviewDialog> {
  late final AudioPlayer _player;
  String? _error;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _player = AudioPlayer();
    _prepare();
  }

  Future<void> _prepare() async {
    try {
      await _player.setAudioSource(
        AudioSource.uri(widget.service.previewUri(widget.download.id), headers: widget.service.previewHeaders),
      );
      if (mounted) setState(() => _ready = true);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  @override
  void dispose() {
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.download.filename.split(RegExp(r'[/\\]')).last, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: _error != null
          ? Text(_error!)
          : !_ready
          ? const SizedBox(height: 70, child: Center(child: CircularProgressIndicator()))
          : StreamBuilder<Duration?>(
              stream: _player.durationStream,
              builder: (context, durationSnapshot) {
                final duration = durationSnapshot.data ?? Duration.zero;
                final durationMs = duration.inMilliseconds;
                return StreamBuilder<Duration>(
                  stream: _player.positionStream,
                  initialData: Duration.zero,
                  builder: (context, positionSnapshot) {
                    final position = positionSnapshot.data ?? Duration.zero;
                    final positionMs = position.inMilliseconds.clamp(0, durationMs);
                    final sliderValue = durationMs == 0 ? 0.0 : positionMs / durationMs;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            StreamBuilder<PlayerState>(
                              stream: _player.playerStateStream,
                              builder: (context, playerSnapshot) {
                                final playing = playerSnapshot.data?.playing ?? false;
                                return IconButton.filled(
                                  onPressed: () => playing ? _player.pause() : _player.play(),
                                  icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                                  iconSize: 30,
                                );
                              },
                            ),
                            Expanded(
                              child: Slider(
                                value: sliderValue.toDouble().clamp(0.0, 1.0),
                                onChanged: durationMs <= 0
                                    ? null
                                    : (value) => _player.seek(Duration(milliseconds: (value * durationMs).round())),
                              ),
                            ),
                          ],
                        ),
                        Row(
                          children: [
                            Text(_formatPlaybackDuration(position)),
                            const Spacer(),
                            Text(_formatPlaybackDuration(duration)),
                          ],
                        ),
                      ],
                    );
                  },
                );
              },
            ),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
    );
  }

  String _formatPlaybackDuration(Duration duration) {
    final totalSeconds = duration.inSeconds;
    return '${totalSeconds ~/ 60}:${(totalSeconds % 60).toString().padLeft(2, '0')}';
  }
}
