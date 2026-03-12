import 'dart:async';
import 'dart:developer' as dev;
import 'dart:io';

import 'package:flutter_net_printer/model/network_device.dart';
import 'package:network_info_plus/network_info_plus.dart';

class NetworkManager {
  const NetworkManager();

  static Future<void> discoverPrinters({
    required StreamController<List<NetworkDevice>> controller,
    List<int> ports = const [9100, 631],
    Duration timeout = const Duration(seconds: 1),
    required bool Function() shouldCancel,
  }) async {
    try {
      for (final port in ports) {
        if (port < 1 || port > 65535) {
          throw ArgumentError('Port must be between 1 and 65535: $port');
        }
      }

      final devices = <NetworkDevice>[];
      final info = NetworkInfo();
      final ip = await info.getWifiIP();
      final mask = await info.getWifiSubmask();

      if (ip == null || mask == null) {
        controller.close();
        throw Exception('Could not get IP address or subnet mask');
      }

      final ipParts = ip.split('.').map(int.parse).toList();
      final maskParts = mask.split('.').map(int.parse).toList();

      final ipInt =
          (ipParts[0] << 24) |
          (ipParts[1] << 16) |
          (ipParts[2] << 8) |
          ipParts[3];
      final maskInt =
          (maskParts[0] << 24) |
          (maskParts[1] << 16) |
          (maskParts[2] << 8) |
          maskParts[3];

      final network = ipInt & maskInt;
      final broadcast = network | (~maskInt & 0xFFFFFFFF);

      for (var i = network + 1; i < broadcast; i++) {
        if (shouldCancel()) break;

        final address =
            '${(i >> 24) & 0xFF}.${(i >> 16) & 0xFF}.${(i >> 8) & 0xFF}.${i & 0xFF}';

        // Probe all ports for this host concurrently.
        final openPorts = await _scanPorts(address, ports, timeout);

        if (openPorts.isEmpty || shouldCancel()) continue;

        // Try to get a friendly printer name via HTTP/HTTPS/PJL.
        String? deviceName = await probePrinterName(address, openPorts.first);

        // Fall back to reverse DNS if probing returned nothing.
        if (deviceName == null) {
          try {
            final resolved = await InternetAddress(address).reverse();
            deviceName = resolved.host;
          } catch (_) {
            // Reverse DNS also failed; leave name as null.
          }
        }

        for (final port in openPorts) {
          devices.add(
            NetworkDevice(address: address, port: port, name: deviceName),
          );
          dev.log('Found device at $address:$port (name: $deviceName)');
        }

        if (!shouldCancel()) {
          controller.add(List<NetworkDevice>.from(devices));
        }
      }
    } catch (e) {
      if (!shouldCancel()) {
        controller.addError(e);
      }
    } finally {
      if (!controller.isClosed) {
        controller.close();
      }
    }
  }

  /// Probes [ports] on [address] concurrently and returns the list of open ports.
  static Future<List<int>> _scanPorts(
    String address,
    List<int> ports,
    Duration timeout,
  ) async {
    final results = await Future.wait(
      ports.map((port) => _isPortOpen(address, port, timeout)),
    );
    return [
      for (var i = 0; i < ports.length; i++)
        if (results[i]) ports[i],
    ];
  }

