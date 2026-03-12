import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_net_printer/flutter_net_printer.dart';
import 'package:flutter_net_printer/model/network_device.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(home: _HomeScreen());
  }
}

class _HomeScreen extends StatefulWidget {
  const _HomeScreen();

  @override
  State<_HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<_HomeScreen> {
  

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Flutter Net Printer Example')),
      body: const FlutterNetPrinterPage(),
    );
  }
}

// ── Page 1: flutter_net_printer ─────────────────────────────────────────────

class FlutterNetPrinterPage extends StatefulWidget {
  const FlutterNetPrinterPage({super.key});

  @override
  State<FlutterNetPrinterPage> createState() => _FlutterNetPrinterPageState();
}

class _FlutterNetPrinterPageState extends State<FlutterNetPrinterPage> {
  final _flutterNetPrinterPlugin = FlutterNetPrinter();
  Stream<List<NetworkDevice>>? _printerStream;
  StreamSubscription<List<NetworkDevice>>? _printerSubscription;

  NetworkDevice? _connectedDevice;
  NetworkDevice? _connectingDevice;
  bool _isPrinting = false;

  @override
  void initState() {
    super.initState();
    _discoverPrinters();
  }

  Future<void> _discoverPrinters() async {
    try {
      // Cancel any existing subscription before starting a new discovery
      _printerSubscription?.cancel();
      _printerSubscription = null;
      setState(() => _printerStream = null);
      // Scan all common printer ports on the current Wi-Fi subnet.
      setState(() {
        _printerStream = _flutterNetPrinterPlugin.discoverPrinters(
          ports: [9100, 631],
          timeout: Duration(milliseconds: 200),
        );
      });
    } catch (e) {
      // Handle any errors that occur during discovery
    }
  }

  Future<void> _connectToDevice(NetworkDevice device) async {
    setState(() => _connectingDevice = device);
    final result = await _flutterNetPrinterPlugin.connectToPrinter(
      device.address,
      device.port,
    );
    if (!mounted) return;
    setState(() {
      _connectingDevice = null;
      _connectedDevice = result != null ? device : null;
    });
    if (result == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to connect to ${device.address}:${device.port}')),
      );
    }
  }

  Future<void> _disconnect() async {
    await _flutterNetPrinterPlugin.disconnect();
    if (!mounted) return;
    setState(() => _connectedDevice = null);
  }

  Future<void> _print() async {
    setState(() => _isPrinting = true);
    // ESC @ (init) + notification text + line feeds
    final data = [
      0x1B, 0x40, // ESC @ — initialize printer
      ...'Test Print\nIf you receive a print, please reach me out to japan.shah@simformsolutions.com\n\n\n'
          .codeUnits,
    ];
    await _flutterNetPrinterPlugin.printBytes(data: data);
    if (!mounted) return;
    setState(() => _isPrinting = false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Print job sent')),
    );
  }

  bool _isDeviceConnected(NetworkDevice device) =>
      _connectedDevice != null &&
      _connectedDevice!.address == device.address &&
      _connectedDevice!.port == device.port;

  bool _isDeviceConnecting(NetworkDevice device) =>
      _connectingDevice != null &&
      _connectingDevice!.address == device.address &&
      _connectingDevice!.port == device.port;

  @override
  void dispose() {
    _printerSubscription?.cancel();
    _printerSubscription = null;
    _flutterNetPrinterPlugin.disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.all(16.0),
      child: Column(
        children: [
          if (_connectedDevice != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12.0),
              child: Row(
                children: [
                  const Icon(Icons.check_circle, color: Colors.green),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Connected: ${_connectedDevice!.address}:${_connectedDevice!.port}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _isPrinting ? null : _print,
                    icon: _isPrinting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.print),
                    label: const Text('Print'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _disconnect,
                    child: const Text('Disconnect'),
                  ),
                ],
              ),
            ),
          Expanded(
            child: StreamBuilder<List<NetworkDevice>>(
              stream: _printerStream,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                } else if (snapshot.hasError) {
                  return Center(child: Text('Error: ${snapshot.error}'));
                } else if (!snapshot.hasData || snapshot.data!.isEmpty) {
                  return const Center(child: Text('No printers found'));
                } else {
                  final devices = snapshot.data!;
                  return ListView.builder(
                    itemCount: devices.length,
                    itemBuilder: (context, index) {
                      final device = devices[index];
                      final isConnected = _isDeviceConnected(device);
                      final isConnecting = _isDeviceConnecting(device);
                      return ListTile(
                        leading: Icon(
                          Icons.print,
                          color: isConnected ? Colors.green : null,
                        ),
                        title: Text(device.name ?? device.address),
                        subtitle: Text('${device.address}:${device.port}'),
                        trailing: isConnected
                            ? const Chip(
                                label: Text('Connected'),
                                backgroundColor: Colors.green,
                                labelStyle: TextStyle(color: Colors.white),
                              )
                            : FilledButton(
                                onPressed: isConnecting
                                    ? null
                                    : () => _connectToDevice(device),
                                child: isConnecting
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Text('Connect'),
                              ),
                      );
                    },
                  );
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}
