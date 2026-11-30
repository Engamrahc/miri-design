// lib/core/widgets/content_context_card.dart
//
// MIRI-CTX-04f — the surface the professor asked for: what MIRI is reading,
// on screen, next to the ML state, at all times.
//
// MIRI-AI-02 — in a build where screen context is OFF (kScreenContextUserToggle
// == false, which is the whole pilot), this card no longer describes a reading
// capability the student does not have. It states, in the consent form's own
// words, that nothing on screen is read. The original card is kept intact
// behind the flag for a future build that does disclose title reading.
//
// Two widgets:
//   ContentContextCard  full card with diagnostics — put it under ModelStatusCard
//   ContentContextRow   one-line version — drop inside ModelStatusCard/ActiveSessionCard
//
// Both are self-contained ConsumerWidgets. No parameters required.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/content_signal.dart';
import '../../providers/content_providers.dart';
import '../../services/miri_nudge.dart';
import 'a11y_status_line.dart'; // PILOT-FIX-03

/// PILOT-04 / MIRI-CTX-11 - Screen Context switch visibility.
///
/// false: the opt-in switch is not rendered, and main() forces native content
/// awareness off at every launch (verified: main.dart does call
/// setContentAwarenessEnabled(false) under this flag), so a phone that had
/// it on from development cannot carry it into a participant build.
///
/// true: the switch is rendered and the student can enable title reading.
///
/// CONSENT: only ship true in a build whose consent form discloses that MIRI
/// reads the foreground window's title. Titles never leave the device in a
/// RELEASE build - ContentEvaluator.cloudEnabled is assigned only inside
/// _startContentDebugHarness(), which returns immediately when !kDebugMode,
/// so ContentFallback's on-device lexicon is the only evaluator that runs -
/// but reading them at all is screen-content access and belongs in consent.
///
/// TO REVERT FOR A PARTICIPANT BUILD: set this back to false. That alone
/// disables the whole content path; nothing else needs touching.
const bool kScreenContextUserToggle = true;

Color _healthColor(ContentHealth h) {
  switch (h) {
    case ContentHealth.live:
      return const Color(0xFF16A34A); // green — reading, current
    case ContentHealth.searching:
      return const Color(0xFF0891B2); // cyan — armed, waiting
    case ContentHealth.stale:
      return const Color(0xFFD97706); // amber — held, ageing
    case ContentHealth.outOfScope:
      return const Color(0xFF94A3B8); // slate — nothing to read here
    case ContentHealth.disabled:
      return const Color(0xFF475569); // grey — off by choice
    case ContentHealth.serviceOff:
      return const Color(0xFFDC2626); // red — broken
  }
}

