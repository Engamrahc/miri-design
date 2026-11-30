import 'package:flutter/material.dart';
// If you don't have the `flutter_overlay_window` package available, provide
// a minimal local stub so the project can compile. Replace this import with
// the real package when available.

// Stub implementation for FlutterOverlayWindow to avoid import errors.
// This is intentionally minimal and performs no real overlay work.
class FlutterOverlayWindow {
  static Future<bool> isPermissionGranted() async {
    // In a real implementation, check platform permissions here.
    return Future.value(false);
  }

  static Future<void> showOverlay({double? height, double? width, dynamic alignment}) async {
    // No-op stub: show overlay not supported in this build.
    return Future.value();
  }

  static Future<void> closeOverlay() async {
    // No-op stub
    return Future.value();
  }
}

class MiriApp extends StatefulWidget {
  const MiriApp({super.key});

  @override
  _MiriAppState createState() => _MiriAppState();
}

class _MiriAppState extends State<MiriApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      // User minimized the app or opened another app
      _showMiriOverlay();
    } else if (state == AppLifecycleState.resumed) {
      // User came back to MIRI
      _closeMiriOverlay();
    }
  }

  void _showMiriOverlay() async {
    // Check permissions first, then show
    if (await FlutterOverlayWindow.isPermissionGranted()) {
      FlutterOverlayWindow.showOverlay(
        height: 150, // Adjust to fit your cute design
        width: 150,
        alignment: OverlayAlignment.centerRight,
      );
    }
  }

  void _closeMiriOverlay() {
    FlutterOverlayWindow.closeOverlay();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('MIRI Core')),
        body: const Center(child: Text('Ambient Mode Ready')),
      ),
    );
  }
}
