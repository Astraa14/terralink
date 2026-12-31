import 'package:flutter/foundation.dart';
import 'bluetooth_service.dart';

typedef Clock = DateTime Function();

enum AutomationActuator { mist, fan, irrigation, night }

class AutomationEngineService extends ChangeNotifier {
  static const Duration defaultCooldown = Duration(seconds: 30);

  final BluetoothManagerService bluetoothService;
  final Clock _clock;
  final Duration cooldownDuration;
  final Map<AutomationActuator, DateTime> _lastCommandTimes = {};

  bool isSmartAutomationEnabled = true;

  // Rule 1: Mist Pump
  bool isMistTriggerEnabled = true;
  double mistHumidityThreshold = 50.0;
  bool isMistPumpActive = false;

  // Rule 2: Cooling Fan
  bool isOverheatingProtectionEnabled = true;
  double overheatTempThreshold = 32.0;
  bool isCoolingFanActive = false;

  // Rule 3: Night Optimization Light
  bool isNightOptimizationEnabled = false;
  bool isNightModeActive = false;

  // Rule 4: Soil Irrigation Pump
  bool isIrrigationTriggerEnabled = true;
  double soilMoistureMinThreshold = 200.0;
  bool isIrrigationActive = false;

  AutomationEngineService({
    required this.bluetoothService,
    Clock? clock,
    this.cooldownDuration = defaultCooldown,
  }) : _clock = clock ?? DateTime.now {
    if (cooldownDuration.isNegative) {
      throw ArgumentError.value(
        cooldownDuration,
        'cooldownDuration',
        'Cooldown duration cannot be negative',
      );
    }
  }

  /// Remaining cooldown for [actuator], or [Duration.zero] if ready to actuate.
  Duration cooldownRemaining(AutomationActuator actuator) {
    if (cooldownDuration == Duration.zero) return Duration.zero;
    final last = _lastCommandTimes[actuator];
    if (last == null) return Duration.zero;
    final elapsed = _clock().difference(last);
    if (elapsed >= cooldownDuration) return Duration.zero;
    if (elapsed.isNegative) return cooldownDuration;
    return cooldownDuration - elapsed;
  }

  bool _isCooldownElapsed(AutomationActuator actuator, DateTime now) {
    if (cooldownDuration == Duration.zero) return true;
    final last = _lastCommandTimes[actuator];
    if (last == null) return true;
    return now.difference(last) >= cooldownDuration;
  }

  void _recordAndSend(
    AutomationActuator actuator,
    String command,
    DateTime now,
  ) {
    _lastCommandTimes[actuator] = now;
    bluetoothService.sendCommand(command);
  }

  bool _shutOffAllActuators(DateTime now) {
    var changed = false;
    if (isMistPumpActive) {
      isMistPumpActive = false;
      _recordAndSend(AutomationActuator.mist, 'MIST:OFF', now);
      changed = true;
    }
    if (isCoolingFanActive) {
      isCoolingFanActive = false;
      _recordAndSend(AutomationActuator.fan, 'FAN:OFF', now);
      changed = true;
    }
    if (isIrrigationActive) {
      isIrrigationActive = false;
      _recordAndSend(AutomationActuator.irrigation, 'PUMP:OFF', now);
      changed = true;
    }
    if (isNightModeActive) {
      isNightModeActive = false;
      _recordAndSend(AutomationActuator.night, 'NIGHT:OFF', now);
      changed = true;
    }
    return changed;
  }

  void toggleSmartAutomation(bool val) {
    isSmartAutomationEnabled = val;
    if (!val) {
      _shutOffAllActuators(_clock());
    }
    notifyListeners();
  }

  void updateMistRule({bool? enabled, double? threshold}) {
    if (enabled != null) {
      isMistTriggerEnabled = enabled;
      if (!enabled && isMistPumpActive) {
        isMistPumpActive = false;
        _recordAndSend(AutomationActuator.mist, 'MIST:OFF', _clock());
      }
    }
    if (threshold != null) mistHumidityThreshold = threshold;
    notifyListeners();
  }

  void updateOverheatRule({bool? enabled, double? threshold}) {
    if (enabled != null) {
      isOverheatingProtectionEnabled = enabled;
      if (!enabled && isCoolingFanActive) {
        isCoolingFanActive = false;
        _recordAndSend(AutomationActuator.fan, 'FAN:OFF', _clock());
      }
    }
    if (threshold != null) overheatTempThreshold = threshold;
    notifyListeners();
  }

