import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'intro_timeline.dart';
import 'setlist_models.dart';

typedef MidiTempo = ({int tick, int microsecondsPerQuarter});
typedef MidiTimeSignature = ({int tick, Meter meter});
typedef MidiProgram = ({int tick, int track, int channel, int program});
typedef MidiSustain = ({int tick, int track, int channel, int value});

class MidiAnalysis {
  const MidiAnalysis({
    required this.ticksPerQuarter,
    required this.tempos,
    required this.timeSignatures,
    required this.trackNames,
    required this.programChanges,
    required this.sustainChanges,
    required this.notes,
    required this.trackMapping,
    required this.totalBars,
  });
  final int ticksPerQuarter, totalBars;
  final List<MidiTempo> tempos;
  final List<MidiTimeSignature> timeSignatures;
  final List<String> trackNames;
  final List<MidiProgram> programChanges;
  final List<MidiSustain> sustainChanges;
  final List<MidiNote> notes;
  final Map<int, ChannelBus> trackMapping;
  int get initialBpm =>
      (60000000 / tempos.first.microsecondsPerQuarter).round();
  Meter get meter => timeSignatures.first.meter;
}

typedef _Message = ({int tick, int track, int order, int status, int a, int b});
typedef _Held = ({int tick, int velocity});

class MidiParser {
  static const maxBytes = 32 * 1024 * 1024;

  static ChannelBus busForProgram(int channel, int program) =>
      switch ((channel, program)) {
        (9, _) => ChannelBus.drums,
        (_, >= 0 && <= 3) => ChannelBus.piano,
        (_, >= 24 && <= 31) => ChannelBus.guitar,
        (_, >= 32 && <= 39) => ChannelBus.bass,
        (_, >= 88 && <= 95) => ChannelBus.pad,
        _ => ChannelBus.keys2,
      };

