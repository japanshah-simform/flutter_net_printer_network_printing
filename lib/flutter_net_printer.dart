import 'dart:async';
import 'dart:io';

import 'package:flutter_net_printer/model/network_device.dart';
import 'package:flutter_net_printer/src/network_manager.dart';

class FlutterNetPrinter {
  FlutterNetPrinter();

  /// The socket used for communication with the network printer.
  ///
  /// This is set when a connection to a printer is established and is `null` when not connected.
  Socket? _socket;

  /// Indicates whether the printer is currently connected.
  ///
  /// This is `true` when a connection is established and `false` otherwise.
  bool _isConnected = false;

  /// Discovers printers available on the network.
  ///
  /// Scans the current Wi-Fi subnet for devices listening on any of the given [ports].
  /// Each open port on a host is reported as a separate [NetworkDevice].
  ///
  /// - [ports]: The list of ports to probe on each host.
  ///   Defaults to the common printer ports: 9100 (RAW), 631 (IPP).
  /// - [timeout]: Per-connection timeout. Defaults to 1 second.
  /// - [concurrency]: Maximum number of hosts scanned simultaneously. Defaults to 50.
  ///
  /// Returns a `Stream<List<NetworkDevice>>` that emits the growing list of discovered devices.
  Stream<List<NetworkDevice>> discoverPrinters({
    List<int> ports = const [9100, 631],
    Duration timeout = const Duration(seconds: 1),
    int concurrency = 50,
  }) {
    late StreamController<List<NetworkDevice>> controller;
    bool isCancelled = false;

    controller = StreamController<List<NetworkDevice>>(
      onListen: () {
        NetworkManager.discoverPrinters(
          controller: controller,
          ports: ports,
          timeout: timeout,
          shouldCancel: () => isCancelled,
          concurrency: concurrency,
        );
      },
      onCancel: () {
        print('Stream subscription cancelled');
        isCancelled = true;
        if (!controller.isClosed) {
          controller.close();
        }
      },
    );

    return controller.stream;
  }

  /// Checks if a network device is available at the given [address] and [port] within the specified
  /// [timeout]. Returns a [NetworkDevice] if available, otherwise returns null.
  Future<NetworkDevice?> isDeviceAvailable(
    String address,
    int port,
    Duration timeout,
  ) {
    return NetworkManager.isDeviceAvailable(
      address: address,
      port: port,
      timeout: timeout,
    );
  }

  /// Attempts to connect to a printer at the specified [address] and [port].
  ///
  /// Validates the [address] and [port] before attempting to connect.
  /// If there's an existing connection, it will be closed before establishing a new one.
  ///
  /// Optionally, a [timeout] can be provided (defaults to 10 seconds).
  ///
  /// Returns a [NetworkDevice] if the connection is successful, or `null` if the connection fails.
  /// Sets the internal connection state accordingly and properly cleans up resources on failure.
  Future<NetworkDevice?> connectToPrinter(
    String address,
    int port, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    // Input validation
    if (address.isEmpty) {
      print('Invalid address: address cannot be empty');
      return null;
    }

    if (port <= 0 || port > 65535) {
      print('Invalid port: port must be between 1 and 65535');
      return null;
    }

    // Close any existing connection first
    if (_socket != null || _isConnected) {
      await disconnect();
    }

    try {
      _socket = await NetworkManager.connectToPrinter(
        address: address,
        port: port,
        timeout: timeout,
      );
      _isConnected = true;
      return NetworkDevice(address: address, port: port);
    } catch (e) {
      _isConnected = false;
      await _socket
          ?.close()
          .catchError((_) {
            _socket?.destroy();
          })
          .whenComplete(() {
            _socket = null;
          });
      return null;
    }
  }

  /// Disconnects from the currently connected printer.
  ///
  /// Gracefully closes the socket connection if it exists, sets the socket to null,
  /// and updates the connection state to not connected. Uses a timeout to ensure
  /// the method doesn't hang indefinitely.
  Future<void> disconnect() async {
    if (_socket == null) {
      _isConnected = false;
      return;
    }

    try {
      // First attempt graceful close with timeout
      await _socket!.close().timeout(
        const Duration(seconds: 3),
        onTimeout: () {
          // If graceful close times out, force destroy the socket
          _socket?.destroy();
        },
      );
    } catch (e) {
      // If graceful close fails, force destroy the socket
      _socket?.destroy();
    } finally {
      // Always clean up state regardless of how the socket was closed
      _socket = null;
      _isConnected = false;
    }
  }

  /// Sends raw bytes to the connected printer.
  ///
  /// This method checks if the socket is connected before attempting to send data.
  /// If the socket is not connected, the method returns immediately.
  /// Any errors during the send operation are caught and ignored.
  ///
  /// - [data]: The list of bytes to send to the printer.
  Future<void> printBytes({required List<int> data}) async {
    if (_socket == null || !_isConnected) {
      return;
    }
    try {
      _socket!.add(data);
      await _socket!.flush();
    } catch (e) {
      return;
    }
  }

  /// Sends data to a network device at the specified [address] and [port].
  ///
  /// This method uses the [NetworkManager] to send the provided [data] to the device,
  /// waiting up to [timeout] for the operation to complete.
  ///
  /// Returns a [Future] that completes when the data has been sent.
  Future<void> sendData(
    String address,
    int port,
    List<int> data,
    Duration timeout,
  ) {
    return NetworkManager.sendData(
      address: address,
      port: port,
      data: data,
      timeout: timeout,
    );
  }
}
