import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_bluetooth_serial/flutter_bluetooth_serial.dart';
import 'package:permission_handler/permission_handler.dart';

enum BluetoothConnectionState {
  disconnected,
  scanning,
  connecting,
  connected,
  error,
}

class BluetoothSensorReading {
  final double temperature;
  final double humidity;
  final int npk;
  final int moisture;
  final double? ph;
  final double? ec;

  const BluetoothSensorReading({
    required this.temperature,
    required this.humidity,
    required this.npk,
    required this.moisture,
    this.ph,
    this.ec,
  });

  bool get hasExtendedSoilMetrics => ph != null && ec != null;
}

class BluetoothManagerService extends ChangeNotifier {
  static const int maxBufferLength = 4096;

  // ─── State ───────────────────────────────────────
  BluetoothState bluetoothState = BluetoothState.UNKNOWN;
  BluetoothDevice? connectedDevice;
  List<BluetoothDevice> devicesList = [];
  BluetoothConnection? connection;

  bool isConnecting = false;
  bool isConnected = false;
  bool isScanning = false;
  bool autoReconnect = false;

  String errorMessage = '';
  BluetoothConnectionState state = BluetoothConnectionState.disconnected;

  final List<String> sentCommandLogs = [];
  String _buffer = '';
  StreamSubscription<BluetoothState>? _stateSubscription;
  BluetoothSensorReading? latestReading;

  Function(double temp, double humidity, int npk, int moisture)?
      onDataReceivedCallback;
  void Function(BluetoothSensorReading reading)? onTelemetryReceived;

  // ─── Constructor ─────────────────────────────────
  BluetoothManagerService({bool requestPermissionsOnInit = true}) {
    if (requestPermissionsOnInit) {
      requestPermissions();
    }
  }

  // ─── Derived getters ─────────────────────────────
  List<BluetoothDevice> get devices => devicesList;

  String get statusLabel {
    switch (state) {
      case BluetoothConnectionState.connected:
        return connectedDevice?.name ?? 'Connected';
      case BluetoothConnectionState.connecting:
        return 'Connecting…';
      case BluetoothConnectionState.scanning:
        return 'Scanning for devices…';
      case BluetoothConnectionState.error:
        return errorMessage.isNotEmpty ? errorMessage : 'Connection error';
      case BluetoothConnectionState.disconnected:
        return 'Not connected';
    }
  }

  // ─── Permissions & Setup ─────────────────────────
  Future<void> requestPermissions() async {
    try {
      await [
        Permission.bluetooth,
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
        Permission.location,
      ].request();

      final btState = await FlutterBluetoothSerial.instance.state;
      bluetoothState = btState;
      notifyListeners();

      if (btState == BluetoothState.STATE_ON) {
        getPairedDevices();
      }

      _stateSubscription?.cancel();
      _stateSubscription = FlutterBluetoothSerial.instance
          .onStateChanged()
          .listen((BluetoothState s) {
        bluetoothState = s;
        if (s == BluetoothState.STATE_ON) {
          getPairedDevices();
        }
        notifyListeners();
      });
    } catch (e) {
      debugPrint('Bluetooth serial channel not supported on this platform: $e');
    }
  }

  // ─── Scan / Refresh paired devices ───────────────
  Future<void> startScan() async {
    isScanning = true;
    state = BluetoothConnectionState.scanning;
    errorMessage = '';
    notifyListeners();
    await getPairedDevices();
    isScanning = false;
    if (state == BluetoothConnectionState.scanning) {
      state = BluetoothConnectionState.disconnected;
    }
    notifyListeners();
  }

  Future<void> getPairedDevices() async {
    try {
      devicesList = await FlutterBluetoothSerial.instance.getBondedDevices();
      notifyListeners();
    } catch (e) {
      debugPrint('Error fetching paired devices: $e');
    }
  }

