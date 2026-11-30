Write-Host ""
Write-Host "MIRI defense revisions - overlay removal + visible AI" -ForegroundColor Cyan

if (-not (Test-Path 'pubspec.yaml')) {
    Write-Host "  Not in the project root - cd to C:\Users\Charmagne\ecm first." -ForegroundColor Red
    return
}

$script:Fails = 0

function Patch-File {
    param([string]$Rel, [string]$Marker, [array]$Pairs)

    Write-Host ""
    Write-Host "[$Rel]" -ForegroundColor Cyan
    if (-not (Test-Path $Rel)) {
        Write-Host "  MISSING - skipped" -ForegroundColor Red; $script:Fails++; return
    }
    $full = (Convert-Path $Rel)
    $orig = [System.IO.File]::ReadAllText($full)
    $eol  = if ($orig.Contains("`r`n")) { "`r`n" } else { "`n" }
    $text = $orig.Replace("`r`n", "`n")

    if ($text.Contains($Marker)) {
        Write-Host "  already patched (marker '$Marker')" -ForegroundColor Yellow; return
    }
    foreach ($p in $Pairs) {
        $n = ($text -split [regex]::Escape($p.Find)).Count - 1
        if ($n -ne 1) {
            Write-Host "  anchor '$($p.Label)' matched $n times - FILE LEFT UNTOUCHED" -ForegroundColor Red
            $script:Fails++; return
        }
    }
    Copy-Item -LiteralPath $full -Destination "$full.bak" -Force
    foreach ($p in $Pairs) {
        $text = $text.Replace($p.Find, $p.Replace)
        Write-Host "  - $($p.Label)" -ForegroundColor DarkGray
    }
    [System.IO.File]::WriteAllText($full, $text.Replace("`n", $eol))
    Write-Host "  patched (backup: $Rel.bak)" -ForegroundColor Green
}

# =====================================================================
# 1. main.dart - stop launching the floating overlay
# =====================================================================
Patch-File 'lib\main.dart' 'OVERLAY-REMOVED' @(
    @{
        Label   = 'lifecycle: no more startOverlay'
        Find    = @'
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive || state == AppLifecycleState.hidden) {
      debugPrint('[MIRI App] App backgrounded. Triggering Native Overlay...');
      SystemBridge.instance.startOverlay();
    } else if (state == AppLifecycleState.resumed) {
      debugPrint('[MIRI App] App resumed. Hiding Native Overlay...');
      SystemBridge.instance.stopOverlay();
    }
'@
        Replace = @'
    // OVERLAY-REMOVED
    // The floating buddy window is gone. It fired on paused AND inactive AND
    // hidden, and the overlay window itself re-triggered the callback, so a
    // single app switch produced five startOverlay() calls and a visible
    // flicker. Feedback now goes to the BLE companion (the channel the study
    // actually argues for) and to the in-app AI panel.
    //
    // stopOverlay() is kept deliberately: it tears down any overlay window left
    // running by a previous build of the app.
    if (state == AppLifecycleState.resumed) {
      SystemBridge.instance.stopOverlay();
    }
'@
    }
)

# =====================================================================
# 2. usage_access_screen.dart - don't start the overlay at onboarding
# =====================================================================
Patch-File 'lib\screens\onboarding\usage_access_screen.dart' 'OVERLAY-REMOVED' @(
    @{
        Label   = 'onboarding: agent service only'
        Find    = @'
      await SystemBridge.instance.startAgentService();
      await SystemBridge.instance.startOverlay();
'@
        Replace = @'
      // OVERLAY-REMOVED - the foreground service still runs (it keeps the
      // classifier alive); only the floating window is gone.
      await SystemBridge.instance.startAgentService();
'@
    }
)

