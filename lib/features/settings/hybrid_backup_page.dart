import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';

import '../../core/nostr/identity_service.dart';
import 'backup_file_selection.dart';
import 'hybrid_restore_page.dart';

/// Deliberately separate exports: no clipboard, share sheet, server or password.
/// Recovery is tested here without exposing/importing the decrypted private key.
class HybridBackupPage extends StatefulWidget {
  const HybridBackupPage({
    super.key,
    required this.identityService,
    this.onIdentityRestored,
  });
  final IdentityService identityService;
  final Future<void> Function()? onIdentityRestored;
  @override
  State<HybridBackupPage> createState() => _HybridBackupPageState();
}

class _HybridBackupPageState extends State<HybridBackupPage>
    with WidgetsBindingObserver {
  HybridBackup? _backup;
  bool _busy = false;
  bool _acknowledged = false;
  bool _savedEnvelope = false;
  bool _savedRecovery = false;
  bool _fileDialog = false;
  String _status = '';
  int _generation = 0;
  int? _backupIdentityGeneration;
  String? _backupPubkey;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _generation++;
    _backup?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // OS file dialogs background Android. Only keep the recovery bytes across
    // that explicitly requested operation, never across arbitrary backgrounding.
    if (!_fileDialog &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) &&
        (_backup != null || _busy)) {
      _clear('Backup cleared when the app left the foreground.');
    }
  }

  void _clear(String message) {
    _generation++;
    _backup?.dispose();
    _backup = null;
    _backupIdentityGeneration = null;
    _backupPubkey = null;
    if (mounted) {
      setState(() {
        _savedEnvelope = false;
        _savedRecovery = false;
        _status = message;
      });
    }
  }

  Future<void> _create() async {
    if (_busy || !_acknowledged) return;
    _clear('');
    final generation = _generation;
    setState(() => _busy = true);
    Uint8List? secret;
    HybridBackup? backup;
    try {
      final initialMutation = widget.identityService.mutationGeneration;
      if (widget.identityService.isMutatingCredentials) {
        throw StateError('credentials-changing');
      }
      final before = await widget.identityService.currentIdentity();
      final hex = await widget.identityService.currentNsecHex();
      final after = await widget.identityService.currentIdentity();
      if (before == null ||
          before.type != IdentityType.localKey ||
          before.pubkey != after?.pubkey ||
          hex == null ||
          hex.length != 64) {
        throw StateError('local-key-unavailable');
      }
      secret = Uint8List.fromList([
        for (var i = 0; i < 64; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16)
      ]);
      if (!probeHybridBackupRuntime()) throw StateError('native-unavailable');
      backup = createHybridBackup(secret);
      if (backup == null) throw StateError('create-failed');
      // Prove the freshly generated pair recovers before offering any export.
      final check = restoreHybridBackup(backup.envelope, backup.recoveryKey);
      final matches = check != null && _same(check, secret);
      check?.fillRange(0, check.length, 0);
      if (!matches) throw StateError('roundtrip-failed');
      final current = await widget.identityService.currentIdentity();
      if (!mounted ||
          generation != _generation ||
          current?.pubkey != before.pubkey ||
          widget.identityService.isMutatingCredentials ||
          widget.identityService.mutationGeneration != initialMutation) {
        return;
      }
      setState(() {
        _backup = backup;
        _backupIdentityGeneration = initialMutation;
        _backupPubkey = before.pubkey;
        _status =
            'Created and recovery-tested locally. Save both files separately.';
      });
      backup = null;
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _status =
            'Backup unavailable. Requires a local key and the bundled native module. No plaintext was exported.');
      }
    } finally {
      secret?.fillRange(0, secret.length, 0);
      backup?.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var different = 0;
    for (var i = 0; i < a.length; i++) {
      different |= a[i] ^ b[i];
    }
    return different == 0;
  }

  Future<void> _save(bool recovery) async {
    final backup = _backup;
    if (_busy || backup == null) return;
    setState(() => _busy = true);
    try {
      if (recovery) {
        final confirmed = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
                  title: const Text('Save the secret recovery key separately'),
                  content: const Text(
                      'This is an unencrypted high-entropy recovery key, NOT the encrypted backup. '
                      'Anyone with both files controls the account. Choose offline removable storage or a different secure vault. '
                      'Do not use the same folder or cloud account as the backup. OS file providers may retain copies.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('Choose separate storage'))
                  ],
                ));
        if (confirmed != true || !mounted || !identical(backup, _backup)) {
          return;
        }
      }
      final active = await widget.identityService.currentIdentity();
      if (!mounted || !identical(backup, _backup)) return;
      if (active?.pubkey != _backupPubkey ||
          widget.identityService.isMutatingCredentials ||
          widget.identityService.mutationGeneration !=
              _backupIdentityGeneration) {
        _clear(
            'Account changed. Old recovery bytes cleared; create a new backup.');
        return;
      }
      _fileDialog = true;
      final uri = await FilePicker.saveFile(
        fileName: recovery
            ? 'molstr-secret-recovery-key.molkey'
            : 'molstr-encrypted-backup.molbak',
        bytes: recovery ? backup.recoveryKey : backup.envelope,
        dialogTitle: recovery
            ? 'SECRET — save separately from backup'
            : 'Save encrypted backup',
      );
      if (mounted && identical(backup, _backup) && uri != null) {
        setState(() {
          if (recovery) {
            _savedRecovery = true;
          } else {
            _savedEnvelope = true;
          }
          _status =
              'File saved. Verify both exported files with Test recovery before relying on them.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status = 'File export failed or was cancelled.');
      }
    } finally {
      _fileDialog = false;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<Uint8List?> _pick(
      int length, String title, bool Function() isContextCurrent) async {
    _fileDialog = true;
    try {
      return await pickBackupFile(
          length: length, title: title, isContextCurrent: isContextCurrent);
    } finally {
      _fileDialog = false;
    }
  }

  Future<void> _testRecovery() async {
    if (!mounted || _busy || !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return;
    }
    final generation = _generation;
    final service = widget.identityService;
    final identityGeneration = service.mutationGeneration;
    bool current() =>
        mounted &&
        generation == _generation &&
        identical(service, widget.identityService) &&
        !service.isMutatingCredentials &&
        service.mutationGeneration == identityGeneration &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    setState(() {
      _busy = true;
      _status = 'Choose the encrypted .molbak file.';
    });
    Uint8List? envelope;
    Uint8List? recovery;
    Uint8List? secret;
    var selectingRecovery = false;
    try {
      envelope = await _pick(
          hybridBackupLength, 'Choose encrypted .molbak file', current);
      if (!current()) return;
      if (envelope == null) {
        setState(() => _status =
            'Backup selection cancelled. No recovery test was completed.');
        return;
      }
      selectingRecovery = true;
      setState(() => _status = 'Choose the separate SECRET .molkey file.');
      recovery = await _pick(hybridRecoveryKeyLength,
          'Choose separate SECRET .molkey file', current);
      if (!current()) return;
      if (recovery == null) {
        setState(() => _status =
            'Recovery-key selection cancelled. No recovery test was completed.');
        return;
      }
      secret = restoreHybridBackup(envelope, recovery);
      if (!current()) return;
      setState(() => _status = secret == null
          ? 'Recovery failed: wrong files, tampering, or native module unavailable.'
          : 'Recovery authenticated successfully. No key was displayed, imported or sent.');
    } on BackupFileSelectionException catch (error) {
      if (mounted && generation == _generation) {
        if (error.failure == BackupFileSelectionFailure.interrupted) {
          _clear('Recovery test interrupted. Return to MolStr and start again '
              'explicitly. No recovery test was completed.');
        } else {
          setState(() => _status = selectingRecovery
              ? 'Invalid or unreadable .molkey file. No recovery test was completed.'
              : 'Invalid or unreadable .molbak file. No recovery test was completed.');
        }
      }
    } catch (_) {
      if (current()) {
        setState(() => _status = 'Recovery test failed. No key was imported.');
      }
    } finally {
      envelope?.fillRange(0, envelope.length, 0);
      recovery?.fillRange(0, recovery.length, 0);
      secret?.fillRange(0, secret.length, 0);
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Hybrid encrypted backup')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          const Text('Experimental local-key backup',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          const Text('ML-KEM-768 + X25519, HKDF-SHA256 and AES-256-GCM. '
              'Uses OS randomness and a separate high-entropy recovery file, not a password. '
              'The implementation has not been independently audited. It does not make Nostr signatures, '
              'Lightning, Amber, messages or this device quantum-safe. '
              'The 256-bit AES key is not a claim of 256-bit post-quantum strength. '
              'External signer keys cannot be exported here. '
              'Dart and OS file-provider memory or cached copies cannot be guaranteed erased.'),
          CheckboxListTile(
              value: _acknowledged,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _acknowledged = value ?? false),
              title: const Text(
                  'I will keep the recovery file separate, offline and secret, and test both exports.')),
          FilledButton(
              onPressed: !_busy && _acknowledged ? _create : null,
              child: const Text('Create encrypted backup')),
          if (_backup != null) ...[
            OutlinedButton(
                onPressed: _busy ? null : () => _save(false),
                child: Text(_savedEnvelope
                    ? 'Save encrypted backup again'
                    : 'Save encrypted backup')),
            OutlinedButton(
                onPressed: _busy || !_savedEnvelope ? null : () => _save(true),
                child: Text(_savedRecovery
                    ? 'Save SECRET recovery key again'
                    : 'Save SECRET recovery key separately')),
            TextButton(
                onPressed: _busy
                    ? null
                    : () => _clear('In-app recovery bytes cleared.'),
                child: const Text('Clear in-app recovery key')),
          ],
          const Divider(),
          OutlinedButton(
              onPressed: _busy ? null : _testRecovery,
              child: const Text('Test recovery from exported files')),
          OutlinedButton(
              onPressed: _busy
                  ? null
                  : () async {
                      _clear(
                          'In-app backup bytes cleared before opening restore.');
                      final restored = await Navigator.of(context).push<bool>(
                        MaterialPageRoute<bool>(
                            builder: (_) => HybridRestorePage(
                                  identityService: widget.identityService,
                                  onIdentityRestored: widget.onIdentityRestored,
                                )),
                      );
                      if (restored == true && mounted) {
                        _clear(
                            'Local identity restored. Check the active profile before continuing. '
                            'No app-data migration was performed. Do not restore again.');
                      }
                    },
              child: const Text('Restore encrypted local identity')),
          if (_busy) const LinearProgressIndicator(),
          if (_status.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 16), child: Text(_status)),
        ]),
      );
}
