import 'dart:math' as math;
import 'intro_timeline.dart';

enum KeyMode { major, minor }

typedef KeyCandidate = ({int tonic, String name, KeyMode mode, double score});
typedef DetectedKey = ({
  KeyCandidate best,
  KeyCandidate runnerUp,
  List<KeyCandidate> candidates,
  double confidence,
  String level,
  double gap,
  bool tied,
  int noteCount,
  double totalWeight,
});

class KeyDetector {
  static const names = [
    'C',
    'Db',
    'D',
    'Eb',
    'E',
    'F',
    'Gb',
    'G',
    'Ab',
    'A',
    'Bb',
    'B',
  ];
  static const major = [
    6.35,
    2.23,
    3.48,
    2.33,
    4.38,
    4.09,
    2.52,
    5.19,
    2.39,
    3.66,
    2.29,
    2.88,
  ];
  static const minor = [
    6.33,
    2.68,
    3.52,
    5.38,
    2.60,
    3.53,
    2.54,
    4.75,
    3.98,
    2.69,
    3.34,
    3.17,
  ];
  static DetectedKey? detect(Iterable<MidiNote> notes, {int minNotes = 3}) {
    final histogram = List.filled(12, 0.0);
    var count = 0, weight = 0.0;
    for (final note in notes) {
      if (note.channel == 9 || note.percussion) continue;
      final duration = note.durationBeats;
      final value = duration.isFinite && duration > 0 ? duration : 1.0;
      histogram[note.midi % 12] += value;
      count++;
      weight += value;
    }
    if (count < minNotes || histogram.where((v) => v > 0).length < 2) {
      return null;
    }
    final scores =
        <KeyCandidate>[
          for (var tonic = 0; tonic < 12; tonic++)
            for (final mode in KeyMode.values)
              (
                tonic: tonic,
                name: names[tonic],
                mode: mode,
                score: _score(
                  histogram,
                  mode == KeyMode.major ? major : minor,
                  tonic,
                ),
              ),
        ]..sort((a, b) {
          if ((a.score - b.score).abs() > 1e-9) {
            return b.score.compareTo(a.score);
          }
          return a.tonic == b.tonic
              ? a.mode.index.compareTo(b.mode.index)
              : a.tonic.compareTo(b.tonic);
        });
    final gap = math.max(0.0, scores[0].score - scores[1].score);
    return (
      best: scores[0],
      runnerUp: scores[1],
      candidates: List.unmodifiable(scores.take(5)),
      confidence: gap <= 1e-9 ? 0 : (gap / .06).clamp(0, 1),
      level: gap < .015
          ? 'low'
          : gap >= .04
          ? 'high'
          : 'medium',
      gap: gap,
      tied: gap <= 1e-9,
      noteCount: count,
      totalWeight: weight,
    );
  }

  static double _score(List<double> x, List<double> y, int tonic) {
    final mx = x.reduce((a, b) => a + b) / 12,
        my = y.reduce((a, b) => a + b) / 12;
    var covariance = 0.0, vx = 0.0, vy = 0.0;
    for (var i = 0; i < 12; i++) {
      final a = x[i] - mx, b = y[(i - tonic) % 12] - my;
      covariance += a * b;
      vx += a * a;
      vy += b * b;
    }
    return vx == 0 || vy == 0 ? 0 : covariance / math.sqrt(vx * vy);
  }
}