  // ─── Connect ─────────────────────────────────────
  Future<bool> connectToDevice(BluetoothDevice device) async {
    isConnecting = true;
    state = BluetoothConnectionState.connecting;
    errorMessage = '';
    notifyListeners();

    try {
      connection = await BluetoothConnection.toAddress(device.address);
      isConnected = true;
      isConnecting = false;
      connectedDevice = device;
      state = BluetoothConnectionState.connected;
      notifyListeners();

      connection!.input!.listen(_onDataReceived).onDone(() {
        isConnected = false;
        connectedDevice = null;
        state = BluetoothConnectionState.disconnected;
        notifyListeners();
        if (autoReconnect) {
          Future.delayed(const Duration(seconds: 3), () => connectToDevice(device));
        }
      });
      return true;
    } catch (e) {
      isConnecting = false;
      isConnected = false;
      errorMessage = 'Failed to connect to ${device.name ?? device.address}';
      state = BluetoothConnectionState.error;
      notifyListeners();
      return false;
    }
  }

  // ─── Disconnect ──────────────────────────────────
  void disconnect() {
    connection?.dispose();
    isConnected = false;
    connectedDevice = null;
    state = BluetoothConnectionState.disconnected;
    notifyListeners();
  }

  // ─── Auto-reconnect toggle ───────────────────────
  void setAutoReconnect(bool value) {
    autoReconnect = value;
    notifyListeners();
  }

  // ─── Send command ────────────────────────────────
  void sendCommand(String command) {
    final timestamp = DateTime.now().toIso8601String().substring(11, 19);
    sentCommandLogs.insert(0, '[$timestamp] Tx: $command');
    if (sentCommandLogs.length > 30) sentCommandLogs.removeLast();
    notifyListeners();

    if (isConnected && connection != null && connection!.isConnected) {
      try {
        connection!.output.add(ascii.encode('$command\n'));
        connection!.output.allSent;
      } catch (e) {
        debugPrint('Error transmitting BT packet: $e');
      }
    }
  }

  // ─── Data receive ────────────────────────────────
  @visibleForTesting
  int get bufferedLength => _buffer.length;

  @visibleForTesting
  void processIncomingBytes(Uint8List data) => _onDataReceived(data);

  /// Parses a single trimmed CSV telemetry line in either legacy 4-field
  /// (`temp,hum,npk,moist`) or extended 6-field (`temp,hum,npk,moist,ph,ec`)
  /// format. Returns `null` when malformed or containing non-finite values.
  static BluetoothSensorReading? parseTelemetryLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return null;

    final values = trimmed.split(',').map((v) => v.trim()).toList();
    if (values.length != 4 && values.length != 6) {
      return null;
    }

    final temp = double.tryParse(values[0]);
    final hum = double.tryParse(values[1]);
    final npk = int.tryParse(values[2]);
    final moist = int.tryParse(values[3]);

    if (temp == null ||
        hum == null ||
        npk == null ||
        moist == null ||
        !temp.isFinite ||
        !hum.isFinite) {
      return null;
    }

    double? ph;
    double? ec;
    if (values.length == 6) {
      ph = double.tryParse(values[4]);
      ec = double.tryParse(values[5]);
      if (ph == null || ec == null || !ph.isFinite || !ec.isFinite) {
        return null;
      }
    }

    return BluetoothSensorReading(
      temperature: temp,
      humidity: hum,
      npk: npk,
      moisture: moist,
      ph: ph,
      ec: ec,
    );
  }

  void _onDataReceived(Uint8List data) {
    final incoming = utf8.decode(data, allowMalformed: true);
    _buffer += incoming;

    while (true) {
      final newlineIndex = _buffer.indexOf('\n');
      if (newlineIndex == -1) break;

      final completeLine = _buffer.substring(0, newlineIndex).trim();
      _buffer = _buffer.substring(newlineIndex + 1);

      if (completeLine.isNotEmpty) {
        _processTelemetryLine(completeLine);
      }
    }

    // Discard runaway partial frames that exceed the cap without a newline.
    if (_buffer.length > maxBufferLength) {
      _buffer = '';
    }
  }

  void _processTelemetryLine(String line) {
    final reading = parseTelemetryLine(line);
    if (reading == null) return;

    latestReading = reading;
    onDataReceivedCallback?.call(
      reading.temperature,
      reading.humidity,
      reading.npk,
      reading.moisture,
    );
    onTelemetryReceived?.call(reading);
  }

  @override
  void dispose() {
    _stateSubscription?.cancel();
    connection?.dispose();
    super.dispose();
  }
}
