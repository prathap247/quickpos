/// Browsers cannot open raw TCP sockets: the web preview has no printer.
Future<void> sendBytes(String host, int port, List<int> bytes, {Duration timeout = const Duration(seconds: 5)}) =>
    throw UnsupportedError('Network printers need the installed app');
