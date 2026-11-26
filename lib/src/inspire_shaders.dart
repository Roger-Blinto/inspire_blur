import 'dart:ui';

import 'package:flutter/foundation.dart';

class InspireShaders {
  static const String _pkgName = 'inspire_blur';

  static Future<FragmentProgram?>? _childBlurFuture;

  /// Returns the child blur shader, or `null` if it cannot be loaded.
  static Future<FragmentProgram?> get childBlur =>
      _childBlurFuture ??= _loadShader(
        'shaders/inspire_blur_child.frag',
      );

  static final _backdropFutures = <String, Future<FragmentProgram?>>{};
  static final _loadedBackdrops = <String, FragmentProgram>{};

  static String _backdropAsset({required bool paired, required bool scaled}) =>
      scaled
          ? 'shaders/inspire_blur_backdrop_scaled.frag'
          : paired
              ? 'shaders/inspire_blur_backdrop_paired.frag'
              : 'shaders/inspire_blur_backdrop.frag';

  static Future<FragmentProgram?> loadBackdrop({
    bool paired = false,
    bool scaled = false,
  }) {
    final asset = _backdropAsset(paired: paired, scaled: scaled);
    return _backdropFutures.putIfAbsent(asset, () async {
      final program = await _loadShader(asset);
      if (program != null) _loadedBackdrops[asset] = program;
      return program;
    });
  }

  static FragmentProgram? loadedBackdrop({
    required bool paired,
    required bool scaled,
  }) =>
      _loadedBackdrops[_backdropAsset(paired: paired, scaled: scaled)];

  static Future<FragmentProgram?> get backdropBlur => loadBackdrop();

  static Future<FragmentProgram?> get pairedBackdropBlur =>
      loadBackdrop(paired: true);

  static Future<FragmentProgram?> get scaledBackdropBlur =>
      loadBackdrop(scaled: true);

  /// Tries to load asset from two different paths during:
  /// * Normal package use.
  /// * Running tests inside this package.
  static Future<FragmentProgram?> _loadShader(String path) async {
    return await _tryLoad('packages/$_pkgName/$path') ?? await _tryLoad(path);
  }

  static Future<FragmentProgram?> _tryLoad(String path) async {
    try {
      return await FragmentProgram.fromAsset(path);
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static void reset() {
    _childBlurFuture = null;
    _backdropFutures.clear();
    _loadedBackdrops.clear();
  }
}
