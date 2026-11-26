import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:inspire_blur/src/color_adjustment/blur_color_adjustment.dart';
import 'package:inspire_blur/src/inspire_blur_config.dart';
import 'package:inspire_blur/src/inspire_blur_wrapper.dart';
import 'package:inspire_blur/src/inspire_child_blur.dart';
import 'package:inspire_blur/src/inspire_shaders.dart';
import 'package:inspire_blur/src/transform/blur_transform.dart';
import 'package:inspire_blur/src/utils/extensions/inspire_geometry_extensions.dart';

/// How the backdrop shader reads neighbouring pixels along each blur axis.
enum BackdropSampling {
  /// Reads each pixel individually with nearest-neighbour filtering.
  separate,

  /// Approximates two adjacent weighted samples with one bilinear lookup.
  pairedBilinear,
}

/// Fraction of each backdrop dimension used for a clipped, two-axis blur.
///
/// Reduced resolutions use paired sampling and preserve full-size foregrounds.
enum BackdropResolution {
  full(1),
  half(0.5),
  threeEighths(0.375),
  quarter(0.25);

  const BackdropResolution(this.scale);

  final double scale;
}

/// Applies a blur effect to the content behind this widget.
///
/// Unlike [InspireChildBlur], this widget does not blur its child.
/// Instead, it blurs everything rendered behind it in the widget tree.
///
/// Typically used inside a [Stack], positioned above the content that
/// should be blurred.
class InspireBackdropBlur extends StatelessWidget {
  /// Configuration of the backdrop blur.
  ///
  /// Specifies the strength and spatial distribution of the blur effect.
  final InspireBlurConfig config;

  /// Sampling strategy used for the backdrop texture.
  final BackdropSampling sampling;

  /// Resolution of the backdrop passes. Reduced resolutions require paired
  /// sampling, clipping, two blur axes, and no shader color adjustment.
  final BackdropResolution resolution;

  /// Defines how the blur effect is clipped.
  ///
  /// Disabling clipping allows the blur to extend beyond widget bounds.
  final Clip clipBehavior;

  /// Defines whether to isolate the widget into a [RepaintBoundary].
  ///
  /// Can improve rendering performance and stability.
  ///
  /// In some cases, disabling it may produce more accurate blur updates,
  /// such as in deeply nested scrollable lists.
  final bool useRepaintBoundary;

  /// Allows to manually invalidate the cached screen position of the
  /// blur effect.
  ///
  /// Set [layoutInvalidationKey] to a different value whenever the blur effect
  /// should recalculate its position on the screen. The value can be a simple
  /// integer counter.
  ///
  /// In most cases, this is not needed. The blur effect automatically tracks
  /// changes to the blurred widget's position.
  ///
  /// This might be needed during advanced transitions or animations, where
  /// the blur effect is not receiving a callback about the change of its
  /// screen bounds.
  ///
  /// For example, this might be required when the blur widget is
  /// transformed with [ScaleTransition] or [PositionedTransition].
  final Object? layoutInvalidationKey;

  /// Optional child widget.
  ///
  /// Typically used to define the size of the backdrop blur area.
  ///
  /// Alternatively, the size can be controlled externally using widgets
  /// such as [SizedBox] or [Positioned].
  final Widget? child;

  /// Creates a backdrop blur.
  ///
  /// Blur effect visual properties are specified in the [config].
  ///
  /// An optional [child] may be used, mainly for sizing.
  ///
  /// For performance and stability adjustments, refer to documentation of the
  /// [clipBehavior] and [useRepaintBoundary].
  const InspireBackdropBlur({
    super.key,
    required this.config,
    this.sampling = BackdropSampling.separate,
    this.resolution = BackdropResolution.full,
    this.clipBehavior = Clip.antiAlias,
    this.useRepaintBoundary = true,
    this.layoutInvalidationKey,
    this.child,
  }) : assert(resolution == BackdropResolution.full ||
            sampling == BackdropSampling.pairedBilinear);

