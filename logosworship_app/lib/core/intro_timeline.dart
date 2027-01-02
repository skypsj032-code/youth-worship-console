import 'dart:math' as math;

typedef BarRange = ({int startBar, int endBar});
typedef BeatRange = ({double start, double end});

class Meter {
  const Meter(this.numerator, this.denominator)
    : assert(numerator > 0),
      assert(denominator > 0);
  final int numerator, denominator;
  double get barBeats => numerator * 4 / denominator;
  int get pulses => denominator == 8 && numerator >= 6 && numerator % 3 == 0
      ? numerator ~/ 3
      : numerator;
  double get pulse => barBeats / pulses;
}

class MidiNote {
  const MidiNote(
    this.midi,
    this.beat,
    this.durationBeats, {
    this.velocity = 1,
    this.channel,
    this.percussion = false,
  });
  final int midi;
  final double beat, durationBeats, velocity;
  final int? channel;
  final bool percussion;
}

class IntroTimeline {
  const IntroTimeline(this.totalBars, this.meter);
  final int totalBars;
  final Meter meter;
  BarRange presetRange(String preset) {
    final last = math.max(1, totalBars);
    if (preset == 'last4' || preset == 'last') {
      return (startBar: math.max(1, last - 3), endBar: last);
    }
    final bars = int.tryParse(preset) ?? 4;
    return (startBar: 1, endBar: math.min(last, bars > 0 ? bars : 4));
  }

  ({int startBar, int endBar, int bars, double barBeats, double beats}) plan({
    bool enabled = true,
    int startBar = 1,
    int? endBar,
    int bars = 4,
  }) {
    final last = math.max(1, totalBars);
    final start = startBar.clamp(1, last).toInt();
    final end = (endBar ?? start + math.max(1, bars) - 1)
        .clamp(start, last)
        .toInt();
    final length = enabled && totalBars > 0 ? end - start + 1 : 0;
    return (
      startBar: start,
      endBar: end,
      bars: length,
      barBeats: meter.barBeats,
      beats: length * meter.barBeats,
    );
  }

  List<({int trackIndex, MidiNote note})> introNotes(
    List<List<MidiNote>> tracks, {
    required int startBar,
    required double introBeats,
  }) {
    final start = (math.max(1, startBar) - 1) * meter.barBeats,
        end = start + introBeats;
    return [
      for (final (i, track) in tracks.indexed)
        for (final n in track)
          if (n.beat >= start && n.beat < end)
            (
              trackIndex: i,
              note: MidiNote(
                n.midi,
                n.beat - start,
                math.min(n.durationBeats, end - n.beat),
                velocity: n.velocity,
                channel: n.channel,
                percussion: n.percussion,
              ),
            ),
    ];
  }

  double jumpBeat(double introBeats, int bar) =>
      introBeats + (bar - 1) * meter.barBeats;
  BeatRange loopRange(double introBeats, [BarRange? range]) => (
    start: jumpBeat(introBeats, range?.startBar ?? 1),
    end: jumpBeat(introBeats, (range?.endBar ?? totalBars) + 1),
  );
  bool shouldLoop(bool introActive) => !introActive;
  ({
    int count,
    double beatQuarterNotes,
    double durationQuarterNotes,
    List<double> clicks,
  })
  countInPlan(bool enabled) => (
    count: enabled ? meter.pulses : 0,
    beatQuarterNotes: meter.pulse,
    durationQuarterNotes: enabled ? meter.barBeats : 0,
    clicks: enabled
        ? List.generate(meter.pulses, (i) => i * meter.pulse)
        : const [],
  );
}
