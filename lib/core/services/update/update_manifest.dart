import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

enum UpdateTarget {
  macos,
  windowsSetup,
  windowsPortable,
  linuxAppImage,
  linuxDeb,
  linuxRpm,
  linuxTarGz,
  android,
  appStore,
  releasePage;

  bool get isLinuxManualPackage =>
      this == linuxDeb || this == linuxRpm || this == linuxTarGz;

  bool get external => this == appStore || this == releasePage;
}

class UpdatePlatform {
  const UpdatePlatform(
    this.target, {
    this.arch = '',
    this.noImpeller = false,
    this.appImagePath,
  });

  final UpdateTarget target;
  final String arch;
  final bool noImpeller;
  final String? appImagePath;

  static Future<UpdatePlatform> detect() async {
    const skia = bool.fromEnvironment('KELIVO_NO_IMPELLER');
    // Jelivo currently publishes native installers only for Android and Windows.
    if (Platform.isWindows) {
      final dir = p.dirname(Platform.resolvedExecutable);
      final installed = await File(p.join(dir, 'unins000.exe')).exists();
      return UpdatePlatform(
        installed ? UpdateTarget.windowsSetup : UpdateTarget.windowsPortable,
        noImpeller: skia,
      );
    }
    final abi = Abi.current();
    if (Platform.isAndroid) {
      final arch = {
        Abi.androidArm: 'armeabi-v7a',
        Abi.androidArm64: 'arm64-v8a',
        Abi.androidX64: 'x86_64',
      }[abi];
      if (arch != null) return UpdatePlatform(UpdateTarget.android, arch: arch);
    }
    return const UpdatePlatform(UpdateTarget.releasePage);
  }

  static Future<UpdatePlatform> detectLinux(
    Map<String, String> environment,
    String executable,
    Abi abi, {
    required bool noImpeller,
  }) async {
    const external = UpdatePlatform(UpdateTarget.releasePage);
    final arch = {Abi.linuxX64: 'x86_64', Abi.linuxArm64: 'aarch64'}[abi];
    final mount = environment['APPDIR'];
    final image = environment['APPIMAGE'];
    if (arch == null) return external;
    try {
      final runner = await File(executable).resolveSymbolicLinks();
      if (mount != null &&
          image != null &&
          p.isAbsolute(mount) &&
          p.isAbsolute(image)) {
        // Only our own mounted runner can replace the outer AppImage.
        final mountedDir = Directory(mount);
        if (await mountedDir.exists() &&
            runner ==
                p.join(
                  await mountedDir.resolveSymbolicLinks(),
                  'usr',
                  'bin',
                  'jelivo',
                )) {
          final path = await File(image).resolveSymbolicLinks();
          if (await FileSystemEntity.type(path) != FileSystemEntityType.file) {
            return external;
          }
          return UpdatePlatform(
            UpdateTarget.linuxAppImage,
            arch: arch,
            noImpeller: noImpeller,
            appImagePath: path,
          );
        }
      }
      // DEB and RPM share an install path. CI records the package format
      // beside the runner, including in portable tarballs.
      final marker = File(p.join(p.dirname(runner), 'jelivo-package-format'));
      if (!await marker.exists()) return external;
      final format = (await marker.readAsString()).trim();
      final target = switch (format) {
        'deb' => UpdateTarget.linuxDeb,
        'rpm' when abi == Abi.linuxX64 => UpdateTarget.linuxRpm,
        'tar.gz' when abi == Abi.linuxX64 => UpdateTarget.linuxTarGz,
        _ => UpdateTarget.releasePage,
      };
      return UpdatePlatform(
        target,
        arch: abi == Abi.linuxArm64 ? 'arm64' : 'amd64',
        noImpeller: noImpeller,
      );
    } on FileSystemException {
      return external;
    }
  }
}

class UpdateNoteSection {
  const UpdateNoteSection(this.title, this.items);
  final String? title;
  final List<String> items;

  factory UpdateNoteSection.fromJson(Map<String, dynamic> json) =>
      UpdateNoteSection(
        json['title'] as String?,
        (json['items'] as List).cast<String>().toList(growable: false),
      );
  Map<String, Object?> toJson() => {
    if (title != null) 'title': title,
    'items': items,
  };
}

class UpdateManifest {
  const UpdateManifest({
    required this.version,
    required this.build,
    required this.date,
    required this.notes,
    this.checksums = const {},
  });

  final String version;
  final int build;
  final DateTime date;
  final Map<String, List<UpdateNoteSection>> notes;
  final Map<String, String> checksums;

