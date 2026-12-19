import 'dart:io';

/// Opens a TCP connection, sends the bytes and closes it.
Future<void> sendBytes(String host, int port, List<int> bytes, {Duration timeout = const Duration(seconds: 5)}) async {
  final s = await Socket.connect(host, port, timeout: timeout);
  try {
    s.add(bytes);
    await s.flush().timeout(timeout);
  } finally {
    await s.close().timeout(timeout, onTimeout: () => s.destroy());
  }
}
