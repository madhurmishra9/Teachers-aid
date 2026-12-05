// Bluetooth Low Energy sync – works without any Wi-Fi network.
//
// Roles
//  * Peripheral (GATT server, advertises): Android, iOS, macOS, Windows.
//  * Central (scans and connects):         Android, iOS, macOS, Windows, Linux.
// Every device advertises (where supported) and scans. When two devices of the
// same sync group see each other, the one with the smaller device tag
// connects, so each pair syncs once.
//
// Bluetooth is slow, so only records changed since the last sync with that
// device are sent, and photos are left for Wi-Fi.
//
// Wire format on both characteristics (data is gzip(JSON)):
//   0x01 + uint32 length   start of message
//   0x02 + bytes           data chunk
//   0x03                   end of message

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ble_peripheral/ble_peripheral.dart' as bp;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../models/models.dart';
import '../store.dart';
import 'sync_common.dart';

const _serviceUuid = '6e7a0001-7ea0-4a1d-9c5e-7eac4e125a1d';
const _rxUuid = '6e7a0002-7ea0-4a1d-9c5e-7eac4e125a1d'; // central -> peripheral
const _txUuid = '6e7a0003-7ea0-4a1d-9c5e-7eac4e125a1d'; // peripheral -> central

class _Assembler {
  int expected = -1;
  final BytesBuilder buf = BytesBuilder();

  /// Returns the complete message when an end frame arrives.
  Uint8List? add(List<int> frame) {
    if (frame.isEmpty) return null;
    switch (frame[0]) {
      case 0x01:
        buf.clear();
        expected = ByteData.sublistView(Uint8List.fromList(frame), 1, 5).getUint32(0);
      case 0x02:
        buf.add(frame.sublist(1));
      case 0x03:
        final out = buf.takeBytes();
        if (expected >= 0 && out.length != expected) {
          expected = -1;
          throw Exception('Bluetooth transfer incomplete (${out.length}/$expected bytes)');
        }
        expected = -1;
        return out;
    }
    return null;
  }
}

List<List<int>> _frames(List<int> data, int chunk) {
  final header = ByteData(5)
    ..setUint8(0, 0x01)
    ..setUint32(1, data.length);
  final out = <List<int>>[header.buffer.asUint8List()];
  for (var i = 0; i < data.length; i += chunk) {
    out.add([0x02, ...data.sublist(i, min(i + chunk, data.length))]);
  }
  out.add([0x03]);
  return out;
}

class BleSync {
  final AppStore store;
  final void Function(Peer) onPeer;
  final void Function(String) onLog;

  bool peripheralActive = false;
  bool centralActive = false;
  final _assemblers = <String, _Assembler>{};
  final _peripheralMtu = <String, int>{};
  final _lastSync = <String, int>{}; // peer tag -> ms of last successful sync
  final _busy = <String>{};
  StreamSubscription? _scanSub;
  Timer? _scanTimer;

  BleSync(this.store, {required this.onPeer, required this.onLog});

  String get _myTag => deviceTag(store.deviceId);
  String get _advName => 'T${groupTag(store.settings.syncCode).substring(0, 3)}$_myTag';

  static bool get _peripheralPlatform =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS || Platform.isWindows;