  bool canVerify(UpdatePlatform platform) => switch (platform.target) {
    UpdateTarget.android ||
    UpdateTarget.windowsSetup ||
    UpdateTarget.windowsPortable => checksums.containsKey(filename(platform)),
    _ => true,
  };

  Future<bool> matchesPackage(UpdatePlatform platform, File file) async {
    if (!canVerify(platform)) return false;
    final expected = checksums[filename(platform)];
    if (expected == null) return true;
    final actual = await crypto.sha256.bind(file.openRead()).first;
    return actual.toString() == expected;
  }

  List<UpdateNoteSection> notesFor(String languageCode) =>
      notes[languageCode == 'zh' ? 'zh' : 'en']!;

  static final _versionPattern = RegExp(r'^\d{1,8}(?:\.\d{1,8}){0,2}$');
  static int compareVersions(String first, String second) {
    List<int> parts(String version) {
      if (!_versionPattern.hasMatch(version)) {
        throw FormatException('Invalid release version', version);
      }
      return [...version.split('.').map(int.parse), 0, 0];
    }

    final a = parts(first);
    final b = parts(second);
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i].compareTo(b[i]);
    }
    return 0;
  }

  factory UpdateManifest.fromJson(Map<String, dynamic> json) {
    final version = json['version'];
    final build = json['build'];
    if (version is! String ||
        !_versionPattern.hasMatch(version) ||
        build is! int ||
        build <= 0) {
      throw const FormatException('Invalid release identity');
    }
    final notes = json['notes'] as Map<String, dynamic>;
    final checksums = <String, String>{};
    final entries = json['sha256'];
    if (entries != null) {
      if (entries is! Map<String, dynamic>) {
        throw const FormatException('Invalid package checksums');
      }
      for (final entry in entries.entries) {
        final digest = entry.value;
        if (digest is! String ||
            !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(digest)) {
          throw const FormatException('Invalid package checksum');
        }
        checksums[entry.key] = digest.toLowerCase();
      }
    }
    return UpdateManifest(
      version: version,
      build: build,
      date: DateTime.parse(json['date'] as String),
      checksums: Map.unmodifiable(checksums),
      notes: {
        for (final lang in ['zh', 'en'])
          lang: (notes[lang] as List)
              .map((s) => UpdateNoteSection.fromJson(s as Map<String, dynamic>))
              .toList(growable: false),
      },
    );
  }
  Map<String, Object?> toJson() => {
    'version': version,
    'build': build,
    'date': date.toIso8601String(),
    if (checksums.isNotEmpty) 'sha256': checksums,
    'notes': {
      for (final entry in notes.entries)
        entry.key: entry.value.map((s) => s.toJson()).toList(),
    },
  };

  String? filename(UpdatePlatform platform) {
    final id = '$version+$build';
    final suffix = platform.noImpeller ? '-NoImpeller' : '';
    return switch (platform.target) {
      UpdateTarget.macos => 'Jelivo_macos_$id$suffix.dmg',
      UpdateTarget.windowsSetup => 'Jelivo_windows_$id${suffix}_setup.exe',
      UpdateTarget.windowsPortable => 'Jelivo_windows_$id$suffix.zip',
      UpdateTarget.linuxAppImage =>
        'Jelivo-$id$suffix-${platform.arch}.AppImage',
      UpdateTarget.linuxDeb => 'Jelivo_linux_$id${suffix}_${platform.arch}.deb',
      UpdateTarget.linuxRpm => 'Jelivo_linux_$id$suffix.rpm',
      UpdateTarget.linuxTarGz => 'Jelivo_linux_$id$suffix.tar.gz',
      UpdateTarget.android => 'Jelivo_android_${id}_${platform.arch}.apk',
      UpdateTarget.appStore || UpdateTarget.releasePage => null,
    };
  }

  static const repositoryPath = '/Thunder-Liu-bit/Jelivo/releases';
  static Uri releasePage(String version) =>
      Uri.https('github.com', '$repositoryPath/tag/v$version');
  static final downloadPage = Uri.https('github.com', '$repositoryPath/latest');
  static final latestManifest = Uri.https(
    'github.com',
    '$repositoryPath/latest/download/release.json',
  );

  List<Uri> packageUrls(UpdatePlatform platform) {
    final name = filename(platform);
    if (name == null) return const [];
    return [
      Uri.parse(
        'https://github.com$repositoryPath/download/v$version/${Uri.encodeComponent(name)}',
      ),
    ];
  }
}