  static MidiAnalysis parse(Uint8List bytes) {
    if (bytes.length > maxBytes) throw const FormatException('MIDI 파일이 너무 큽니다');
    final source = _Reader(bytes, 0, bytes.length);
    if (source.readInt(4) != 0x4d546864) throw const FormatException('MThd');
    final headerLength = source.readInt(4);
    if (headerLength < 6) throw const FormatException('MThd length');
    final header = source.sub(headerLength);
    final format = header.readInt(2),
        count = header.readInt(2),
        ppq = header.readInt(2);
    if (format > 1 ||
        count == 0 ||
        (format == 0 && count != 1) ||
        ppq == 0 ||
        ppq & 0x8000 != 0) {
      throw const FormatException('SMF type or timing');
    }

    final events = <_Message>[];
    final tempos = <int, int>{0: 500000};
    final meters = <int, Meter>{0: const Meter(4, 4)};
    final names = <String>[];
    var last = 0;
    for (var track = 0; track < count; track++) {
      if (source.readInt(4) != 0x4d54726b) throw const FormatException('MTrk');
      final data = source.sub(source.readInt(4));
      var tick = 0, running = 0;
      var name = '';
      var ended = false;
      while (data.remaining > 0 && !ended) {
        tick += data.vlq();
        var status = data.byte();
        if (status < 0x80) {
          if (running == 0) throw const FormatException('running status');
          data.position--;
          status = running;
        }
        if (status == 0xff) {
          running = 0;
          final type = data.byte();
          final payload = data.sub(data.vlq());
          switch (type) {
            case 0x03:
              name = utf8.decode(
                payload.bytes.sublist(payload.position, payload.end),
                allowMalformed: true,
              );
            case 0x51:
              if (payload.remaining != 3) throw const FormatException('tempo');
              final tempo = payload.readInt(3);
              if (tempo == 0) throw const FormatException('tempo');
              tempos[tick] = tempo;
            case 0x58:
              if (payload.remaining != 4) throw const FormatException('meter');
              final numerator = payload.byte(), power = payload.byte();
              if (numerator == 0 || power > 7) {
                throw const FormatException('meter');
              }
              meters[tick] = Meter(numerator, 1 << power);
            case 0x2f:
              if (payload.remaining != 0 || data.remaining != 0) {
                throw const FormatException('end of track');
              }
              ended = true;
          }
        } else if (status == 0xf0 || status == 0xf7) {
          running = 0;
          data.sub(data.vlq());
        } else {
          if (status >= 0xf0) throw const FormatException('status');
          running = status;
          final kind = status >> 4;
          final a = data.dataByte();
          final b = kind == 0xc || kind == 0xd ? 0 : data.dataByte();
          if (kind == 8 ||
              kind == 9 ||
              kind == 0xc ||
              (kind == 0xb && a == 64)) {
            events.add((
              tick: tick,
              track: track,
              order: events.length,
              status: status,
              a: a,
              b: b,
            ));
            if (events.length > 500000) {
              throw const FormatException('too many MIDI events');
            }
          }
        }
      }
      if (!ended) throw const FormatException('missing end of track');
      names.add(name);
      last = math.max(last, tick);
    }
    events.sort(
      (a, b) => a.tick == b.tick
          ? a.order.compareTo(b.order)
          : a.tick.compareTo(b.tick),
    );
    final program = List.filled(16, 0), pedal = List.filled(16, false);
    final programChanges = <MidiProgram>[], sustainChanges = <MidiSustain>[];
    final notes = <MidiNote>[];
    final held = <(int, int, int), _Held>{};
    final sustained = List.generate(16, (_) => <(int, _Held)>[]);
    final votes = <int, Map<ChannelBus, int>>{};
    void finish(int pitch, int channel, _Held start, int tick) {
      if (tick <= start.tick) return;
      notes.add(
        MidiNote(
          pitch,
          start.tick / ppq,
          (tick - start.tick) / ppq,
          channel: channel,
          percussion: channel == 9,
          velocity: start.velocity / 127,
        ),
      );
    }

    for (final event in events) {
      final kind = event.status >> 4, channel = event.status & 15;
      final key = (event.track, channel, event.a);
      if (kind == 0xc) {
        program[channel] = event.a;
        programChanges.add((
          tick: event.tick,
          track: event.track,
          channel: channel,
          program: event.a,
        ));
      } else if (kind == 0xb) {
        sustainChanges.add((
          tick: event.tick,
          track: event.track,
          channel: channel,
          value: event.b,
        ));
        pedal[channel] = event.b >= 64;
        if (!pedal[channel]) {
          for (final (pitch, start) in sustained[channel]) {
            finish(pitch, channel, start, event.tick);
          }
          sustained[channel].clear();
        }
      } else {
        final previous = held.remove(key);
        if (previous != null) {
          if (pedal[channel] && channel != 9) {
            sustained[channel].add((event.a, previous));
          } else {
            finish(event.a, channel, previous, event.tick);
          }
        }
        if (kind == 9 && event.b > 0) {
          held[key] = (tick: event.tick, velocity: event.b);
          final bus = busForProgram(channel, program[channel]);
          votes
              .putIfAbsent(event.track, () => {})
              .update(bus, (n) => n + 1, ifAbsent: () => 1);
        }
      }
    }
    for (final entry in held.entries) {
      finish(entry.key.$3, entry.key.$2, entry.value, last);
    }
    for (var channel = 0; channel < 16; channel++) {
      for (final (pitch, start) in sustained[channel]) {
        finish(pitch, channel, start, last);
      }
    }
    notes.sort((a, b) => a.beat.compareTo(b.beat));

    final timeSignatures = [
      for (final tick in meters.keys.toList()..sort())
        (tick: tick, meter: meters[tick]!),
    ];
    var bars = 0;
    for (var i = 0; i < timeSignatures.length; i++) {
      final mark = timeSignatures[i];
      final end = i + 1 < timeSignatures.length
          ? timeSignatures[i + 1].tick
          : last;
      final numerator = (end - mark.tick) * mark.meter.denominator;
      final denominator = ppq * mark.meter.numerator * 4;
      bars += (numerator + denominator - 1) ~/ denominator;
    }
    return MidiAnalysis(
      ticksPerQuarter: ppq,
      tempos: List.unmodifiable([
        for (final tick in tempos.keys.toList()..sort())
          (tick: tick, microsecondsPerQuarter: tempos[tick]!),
      ]),
      timeSignatures: List.unmodifiable(timeSignatures),
      trackNames: List.unmodifiable(names),
      programChanges: List.unmodifiable(programChanges),
      sustainChanges: List.unmodifiable(sustainChanges),
      notes: List.unmodifiable(notes),
      totalBars: math.max(1, bars),
      trackMapping: Map.unmodifiable({
        for (final entry in votes.entries)
          entry.key: entry.value.containsKey(ChannelBus.drums)
              ? ChannelBus.drums
              : entry.value.entries
                    .reduce((a, b) => a.value >= b.value ? a : b)
                    .key,
      }),
    );
  }
}

class _Reader {
  _Reader(this.bytes, this.position, this.end);
  final Uint8List bytes;
  int position;
  final int end;
  int get remaining => end - position;

  _Reader sub(int size) {
    if (size > remaining) throw const FormatException('truncated MIDI chunk');
    final start = position;
    position += size;
    return _Reader(bytes, start, position);
  }

  int byte() {
    if (remaining <= 0) throw const FormatException('truncated MIDI event');
    return bytes[position++];
  }

  int dataByte() {
    final value = byte();
    if (value >= 128) throw const FormatException('invalid MIDI data byte');
    return value;
  }

  int readInt(int count) {
    var value = 0;
    for (var i = 0; i < count; i++) {
      value = (value << 8) | byte();
    }
    return value;
  }

  int vlq() {
    var value = 0;
    for (var i = 0; i < 4; i++) {
      final part = byte();
      value = (value << 7) | (part & 127);
      if (part < 128) return value;
    }
    throw const FormatException('invalid MIDI variable length quantity');
  }
}