  @override
  Widget build(BuildContext context) {
    if (!ui.ImageFilter.isShaderFilterSupported) {
      // No Impeller support, exit gracefully.
      return child ?? const SizedBox.shrink();
    }

    final childValue = child;

    return InspireBlurWrapper(
      config: config,
      layoutInvalidationKey: layoutInvalidationKey,
      builder: (context, builderData) {
        final gradientMap = builderData.blurGradientMap;
        final globalBounds = builderData.globalBounds;

        // Dependencies are not ready yet — skip a frame with no blur.
        // Typically it should not happen, unless device is slow.
        if (gradientMap == null || globalBounds == null) {
          return const SizedBox.shrink();
        }

        final sigmaHorizontal = config.effectiveSigmaX;
        final sigmaVertical = config.effectiveSigmaY;

        if (sigmaHorizontal != null &&
            sigmaVertical != null &&
            sigmaHorizontal > 0.0 &&
            sigmaVertical > 0.0) {
          final scaled = resolution != BackdropResolution.full &&
              clipBehavior != Clip.none &&
              !config.colorAdjustment.isActive;
          return _wrapWithClipRect(
            child: _maybeWrapWithRepaintBoundary(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: _InspireBackdropBlurPass(
                      gradientMap: gradientMap,
                      transform: config.transform,
                      colorAdjustment: config.colorAdjustment.disabled(),
                      globalBounds: globalBounds,
                      direction: Axis.horizontal,
                      sigma: sigmaHorizontal,
                      verticalSigma: scaled ? sigmaVertical : null,
                      sampling: sampling,
                      resolution: scaled ? resolution : BackdropResolution.full,
                    ),
                  ),
                  if (!scaled)
                    Positioned.fill(
                      child: _InspireBackdropBlurPass(
                        gradientMap: gradientMap,
                        transform: config.transform,
                        colorAdjustment: config.colorAdjustment,
                        globalBounds: globalBounds,
                        direction: Axis.vertical,
                        sigma: sigmaVertical,
                        sampling: sampling,
                      ),
                    ),
                  if (childValue != null)
                    KeyedSubtree(key: const ValueKey(0), child: childValue),
                ],
              ),
            ),
          );
        }

        if (sigmaHorizontal != null && sigmaHorizontal > 0.0) {
          return _wrapWithClipRect(
            child: _maybeWrapWithRepaintBoundary(
              child: _InspireBackdropBlurPass(
                gradientMap: gradientMap,
                transform: config.transform,
                colorAdjustment: config.colorAdjustment,
                globalBounds: globalBounds,
                direction: Axis.horizontal,
                sigma: sigmaHorizontal,
                sampling: sampling,
                child: childValue,
              ),
            ),
          );
        }

        if (sigmaVertical != null && sigmaVertical > 0.0 ||

            // Allow to render the effect if there's no blur, but there's
            // an active color adjustment.
            config.colorAdjustment.isActive) {
          return _wrapWithClipRect(
            child: _maybeWrapWithRepaintBoundary(
              child: _InspireBackdropBlurPass(
                gradientMap: gradientMap,
                transform: config.transform,
                colorAdjustment: config.colorAdjustment,
                globalBounds: globalBounds,
                direction: Axis.vertical,
                sigma: sigmaVertical ?? 0.0,
                sampling: sampling,
                child: childValue,
              ),
            ),
          );
        }

        return childValue ?? const SizedBox.shrink();
      },
    );
  }

  Widget _wrapWithClipRect({required Widget child}) {
    return ClipRect(clipBehavior: clipBehavior, child: child);
  }

  Widget _maybeWrapWithRepaintBoundary({required Widget child}) {
    if (useRepaintBoundary) {
      return RepaintBoundary(child: child);
    } else {
      return child;
    }
  }
}

