// lib/screens/onboarding/usage_access_screen.dart
//
// REPLACES the old usage-access-only screen. Same class name and same
// onComplete(bool) contract, so auth_router.dart and the
// 'miri_usage_access_handled' gate flag need no changes.
//
// WHY IT GREW: MIRI asked for four grants across four different places and
// never offered to open any of them. Every one was a "go find this yourself"
// instruction. This screen is now the single place all four live, and the one
// place any other screen redirects to when it hits a missing grant.

import 'package:flutter/material.dart';

import '../../core/widgets/access_center.dart';

class UsageAccessScreen extends StatefulWidget {
  const UsageAccessScreen({super.key, required this.onComplete});

  /// true  = the required grants are in place
  /// false = the student chose to continue without them
  final ValueChanged<bool> onComplete;

  @override
  State<UsageAccessScreen> createState() => _UsageAccessScreenState();
}

class _UsageAccessScreenState extends State<UsageAccessScreen> {
  bool _coreReady = false;
  bool _advanced = false;

  void _onAccessChanged(AccessSnapshot snap) {
    if (!mounted) return;
    if (snap.coreReady != _coreReady) {
      setState(() => _coreReady = snap.coreReady);
    }
    // Auto-advance once, the moment the required grants land, so nobody has to
    // come back and press a button they already earned.
    if (snap.coreReady && !_advanced) {
      _advanced = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onComplete(true);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'GIVE MIRI ACCESS',
                      style: theme.textTheme.labelLarge?.copyWith(
                        letterSpacing: 2,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'A few permissions first',
                      style: theme.textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'MIRI reads which app is in front and how long it stays '
                      'there. That is the whole input to the focus model. '
                      'Nothing you type is read, and nothing leaves your '
                      'phone for the classifier to run.',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 20),
                    AccessCenter(onChanged: _onAccessChanged),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => widget.onComplete(false),
                      child: const Text('Not now'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: () => widget.onComplete(_coreReady),
                      child: Text(_coreReady ? 'Continue' : 'Continue anyway'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