# =====================================================================
# 3. New file - the AI decision trail card
# =====================================================================
Write-Host ""
Write-Host "[lib\ui\ai_decision_trail_card.dart]" -ForegroundColor Cyan
$cardPath = 'lib\ui\ai_decision_trail_card.dart'
if (Test-Path $cardPath) {
    Write-Host "  already exists - skipped" -ForegroundColor Yellow
} else {
    New-Item -ItemType Directory -Path 'lib\ui' -Force | Out-Null
    $card = @'
// lib/ui/ai_decision_trail_card.dart
//
// "Where is the AI?" - answered on screen.
//
// Every number here is already computed on every inference and was previously
// only visible in logcat. This card makes the pipeline legible to a panel:
//
//   raw 7-feature vector  ->  ANN softmax  ->  heuristic override  ->  verdict
//
// It reads existing providers only; no new state, no new model calls.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme/app_theme.dart';
import '../providers/providers.dart';
import '../providers/focus_synthesis_providers.dart';
import '../services/miri_state_engine.dart';
import '../services/ml_service.dart';

class AiDecisionTrailCard extends ConsumerWidget {
  const AiDecisionTrailCard({super.key});

  static const List<String> _featureNames = <String>[
    'session_duration',
    'whitelisted_app_duration',
    'non_whitelisted_app_duration',
    'app_count',
    'app_switch_rate',
    'tod_sin',
    'tod_cos',
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final synthesis = ref.watch(miriSynthesisProvider);
    final snapshot = ref.watch(liveFocusSnapshotProvider);
    final ambient = ref.watch(ambientSignalProvider);
    final ml = ref.watch(mlServiceProvider);
    final info = ml.info;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                info.loaded ? Icons.memory : Icons.memory_outlined,
                size: 18,
                color: info.loaded ? AppColors.accent : AppColors.textTertiary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  info.loaded ? 'ON-DEVICE AI - LIVE' : 'MODEL NOT LOADED',
                  style: AppTypography.labelLarge.copyWith(
                    color: AppColors.accent,
                    letterSpacing: 2,
                  ),
                ),
              ),
              Text(
                '${(ml.lastInferenceMicros / 1000).toStringAsFixed(2)} ms',
                style: AppTypography.bodySmall.copyWith(
                  color: AppColors.textTertiary,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '${info.version}  -  input ${info.inputShape}  ->  output '
            '${info.outputShape}'
            '${info.cvAccuracy == null ? '' : '  -  CV ${(info.cvAccuracy! * 100).toStringAsFixed(1)}%'}',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textTertiary,
            ),
          ),

          const Divider(height: AppSpacing.xl, color: AppColors.divider),

          // -- Step 1: what the sensors saw ---------------------------------
          _sectionLabel('1. INPUT  (7 features, this window)'),
          const SizedBox(height: AppSpacing.sm),
          if (snapshot == null || snapshot.featureVector.length < 7)
            _muted('Warming up - not enough foreground signal yet.')
          else
            ...List<Widget>.generate(7, (i) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _featureNames[i],
                        style: AppTypography.bodySmall.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                    Text(
                      snapshot.featureVector[i].toStringAsFixed(2),
                      style: AppTypography.bodySmall.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              );
            }),

          const Divider(height: AppSpacing.xl, color: AppColors.divider),

          // -- Step 2: what the network said --------------------------------
          _sectionLabel('2. ANN SOFTMAX  (4 classes)'),
          const SizedBox(height: AppSpacing.sm),
          if (snapshot == null || snapshot.classProbabilities.isEmpty)
            _muted('No inference yet.')
          else
            ...MiriFocusClass.values.map((c) {
              final p = snapshot.classProbabilities[c] ?? 0.0;
              final isArgmax = c == synthesis?.modelFocusClass;
              return Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Row(
                  children: [
                    SizedBox(
                      width: 96,
                      child: Text(
                        c.label,
                        style: AppTypography.bodySmall.copyWith(
                          color: isArgmax
                              ? AppColors.accent
                              : AppColors.textSecondary,
                        ),
                      ),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: p.clamp(0.0, 1.0),
                          minHeight: 6,
                          backgroundColor: AppColors.divider,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            isArgmax ? AppColors.accent : AppColors.textTertiary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    SizedBox(
                      width: 44,
                      child: Text(
                        p.toStringAsFixed(3),
                        textAlign: TextAlign.right,
                        style: AppTypography.bodySmall.copyWith(
                          color: AppColors.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),

          const Divider(height: AppSpacing.xl, color: AppColors.divider),

          // -- Step 3: the heuristic layer ----------------------------------
          _sectionLabel('3. CONTEXT CHECK  (what the model cannot see)'),
          const SizedBox(height: AppSpacing.sm),
          if (ambient == null)
            _muted(
              'No interaction data. Enable the MIRI accessibility service in '
              'Settings to let idle detection run.',
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _kv('foreground app', ambient.foregroundPackage),
                _kv(
                  'counts as productive',
                  ambient.isWhitelistedApp ? 'yes' : 'no',
                ),
                _kv('idle for', '${ambient.idle.inMinutes} min '
                    '${ambient.idle.inSeconds % 60}s'),
              ],
            ),

          const Divider(height: AppSpacing.xl, color: AppColors.divider),

          // -- Step 4: the verdict, and who made it -------------------------
          _sectionLabel('4. VERDICT'),
          const SizedBox(height: AppSpacing.sm),
          if (synthesis == null)
            _muted('Calibrating...')
          else ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    synthesis.focusClass?.label ?? 'Observing',
                    style: AppTypography.titleLarge.copyWith(
                      color: AppColors.accent,
                    ),
                  ),
                ),
                Text(
                  synthesis.isHeuristicOverride
                      ? synthesis.heuristicOverride.label
                      : 'Model',
                  style: AppTypography.bodySmall.copyWith(
                    color: synthesis.isHeuristicOverride
                        ? AppColors.warning
                        : AppColors.textTertiary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              synthesis.headline,
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            if (synthesis.isHeuristicOverride) ...[
              const SizedBox(height: AppSpacing.sm),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: AppColors.surfaceDim,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.warning),
                ),
                child: Text(
                  synthesis.overrideReason ?? '',
                  style: AppTypography.bodySmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) => Text(
    text,
    style: AppTypography.labelLarge.copyWith(
      color: AppColors.textTertiary,
      letterSpacing: 1.5,
    ),
  );

  Widget _muted(String text) => Text(
    text,
    style: AppTypography.bodySmall.copyWith(color: AppColors.textTertiary),
  );

  Widget _kv(String k, String v) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Row(
      children: [
        Expanded(
          child: Text(
            k,
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
          ),
        ),
        Flexible(
          child: Text(
            v,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textPrimary,
            ),
          ),
        ),
      ],
    ),
  );
}
'@
    [System.IO.File]::WriteAllText(
        (Join-Path (Get-Location) $cardPath),
        $card.Replace("`r`n", "`n").Replace("`n", "`r`n"),
        (New-Object System.Text.UTF8Encoding($false))
    )
    Write-Host "  created" -ForegroundColor Green
}

# =====================================================================
# 4. buddy_tab.dart - surface the trail card and the model status card
# =====================================================================
Patch-File 'lib\screens\tabs\buddy_tab.dart' 'AiDecisionTrailCard' @(
    @{
        Label   = 'imports'
        Find    = @'
import '../../services/miri_state_engine.dart';
'@
        Replace = @'
import '../../services/miri_state_engine.dart';
import '../../ui/ai_decision_trail_card.dart';
import '../../ui/model_status_card.dart';
'@
    },
    @{
        Label   = 'insert AI panel under the state card'
        Find    = @'
              child: _StateCard(synthesis: synthesis, emotion: emotion),
            ),
          ),
'@
        Replace = @'
              child: _StateCard(synthesis: synthesis, emotion: emotion),
            ),
          ),

          // The AI, made visible. ModelStatusCard already existed but was
          // collapsed inside Settings, where no panel would ever find it.
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: AiDecisionTrailCard(),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: ModelStatusCard(),
            ),
          ),
'@
    }
)

Write-Host ""
if ($script:Fails -gt 0) {
    Write-Host " $script:Fails file(s) failed - they were not modified." -ForegroundColor Red
} else {
    Write-Host " All revisions applied." -ForegroundColor Green
}
Write-Host ""
Write-Host " Next: flutter analyze  then  flutter run" -ForegroundColor Cyan
