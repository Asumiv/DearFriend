import 'dart:io';

// Flutter only discovers *_test.dart automatically. Pass each suite explicitly
// so Flutter still runs files in separate isolates and reports their paths.
Future<void> main(List<String> args) async {
  final suites = Directory('checks')
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .map((file) => file.path)
      .where((path) => path.endsWith('.dart'))
      .toList()
    ..sort();
  if (suites.isEmpty) {
    stderr.writeln('No Dart suites found in checks/');
    exitCode = 1;
    return;
  }

  final process = await Process.start(
    Platform.isWindows ? 'flutter.bat' : 'flutter',
    ['test', ...args, ...suites],
    mode: ProcessStartMode.inheritStdio,
  );
  exitCode = await process.exitCode;
}
