/// Process-wide count shared by operations that access backup and restore data.
final class BackupActivity {
  BackupActivity._();

  static int _depth = 0;
  static bool externalActive = false;

  /// Whether any backup-class task is running right now.
  static bool get isActive => _depth > 0;

  /// LAN sync spans export, transfer and import, outside the normal backup
  /// progress dialog. Block both scheduled tasks and other interactive work.
  static bool tryBeginLanSync() {
    if (isActive || externalActive) return false;
    externalActive = true;
    begin();
    return true;
  }

  static void endLanSync() {
    externalActive = false;
    end();
  }

  static void begin() => _depth += 1;

  static void end() {
    if (_depth > 0) _depth -= 1;
  }

  /// Test-only: drops any depth a failed test left behind.
  static void debugReset() {
    _depth = 0;
    externalActive = false;
  }
}
