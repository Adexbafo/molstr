import 'dart:io';
import 'package:flutter/material.dart';

import '../../core/network/tor_proxy_service.dart';
import '../../ui/theme/app_design_tokens.dart';

class TorProxySettingsCard extends StatefulWidget {
  const TorProxySettingsCard({super.key, required this.service});

  final TorProxyService service;

  @override
  State<TorProxySettingsCard> createState() => _TorProxySettingsCardState();
}

class _TorProxySettingsCardState extends State<TorProxySettingsCard> {
  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  late bool _enabled;
  bool _saving = false;
  bool _testing = false;

  /// Result of the last MANUAL proxy test. Never populated automatically:
  /// probing the proxy is a network action, so it fires only when the user
  /// taps 'Test connection'.
  bool? _lastTestOk;
  String? _lastTestDetail;

  @override
  void initState() {
    super.initState();
    final config = widget.service.config;
    _enabled = config.enabled;
    _hostController = TextEditingController(text: config.host);
    _portController = TextEditingController(text: '${config.port}');
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    super.dispose();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  int _readPort() {
    final port = int.tryParse(_portController.text);
    if (port == null) {
      throw const FormatException('Enter a numeric SOCKS5 port.');
    }
    return port;
  }

  Future<void> _setEnabled(bool enabled) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final config = enabled
          ? await widget.service.save(
              enabled: true,
              host: _hostController.text,
              port: _readPort(),
            )
          : await widget.service.disable();
      if (!mounted) return;
      setState(() {
        _enabled = config.enabled;
        if (!enabled) {
          _hostController.text = config.host;
          _portController.text = '${config.port}';
        }
      });
    } catch (error) {
      _showMessage('Could not update Tor proxy: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveSettings() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final config = await widget.service.save(
        enabled: _enabled,
        host: _hostController.text,
        port: _readPort(),
      );
      if (!mounted) return;
      setState(() {
        _hostController.text = config.host;
        _portController.text = '${config.port}';
      });
      _showMessage('Tor proxy settings saved.');
    } catch (error) {
      _showMessage('Could not save Tor proxy settings: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    setState(() => _testing = true);
    try {
      await widget.service.testConnection(
        host: _hostController.text,
        port: _readPort(),
      );
      if (!mounted) return;
      setState(() {
        _lastTestOk = true;
        _lastTestDetail =
            'SOCKS5 proxy answered at ${_hostController.text}:${_readPort()}.';
      });
    } catch (error) {
      final String message;
      if (error is SocketException) {
        message = 'No Tor proxy answered at '
            '${_hostController.text}:${_readPort()}. Start Orbot (or your '
            'Tor service) and try again — or switch Tor off. While the proxy '
            'is unreachable connections fail closed: nothing leaks, but '
            'nothing loads.';
      } else {
        message = 'Tor proxy test failed: $error';
      }
      if (!mounted) return;
      setState(() {
        _lastTestOk = false;
        _lastTestDetail = message;
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.service.isSupported) return const SizedBox.shrink();

    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _saving ? null : () => _setEnabled(!_enabled),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Use Tor SOCKS5 proxy',
                            style: textTheme.titleSmall,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'When enabled, network traffic fails closed if the '
                            'proxy cannot be reached.',
                            style: textTheme.bodySmall?.copyWith(
                              color: tokens.textMuted,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Switch.adaptive(
                      value: _enabled,
                      onChanged: _saving ? null : _setEnabled,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: _hostController,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'SOCKS5 host',
                      hintText: '127.0.0.1',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _portController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Port',
                      hintText: '9050',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text('Setting this up', style: textTheme.titleSmall),
            const SizedBox(height: 4),
            const _SetupBullet(
              text: 'Android — install Orbot (Guardian Project) from the Play '
                  'Store or F-Droid, tap Start, then test here. Default SOCKS '
                  'port: 9050.',
            ),
            const _SetupBullet(
              text: 'Linux — install tor (e.g. sudo apt install tor) and start '
                  'it (sudo systemctl start tor). It listens on '
                  '127.0.0.1:9050 by default.',
            ),
            const _SetupBullet(
              text: 'iOS is not supported yet. Traffic fails closed while the '
                  'proxy is unreachable: nothing leaks, but nothing loads.',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _testing || _saving ? null : _testConnection,
                  child: _testing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Test connection'),
                ),
                FilledButton(
                  onPressed: _saving ? null : _saveSettings,
                  child: const Text('Save proxy settings'),
                ),
              ],
            ),
            if (_lastTestOk != null) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _lastTestOk!
                        ? Icons.check_circle_outline
                        : Icons.error_outline,
                    size: 20,
                    color: _lastTestOk!
                        ? context.tokens.statusSecure
                        : context.tokens.statusWarning,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(_lastTestDetail!),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SetupBullet extends StatelessWidget {
  const _SetupBullet({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('•  '),
          Expanded(child: Text(text, style: style)),
        ],
      ),
    );
  }
}