  static Future<bool> _isPortOpen(
    String address,
    int port,
    Duration timeout,
  ) async {
    try {
      final socket = await Socket.connect(
        address,
        port,
        timeout: timeout,
        sourceAddress: InternetAddress.anyIPv4,
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<NetworkDevice?> isDeviceAvailable({
    required String address,
    int port = 9100,
    Duration timeout = const Duration(seconds: 1),
  }) async {
    if (port < 1 || port > 65535) {
      throw ArgumentError('Port must be between 1 and 65535');
    }

    try {
      final socket = await Socket.connect(
        address,
        port,
        timeout: timeout,
        sourceAddress: InternetAddress.anyIPv4,
      );
      socket.destroy();
      return NetworkDevice(address: address, port: port);
    } catch (e) {
      if (e is SocketException) {
        return null;
      }
      return null;
    }
  }

  static Future<Socket> connectToPrinter({
    required String address,
    int port = 9100,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (port < 1 || port > 65535) {
      throw ArgumentError('Port must be between 1 and 65535');
    }

    try {
      final socket = await Socket.connect(
        address,
        port,
        timeout: timeout,
        sourceAddress: InternetAddress.anyIPv4,
      );
      return socket;
    } catch (e) {
      if (e is SocketException) {
        throw Exception(
          'Failed to connect to $address:$port - ${e.osError?.message}',
        );
      }
      throw Exception('Failed to connect to $address:$port - $e');
    }
  }

  static Future<void> sendData({
    required String address,
    int port = 9100,
    required List<int> data,
    Duration timeout = const Duration(seconds: 1),
  }) async {
    if (port < 1 || port > 65535) {
      throw ArgumentError('Port must be between 1 and 65535');
    }

    try {
      final socket = await Socket.connect(
        address,
        port,
        timeout: timeout,
        sourceAddress: InternetAddress.anyIPv4,
      );
      socket.add(data);
      await socket.flush();
      socket.destroy();
    } catch (e) {
      if (e is SocketException) {
        throw Exception(
          'Failed to send data to $address:$port - ${e.osError?.message}',
        );
      }
      throw Exception('Failed to send data to $address:$port - $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Printer-name enrichment
  // ---------------------------------------------------------------------------

  /// Probe a friendly printer name via HTTP/HTTPS paths then PJL.
  ///
  /// Returns the first non-null name found, or `null` if all attempts fail.
  static Future<String?> probePrinterName(String ip, int port) async {
    const paths = [
      '/',
      '/PRESENTATION/HTML/TOP/INDEX.HTML',
      '/webconfig',
      '/status',
      '/DevMgmt/ProductConfigDyn.xml',
    ];

    for (final path in paths) {
      final byHttp = await _probeNameViaHttp(ip, path: path, secure: false);
      if (byHttp != null) {
        dev.log('[name-enrich] HTTP($path) name for $ip: $byHttp');
        return byHttp;
      }
    }

    for (final path in paths) {
      final byHttps = await _probeNameViaHttp(ip, path: path, secure: true);
      if (byHttps != null) {
        dev.log('[name-enrich] HTTPS($path) name for $ip: $byHttps');
        return byHttps;
      }
    }

    final byPjl = await _probeNameViaPjl(ip, port);
    if (byPjl != null) {
      dev.log('[name-enrich] PJL name for $ip: $byPjl');
      return byPjl;
    }

    return null;
  }

  /// Fetch [path] on [ip] over HTTP or HTTPS and extract a printer name.
  static Future<String?> _probeNameViaHttp(
    String ip, {
    required String path,
    required bool secure,
  }) async {
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 2);
    client.badCertificateCallback = (_, __, ___) => true;
    final scheme = secure ? 'https' : 'http';
    final uri = Uri.parse('$scheme://$ip$path');

    try {
      dev.log('[name-enrich] probing $uri');
      final request = await client.getUrl(uri);
      request.followRedirects = true;
      final response = await request.close().timeout(
        const Duration(seconds: 3),
      );
      dev.log('[name-enrich] $uri => HTTP ${response.statusCode}');
      if (response.statusCode < 200 || response.statusCode >= 400) {
        return null;
      }

      final body =
          await response.transform(const SystemEncoding().decoder).join();

      return _extractNameFromWebResponse(body);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Extract a printer name from an HTML/XML response body.
  static String? _extractNameFromWebResponse(String body) {
    final normalized = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) return null;

    final patterns = [
      RegExp(r'(EPSON\s+[A-Z0-9\- ]{2,40}(?:Series)?)', caseSensitive: false),
      RegExp(
        r'(HP\s+(?:LaserJet|OfficeJet|DeskJet)[A-Z0-9\- ]{1,40})',
        caseSensitive: false,
      ),
      RegExp(r'(Canon\s+[A-Z0-9\- ]{2,40})', caseSensitive: false),
      RegExp(r'(Brother\s+[A-Z0-9\- ]{2,40})', caseSensitive: false),
    ];

    for (final pattern in patterns) {
      final hit = pattern.firstMatch(normalized)?.group(1)?.trim();
      if (hit != null && hit.length >= 5) return hit;
    }

    final titleMatch = RegExp(
      r'<title[^>]*>(.*?)</title>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(body);
    final h1Match = RegExp(
      r'<h1[^>]*>(.*?)</h1>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(body);

    for (final raw in [titleMatch?.group(1), h1Match?.group(1)]) {
      if (raw == null) continue;
      final cleaned =
          raw
              .replaceAll(RegExp(r'<[^>]+>'), ' ')
              .replaceAll('&nbsp;', ' ')
              .replaceAll('&amp;', '&')
              .replaceAll('&quot;', '"')
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();

      if (cleaned.length < 3) continue;
      if (RegExp(
        r'^(login|home|index|status|web config)$',
        caseSensitive: false,
      ).hasMatch(cleaned)) {
        continue;
      }
      if (RegExp(
        r'\b(ep?son|hp|canon|brother|xerox|ricoh|kyocera)\b',
        caseSensitive: false,
      ).hasMatch(cleaned)) {
        return cleaned;
      }
    }

    return null;
  }

  /// Probe a printer name by sending a PJL INFO ID request over a raw socket.
  static Future<String?> _probeNameViaPjl(String ip, int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        ip,
        port,
        timeout: const Duration(seconds: 2),
      );

      const pjl = '\u001B%-12345X@PJL INFO ID\r\n\u001B%-12345X';
      socket.add(pjl.codeUnits);
      await socket.flush();

      final completer = Completer<String>();
      final buffer = StringBuffer();
      late StreamSubscription<List<int>> subscription;
      subscription = socket.listen((chunk) {
        buffer.write(String.fromCharCodes(chunk));
        if (!completer.isCompleted && buffer.length > 0) {
          completer.complete(buffer.toString());
        }
      });

      final raw = await completer.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () => '',
      );
      await subscription.cancel();

      if (raw.trim().isEmpty) return null;
      final normalized = raw.replaceAll(RegExp(r'\s+'), ' ').trim();

      final quoted = RegExp(r'"([^"]{3,})"').firstMatch(normalized)?.group(1);
      if (quoted != null && quoted.isNotEmpty) return quoted.trim();

      final idMatch =
          RegExp(
            r'INFO\s+ID\s*=\s*([^\r\n]+)',
            caseSensitive: false,
          ).firstMatch(normalized)?.group(1)?.trim();
      if (idMatch != null && idMatch.isNotEmpty) return idMatch;

      if (normalized.length <= 80) return normalized;
      return normalized.substring(0, 80).trim();
    } catch (_) {
      return null;
    } finally {
      socket?.destroy();
    }
  }
}
