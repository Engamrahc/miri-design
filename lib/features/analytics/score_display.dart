/// Decides whether a numeric score is honest enough to show.
/// Below [kMinBlocksForScore] observations, a percentage is noise dressed as
/// a grade — we show a learning state instead.
const int kMinBlocksForScore = 3;

class ScoreDisplay {
  final bool showNumber;
  final int? percent;
  final String headline;
  final String sub;

  const ScoreDisplay({
    required this.showNumber,
    required this.headline,
    required this.sub,
    this.percent,
  });
}

ScoreDisplay resolveScoreDisplay({
  required int totalBlocks,
  required int goodSessions,
  required int plannedSessions,
  required double alignmentScore, // 0.0 - 1.0
}) {
  if (totalBlocks < kMinBlocksForScore) {
    return const ScoreDisplay(
      showNumber: false,
      headline: 'Still learning your day',
      sub: 'Check back after a few focus blocks.',
    );
  }

  final countLabel = goodSessions == 1
      ? '1 good session this week'
      : '$goodSessions good sessions this week';

  return ScoreDisplay(
    showNumber: true,
    percent: (alignmentScore * 100).round(),
    headline: countLabel,
    sub: plannedSessions > 0 ? 'out of $plannedSessions planned' : '',
  );
}
