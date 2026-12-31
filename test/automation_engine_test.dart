import 'package:flutter_test/flutter_test.dart';
import 'package:terra_link/services/automation_engine.dart';
import 'package:terra_link/services/bluetooth_service.dart';

class RecordingBluetoothService extends BluetoothManagerService {
  final List<String> commands = <String>[];

  RecordingBluetoothService() : super(requestPermissionsOnInit: false);

  @override
  void sendCommand(String command) {
    commands.add(command);
    super.sendCommand(command);
  }
}

void main() {
  group('AutomationEngineService', () {
    late RecordingBluetoothService bt;
    late DateTime now;
    late AutomationEngineService engine;

    setUp(() {
      bt = RecordingBluetoothService();
      now = DateTime(2026, 12, 31, 14, 0, 0);
      engine = AutomationEngineService(
        bluetoothService: bt,
        clock: () => now,
      );
    });

    tearDown(() {
      engine.dispose();
      bt.dispose();
    });

    test('triggers hysteresis ON and OFF transitions after cooldown', () {
      // Initial dry/hot/arid readings activate mist, fan, and irrigation.
      engine.evaluateRules(
        currentTemp: 35.0,
        currentHumidity: 40.0,
        currentSoilMoisture: 150.0,
      );

      expect(engine.isMistPumpActive, isTrue);
      expect(engine.isCoolingFanActive, isTrue);
      expect(engine.isIrrigationActive, isTrue);
      expect(bt.commands, ['MIST:ON', 'FAN:ON', 'PUMP:ON']);

      bt.commands.clear();
      now = now.add(AutomationEngineService.defaultCooldown);

      // Inside hysteresis deadbands -> stay ON.
      engine.evaluateRules(
        currentTemp: 31.0, // > 32 - 2 = 30
        currentHumidity: 52.0, // < 50 + 5 = 55
        currentSoilMoisture: 250.0, // < 200 + 100 = 300
      );
      expect(engine.isMistPumpActive, isTrue);
      expect(engine.isCoolingFanActive, isTrue);
      expect(engine.isIrrigationActive, isTrue);
      expect(bt.commands, isEmpty);

      // Past recovery thresholds -> turn OFF.
      engine.evaluateRules(
        currentTemp: 30.0,
        currentHumidity: 55.0,
        currentSoilMoisture: 300.0,
      );
      expect(engine.isMistPumpActive, isFalse);
      expect(engine.isCoolingFanActive, isFalse);
      expect(engine.isIrrigationActive, isFalse);
      expect(bt.commands, ['MIST:OFF', 'FAN:OFF', 'PUMP:OFF']);
    });

    test('fails safe by shutting off all active actuators when master is disabled', () {
      engine.updateNightRule(enabled: true);
      now = DateTime(2026, 12, 31, 23, 0, 0);

      engine.evaluateRules(
        currentTemp: 36.0,
        currentHumidity: 35.0,
        currentSoilMoisture: 120.0,
      );

      expect(engine.isMistPumpActive, isTrue);
      expect(engine.isCoolingFanActive, isTrue);
      expect(engine.isIrrigationActive, isTrue);
      expect(engine.isNightModeActive, isTrue);
      bt.commands.clear();

      // Immediately disable master automation (inside cooldown window):
      // all active actuators must turn OFF without waiting for cooldown.
      now = now.add(const Duration(seconds: 2));
      engine.toggleSmartAutomation(false);

      expect(engine.isSmartAutomationEnabled, isFalse);
      expect(engine.isMistPumpActive, isFalse);
      expect(engine.isCoolingFanActive, isFalse);
      expect(engine.isIrrigationActive, isFalse);
      expect(engine.isNightModeActive, isFalse);
      expect(bt.commands, ['MIST:OFF', 'FAN:OFF', 'PUMP:OFF', 'NIGHT:OFF']);
    });

    test('evaluateRules shuts off stale active actuators if master is disabled', () {
      engine.evaluateRules(
        currentTemp: 35.0,
        currentHumidity: 60.0,
        currentSoilMoisture: 350.0,
      );
      expect(engine.isCoolingFanActive, isTrue);
      bt.commands.clear();

      // Simulate master flag disabled directly without going through toggleSmartAutomation.
      engine.isSmartAutomationEnabled = false;
      engine.evaluateRules(
        currentTemp: 35.0,
        currentHumidity: 60.0,
        currentSoilMoisture: 350.0,
      );

      expect(engine.isCoolingFanActive, isFalse);
      expect(bt.commands, ['FAN:OFF']);
    });

    test('uses injected Clock for night mode boundaries (22:00 - 05:59)', () {
      engine.updateNightRule(enabled: true);

      // 21:59 -> daytime, stays OFF.
      now = DateTime(2026, 12, 31, 21, 59, 0);
      engine.evaluateRules(
        currentTemp: 26.0,
        currentHumidity: 65.0,
        currentSoilMoisture: 350.0,
      );
      expect(engine.isNightModeActive, isFalse);
      expect(bt.commands, isEmpty);

      // 22:00 -> night starts, turns ON.
      now = DateTime(2026, 12, 31, 22, 0, 0);
      engine.evaluateRules(
        currentTemp: 26.0,
        currentHumidity: 65.0,
        currentSoilMoisture: 350.0,
      );
      expect(engine.isNightModeActive, isTrue);
      expect(bt.commands, ['NIGHT:ON']);

      // 05:59 next day -> still night, stays ON.
      bt.commands.clear();
      now = DateTime(2027, 1, 1, 5, 59, 0);
      engine.evaluateRules(
        currentTemp: 26.0,
        currentHumidity: 65.0,
        currentSoilMoisture: 350.0,
      );
      expect(engine.isNightModeActive, isTrue);
      expect(bt.commands, isEmpty);

      // 06:00 -> daytime resumes, turns OFF.
      now = DateTime(2027, 1, 1, 6, 0, 0);
      engine.evaluateRules(
        currentTemp: 26.0,
        currentHumidity: 65.0,
        currentSoilMoisture: 350.0,
      );
      expect(engine.isNightModeActive, isFalse);
      expect(bt.commands, ['NIGHT:OFF']);
    });

    test('enforces per-actuator minimum cooldown independently', () {
      // Turn Mist ON at t=0.
      engine.evaluateRules(
        currentTemp: 26.0,
        currentHumidity: 40.0,
        currentSoilMoisture: 350.0,
      );
      expect(engine.isMistPumpActive, isTrue);
      expect(bt.commands, ['MIST:ON']);

      // At t=10s (< 30s cooldown): Mist recovery is blocked, but Fan can still
      // turn ON immediately because cooldown is tracked per actuator.
      bt.commands.clear();
      now = now.add(const Duration(seconds: 10));
      expect(
        engine.cooldownRemaining(AutomationActuator.mist),
        const Duration(seconds: 20),
      );
      expect(
        engine.cooldownRemaining(AutomationActuator.fan),
        Duration.zero,
      );

      engine.evaluateRules(
        currentTemp: 35.0,
        currentHumidity: 70.0,
        currentSoilMoisture: 350.0,
      );
      expect(engine.isMistPumpActive, isTrue);
      expect(engine.isCoolingFanActive, isTrue);
      expect(bt.commands, ['FAN:ON']);

      // At t=29s: Mist still in cooldown (1s left).
      bt.commands.clear();
      now = now.add(const Duration(seconds: 19));
      engine.evaluateRules(
        currentTemp: 35.0,
        currentHumidity: 70.0,
        currentSoilMoisture: 350.0,
      );
      expect(engine.isMistPumpActive, isTrue);
      expect(bt.commands, isEmpty);

      // At t=30s: Mist cooldown elapsed -> turns OFF, while Fan (triggered at
      // t=10s, only 20s elapsed) remains in cooldown.
      now = now.add(const Duration(seconds: 1));
      engine.evaluateRules(
        currentTemp: 28.0,
        currentHumidity: 70.0,
        currentSoilMoisture: 350.0,
      );
      expect(engine.isMistPumpActive, isFalse);
      expect(engine.isCoolingFanActive, isTrue);
      expect(bt.commands, ['MIST:OFF']);
    });

    test('disabling individual rules immediately shuts off active actuators', () {
      engine.updateNightRule(enabled: true);
      now = DateTime(2026, 12, 31, 23, 0, 0);
      engine.evaluateRules(
        currentTemp: 36.0,
        currentHumidity: 35.0,
        currentSoilMoisture: 120.0,
      );
      bt.commands.clear();

      engine.updateMistRule(enabled: false);
      engine.updateOverheatRule(enabled: false);
      engine.updateIrrigationRule(enabled: false);
      engine.updateNightRule(enabled: false);

      expect(engine.isMistPumpActive, isFalse);
      expect(engine.isCoolingFanActive, isFalse);
      expect(engine.isIrrigationActive, isFalse);
      expect(engine.isNightModeActive, isFalse);
      expect(bt.commands, ['MIST:OFF', 'FAN:OFF', 'PUMP:OFF', 'NIGHT:OFF']);
    });

    test('rejects negative cooldownDuration', () {
      expect(
        () => AutomationEngineService(
          bluetoothService: bt,
          cooldownDuration: const Duration(seconds: -1),
        ),
        throwsArgumentError,
      );
    });
  });
}