IconData _healthIcon(MiriContentSignal s) {
  switch (s.health) {
    case ContentHealth.live:
      return s.isBrowser ? Icons.public : Icons.play_circle_fill;
    case ContentHealth.searching:
      return Icons.radar;
    case ContentHealth.stale:
      return Icons.history_toggle_off;
    case ContentHealth.outOfScope:
      return Icons.visibility_off_outlined;
    case ContentHealth.disabled:
      return Icons.toggle_off_outlined;
    case ContentHealth.serviceOff:
      return Icons.error_outline;
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Compact row — for ModelStatusCard / ActiveSessionCard
// ═════════════════════════════════════════════════════════════════════════════

class ContentContextRow extends ConsumerWidget {
  const ContentContextRow({super.key, this.showLabel = true});

  final bool showLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final signal =
        ref.watch(contentSignalProvider).valueOrNull ?? MiriContentSignal.empty;
    final color = _healthColor(signal.health);
    final headline = signal.hasCurrentTitle ? signal.title : signal.statusLine;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(_healthIcon(signal), size: 17, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (showLabel)
                  Text(
                    'CURRENT CONTEXT',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      letterSpacing: 1.1,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(
                        context,
                      ).textTheme.bodySmall?.color?.withValues(alpha: 0.6),
                    ),
                  ),
                Text(
                  headline,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: signal.hasCurrentTitle
                        ? FontWeight.w600
                        : FontWeight.w400,
                    fontStyle: signal.hasCurrentTitle
                        ? FontStyle.normal
                        : FontStyle.italic,
                  ),
                ),
                if (signal.hasCurrentTitle)
                  Text(
                    signal.statusLine,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: color, fontSize: 11),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Full card — context + why + the numbers behind it
// ═════════════════════════════════════════════════════════════════════════════

class ContentContextCard extends ConsumerStatefulWidget {
  const ContentContextCard({super.key, this.showDiagnostics = true});

  final bool showDiagnostics;

  @override
  ConsumerState<ContentContextCard> createState() => _ContentContextCardState();
}

class _ContentContextCardState extends ConsumerState<ContentContextCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(contentSignalProvider);
    final signal = async.valueOrNull ?? MiriContentSignal.empty;

    // MIRI-AI-02 - the pilot build. One branch, one early return; the legacy
    // card below is untouched and comes back the moment the flag flips.
    if (!kScreenContextUserToggle) return _privacyCard(context, signal);

    final color = _healthColor(signal.health);
    final theme = Theme.of(context);

    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: color.withValues(alpha: 0.35), width: 1.2),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── header ────────────────────────────────────────────────────
            Row(
              children: [
                Icon(_healthIcon(signal), size: 18, color: color),
                const SizedBox(width: 8),
                // MIRI-FIX-OVF-01: the title shrinks/wraps, the pill never
                // pushes past the card edge (overflowed 14 px at 360 dp).
                Expanded(
                  child: Text(
                    'What MIRI is reading',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _Pill(
                  label: switch (signal.health) {
                    ContentHealth.live => 'LIVE',
                    ContentHealth.stale => 'HELD',
                    ContentHealth.searching => 'WATCHING',
                    ContentHealth.outOfScope => 'STANDBY',
                    ContentHealth.disabled => 'OFF',
                    ContentHealth.serviceOff => 'NO ACCESS',
                  },
                  color: color,
                ),
              ],
            ),
            const SizedBox(height: 12),

            // ── the title, or the reason there isn't one ──────────────────
            if (signal.hasCurrentTitle) ...[
              Text(
                signal.title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _Pill(
                    label: MiriContentSignal.appLabel(signal.displayPackage),
                    color: color,
                  ),
                  _Pill(label: signal.surfaceLabel, color: color),
                  if (signal.source.isNotEmpty)
                    _Pill(label: signal.source, color: color),
                  _Pill(
                    label: '${MiriContentSignal.ageLabel(signal.ageMs)} ago',
                    color: color,
                  ),
                  _Pill(
                    label: signal.worthEvaluating
                        ? 'evaluating'
                        : 'not evaluated',
                    color: signal.worthEvaluating
                        ? const Color(0xFF16A34A)
                        : const Color(0xFF94A3B8),
                  ),
                ],
              ),
            ] else ...[
              Text(
                signal.statusLine,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontStyle: FontStyle.italic,
                  color: theme.textTheme.bodySmall?.color,
                ),
              ),
            ],

            // ── master toggle — rendered in BOTH states ───────────────────
            const SizedBox(height: 8),
            // PILOT-04 - label was "Cloud AI Context", but this switch has
            // never controlled the cloud: it toggles on-device title reading
            // (ContentChannel.setAwareness). Hidden in the pilot build.
            if (kScreenContextUserToggle)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      signal.enabled
                          ? 'Screen context (on-device) — on'
                          : 'Screen context (on-device, optional)',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  Switch(
                    value: signal.enabled,
                    onChanged: (v) =>
                        ref.read(contentAwarenessProvider.notifier).set(v),
                  ),
                ],
              )
            else
              Text(
                'Screen context is off in this version.',
                style: theme.textTheme.bodySmall,
              ),

            // PILOT-FIX-03: 'off' and 'on but not running' are different fixes.
            if (!signal.a11yConnected) ...[
              const SizedBox(height: 6),
              const A11yStatusLine(),
            ],

            // -- diagnostics --
            if (widget.showDiagnostics) ...[
              const SizedBox(height: 4),
              InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Text(
                        'AI decision trail',
                        style: theme.textTheme.labelSmall?.copyWith(
                          letterSpacing: 1.0,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _expanded ? Icons.expand_less : Icons.expand_more,
                        size: 16,
                      ),
                    ],
                  ),
                ),
              ),
              if (_expanded) _Diagnostics(signal: signal),
            ],
          ],
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // MIRI-AI-02 — privacy status card (screen context OFF)
  //
  // The heading and the body sentence are FIXED. They are the same words as
  // the pilot consent form and the Day-0 sheet; if one changes, all three
  // change together. Do not paraphrase them to fit a layout.
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _privacyCard(BuildContext context, MiriContentSignal signal) {
    final theme = Theme.of(context);
    const offColor = Color(0xFF475569); // ContentHealth.disabled grey

    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: offColor.withValues(alpha: 0.35), width: 1.2),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.apps_outlined, size: 18, color: offColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'What MIRI sees',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            // UX-PRIV-01 - positive framing.
            //
            // The previous heading, "Screen context - off", described a
            // capability the student does not have and then disclaimed it.
            // Naming a thing in order to deny it is what made the card read as
            // a cover story. This states what MIRI actually uses, and nothing
            // else. Every clause is verifiable in the code: the window builder
            // reads package names only, and AmbientSignal carries idleMs.
            Text(
              'Which app is open, and when you last tapped. That\u2019s all.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 6),
            Text(
              'MIRI does not read the words on your screen.',
              style: theme.textTheme.bodySmall,
            ),

            // The counters stay reachable - they are how the pilot log gets
            // reconciled at the end of each day - but they no longer lead.
            if (widget.showDiagnostics) ...[
              const SizedBox(height: 4),
              InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Text(
                        'Technical details',
                        style: theme.textTheme.labelSmall?.copyWith(
                          letterSpacing: 1.0,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _expanded ? Icons.expand_less : Icons.expand_more,
                        size: 16,
                      ),
                    ],
                  ),
                ),
              ),
              if (_expanded) _Diagnostics(signal: signal),
            ],
          ],
        ),
      ),
    );
  }
}

