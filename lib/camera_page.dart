import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:socket_io_client/socket_io_client.dart' as IO;

class CameraPage extends StatefulWidget {
  const CameraPage({super.key});

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> with WidgetsBindingObserver {
  CameraController? _controller;
  List<CameraDescription> _cameras = [];
  int _currentCameraIndex = 0;

  IO.Socket? _socket;
  Timer? _frameTimer;

  String _currentChar = "";
  String _phrase = "";
  double _currentConfidence = 0.0;

  bool _isPaused = false;
  bool _isSending = false;
  bool _isConnected = false;
  String _connectionStatus = "Déconnecté";

  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);

  static const int _minIntervalMs = 3000;
  static const double _confThreshold = 0.86;
  static const String _serverUrl = 'http://10.72.39.179:5000';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    await _initCamera();
    await _initSocket();
    _startFrameCapture();
  }

  // ================= CAMERA =================
  Future<void> _initCamera() async {
    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        _showError("Aucune caméra disponible");
        return;
      }
      await _startCamera(_cameras[_currentCameraIndex]);
    } catch (e) {
      _showError("Erreur d'initialisation de la caméra: $e");
    }
  }

  Future<void> _startCamera(CameraDescription camera) async {
    try {
      await _controller?.dispose();

      _controller = CameraController(
        camera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );

      await _controller!.initialize();
      if (mounted) setState(() {});
    } catch (e) {
      _showError("Erreur de démarrage de la caméra: $e");
    }
  }

  void _switchCamera() {
    if (_cameras.length < 2) return;
    _currentCameraIndex = (_currentCameraIndex + 1) % _cameras.length;
    _startCamera(_cameras[_currentCameraIndex]);
  }

  // ================= SOCKET =================
  Future<void> _initSocket() async {
    try {
      _socket = IO.io(
        _serverUrl,
        IO.OptionBuilder()
            .setTransports(['websocket'])
            .setReconnectionDelay(2000)
            .setReconnectionAttempts(5)
            .disableAutoConnect()
            .build(),
      );

      _socket!.connect();

      _socket!.onConnect((_) {
        debugPrint("✅ Socket connecté");
        setState(() {
          _isConnected = true;
          _connectionStatus = "Connecté";
        });
      });

      _socket!.onDisconnect((_) {
        debugPrint("❌ Socket déconnecté");
        setState(() {
          _isConnected = false;
          _connectionStatus = "Déconnecté";
        });
      });

      _socket!.onConnectError((data) {
        debugPrint("❌ Erreur de connexion: $data");
        setState(() {
          _isConnected = false;
          _connectionStatus = "Erreur de connexion";
        });
      });

      _socket!.on('prediction', (data) {
        _handlePrediction(data);
      });

      _socket!.on('error', (data) {
        debugPrint("❌ Erreur serveur: $data");
      });
    } catch (e) {
      _showError("Erreur d'initialisation du socket: $e");
    }
  }

  void _handlePrediction(dynamic data) {
    try {
      final String? char = data['predicted_class'];
      final double? conf = data['confidence'] != null
          ? (data['confidence'] as num).toDouble()
          : null;

      if (char == null || conf == null) return;

      setState(() {
        _currentChar = char;
        _currentConfidence = conf;
      });

      if (conf >= _confThreshold && !_isPaused) {
        setState(() {
          _phrase += char;
        });
      }
    } catch (e) {
      debugPrint("❌ Erreur de traitement de prédiction: $e");
    }
  }

  // ================= FRAME CAPTURE =================
  void _startFrameCapture() {
    _frameTimer = Timer.periodic(
      const Duration(milliseconds: 500),
          (_) => _sendFrame(),
    );
  }

  Future<void> _sendFrame() async {
    if (_isPaused || !_isConnected) return;
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (_isSending) return;

    final now = DateTime.now();
    if (now.difference(_lastSent).inMilliseconds < _minIntervalMs) return;

    try {
      _isSending = true;
      _lastSent = now;

      final XFile file = await _controller!.takePicture();
      final Uint8List bytes = await file.readAsBytes();

      img.Image? image = img.decodeImage(bytes);
      if (image == null) return;

      img.Image resized = img.copyResize(image, width: 64, height: 64);
      Uint8List jpg = Uint8List.fromList(img.encodeJpg(resized, quality: 85));

      _socket?.emit('frame', {
        'image': base64Encode(jpg),
        'timestamp': now.millisecondsSinceEpoch,
      });
    } catch (e) {
      debugPrint("❌ Erreur d'envoi de frame: $e");
    } finally {
      _isSending = false;
    }
  }

  // ================= ACTIONS =================
  void _togglePause() {
    setState(() {
      _isPaused = !_isPaused;
    });
  }

  void _clearPhrase() {
    setState(() {
      _phrase = "";
      _currentChar = "";
      _currentConfidence = 0.0;
    });
  }

  void _deleteLastChar() {
    if (_phrase.isNotEmpty) {
      setState(() {
        _phrase = _phrase.substring(0, _phrase.length - 1);
      });
    }
  }

  void _addSpace() {
    setState(() {
      _phrase += " ";
    });
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.red.shade700,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // ================= LIFECYCLE =================
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_controller == null || !_controller!.value.isInitialized) return;

    if (state == AppLifecycleState.inactive) {
      _controller?.dispose();
    } else if (state == AppLifecycleState.resumed) {
      _startCamera(_cameras[_currentCameraIndex]);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _frameTimer?.cancel();
    _controller?.dispose();
    _socket?.dispose();
    super.dispose();
  }

  // ================= UI =================
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey.shade50,
      appBar: _buildAppBar(),
      body: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            children: [
              _buildCameraPreview(),
              const SizedBox(height: 12),
              _buildStatusIndicators(),
              const SizedBox(height: 12),
              _buildCurrentCharDisplay(),
              const SizedBox(height: 12),
              _buildPhraseCard(),
              const SizedBox(height: 12),
              _buildControlButtons(),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      elevation: 0,
      backgroundColor: Colors.blue.shade700,
      title: const Text(
        "ArASL Recognition",
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      actions: [
        IconButton(
          icon: Icon(_isPaused ? Icons.play_arrow : Icons.pause),
          onPressed: _togglePause,
          tooltip: _isPaused ? "Reprendre" : "Pause",
        ),
        IconButton(
          icon: const Icon(Icons.flip_camera_android),
          onPressed: _switchCamera,
          tooltip: "Changer de caméra",
        ),
      ],
    );
  }

  Widget _buildCameraPreview() {
    final screenHeight = MediaQuery.of(context).size.height;
    final cameraHeight = screenHeight * 0.65; // 65% de la hauteur de l'écran

    if (_controller == null || !_controller!.value.isInitialized) {
      return Container(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        height: cameraHeight,
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(16),
        ),
        child: const Center(
          child: CircularProgressIndicator(color: Colors.white),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      height: cameraHeight,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.2),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: _controller!.value.previewSize!.height,
                height: _controller!.value.previewSize!.width,
                child: CameraPreview(_controller!),
              ),
            ),
            if (_isPaused)
              Container(
                color: Colors.black54,
                child: const Center(
                  child: Icon(
                    Icons.pause_circle_outline,
                    size: 80,
                    color: Colors.white,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusIndicators() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [

        ],
      ),
    );
  }


  Widget _buildCurrentCharDisplay() {
    bool showEmptyCircle = _currentChar.isEmpty || _currentConfidence < _confThreshold;

    return Column(
      children: [
        Text(
          "الحرف الحالي",
          style: TextStyle(
            color: Colors.grey.shade600,
            fontSize: 14,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          width: 100,
          height: 100,
          decoration: BoxDecoration(
            color: showEmptyCircle ? Colors.grey.shade300 : Colors.blue.shade50,
            shape: BoxShape.circle,
            border: Border.all(
              color: showEmptyCircle ? Colors.grey.shade500 : Colors.blue.shade200,
              width: 3,
            ),
          ),
          child: Center(
            child: Text(
              showEmptyCircle ? "—" : _currentChar,
              style: TextStyle(
                fontSize: 48,
                fontWeight: FontWeight.bold,
                color: showEmptyCircle ? Colors.grey.shade500 : Colors.blue.shade700,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPhraseCard() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      constraints: const BoxConstraints(minHeight: 100),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  "العبارة",
                  style: TextStyle(
                    color: Colors.grey.shade600,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  "${_phrase.length} حرف",
                  style: TextStyle(
                    color: Colors.grey.shade500,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              _phrase.isEmpty ? "ابدأ بالتوقيع..." : _phrase,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w500,
                color: _phrase.isEmpty ? Colors.grey.shade400 : Colors.black87,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildControlButtons() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: _buildControlButton(
              icon: Icons.backspace_outlined,
              label: "حدف",
              color: Colors.orange,
              onPressed: _phrase.isNotEmpty ? _deleteLastChar : null,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _buildControlButton(
              icon: Icons.space_bar,
              label: "فراع",
              color: Colors.blue,
              onPressed: _addSpace,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _buildControlButton(
              icon: Icons.delete_outline,
              label: "حدف الكل",
              color: Colors.red,
              onPressed: _phrase.isNotEmpty ? _clearPhrase : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControlButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback? onPressed,
  }) {
    return ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: onPressed != null ? color : Colors.grey.shade300,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        elevation: onPressed != null ? 2 : 0,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 24),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}