class _InspireBackdropBlurPass extends StatefulWidget {
  final ui.Image gradientMap;
  final BlurTransform transform;
  final BlurColorAdjustment colorAdjustment;
  final Rect globalBounds;
  final Axis direction;
  final double sigma;
  final double? verticalSigma;
  final BackdropSampling sampling;
  final BackdropResolution resolution;
  final Widget? child;

  const _InspireBackdropBlurPass({
    required this.gradientMap,
    required this.transform,
    required this.colorAdjustment,
    required this.globalBounds,
    required this.direction,
    required this.sigma,
    this.verticalSigma,
    required this.sampling,
    this.resolution = BackdropResolution.full,
    this.child,
  });

  @override
  State<_InspireBackdropBlurPass> createState() =>
      _InspireBackdropBlurPassState();
}

class _InspireBackdropBlurPassState extends State<_InspireBackdropBlurPass> {
  ui.FragmentShader? _shader;
  ui.FragmentShader? _verticalShader;
  ui.FilterQuality _filterQuality = ui.FilterQuality.none;
  BackdropResolution _resolution = BackdropResolution.full;
  int _shaderRequest = 0;

  static final _scaleFilters = {
    for (final resolution in BackdropResolution.values)
      if (resolution != BackdropResolution.full)
        resolution: (
          down: _scaleFilter(resolution.scale),
          up: _scaleFilter(1 / resolution.scale),
        ),
  };

  static ui.ImageFilter _scaleFilter(double scale) => ui.ImageFilter.matrix(
        Float64List.fromList([
          scale,
          0,
          0,
          0,
          0,
          scale,
          0,
          0,
          0,
          0,
          1,
          0,
          0,
          0,
          0,
          1,
        ]),
        filterQuality: ui.FilterQuality.low,
      );

  @override
  void initState() {
    super.initState();
    _loadShader();
  }

  void _loadShader() {
    final request = ++_shaderRequest;
    final resolution = widget.resolution;
    final scaled = resolution != BackdropResolution.full;
    final paired = widget.sampling == BackdropSampling.pairedBilinear;
    final loaded =
        InspireShaders.loadedBackdrop(paired: paired, scaled: scaled);
    if (loaded != null) {
      _setShader(loaded, paired: paired, resolution: resolution);
      return;
    }

    unawaited(_loadPendingShader(request, paired, resolution));
  }

  Future<void> _loadPendingShader(
    int request,
    bool paired,
    BackdropResolution resolution,
  ) async {
    final scaled = resolution != BackdropResolution.full;
    final program =
        await InspireShaders.loadBackdrop(paired: paired, scaled: scaled);
    final fallback = program == null && paired && !scaled
        ? await InspireShaders.backdropBlur
        : null;
    if (!mounted || request != _shaderRequest) return;

    setState(() {
      _setShader(program ?? fallback,
          paired: program != null && paired, resolution: resolution);
      _updateShader();
    });
  }