class _Diagnostics extends StatelessWidget {
  const _Diagnostics({required this.signal});

  final MiriContentSignal signal;

  @override
  Widget build(BuildContext context) {
    final rows = <List<String>>[
      ['Accessibility', signal.a11yConnected ? 'connected' : 'NOT CONNECTED'],
      [
        'Last a11y event',
        '${MiriContentSignal.ageLabel(signal.a11yLastEventAgeMs)} ago',
      ],
      ['Opt-in', signal.enabled ? 'on' : 'off'],
      ['Extractions', '${signal.hits} hit / ${signal.attempts} attempt'],
      [
        'Last read',
        '${signal.lastNodesVisited} nodes · ${signal.lastDurationMs} ms',
      ],
      ['Surface', signal.surface],
      ['Last skip', signal.skipReason],
      ['Title hash', signal.title.isEmpty ? '—' : '${signal.titleHash}'],
      ['Noise rules', 'v${signal.noiseRulesVersion}'],
      // PILOT-06 - on-device nudge provenance counters (all pilot days).
      ...MiriNudge.statsRows(),
    ];

    return Column(
      children: rows
          .map(
            (r) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 118,
                    child: Text(
                      r[0],
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontSize: 11,
                        color: Theme.of(
                          context,
                        ).textTheme.bodySmall?.color?.withValues(alpha: 0.65),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      r[1],
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontSize: 11,
                        fontFeatures: const [],
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
          .toList(),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}
