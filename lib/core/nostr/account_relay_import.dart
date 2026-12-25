import '../network/tor_proxy_service.dart';
import 'nostr_event.dart';
import 'relay_service.dart';
import 'relay_url_policy.dart';
import 'user_relays.dart';

class AccountRelayImportReport {
  const AccountRelayImportReport(
      {required this.event,
      required this.list,
      required this.queried,
      required this.responded,
      required this.omitted});
  final NostrEvent? event;
  final UserRelayList? list;
  final List<String> queried;
  final List<String> responded;
  final int omitted;
}

/// Explicit Settings import only. Query each already-configured/directory relay
/// independently so a busy relay cannot consume another relay's result budget.
/// Never contact URLs advertised by the discovered event before user approval.
/// Choose ONE newest observed replaceable list, not a union of old versions.
Future<AccountRelayImportReport> inspectAccountRelayImport({
  required RelayService service,
  required String pubkey,
  required List<String> selected,
  required List<String> directories,
}) async {
  final route = TorProxyService.activeInstalledService;
  final routingGeneration = route?.routingGeneration;
  final allowOnion = TorProxyService.isTorRoutingActive;
  final urls = <String>{};
  for (final raw in [...selected, ...directories]) {
    final url = tryNormalizeRemoteRelayUrl(raw, allowOnion: allowOnion);
    if (url != null) urls.add(url);
  }
  const maxRelays = 24;
  final queried = urls.take(maxRelays).toList();
  final responded = <String>[];
  final events = <NostrEvent>[];
  await Future.wait(queried.map((url) async {
    try {
      final result = await service.queryEvents({
        'kinds': [kRelayListKind],
        'authors': [pubkey.toLowerCase()],
        'limit': 5,
      }, [
        url
      ]);
      if (!result.reachedRelay) return;
      responded.add(url);
      events.addAll(result.events.where((event) =>
          event.kind == kRelayListKind &&
          event.pubkey == pubkey.toLowerCase()));
    } catch (_) {
      // Keep partial coverage explicit; a failed lookup is not "already added".
    }
  }));
  if (!identical(route, TorProxyService.activeInstalledService) ||
      routingGeneration != route?.routingGeneration ||
      allowOnion != TorProxyService.isTorRoutingActive) {
    throw StateError('Routing changed during relay import. Try again.');
  }
  NostrEvent? latest;
  for (final event in events) {
    if (latest == null || isPreferredReplaceableEvent(event, latest)) {
      latest = event;
    }
  }
  return AccountRelayImportReport(
    event: latest,
    list: latest == null
        ? null
        : parseRelayListEvent(latest, allowOnion: allowOnion),
    queried: List.unmodifiable(queried),
    responded: List.unmodifiable(responded..sort()),
    omitted: urls.length - queried.length,
  );
}

/// Same URL policy and normalization for comparison and actual local merge.
List<String> accountRelayAdditions(
    UserRelayList list, List<String> configured) {
  final existing = <String>{};
  for (final raw in configured) {
    final url = tryNormalizeRemoteRelayUrl(raw, allowOnion: true);
    if (url != null) existing.add(url);
  }
  return list
      .relaysForReading()
      .where((url) => !existing.contains(url))
      .toList();
}
