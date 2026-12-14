import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../sky_view/astro_math.dart';
import '../sky_view/sky_catalog.dart';

enum Evidence {
  catalogue('Catalogued'),
  disputed('Disputed'),
  candidate('Candidate'),
  reported('Reported'),
  generated('Hypothetical');

  const Evidence(this.label);
  final String label;
}

double? _number(dynamic value) => (value as num?)?.toDouble();
double? _positive(dynamic value) {
  final n = _number(value);
  return n != null && n.isFinite && n > 0 ? n : null;
}

class Planet {
  const Planet(
    this.name,
    this.days,
    this.au,
    this.earthRadii,
    this.eccentricity,
    this.circumbinary,
    this.evidence, {
    this.classification,
    this.modelRadius = false,
    this.possiblyProjected = false,
  });

  factory Planet.fromRow(List row) => Planet(
    row[0],
    _positive(row[1]),
    _positive(row[2]),
    _positive(row[3]),
    switch (_number(row[4])) {
      final double e when e >= 0 && e < 1 => e,
      _ => null,
    },
    row[5] == 1,
    Evidence.values.byName(row[6]),
    classification: row.length > 7 ? row[7] : null,
    modelRadius: row.length > 8 && row[8] == true,
    possiblyProjected: row.length > 9 && row[9] == true,
  );

  final String name;
  final double? days, au, earthRadii, eccentricity;
  final bool circumbinary;
  final Evidence evidence;
  final String? classification;
  final bool modelRadius, possiblyProjected;
}

final _separators = RegExp(r'[\s-]');
String searchKey(String value) =>
    value.toLowerCase().replaceAll(_separators, '');

class Host {
  Host(this.id, List row)
    : name = row[0],
      ra = _number(row[1])!,
      dec = _number(row[2])!,
      magnitude = _number(row[3]),
      parsecs = _number(row[4]),
      kelvin = _number(row[5]),
      logLuminosity = _number(row[6]),
      solarMass = _positive(row[7]),
      solarRadii = row.length > 11 ? _positive(row[11]) : null,
      stars = row[8],
      aliases = List<String>.from(row[9]),
      planets = [for (final p in row[10]) Planet.fromRow(p)];

  final String id, name;
  final double ra, dec;
  final double? magnitude,
      parsecs,
      kelvin,
      logLuminosity,
      solarMass,
      solarRadii;
  final int stars;
  final List<String> aliases;
  final List<Planet> planets;

  late final evidence = planets.any((p) => p.evidence == Evidence.catalogue)
      ? Evidence.catalogue
      : planets.first.evidence;
  late final mixed = planets.any((p) => p.evidence != evidence);
  String get tag => mixed ? 'Includes disputed' : evidence.label;
  late final search = [
    name,
    id,
    ...aliases,
    for (final p in planets) p.name,
    if (name == 'KOI-351')
      for (final p in planets) p.name.replaceFirst(name, 'Kepler-90'),
  ].map(searchKey).join('|');
  late final direction = raDecToVec(ra, dec);
  String get source => switch (evidence) {
    Evidence.candidate => 'NASA Exoplanet Archive · TESS candidates',
    Evidence.reported => 'Exoplanet.eu',
    _ => 'NASA Exoplanet Archive',
  };
  Color get color => switch (kelvin) {
    null => const Color(0xffffe2b7),
    < 3800 => const Color(0xffff9161),
    < 5100 => const Color(0xffffbf76),
    < 6200 => const Color(0xffffdf9c),
    < 8000 => const Color(0xfff5f8ff),
    _ => const Color(0xffa9cbff),
  };

  late final object = SkyObject(
    id: id,
    name: name,
    kind: SkyBodyKind.star,
    typeLabel: evidence == Evidence.catalogue
        ? 'Planetary system'
        : '${evidence.label} system',
    icrs: direction,
    raDeg: ra,
    decDeg: dec,
    magnitude: magnitude,
    aliases: aliases,
    color: color,
    distanceLy: parsecs == null ? null : parsecs! * 3.26156,
    summary: '$tag · ${planets.map((p) => p.name).join(" · ")}\n$source',
  );
}

class SystemCatalog {
  SystemCatalog(this.date, this.hosts);
  final String date;
  final Map<String, Host> hosts;
  late final recorded =
      hosts.values.where((h) => h.evidence == Evidence.catalogue).toList()
        ..sort((a, b) => b.planets.length.compareTo(a.planets.length));
  late final other = hosts.values
      .where((h) => h.evidence != Evidence.catalogue)
      .toList();

  static SystemCatalog parse(String input) {
    final data = jsonDecode(input) as Map<String, dynamic>;
    final catalog = SystemCatalog(
      data['date'],
      (data['hosts'] as Map<String, dynamic>).map(
        (key, row) => MapEntry(key, Host(key, row)),
      ),
    );
    // Warm up the index on the parsing isolate, ahead of the first keystroke.
    for (final host in catalog.hosts.values) {
      host.search;
      host.direction;
    }
    catalog.recorded;
    catalog.other;
    return catalog;
  }
}

final systemsProvider = FutureProvider<SystemCatalog>((ref) async {
  final input = await rootBundle.loadString('assets/sky/systems.json');
  return compute(SystemCatalog.parse, input);
}, retry: (count, error) => null);
