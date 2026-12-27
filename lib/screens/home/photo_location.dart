import 'dart:io';

import 'package:exif/exif.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';

import '../../models/photo_delivery.dart' show PhotoLocation;
export '../../models/photo_delivery.dart' show PhotoLocation;

typedef PhotoPoint = ({double lat, double lng});

/// Only for a photo just taken with the home camera. Imported images must not
/// fall back to the phone's current position. Never starts live sharing.
class PhotoLocationResolver {
  const PhotoLocationResolver({
    this.metadata = _readExif,
    this.current = _current,
    this.describe = _describe,
    this.limit = const Duration(seconds: 3),
  });

  final Future<PhotoPoint?> Function(String path) metadata;
  final Future<PhotoPoint?> Function(bool Function() active) current;
  final Future<String?> Function(PhotoPoint point) describe;
  final Duration limit;

  Future<PhotoLocation?> resolve(
    String path, {
    required bool toMemories,
    required bool Function() isCurrent,
  }) async {
    if (!toMemories || !isCurrent()) return null;
    // A timeout must not start a later GPS read or a reverse lookup.
    var stopped = false;
    bool active() => !stopped && isCurrent();
    PhotoPoint? point;
    PhotoLocation? result([String? name]) {
      final value = point;
      if (value == null || !active()) return null;
      return (lat: value.lat, lng: value.lng, name: name);
    }

    Future<PhotoLocation?> resolveOnce() async {
      try {
        point = _valid(await metadata(path));
      } catch (_) {
        // A camera or cropper can omit EXIF altogether.
      }
      if (!active()) return null;
      try {
        point ??= _valid(await current(active));
        final value = point;
        if (value == null || !active()) return null;
        return result(await describe(value));
      } catch (_) {
        // A place name is optional. Paths and coordinates stay out of logs.
        return result();
      }
    }

    try {
      return await resolveOnce().timeout(limit, onTimeout: result);
    } finally {
      stopped = true;
    }
  }

  static PhotoPoint? _valid(PhotoPoint? p) =>
      p != null && p.lat.abs() <= 90 && p.lng.abs() <= 180 ? p : null;

  static Future<PhotoPoint?> _readExif(String path) async {
    final tags = await readExifFromFile(File(path), details: false);
    final lat = degrees(
      tags['GPS GPSLatitude']?.values,
      tags['GPS GPSLatitudeRef']?.printable,
      latitude: true,
    );
    final lng = degrees(
      tags['GPS GPSLongitude']?.values,
      tags['GPS GPSLongitudeRef']?.printable,
      latitude: false,
    );
    return lat == null || lng == null ? null : (lat: lat, lng: lng);
  }

  static double? degrees(
    IfdValues? values,
    String? direction, {
    required bool latitude,
  }) {
    if (values is! IfdRatios || values.length != 3) return null;
    if (!(latitude ? const ['N', 'S'] : const ['E', 'W']).contains(direction)) {
      return null;
    }
    final parts = values.ratios;
    if (parts.any((part) => part.denominator <= 0 || part.numerator < 0)) {
      return null;
    }
    final minutes = parts[1].toDouble();
    final seconds = parts[2].toDouble();
    if (minutes >= 60 || seconds >= 60) return null;
    final value = parts[0].toDouble() + minutes / 60 + seconds / 3600;
    if (value > (latitude ? 90 : 180)) return null;
    return direction == 'S' || direction == 'W' ? -value : value;
  }

  static Future<PhotoPoint?> _current(bool Function() active) async {
    // A quick photo is not an explicit permission request. The map and
    // memory editor retain their own "use my location" actions.
    final permission = await Geolocator.checkPermission();
    if (permission != LocationPermission.always &&
        permission != LocationPermission.whileInUse) {
      return null;
    }
    if (!active() ||
        !await Geolocator.isLocationServiceEnabled() ||
        !active()) {
      return null;
    }
    final pos = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.low,
        timeLimit: Duration(seconds: 3),
      ),
    );
    return (lat: pos.latitude, lng: pos.longitude);
  }

  static Future<String?> _describe(PhotoPoint point) async {
    final places = await placemarkFromCoordinates(point.lat, point.lng);
    final place = places.firstOrNull;
    final name = [place?.locality, place?.country]
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .join(', ');
    return name.isEmpty ? null : name;
  }
}