  void updateIrrigationRule({bool? enabled, double? threshold}) {
    if (enabled != null) {
      isIrrigationTriggerEnabled = enabled;
      if (!enabled && isIrrigationActive) {
        isIrrigationActive = false;
        _recordAndSend(AutomationActuator.irrigation, 'PUMP:OFF', _clock());
      }
    }
    if (threshold != null) soilMoistureMinThreshold = threshold;
    notifyListeners();
  }

  void updateNightRule({bool? enabled}) {
    if (enabled != null) {
      isNightOptimizationEnabled = enabled;
      if (!enabled && isNightModeActive) {
        isNightModeActive = false;
        _recordAndSend(AutomationActuator.night, 'NIGHT:OFF', _clock());
      }
    }
    notifyListeners();
  }

  bool _applyRule({
    required AutomationActuator actuator,
    required bool ruleEnabled,
    required bool currentlyActive,
    required bool shouldActivate,
    required bool shouldDeactivate,
    required String onCommand,
    required String offCommand,
    required void Function(bool active) setActive,
    required DateTime now,
  }) {
    if (!ruleEnabled) {
      if (!currentlyActive) return false;
      setActive(false);
      _recordAndSend(actuator, offCommand, now);
      return true;
    }

    if (shouldActivate && !currentlyActive) {
      if (!_isCooldownElapsed(actuator, now)) return false;
      setActive(true);
      _recordAndSend(actuator, onCommand, now);
      return true;
    }

    if (shouldDeactivate && currentlyActive) {
      if (!_isCooldownElapsed(actuator, now)) return false;
      setActive(false);
      _recordAndSend(actuator, offCommand, now);
      return true;
    }

    return false;
  }

  void evaluateRules({
    required double currentTemp,
    required double currentHumidity,
    required double currentSoilMoisture,
  }) {
    final now = _clock();
    if (!isSmartAutomationEnabled) {
      if (_shutOffAllActuators(now)) {
        notifyListeners();
      }
      return;
    }

    var changed = false;

    // 1. Mist Pump evaluation
    if (_applyRule(
      actuator: AutomationActuator.mist,
      ruleEnabled: isMistTriggerEnabled,
      currentlyActive: isMistPumpActive,
      shouldActivate: currentHumidity < mistHumidityThreshold,
      shouldDeactivate: currentHumidity >= (mistHumidityThreshold + 5.0),
      onCommand: 'MIST:ON',
      offCommand: 'MIST:OFF',
      setActive: (active) => isMistPumpActive = active,
      now: now,
    )) {
      changed = true;
    }

    // 2. Overheating Protection evaluation
    if (_applyRule(
      actuator: AutomationActuator.fan,
      ruleEnabled: isOverheatingProtectionEnabled,
      currentlyActive: isCoolingFanActive,
      shouldActivate: currentTemp > overheatTempThreshold,
      shouldDeactivate: currentTemp <= (overheatTempThreshold - 2.0),
      onCommand: 'FAN:ON',
      offCommand: 'FAN:OFF',
      setActive: (active) => isCoolingFanActive = active,
      now: now,
    )) {
      changed = true;
    }

    // 3. Soil Irrigation evaluation
    if (_applyRule(
      actuator: AutomationActuator.irrigation,
      ruleEnabled: isIrrigationTriggerEnabled,
      currentlyActive: isIrrigationActive,
      shouldActivate: currentSoilMoisture < soilMoistureMinThreshold,
      shouldDeactivate: currentSoilMoisture >= (soilMoistureMinThreshold + 100.0),
      onCommand: 'PUMP:ON',
      offCommand: 'PUMP:OFF',
      setActive: (active) => isIrrigationActive = active,
      now: now,
    )) {
      changed = true;
    }

    // 4. Night Mode Optimization evaluation
    final currentHour = now.hour;
    final isNightHour = currentHour >= 22 || currentHour < 6;
    if (_applyRule(
      actuator: AutomationActuator.night,
      ruleEnabled: isNightOptimizationEnabled,
      currentlyActive: isNightModeActive,
      shouldActivate: isNightHour,
      shouldDeactivate: !isNightHour,
      onCommand: 'NIGHT:ON',
      offCommand: 'NIGHT:OFF',
      setActive: (active) => isNightModeActive = active,
      now: now,
    )) {
      changed = true;
    }

    if (changed) {
      notifyListeners();
    }
  }
}
