import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';

import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nip19.dart';
import 'backup_file_selection.dart';

/// Recovers one local identity, not app data, signer authority or wallet history.
class HybridRestorePage extends StatefulWidget {
  const HybridRestorePage({
    super.key,
    required this.identityService,
    this.onIdentityRestored,
  });
  final IdentityService identityService;

  /// UI reload only, after the reviewed import has completed. Never authorizes
  /// credential writes or repeats restoration if refreshing the shell fails.
  final Future<void> Function()? onIdentityRestored;

  @override
  State<HybridRestorePage> createState() => _HybridRestorePageState();
}

class _HybridRestorePageState extends State<HybridRestorePage>
    with WidgetsBindingObserver {
  bool _busy = false;
  bool _acknowledged = false;
  bool _saved = false;
  bool _blocked = false;
  bool _picking = false;
  bool _foreground = true;
  int _generation = 0;
  String _status = '';
  Uint8List? _recovered;
  final _revision = ValueNotifier<int>(0);
  Timer? _expiry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  void _invalidate() {
    _generation++;
    _recovered?.fillRange(0, _recovered!.length, 0);
    _revision.value++;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    // Permit only the explicitly requested picker to leave the foreground.
    // The selection helper bounds the OS handoff and requires foreground
    // before returning any bytes. An ordinary departure still invalidates review.
    if (!_foreground && !_picking && _busy) _invalidate();
  }

  @override
  void didUpdateWidget(covariant HybridRestorePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.identityService, widget.identityService)) {
      _generation++;
      _recovered?.fillRange(0, _recovered!.length, 0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _revision.value++;
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    _expiry?.cancel();
    _recovered?.fillRange(0, _recovered!.length, 0);
    WidgetsBinding.instance.removeObserver(this);
    _revision.dispose();
    super.dispose();
  }

  Future<Uint8List?> _pick(
      int length, String title, bool Function() isContextCurrent) async {
    _picking = true;
    try {
      return await pickBackupFile(
          length: length, title: title, isContextCurrent: isContextCurrent);
    } finally {
      _picking = false;
    }
  }

  Future<void> _notifyIdentityRestored(
      Future<void> Function() notify, int generation) async {
    try {
      await notify();
    } catch (_) {
      if (!mounted || generation != _generation || !_saved) return;
      setState(() => _status =
          'Local identity restored, but the app view could not be refreshed. '
              'Do not restore again. Keep the original app and its payment records. '
              'No app-data migration or wallet recovery was performed.');
    }
  }

  Future<void> _restore() async {
    if (!mounted ||
        _busy ||
        _saved ||
        _blocked ||
        !_acknowledged ||
        !_foreground ||
        !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return;
    }
    final service = widget.identityService;
    final onIdentityRestored = widget.onIdentityRestored;
    final identityGeneration = service.mutationGeneration;
    if (service.isMutatingCredentials) return;
    final generation = ++_generation;
    final age = Stopwatch()..start();
    var invalidated = false;
    bool alive() {
      if (invalidated) return false;
      if (mounted &&
          _foreground &&
          generation == _generation &&
          identical(service, widget.identityService) &&
          age.elapsed < const Duration(minutes: 2)) {
        return true;
      }
      invalidated = true;
      return false;
    }

    bool reviewed() {
      if (alive() &&
          !service.isMutatingCredentials &&
          service.mutationGeneration == identityGeneration) {
        return true;
      }
      invalidated = true;
      return false;
    }

    // Unlike reviewed(), this predicate does not infer foreground from a native
    // result callback. The picker helper separately requires actual resumed state.
    bool pickerContextCurrent() =>
        mounted &&
        generation == _generation &&
        identical(service, widget.identityService) &&
        age.elapsed < const Duration(minutes: 2) &&
        !service.isMutatingCredentials &&
        service.mutationGeneration == identityGeneration &&
        (ModalRoute.of(context)?.isCurrent ?? true);

    Uint8List? envelope;
    Uint8List? recovery;
    Uint8List? secret;
    var selectingRecovery = false;
    var restored = false;
    setState(() {
      _busy = true;
      _status = 'Choose the encrypted .molbak file.';
    });
    try {
      envelope = await _pick(hybridBackupLength,
          'Choose encrypted .molbak file', pickerContextCurrent);
      if (!reviewed()) {
        throw const LocalIdentityRestoreException('context-changed');
      }
      if (envelope == null) {
        setState(() =>
            _status = 'Backup selection cancelled. No identity was imported.');
        return;
      }
      selectingRecovery = true;
      setState(() => _status = 'Choose the separate SECRET .molkey file.');
      recovery = await _pick(hybridRecoveryKeyLength,
          'Choose separate SECRET .molkey file', pickerContextCurrent);
      if (!reviewed()) {
        throw const LocalIdentityRestoreException('context-changed');
      }
      if (recovery == null) {
        setState(() => _status =
            'Recovery-key selection cancelled. No identity was imported.');
        return;
      }
      secret = restoreHybridBackup(envelope, recovery);
      recovery.fillRange(0, recovery.length, 0);
      if (secret == null || !reviewed()) {
        throw const LocalIdentityRestoreException('recovery-failed');
      }
      _recovered = secret;
      final nsec = Nip19.nsecFromHex(Nip19.bytesToHex(secret));
      final review = await service.reviewLocalIdentityRestore(nsec,
          isContextCurrent: reviewed);
      if (!reviewed()) {
        throw const LocalIdentityRestoreException('context-changed');
      }
      if (!mounted) return;
      _expiry = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!reviewed()) secret?.fillRange(0, secret.length, 0);
        if (mounted) _revision.value++;
      });
      final approved = await showDialog<bool>(
        context: context,
        builder: (ctx) => ValueListenableBuilder<int>(
          valueListenable: _revision,
          builder: (ctx, _, child) => AlertDialog(
            title: const Text('Restore this local identity?'),
            content: SingleChildScrollView(
                child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(review.identity.npub),
                const SizedBox(height: 12),
                const Text(
                    'Compare this public identity with your independent record. '
                    'Restore adds and selects this identity only in an empty identity store. '
                    'It does not restore messages, settings, attachments, signer permissions, '
                    'wallet connections or payment reservations. It is not permission to pay '
                    'or remove the original app. Signing in can enable ordinary app/relay activity.'),
                if (!reviewed())
                  const Text('This review expired. Cancel and start again.'),
              ],
            )),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel')),
              FilledButton(
                onPressed: !reviewed()
                    ? null
                    : () {
                        if (reviewed()) Navigator.pop(ctx, true);
                      },
                child: const Text('Restore local identity'),
              ),
            ],
          ),
        ),
      );
      _expiry?.cancel();
      _expiry = null;
      if (approved != true) {
        if (mounted) {
          setState(
              () => _status = 'Restore cancelled. No identity was imported.');
        }
        return;
      }
      if (!reviewed()) {
        throw const LocalIdentityRestoreException('context-changed');
      }
      await service.restoreLocalIdentityReviewed(nsec,
          review: review, isContextCurrent: alive);
      restored = true;
      if (mounted) {
        setState(() {
          _saved = true;
          _status =
              'Local identity restored. No app-data migration or wallet recovery was performed. '
              'Keep the original app and its payment records. Do not retry an uncertain payment.';
        });
      }
    } on BackupFileSelectionException catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _status = error.failure ==
                BackupFileSelectionFailure.interrupted
            ? 'File selection interrupted. Return to MolStr and start again '
                'explicitly. No identity was imported.'
            : selectingRecovery
                ? 'Invalid or unreadable .molkey file. No identity was imported.'
                : 'Invalid or unreadable .molbak file. No identity was imported.');
      }
    } on LocalIdentityRestoreException catch (error) {
      if (mounted) {
        setState(() {
          _blocked = error.code == 'partial-write';
          _status = switch (error.code) {
            'destination-not-empty' =>
              'Destination identity state is not empty or conflicts with this identity. '
                  'Nothing was overwritten. This restore cannot merge or replace accounts. Do not clear data to bypass this stop.',
            'partial-write' =>
              'Storage writes may have partially completed. Stop: do not repeat the restore, '
                  'clear data, delete credentials or remove the original app. No automatic rollback was attempted.',
            'context-changed' =>
              'Restore context changed or review expired. No further writes were authorized. '
                  'If storage had already started, state may be partial; inspect locally before any further action.',
            _ =>
              'Recovery unavailable: wrong files, unavailable native module or busy identity storage. '
                  'No private key was displayed or sent.',
          };
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status =
            'Restore unavailable. No private key was displayed or sent. '
                'Do not assume a complete app backup or reset existing data.');
      }
    } finally {
      invalidated = true;
      _expiry?.cancel();
      _expiry = null;
      envelope?.fillRange(0, envelope.length, 0);
      recovery?.fillRange(0, recovery.length, 0);
      secret?.fillRange(0, secret.length, 0);
      _recovered = null;
      if (mounted) setState(() => _busy = false);
    }
    // Discard temporary recovery buffers before notifying the app shell. This
    // is a one-shot read/refresh handoff, not another credential mutation. Do
    // not depend on Done: normal Back after success must not leave a stale shell.
    if (restored &&
        mounted &&
        _saved &&
        _foreground &&
        generation == _generation &&
        identical(service, widget.identityService) &&
        onIdentityRestored != null) {
      unawaited(_notifyIdentityRestored(onIdentityRestored, generation));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Restore encrypted local identity')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          const Text('One identity only — not app migration',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          const Text(
              'Use the encrypted .molbak file and its separate secret .molkey file. '
              'Only an empty identity store is supported; existing or legacy accounts are never merged or replaced. '
              'External signer keys are not restored here. File providers may retain copies; '
              'Dart/OS memory erasure cannot be guaranteed. Keep both files separate and secret.'),
          CheckboxListTile(
              value: _acknowledged,
              onChanged: _busy || _saved || _blocked
                  ? null
                  : (value) => setState(() => _acknowledged = value ?? false),
              title: const Text(
                  'I understand this restores one local identity only and will compare its public identity before confirming.')),
          FilledButton(
              onPressed: _busy || _saved || _blocked || !_acknowledged
                  ? null
                  : _restore,
              child: const Text('Choose backup files')),
          if (_busy) const LinearProgressIndicator(),
          if (_status.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 16), child: Text(_status)),
          if (_saved)
            TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Done')),
        ]),
      );
}
