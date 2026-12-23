// Wi-Fi / LAN sync.
//
// Every device runs a small HTTP server and announces it with mDNS/Bonjour
// (service type _teachersaid._tcp). Devices with the same sync code discover
// each other automatically and exchange data:
//
//   POST /sync          body: gzip(snapshot)  -> reply: gzip(merged snapshot)
//   GET  /media/<name>  -> photo / PDF bytes
//   GET  /hello         -> this device's id and name
//
// Every request is signed with an HMAC of the sync code, so devices outside
// the group cannot read or change data.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../store.dart';
import 'sync_common.dart';

/// Finds devices of the same group on the local network and syncs with them.
class LanSync {
  final AppStore store;
  final void Function(Peer peer) onPeer;
  final void Function(String message) onLog;
  final VoidCallback onChanged;

  HttpServer? _server;
  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _discovery;
  StreamSubscription? _discoverySub;
  final _client = http.Client();
  final Set<String> _pullingFrom = {};

  int? get port => _server?.port;
  bool get running => _server != null;

  LanSync(this.store,
      {required this.onPeer, required this.onLog, required this.onChanged});

  /// Starts the server and automatic discovery.
  Future<void> start() async {
    if (_server != null) return;
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, syncPreferredPort);
    } catch (_) {
      // Port in use: take any free one. Discovery announces the real port.
      _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    _server!.listen(_handle, onError: (e) => onLog('Server error: $e'));
    onLog('Wi-Fi sync listening on port ${_server!.port}');
    await _startMdns();
  }

  /// Announces this device and listens for others of the same group.
  Future<void> _startMdns() async {
    try {
      final service = BonsoirService(
        name: 'TeachersAid-${deviceTag(store.deviceId)}',
        type: syncServiceType,
        port: _server!.port,
        attributes: {
          'id': store.deviceId,
          'g': groupTag(store.settings.syncCode),
          'n': store.settings.deviceName.length > 40
              ? store.settings.deviceName.substring(0, 40)
              : store.settings.deviceName,
        },
      );
      _broadcast = BonsoirBroadcast(service: service);
      await _broadcast!.initialize();
      await _broadcast!.start();

      _discovery = BonsoirDiscovery(type: syncServiceType);
      await _discovery!.initialize();
      _discoverySub = _discovery!.eventStream?.listen((event) {
        switch (event) {
          case BonsoirDiscoveryServiceFoundEvent():
            event.service.resolve(_discovery!.serviceResolver);
          case BonsoirDiscoveryServiceResolvedEvent():
            _onResolved(event.service);
          default:
            break;
        }
      });
      await _discovery!.start();
    } catch (e) {
      onLog('Automatic Wi-Fi discovery unavailable ($e). '
          'You can still connect by entering the other device\'s address.');
    }
  }

  /// Reports a discovered device, unless it is this one or another group's.
  void _onResolved(BonsoirService s) {
    final id = s.attributes['id'];
    if (id == null || id == store.deviceId) return;
    if (s.attributes['g'] != groupTag(store.settings.syncCode)) return;
    final host = s.hostAddresses.firstWhere(
        (a) => InternetAddress.tryParse(a)?.type == InternetAddressType.IPv4,
        orElse: () => s.hostAddress ?? '');
    if (host.isEmpty) return;
    onPeer(Peer(
      id: id,
      name: s.attributes['n'] ?? s.name,
      transport: PeerTransport.wifi,
      host: host,
      port: s.port,
    ));
  }

  Future<void> stop() async {
    await _discoverySub?.cancel();
    try {
      await _discovery?.stop();
      await _broadcast?.stop();
    } catch (_) {
      // Already stopped, or mDNS was never available on this device.
    }
    _discovery = null;
    _broadcast = null;
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> restart() async {
    await stop();
    await start();
  }

  // -------------------------------------------------------------------------
  // Server side
  // -------------------------------------------------------------------------

  /// Answers one request from another device.
  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      if (_isFromGroup(req)) {
        await _route(req);
      } else {
        res.statusCode = HttpStatus.forbidden;
        res.write('wrong sync code');
      }
    } catch (e) {
      res.statusCode = HttpStatus.internalServerError;
      onLog('Sync request failed: $e');
    }
    await res.close();
  }

  /// Checks the signature that proves the sender knows our sync code.
  bool _isFromGroup(HttpRequest req) {
    final from = req.headers.value('x-ta-device') ?? '';
    final ts = int.tryParse(req.headers.value('x-ta-ts') ?? '') ?? 0;
    final sig = req.headers.value('x-ta-sig') ?? '';
    return verifySignature(store.settings.syncCode, from, ts, sig);
  }

  Future<void> _route(HttpRequest req) async {
    final path = req.uri.path;
    switch (req.method) {
      case 'GET' when path == '/hello':
        _sendHello(req.response);
      case 'POST' when path == '/sync':
        await _receiveSync(req);
      case 'GET' when path.startsWith('/media/'):
        await _sendMedia(req.response, path.substring('/media/'.length));
      default:
        req.response.statusCode = HttpStatus.notFound;
    }
  }

  /// GET /hello: who we are, for devices connected by address.
  void _sendHello(HttpResponse res) {
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode({
      'id': store.deviceId,
      'name': store.settings.deviceName,
      'platform': Platform.operatingSystem,
    }));
  }

  /// POST /sync: merges the caller's data and replies with the merged result.
  Future<void> _receiveSync(HttpRequest req) async {
    final changes = store.mergeRemote(unpackSnapshot(await _readAll(req)));
    if (changes > 0) {
      onLog('Received $changes change(s) from ${req.headers.value('x-ta-name') ?? 'a device'}');
    }
    req.response.headers.contentType = ContentType.binary;
    req.response.add(packSnapshot(store.db));
    _pullMediaFromCaller(req);
    onChanged();
  }

  /// Fetches the photos we are missing from the caller's own server, shortly
  /// after this reply has been sent.
  void _pullMediaFromCaller(HttpRequest req) {
    final port = int.tryParse(req.headers.value('x-ta-port') ?? '');
    final host = req.connectionInfo?.remoteAddress.address;
    if (port == null || host == null) return;
    final from = req.headers.value('x-ta-device') ?? '';
    unawaited(Future.delayed(const Duration(milliseconds: 300), () => pullMedia(host, port, from)));
  }

  /// GET /media/…: one photo or PDF.
  Future<void> _sendMedia(HttpResponse res, String name) async {
    // Check the name before touching the disk, so that a request can never
    // reach files outside the media folder.
    if (!isSafeMediaName(name) || !await store.hasMedia(name)) {
      res.statusCode = HttpStatus.notFound;
      return;
    }
    res.headers.contentType = ContentType.binary;
    await res.addStream(store.mediaFile(name).openRead());
  }

  /// Reads a request body, refusing more than 200 MB.
  static Future<List<int>> _readAll(Stream<List<int>> s) async {
    final b = BytesBuilder(copy: false);
    await for (final chunk in s) {
      b.add(chunk);
      if (b.length > 200 * 1024 * 1024) throw Exception('payload too large');
    }
    return b.takeBytes();
  }

  // -------------------------------------------------------------------------
  // Client side
  // -------------------------------------------------------------------------

  /// Identifies this device and proves that it knows the sync code.
  Map<String, String> _headers() {
    final ts = DateTime.now().millisecondsSinceEpoch;
    return {
      'x-ta-device': store.deviceId,
      'x-ta-name': store.settings.deviceName,
      'x-ta-ts': '$ts',
      'x-ta-sig': signRequest(store.settings.syncCode, store.deviceId, ts),
      if (_server != null) 'x-ta-port': '${_server!.port}',
    };
  }

  Uri _uri(String host, int port, String path) =>
      Uri(scheme: 'http', host: host, port: port, path: path);

  /// Checks that a manually entered address is a device in the same group.
  Future<Peer> hello(String host, int port) async {
    final r = await _client
        .get(_uri(host, port, '/hello'), headers: _headers())
        .timeout(const Duration(seconds: 8));
    if (r.statusCode == 403) {
      throw Exception('That device uses a different sync code.');
    }
    if (r.statusCode != 200) throw Exception('Unexpected reply ${r.statusCode}');
    final j = jsonDecode(r.body);
    return Peer(
        id: j['id'], name: j['name'], transport: PeerTransport.wifi, host: host, port: port);
  }

  /// Two-way sync with one peer: send our data, merge theirs, fetch photos.
  Future<int> syncWith(Peer peer) async {
    final r = await _client
        .post(_uri(peer.host!, peer.port!, '/sync'),
            headers: {..._headers(), 'content-type': 'application/octet-stream'},
            body: packSnapshot(store.db))
        .timeout(const Duration(minutes: 2));
    if (r.statusCode == 403) {
      throw Exception('${peer.name} uses a different sync code.');
    }
    if (r.statusCode != 200) throw Exception('Sync failed (${r.statusCode})');
    final remote = await compute(unpackSnapshot, r.bodyBytes);
    final n = store.mergeRemote(remote);
    await pullMedia(peer.host!, peer.port!, peer.id);
    return n;
  }

  /// Downloads photos referenced by our records that this device lacks.
  Future<void> pullMedia(String host, int port, String peerId) async {
    // Both sides start a pull after a sync; one per device is enough.
    if (!_pullingFrom.add(peerId)) return;
    var got = 0;
    try {
      for (final name in store.db.referencedFiles()) {
        if (!isSafeMediaName(name) || await store.hasMedia(name)) continue;
        if (await _download(host, port, name)) got++;
      }
    } finally {
      _pullingFrom.remove(peerId);
    }
    if (got > 0) {
      onLog('Copied $got photo(s)');
      onChanged();
    }
  }

  /// Copies one file. Returns false if the other device does not have it or
  /// the connection failed; the next sync tries again.
  Future<bool> _download(String host, int port, String name) async {
    try {
      final r = await _client
          .get(_uri(host, port, '/media/$name'), headers: _headers())
          .timeout(const Duration(minutes: 2));
      if (r.statusCode != 200) return false;
      // Write to a temporary name first, so that an interrupted copy is never
      // mistaken for the finished photo.
      final tmp = store.mediaFile('$name.part');
      await tmp.writeAsBytes(r.bodyBytes, flush: true);
      await tmp.rename(store.mediaFile(name).path);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// This device's IPv4 addresses, shown so another device can connect by hand.
  static Future<List<String>> localAddresses() async {
    try {
      final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      return [
        for (final i in ifaces)
          for (final a in i.addresses)
            if (!a.isLoopback) a.address
      ];
    } catch (_) {
      return [];
    }
  }
}
