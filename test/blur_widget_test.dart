import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inspire_blur/src/inspire_backdrop_blur.dart';
import 'package:inspire_blur/src/inspire_blur.dart';
import 'package:inspire_blur/src/inspire_blur_config.dart';
import 'package:inspire_blur/src/inspire_child_blur.dart';
import 'package:inspire_blur/src/inspire_shaders.dart';

void main() {
  InspireBlurConfig mockConfig() => InspireBlurConfig.topToBottom(sigma: 5);

  testWidgets('Inspire.childBlur builds with child widget', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: mockConfig(),
          child: Container(),
        ),
      ),
    );

    expect(find.byType(Container), findsOneWidget);
    expect(find.byType(InspireChildBlur), findsOneWidget);
  });

  testWidgets('Inspire.backdropBlur builds with child widget', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.backdropBlur(
          config: mockConfig(),
          child: Container(),
        ),
      ),
    );

    expect(find.byType(Container), findsOneWidget);
    expect(find.byType(InspireBackdropBlur), findsOneWidget);
    expect(
      tester.widget<InspireBackdropBlur>(find.byType(InspireBackdropBlur)).sampling,
      BackdropSampling.separate,
    );
  });

  testWidgets('prepared backdrop quality changes in one frame', (tester) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
    final picture = recorder.endRecording();
    addTearDown(picture.dispose);
    final mask = picture.toImageSync(1, 1);
    addTearDown(mask.dispose);
    final config = InspireBlurConfig.customMask(maskImage: mask, sigma: 5);
    const childKey = ValueKey('blur child');

    Future<void> show(BackdropSampling sampling, BackdropResolution resolution) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Inspire.backdropBlur(
            config: config,
            sampling: sampling,
            resolution: resolution,
            child: const SizedBox.expand(key: childKey),
          ),
        ),
      );
    }

    await tester.runAsync(() async {
      expect(await Inspire.prepareBackdrop(), isTrue);
      for (final resolution in BackdropResolution.values) {
        expect(
          await Inspire.prepareBackdrop(sampling: BackdropSampling.pairedBilinear, resolution: resolution),
          isTrue,
        );
      }
    });
    await show(BackdropSampling.separate, BackdropResolution.full);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNWidgets(2));
    final child = tester.element(find.byKey(childKey));

    for (final resolution in BackdropResolution.values) {
      await show(BackdropSampling.pairedBilinear, resolution);
      expect(tester.element(find.byKey(childKey)), same(child));
      expect(find.byType(BackdropFilter), findsNWidgets(resolution == BackdropResolution.full ? 2 : 1));
    }

    await show(BackdropSampling.separate, BackdropResolution.full);
    expect(tester.element(find.byKey(childKey)), same(child));
    expect(find.byType(BackdropFilter), findsNWidgets(2));
  }, skip: !ui.ImageFilter.isShaderFilterSupported);

  testWidgets('all backdrop shader programs are bundled', (tester) async {
    await tester.runAsync(() async {
      expect(await InspireShaders.backdropBlur, isNotNull);
      expect(await InspireShaders.pairedBackdropBlur, isNotNull);
      expect(await InspireShaders.scaledBackdropBlur, isNotNull);
    });
  });

  testWidgets('Rebuild of child blur does not crash', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: mockConfig(),
          child: Container(),
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: mockConfig(),
          child: Container(),
        ),
      ),
    );

    expect(find.byType(Container), findsOneWidget);
    expect(find.byType(InspireChildBlur), findsOneWidget);
  });

  testWidgets('Rebuild of backdrop blur does not crash', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.backdropBlur(
          config: mockConfig(),
          child: Container(),
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.backdropBlur(
          config: mockConfig(),
          child: Container(),
        ),
      ),
    );

    expect(find.byType(Container), findsOneWidget);
    expect(find.byType(InspireBackdropBlur), findsOneWidget);
  });

  testWidgets('Child blur works after async shader load', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: mockConfig(),
          child: Container(),
        ),
      ),
    );

    await tester.pump(); // allow shader Future to resolve
    await tester.pump(); // apply setState

    expect(find.byType(InspireChildBlur), findsOneWidget);
  });

  testWidgets('Backdrop blur works after async shader load', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.backdropBlur(
          config: mockConfig(),
          child: Container(),
        ),
      ),
    );

    await tester.pump(); // allow shader Future to resolve
    await tester.pump(); // apply setState

    expect(find.byType(InspireBackdropBlur), findsOneWidget);
  });

  testWidgets('Config is propagated to child blur', (tester) async {
    final config = mockConfig();

    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: config,
          child: Container(),
        ),
      ),
    );

    final widget = tester.widget<InspireChildBlur>(
      find.byType(InspireChildBlur),
    );

    expect(widget.config, equals(config));
  });

  testWidgets('Config is propagated to backdrop blur', (tester) async {
    final config = mockConfig();

    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.backdropBlur(
          config: config,
          child: Container(),
        ),
      ),
    );

    final widget = tester.widget<InspireBackdropBlur>(
      find.byType(InspireBackdropBlur),
    );

    expect(widget.config, equals(config));
  });

  testWidgets('Child blur rebuilds with new config', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: InspireBlurConfig.topToBottom(sigma: 5),
          child: Container(),
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: InspireBlurConfig.topToBottom(sigma: 10),
          child: Container(),
        ),
      ),
    );

    expect(find.byType(InspireChildBlur), findsOneWidget);

    final widget = tester.widget<InspireChildBlur>(
      find.byType(InspireChildBlur),
    );

    expect(widget.config, InspireBlurConfig.topToBottom(sigma: 10));
  });

  testWidgets('Child is preserved across rebuilds', (tester) async {
    final key = GlobalKey();

    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: mockConfig(),
          child: Container(key: key),
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: mockConfig(),
          child: Container(key: key),
        ),
      ),
    );

    expect(find.byKey(key), findsOneWidget);
  });

  testWidgets('Backdrop blur builds with background', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            Container(color: Colors.lightBlueAccent),
            Inspire.backdropBlur(
              config: mockConfig(),
              child: Container(),
            ),
          ],
        ),
      ),
    );

    expect(find.byType(InspireBackdropBlur), findsOneWidget);
  });

  test('Inspire.warmUp completes without throwing', () async {
    await expectLater(
      Inspire.warmUp(),
      completes,
    );
  });

  test('Inspire.warmUp can be called multiple times', () async {
    await Inspire.warmUp();
    await Inspire.warmUp();

    expect(true, isTrue); // just ensures test completes
  });

  testWidgets('Widget works after warmUp', (tester) async {
    await Inspire.warmUp();

    await tester.pumpWidget(
      MaterialApp(
        home: Inspire.childBlur(
          config: mockConfig(),
          child: Container(),
        ),
      ),
    );

    expect(find.byType(InspireChildBlur), findsOneWidget);
  });

  tearDown(() {
    InspireShaders.reset();
  });
}