  Future<bool> _permissions() async {
    if (!Platform.isAndroid) return true;
    final res = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.bluetoothAdvertise,
      Permission.locationWhenInUse, // needed for scanning on Android 11 and older
    ].request();
    return res[Permission.bluetoothScan]?.isGranted != false &&
        res[Permission.bluetoothConnect]?.isGranted != false;
  }

  Future<void> start() async {
    if (!await _permissions()) {
      onLog('Bluetooth permission denied – Bluetooth sync is off.');
      return;
    }
    await _startPeripheral();
    await _startCentral();
  }

  Future<void> stop() async {
    _scanTimer?.cancel();
    await _scanSub?.cancel();
    try {
      if (centralActive) await FlutterBluePlus.stopScan();
    } catch (_) {}
    try {
      if (peripheralActive) await bp.BlePeripheral.stopAdvertising();
    } catch (_) {}
    centralActive = false;
    peripheralActive = false;
  }

  // -------------------------------------------------------------------------
  // Peripheral (GATT server)
  // -------------------------------------------------------------------------

  Future<void> _startPeripheral() async {
    if (!_peripheralPlatform) return;
    try {
      await bp.BlePeripheral.initialize();
      if (!await bp.BlePeripheral.isSupported()) return;
      await bp.BlePeripheral.clearServices();
      await bp.BlePeripheral.addService(bp.BleService(
        uuid: _serviceUuid,
        primary: true,
        characteristics: [
          bp.BleCharacteristic(
            uuid: _rxUuid,
            properties: [
              bp.CharacteristicProperties.write.index,
              bp.CharacteristicProperties.writeWithoutResponse.index,
            ],
            permissions: [bp.AttributePermissions.writeable.index],
            value: null,
          ),
          bp.BleCharacteristic(
            uuid: _txUuid,
            properties: [
              bp.CharacteristicProperties.read.index,
              bp.CharacteristicProperties.notify.index,
            ],
            permissions: [bp.AttributePermissions.readable.index],
            value: null,
          ),
        ],
      ));
      bp.BlePeripheral.setMtuChangeCallback((deviceId, mtu) => _peripheralMtu[deviceId] = mtu);
      bp.BlePeripheral.setWriteRequestCallback((deviceId, charId, offset, value) {
        if (charId.toLowerCase() == _rxUuid && value != null) {
          _onCentralFrame(deviceId, value);
        }
        return null;
      });
      await bp.BlePeripheral.startAdvertising(services: [_serviceUuid], localName: _advName);
      peripheralActive = true;
      onLog('Bluetooth: visible to nearby devices');
    } catch (e) {
      onLog('Bluetooth advertising unavailable on this device ($e)');
    }
  }

  void _onCentralFrame(String deviceId, List<int> frame) {
    final a = _assemblers.putIfAbsent(deviceId, _Assembler.new);
    try {
      final msg = a.add(frame);
      if (msg != null) unawaited(_answerCentral(deviceId, msg));
    } catch (e) {
      onLog('Bluetooth: $e');
    }
  }

  Future<void> _answerCentral(String deviceId, Uint8List msg) async {
    final env = jsonDecode(utf8.decode(gzip.decode(msg)));
    final remote = Snapshot.fromJson(Map<String, dynamic>.from(env['data']));
    final n = store.mergeRemote(remote);
    final since = (env['since'] as num?)?.toInt() ?? 0;
    final reply = gzip.encode(utf8.encode(jsonEncode({
      'name': store.settings.deviceName,
      'tag': _myTag,
      'data': store.db.changedSince(since).toJson(),
    })));
    final chunk = max(20, (_peripheralMtu[deviceId] ?? 23) - 4);
    for (final f in _frames(reply, chunk)) {
      await bp.BlePeripheral.updateCharacteristic(
          characteristicId: _txUuid, value: Uint8List.fromList(f), deviceId: deviceId);
      await Future.delayed(const Duration(milliseconds: 12));
    }
    onLog('Bluetooth: synced with ${env['name'] ?? 'a device'} ($n change(s) received)');
  }

  // -------------------------------------------------------------------------
  // Central (scanner / client)
  // -------------------------------------------------------------------------

  Future<void> _startCentral() async {
    try {
      if (!await FlutterBluePlus.isSupported) return;
      centralActive = true;
      _scanSub = FlutterBluePlus.onScanResults.listen(_onScan);
      _scanTimer = Timer.periodic(const Duration(seconds: 90), (_) => _scanOnce());
      unawaited(_scanOnce());
    } catch (e) {
      onLog('Bluetooth scanning unavailable ($e)');
    }
  }

  Future<void> _scanOnce() async {
    try {
      if (FlutterBluePlus.adapterStateNow != BluetoothAdapterState.on) return;
      if (FlutterBluePlus.isScanningNow) return;
      await FlutterBluePlus.startScan(
        withServices: [Guid(_serviceUuid)],
        timeout: const Duration(seconds: 12),
      );
    } catch (e) {
      onLog('Bluetooth scan failed: $e');
    }
  }

  /// Scans right away (used by the "Sync now" button).
  Future<void> scanNow() => _scanOnce();

  void _onScan(List<ScanResult> results) {
    final myGroup = groupTag(store.settings.syncCode).substring(0, 3);
    for (final r in results) {
      final name = r.advertisementData.advName;
      if (name.length != 8 || !name.startsWith('T$myGroup')) continue;
      final tag = name.substring(4);
      if (tag == _myTag) continue;
      final peer = Peer(
        id: tag,
        name: 'Bluetooth device $tag',
        transport: PeerTransport.bluetooth,
        status: 'nearby',
      );
      onPeer(peer);
      // One side connects. If we can't advertise, the other side can't see
      // us, so we always connect.
      final shouldConnect = !peripheralActive || _myTag.compareTo(tag) < 0;
      final recent = DateTime.now().millisecondsSinceEpoch - (_lastSync[tag] ?? 0) <
          const Duration(minutes: 3).inMilliseconds;
      if (shouldConnect && !recent && !_busy.contains(tag)) {
        unawaited(syncWithDevice(r.device, tag).catchError((e) {
          onLog('Bluetooth sync with $tag failed: $e');
          return 0;
        }));
      }
    }
  }

  Future<int> syncWithDevice(BluetoothDevice device, String tag) async {
    _busy.add(tag);
    try {
      await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 20));
      if (Platform.isAndroid) {
        try {
          await device.requestMtu(512);
        } catch (_) {}
      }
      final services = await device.discoverServices();
      final svc = services.firstWhere((s) => s.uuid == Guid(_serviceUuid));
      final rx = svc.characteristics.firstWhere((c) => c.uuid == Guid(_rxUuid));
      final tx = svc.characteristics.firstWhere((c) => c.uuid == Guid(_txUuid));

      final done = Completer<Uint8List>();
      final asm = _Assembler();
      final sub = tx.onValueReceived.listen((v) {
        try {
          final m = asm.add(v);
          if (m != null && !done.isCompleted) done.complete(m);
        } catch (e) {
          if (!done.isCompleted) done.completeError(e);
        }
      });
      device.cancelWhenDisconnected(sub);
      await tx.setNotifyValue(true);

      final since = _lastSync[tag] ?? 0;
      final payload = gzip.encode(utf8.encode(jsonEncode({
        'name': store.settings.deviceName,
        'tag': _myTag,
        // Allow for clock differences between devices.
        'since': since == 0 ? 0 : since - const Duration(days: 1).inMilliseconds,
        'data': store.db
            .changedSince(since == 0 ? 0 : since - const Duration(days: 1).inMilliseconds)
            .toJson(),
      })));
      final chunk = max(20, min(device.mtuNow - 4, 508));
      for (final f in _frames(payload, chunk)) {
        await rx.write(f, withoutResponse: false);
      }
      final reply = await done.future.timeout(const Duration(minutes: 3));
      final env = jsonDecode(utf8.decode(gzip.decode(reply)));
      final n = store.mergeRemote(Snapshot.fromJson(Map<String, dynamic>.from(env['data'])));
      _lastSync[tag] = DateTime.now().millisecondsSinceEpoch;
      onPeer(Peer(
          id: tag,
          name: env['name'] ?? 'Bluetooth device $tag',
          transport: PeerTransport.bluetooth,
          status: 'synced')
        ..lastSync = DateTime.now());
      onLog('Bluetooth: synced with ${env['name'] ?? tag} ($n change(s) received)');
      return n;
    } finally {
      _busy.remove(tag);
      try {
        await device.disconnect();
      } catch (_) {}
    }
  }
}
