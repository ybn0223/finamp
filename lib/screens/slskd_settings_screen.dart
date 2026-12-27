import 'package:finamp/components/finamp_app_bar_back_button.dart';
import 'package:finamp/services/slskd_service.dart';
import 'package:flutter/material.dart';

class SlskdSettingsScreen extends StatefulWidget {
  const SlskdSettingsScreen({super.key});

  static const routeName = '/slskd-settings';

  @override
  State<SlskdSettingsScreen> createState() => _SlskdSettingsScreenState();
}

class _SlskdSettingsScreenState extends State<SlskdSettingsScreen> {
  final _serverController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _service = SlskdService.instance;
  bool _connecting = false;
  String? _message;
  bool _messageIsError = false;

  @override
  void initState() {
    super.initState();
    _serverController.text = _service.serverUrl;
  }

  @override
  void dispose() {
    _serverController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _connecting = true;
      _message = null;
    });
    try {
      await _service.connect(
        serverUrl: _serverController.text,
        username: _usernameController.text.trim(),
        password: _passwordController.text,
      );
      _passwordController.clear();
      setState(() {
        _message = 'Connected to slskd.';
        _messageIsError = false;
      });
    } catch (error) {
      setState(() {
        _message = error.toString().replaceFirst('Exception: ', '');
        _messageIsError = true;
      });
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _disconnect() async {
    await _service.disconnect();
    setState(() {
      _message = 'Disconnected from slskd.';
      _messageIsError = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Soulseek downloads'),
        leading: FinampAppBarBackButton(),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'Connect Finamp to your slskd server to search for music that is not in Jellyfin, download it, preview it, and approve it into your library.',
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _serverController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'slskd server URL',
              hintText: 'http://100.93.56.33:5030',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _usernameController,
            autocorrect: false,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'slskd username'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passwordController,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'slskd password'),
          ),
          const SizedBox(height: 8),
          const Text(
            'Finamp stores the access token on this device. Your password is only used to sign in.',
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _connecting ? null : _connect,
            icon: _connecting
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.link),
            label: Text(_connecting ? 'Connecting…' : 'Connect'),
          ),
          if (_service.isConnected)
            TextButton.icon(
              onPressed: _connecting ? null : _disconnect,
              icon: const Icon(Icons.link_off),
              label: const Text('Disconnect'),
            ),
          if (_message != null) ...[
            const SizedBox(height: 12),
            Text(
              _message!,
              style: TextStyle(
                color: _messageIsError
                    ? Theme.of(context).colorScheme.error
                    : null,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