  void _setShader(
    ui.FragmentProgram? program, {
    required bool paired,
    required BackdropResolution resolution,
  }) {
    final previous = _shader;
    final previousVertical = _verticalShader;
    _shader = program?.fragmentShader();
    _verticalShader = resolution == BackdropResolution.full
        ? null
        : program?.fragmentShader();
    _resolution =
        _verticalShader == null ? BackdropResolution.full : resolution;
    _filterQuality = paired ? ui.FilterQuality.low : ui.FilterQuality.none;
    if (previous != null || previousVertical != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        previous?.dispose();
        previousVertical?.dispose();
      });
    }
  }

  @override
  void didUpdateWidget(covariant _InspireBackdropBlurPass oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sampling != widget.sampling ||
        oldWidget.resolution != widget.resolution) {
      _loadShader();
    }
    _updateShader();
  }

  void _updateShader() {
    final shader = _shader;
    if (shader == null) return;
    final view = View.of(context);
    final scale = _resolution.scale;
    final dpr = MediaQuery.devicePixelRatioOf(context) * scale;

    _configureShader(shader, widget.sigma * scale, widget.direction, dpr);
    final vertical = _verticalShader;
    if (vertical == null) return;

    _configureShader(vertical, (widget.verticalSigma ?? widget.sigma) * scale,
        Axis.vertical, dpr);
    final size = view.physicalSize;
    shader
      ..setFloat(24, scale)
      ..setFloat(25, size.width * scale)
      ..setFloat(26, size.height * scale)
      ..setFloat(27, 0);
    vertical
      ..setFloat(24, scale)
      ..setFloat(25, size.width * scale)
      ..setFloat(26, size.height * scale)
      ..setFloat(27, 1);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateShader();
  }

  void _configureShader(
      ui.FragmentShader shader, double sigma, Axis direction, double dpr) {
    final normalizedOrigin = widget.transform.origin.toNormalizedOffset();

    shader.setImageSampler(1, widget.gradientMap);
    shader.setFloat(2, sigma);
    shader.setFloat(3, direction == Axis.horizontal ? 1.0 : 0.0);
    shader.setFloat(4, direction == Axis.vertical ? 1.0 : 0.0);
    shader.setFloat(5, widget.globalBounds.left * dpr);
    shader.setFloat(6, widget.globalBounds.top * dpr);
    shader.setFloat(7, widget.globalBounds.width * dpr);
    shader.setFloat(8, widget.globalBounds.height * dpr);
    shader.setFloat(9, widget.transform.scale.scaleX);
    shader.setFloat(10, widget.transform.scale.scaleY);
    shader.setFloat(11, widget.transform.offset.dx);
    shader.setFloat(12, widget.transform.offset.dy);
    shader.setFloat(13, widget.transform.rotation);
    shader.setFloat(14, normalizedOrigin.dx);
    shader.setFloat(15, normalizedOrigin.dy);
    shader.setFloat(16, widget.transform.inversionFactor);
    shader.setFloat(17, widget.colorAdjustment.shaderBrightness);
    shader.setFloat(18, widget.colorAdjustment.shaderContrast);
    shader.setFloat(19, widget.colorAdjustment.shaderExposure);
    shader.setFloat(20, widget.colorAdjustment.shaderSaturation);
    shader.setFloat(21, widget.colorAdjustment.shaderVibrance);
    shader.setFloat(22, widget.colorAdjustment.blurAdjustmentStrength);
    shader.setFloat(23, widget.colorAdjustment.nonBlurAdjustmentStrength);
  }

  @override
  void dispose() {
    _shader?.dispose();
    _verticalShader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    if (shader == null) return widget.child ?? const SizedBox.shrink();

    return BackdropFilter(
      filter: _filter(shader),
      // The child of BackdropFilter is drawn over the blurred background.
      //
      // If no child is provided, a transparent content is filled in order
      // to semantically indicate to the engine that there is content
      // inside, and thus it should not collapse the backdrop filter area.
      child: widget.child ??
          const ColoredBox(
            color: Colors.transparent,
            child: SizedBox.expand(),
          ),
    );
  }

  ui.ImageFilter _filter(ui.FragmentShader shader) {
    final horizontal = _filterQuality == ui.FilterQuality.low
        ? ui.ImageFilter.shader(shader, filterQuality: ui.FilterQuality.low)
        : ui.ImageFilter.shader(shader);
    final vertical = _verticalShader;
    if (vertical == null) return horizontal;

    final scaling = _scaleFilters[_resolution]!;
    return ui.ImageFilter.compose(
      outer: scaling.up,
      inner: ui.ImageFilter.compose(
        outer: ui.ImageFilter.shader(vertical,
            filterQuality: ui.FilterQuality.low),
        inner: ui.ImageFilter.compose(outer: horizontal, inner: scaling.down),
      ),
    );
  }
}
