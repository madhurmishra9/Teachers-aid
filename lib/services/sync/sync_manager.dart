// Coordinates Wi-Fi and Bluetooth sync and keeps devices in step
// automatically: syncs when a device of the group appears, shortly after
// local changes, and every few minutes.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../store.dart';
import 'ble_sync.dart';
import 'lan_sync.dart';
import 'sync_common.dart';

/// Runs both kinds of sync and holds the devices found and the activity log.
class SyncManager extends ChangeNotifier {
  final AppStore store;
  late final LanSync lan;
  late final BleSync ble;

  final Map<String, Peer> peers = {}; // "wifi:<id>" or "bluetooth:<tag>" -> device
  final List<String> log = [];
  bool syncing = false;
  Timer? _periodic;
  Timer? _debounce;
  bool _applyingRemote = false; // ignore changes that come from a sync itself

  SyncManager(this.store) {
    lan = LanSync(store, onPeer: _onPeer, onLog: _log, onChanged: () {});
    ble = BleSync(store, onPeer: _onPeer, onLog: _log);
  }

  /// Starts syncing now, after local changes and every few minutes.
  Future<void> start() async {
    await _startTransports();
    store.addListener(_onLocalChange);
    _periodic = Timer.periodic(const Duration(minutes: 3), (_) => syncAll(quiet: true));
  }

  Future<void> _startTransports() async {
    if (store.settings.autoSyncWifi) {
      try {
        await lan.start();
      } catch (e) {
        _log('Wi-Fi sync could not start: $e');
      }
    }
    if (store.settings.bluetoothSync) {
      try {
        await ble.start();
      } catch (e) {
        _log('Bluetooth sync could not start: $e');
      }
    }
    notifyListeners();
  }

  /// Call after the sync code, device name or transport switches change.
  Future<void> restart() async {
    await lan.stop();
    await ble.stop();
    peers.clear();
    await _startTransports();
  }

  @override
  void dispose() {
    _periodic?.cancel();
    _debounce?.cancel();
    store.removeListener(_onLocalChange);
    lan.stop();
    ble.stop();
    super.dispose();
  }

  /// Errors raised in the background by networking plugins.
  void reportError(Object e) => _log('Background sync error: $e');

  /// Adds a line with the time to the activity log, newest first.
  void _log(String m) {
    final t = DateTime.now();
    log.insert(0,
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}  $m');
    if (log.length > 200) log.removeLast();
    notifyListeners();
  }

  /// Adds or updates a device. A new one on Wi-Fi is synced right away.
  void _onPeer(Peer p) {
    final key = '${p.transport.name}:${p.id}';
    final existing = peers[key];
    final isNew = existing == null;
    if (existing != null) {
      existing.name = p.name;
      existing.host = p.host ?? existing.host;
      existing.port = p.port ?? existing.port;
      if (p.lastSync != null) existing.lastSync = p.lastSync;
      existing.status = p.status;
    } else {
      peers[key] = p;
      if (p.transport == PeerTransport.wifi) _log('Found ${p.name} on Wi-Fi');
    }
    notifyListeners();
    if (isNew && p.transport == PeerTransport.wifi) {
      unawaited(syncPeer(peers[key]!, quiet: true));
    }
  }

  /// Waits until the teacher pauses for a few seconds, then syncs.
  void _onLocalChange() {
    if (_applyingRemote || syncing) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 8), () => syncAll(quiet: true));
  }

  /// Syncs with one Wi-Fi device. [quiet] keeps routine syncs out of the log.
  /// Bluetooth devices are synced by [BleSync] when a scan finds them.
  Future<void> syncPeer(Peer p, {bool quiet = false}) async {
    if (p.transport != PeerTransport.wifi) return;
    try {
      p.status = 'syncing…';
      notifyListeners();
      _applyingRemote = true;
      final n = await lan.syncWith(p);
      p
        ..lastSync = DateTime.now()
        ..status = 'synced';
      if (!quiet || n > 0) _log('Synced with ${p.name}: $n change(s) received');
    } catch (e) {
      p.status = 'unreachable';
      if (!quiet) _log('Could not sync with ${p.name}: $e');
    } finally {
      _applyingRemote = false;
      notifyListeners();
    }
  }

  /// Syncs with every known device.
  Future<void> syncAll({bool quiet = false}) async {
    if (syncing) return;
    syncing = true;
    notifyListeners();
    try {
      for (final p in peers.values.where((p) => p.transport == PeerTransport.wifi).toList()) {
        await syncPeer(p, quiet: quiet);
      }
      if (!quiet && store.settings.bluetoothSync) await ble.scanNow();
      if (!quiet && peers.isEmpty) {
        _log('No other devices found yet. Make sure they use the same sync '
            'code and are on the same Wi-Fi or have Bluetooth on.');
      }
    } finally {
      syncing = false;
      notifyListeners();
    }
  }

  /// Connect by typing the other device's address (e.g. 192.168.1.20:47820).
  Future<void> addManual(String address) async {
    final parts = address.trim().split(':');
    final host = parts[0];
    final port = parts.length > 1 ? int.tryParse(parts[1]) ?? syncPreferredPort : syncPreferredPort;
    final p = await lan.hello(host, port);
    if (p.id == store.deviceId) throw Exception('That is this device.');
    _onPeer(p);
  }
}
