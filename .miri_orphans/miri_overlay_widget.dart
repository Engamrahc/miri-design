import 'package:flutter/material.dart';

class MiriOverlayWidget extends StatefulWidget {
  @override
  _MiriOverlayWidgetState createState() => _MiriOverlayWidgetState();
}

class _MiriOverlayWidgetState extends State<MiriOverlayWidget> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    // Creates a soft, breathing animation for the companion
    _controller = AnimationController(
      duration: const Duration(seconds: 2),
      vsync: this,
    )..repeat(reverse: true);
    
    _animation = Tween<double>(begin: 0.95, end: 1.05).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent, // Crucial for a floating overlay
      body: Center(
        child: ScaleTransition(
          scale: _animation,
          child: Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white, // Match to MIRI's theme
              boxShadow: [
                BoxShadow(
                  color: Colors.blueAccent.withOpacity(0.3), // Use MIRI's brand color here
                  blurRadius: 15,
                  spreadRadius: 5,
                ),
              ],
              border: Border.all(
                color: Colors.blueAccent.withOpacity(0.5),
                width: 2,
              ),
            ),
            child: ClipOval(
              // Replace this Icon with MIRI's actual logo using Image.asset
              child: Icon(
                Icons.spa_rounded, 
                color: Colors.blueAccent,
                size: 40,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
