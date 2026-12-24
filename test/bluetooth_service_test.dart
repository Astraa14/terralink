import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:terra_link/services/bluetooth_service.dart';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  group('BluetoothManagerService CSV framing and parsing', () {
    late BluetoothManagerService bt;

    setUp(() {
      bt = BluetoothManagerService(requestPermissionsOnInit: false);
    });

    tearDown(() {
      bt.dispose();
    });

    test('parses legacy 4-field CSV payload and fires both callbacks', () {
      final legacyReadings = <(double, double, int, int)>[];
      final structuredReadings = <BluetoothSensorReading>[];

      bt.onDataReceivedCallback = (t, h, npk, m) {
        legacyReadings.add((t, h, npk, m));
      };
      bt.onTelemetryReceived = structuredReadings.add;

      bt.processIncomingBytes(_bytes('28.4,62.0,430,310\n'));

      expect(legacyReadings, [(28.4, 62.0, 430, 310)]);
      expect(structuredReadings, hasLength(1));
      expect(structuredReadings.single.temperature, 28.4);
      expect(structuredReadings.single.humidity, 62.0);
      expect(structuredReadings.single.npk, 430);
      expect(structuredReadings.single.moisture, 310);
      expect(structuredReadings.single.ph, isNull);
      expect(structuredReadings.single.ec, isNull);
      expect(structuredReadings.single.hasExtendedSoilMetrics, isFalse);
      expect(bt.latestReading, same(structuredReadings.single));
      expect(bt.bufferedLength, 0);
    });

    test('parses extended 6-field CSV payload with ph and ec', () {
      final legacyReadings = <(double, double, int, int)>[];
      final structuredReadings = <BluetoothSensorReading>[];

      bt.onDataReceivedCallback = (t, h, npk, m) {
        legacyReadings.add((t, h, npk, m));
      };
      bt.onTelemetryReceived = structuredReadings.add;

      bt.processIncomingBytes(_bytes('27.5, 68.2, 415, 295, 6.45, 1.82\r\n'));

      expect(legacyReadings, [(27.5, 68.2, 415, 295)]);
      expect(structuredReadings, hasLength(1));
      final reading = structuredReadings.single;
      expect(reading.temperature, 27.5);
      expect(reading.humidity, 68.2);
      expect(reading.npk, 415);
      expect(reading.moisture, 295);
      expect(reading.ph, 6.45);
      expect(reading.ec, 1.82);
      expect(reading.hasExtendedSoilMetrics, isTrue);
    });

    test('processes all lines in a multi-line packet via while loop', () {
      final readings = <BluetoothSensorReading>[];
      bt.onTelemetryReceived = readings.add;

      bt.processIncomingBytes(
        _bytes(
          '25.0,55.0,400,280\n'
          '\r\n'
          '25.5,56.0,405,285,6.5,1.7\r\n'
          '26.0,57.0,410,290\n',
        ),
      );

      expect(readings, hasLength(3));
      expect(readings[0].temperature, 25.0);
      expect(readings[0].hasExtendedSoilMetrics, isFalse);
      expect(readings[1].temperature, 25.5);
      expect(readings[1].ph, 6.5);
      expect(readings[1].ec, 1.7);
      expect(readings[2].temperature, 26.0);
      expect(bt.bufferedLength, 0);
    });

    test('reassembles fragmented frames split across multiple chunks', () {
      final readings = <BluetoothSensorReading>[];
      bt.onTelemetryReceived = readings.add;

      bt.processIncomingBytes(_bytes('29.1,64.'));
      expect(readings, isEmpty);
      expect(bt.bufferedLength, 8);

      bt.processIncomingBytes(_bytes('3,440,320,'));
      expect(readings, isEmpty);

      bt.processIncomingBytes(_bytes('6.8,2.1\n30.0,'));
      expect(readings, hasLength(1));
      expect(readings.single.temperature, 29.1);
      expect(readings.single.ph, 6.8);
      expect(readings.single.ec, 2.1);
      expect(bt.bufferedLength, 5);

      bt.processIncomingBytes(_bytes('65.0,450,330\n'));
      expect(readings, hasLength(2));
      expect(readings[1].temperature, 30.0);
      expect(readings[1].moisture, 330);
      expect(bt.bufferedLength, 0);
    });

    test('ignores malformed lines, invalid field counts, and non-finite numbers', () {
      final readings = <BluetoothSensorReading>[];
      bt.onTelemetryReceived = readings.add;

      bt.processIncomingBytes(
        _bytes(
          'not,a,valid,line\n'
          '28.0,60.0,400\n'
          '28.0,60.0,400,300,6.5\n'
          '28.0,60.0,400,300,6.5,1.5,99\n'
          '28.0,60.0,400,300,bad,1.5\n'
          'NaN,60.0,400,300\n'
          '28.0,Infinity,400,300\n'
          '28.0,60.0,400,300,NaN,1.5\n'
          '28.2,61.0,410,305\n',
        ),
      );

      expect(readings, hasLength(1));
      expect(readings.single.temperature, 28.2);
    });

    test('handles malformed non-UTF8 serial bytes without throwing', () {
      final readings = <BluetoothSensorReading>[];
      bt.onTelemetryReceived = readings.add;

      bt.processIncomingBytes(Uint8List.fromList([0xFF, 0xFE, 0x0A]));
      bt.processIncomingBytes(_bytes('24.5,58.0,390,275\n'));

      expect(readings, hasLength(1));
      expect(readings.single.temperature, 24.5);
    });

    test('caps runaway buffer without newline and recovers on next valid frame', () {
      final readings = <BluetoothSensorReading>[];
      bt.onTelemetryReceived = readings.add;

      final oversized = 'x' * (BluetoothManagerService.maxBufferLength + 256);
      bt.processIncomingBytes(_bytes(oversized));

      expect(
        bt.bufferedLength,
        lessThanOrEqualTo(BluetoothManagerService.maxBufferLength),
      );
      expect(readings, isEmpty);

      bt.processIncomingBytes(_bytes('27.0,61.5,420,305,6.6,1.9\n'));
      expect(readings, hasLength(1));
      expect(readings.single.temperature, 27.0);
      expect(readings.single.ph, 6.6);
      expect(readings.single.ec, 1.9);
      expect(bt.bufferedLength, 0);
    });
  });
}
