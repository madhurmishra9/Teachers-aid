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

/// Rebuilds a message from the frames described at the top of this file.
class _Assembler {
  int expected = -1; // announced length, or -1 when no message is open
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
        final announced = expected;
        expected = -1;
        if (announced >= 0 && out.length != announced) {
          throw Exception('Bluetooth transfer incomplete (${out.length}/$announced bytes)');
        }
        return out;
    }
    return null;
  }
}

/// Splits [data] into frames of at most [chunk] data bytes.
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

/// Finds devices of the same group over Bluetooth and exchanges changes.
class BleSync {
  final AppStore store;
  final void Function(Peer) onPeer;
  final void Function(String) onLog;

  bool peripheralActive = false;
  bool centralActive = false;
  final _assemblers = <String, _Assembler>{};
  final _peripheralMtu = <String, int>{}; // packet size per connected device
  final _lastSync = <String, int>{}; // peer tag -> ms of last successful sync
  final _busy = <String>{}; // tags of devices being synced right now
  StreamSubscription? _scanSub;
  Timer? _scanTimer;

  BleSync(this.store, {required this.onPeer, required this.onLog});

  String get _myTag => deviceTag(store.deviceId);
  /// Advertised name, see [_groupMemberTag]. Kept to 8 characters because
  /// Bluetooth adverts have very little space.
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
    } catch (_) {
      // Bluetooth was switched off meanwhile.
    }
    try {
      if (peripheralActive) await bp.BlePeripheral.stopAdvertising();
    } catch (_) {
      // Bluetooth was switched off meanwhile.
    }
    centralActive = false;
    peripheralActive = false;
  }

  // -------------------------------------------------------------------------
  // Peripheral (GATT server)
  // -------------------------------------------------------------------------

  /// Makes this device visible and accepts connections from others.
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

  /// Collects frames from a connected device until its message is complete.
  void _onCentralFrame(String deviceId, List<int> frame) {
    final a = _assemblers.putIfAbsent(deviceId, _Assembler.new);
    try {
      final msg = a.add(frame);
      if (msg != null) unawaited(_answerCentral(deviceId, msg));
    } catch (e) {
      onLog('Bluetooth: $e');
    }
  }

  /// Merges the changes we received and sends ours back.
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
      // Notifications are not acknowledged; a short pause avoids lost packets.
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

  /// Looks for nearby devices for a few seconds; results go to [_onScan].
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
    for (final r in results) {
      final tag = _groupMemberTag(r.advertisementData.advName);
      if (tag == null || tag == _myTag) continue;
      onPeer(Peer(
        id: tag,
        name: 'Bluetooth device $tag',
        transport: PeerTransport.bluetooth,
        status: 'nearby',
      ));
      if (!_shouldConnect(tag)) continue;
      unawaited(syncWithDevice(r.device, tag).catchError((e) {
        onLog('Bluetooth sync with $tag failed: $e');
        return 0;
      }));
    }
  }

  /// Reads the device tag from an advertised name such as "Tabc1234": "T",
  /// three characters of the group tag, then the device tag. Returns null for
  /// other devices and other groups.
  String? _groupMemberTag(String name) {
    final myGroup = groupTag(store.settings.syncCode).substring(0, 3);
    return name.length == 8 && name.startsWith('T$myGroup') ? name.substring(4) : null;
  }

  bool _shouldConnect(String tag) {
    // Only one side connects. If we can't advertise, the other side can't see
    // us, so we always connect.
    final ourTurn = !peripheralActive || _myTag.compareTo(tag) < 0;
    final sinceLastSync = DateTime.now().millisecondsSinceEpoch - (_lastSync[tag] ?? 0);
    final recent = sinceLastSync < const Duration(minutes: 3).inMilliseconds;
    return ourTurn && !recent && !_busy.contains(tag);
  }

  /// Connects to a nearby device, exchanges changes both ways and returns the
  /// number of changes received.
  Future<int> syncWithDevice(BluetoothDevice device, String tag) async {
    _busy.add(tag);
    try {
      await _connect(device);
      final (:rx, :tx) = await _findCharacteristics(device);
      final reply = _collectReply(device, tx);
      await tx.setNotifyValue(true);

      // Every packet loses 3 bytes to Bluetooth and 1 to our frame type, so
      // 508 bytes fit into the largest packet we ask for (512).
      final chunk = max(20, min(device.mtuNow - 4, 508));
      for (final f in _frames(_changesFor(tag), chunk)) {
        await rx.write(f, withoutResponse: false);
      }
      return _mergeReply(tag, await reply.timeout(const Duration(minutes: 3)));
    } finally {
      _busy.remove(tag);
      try {
        await device.disconnect();
      } catch (_) {
        // Already disconnected.
      }
    }
  }

  Future<void> _connect(BluetoothDevice device) async {
    await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 20));
    if (!Platform.isAndroid) return; // other systems negotiate this themselves
    try {
      await device.requestMtu(512);
    } catch (_) {
      // Keep the default packet size: slower, but it works.
    }
  }

  /// The channels to write to ([rx], seen from the other device) and to
  /// receive from ([tx]).
  Future<({BluetoothCharacteristic rx, BluetoothCharacteristic tx})> _findCharacteristics(
      BluetoothDevice device) async {
    final services = await device.discoverServices();
    final service = services.firstWhere((s) => s.uuid == Guid(_serviceUuid));
    BluetoothCharacteristic find(String uuid) =>
        service.characteristics.firstWhere((c) => c.uuid == Guid(uuid));
    return (rx: find(_rxUuid), tx: find(_txUuid));
  }

  /// Starts listening and completes when the whole reply has arrived.
  Future<Uint8List> _collectReply(BluetoothDevice device, BluetoothCharacteristic tx) {
    final done = Completer<Uint8List>();
    final assembler = _Assembler();
    final sub = tx.onValueReceived.listen((frame) {
      if (done.isCompleted) return;
      try {
        final message = assembler.add(frame);
        if (message != null) done.complete(message);
      } catch (e) {
        done.completeError(e);
      }
    });
    device.cancelWhenDisconnected(sub);
    return done.future;
  }

  /// Our changes since the last sync with this device, compressed.
  List<int> _changesFor(String tag) {
    final last = _lastSync[tag] ?? 0;
    // Go back one more day to allow for clock differences between devices.
    final since = last == 0 ? 0 : last - const Duration(days: 1).inMilliseconds;
    return gzip.encode(utf8.encode(jsonEncode({
      'name': store.settings.deviceName,
      'tag': _myTag,
      'since': since,
      'data': store.db.changedSince(since).toJson(),
    })));
  }

  /// Merges the other device's changes and returns how many there were.
  int _mergeReply(String tag, Uint8List reply) {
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
  }
}
