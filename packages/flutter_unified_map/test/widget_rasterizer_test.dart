import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_unified_map/src/raster/icon_cache.dart';
import 'package:flutter_unified_map/flutter_unified_map.dart';

bool _isPng(Uint8List bytes) =>
    bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47;

void main() {
  testWidgets('renders a widget off-screen to a PNG', (tester) async {
    final raster = await tester.runAsync(
      () => WidgetRasterizer.render(
        const ColoredBox(color: Color(0xFFFF0000)),
        logicalSize: const Size(20, 10),
        pixelRatio: 2,
      ),
    );
    expect(raster, isNotNull);
    final bytes = raster!.bytes;
    expect(_isPng(bytes), isTrue);
    expect(raster.settled, isTrue);
    final width = bytes.buffer.asByteData(bytes.offsetInBytes).getUint32(16);
    final height = bytes.buffer.asByteData(bytes.offsetInBytes).getUint32(20);
    expect((width, height), (40, 20));
  });

  testWidgets('captures the theme of the given context', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(iconTheme: const IconThemeData(color: Color(0xFF00FF00))),
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    final raster = await tester.runAsync(
      () => WidgetRasterizer.render(
        const Icon(Icons.place),
        logicalSize: const Size(24, 24),
        pixelRatio: 1,
        context: context,
      ),
    );
    expect(_isPng(raster!.bytes), isTrue);
  });

  Future<List<int>> pixelAt(WidgetTester tester, Uint8List png, int x, int y) async =>
      (await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(png);
        final frame = await codec.getNextFrame();
        final data = await frame.image.toByteData();
        final offset = (y * frame.image.width + x) * 4;
        return data!.buffer.asUint8List().sublist(offset, offset + 4);
      }))!;

  Future<List<int>> firstPixel(WidgetTester tester, Uint8List png) => pixelAt(tester, png, 0, 0);

  testWidgets('a widget that rebuilds after its first frame is captured once it settled', (tester) async {
    final raster = await tester.runAsync(
      () => WidgetRasterizer.render(const _LateColor(), logicalSize: const Size(4, 4), pixelRatio: 1),
    );
    expect(raster!.settled, isTrue);
    expect(await firstPixel(tester, raster.bytes), [0, 0xFF, 0, 0xFF], reason: 'the color set after the first frame');
  });

  testWidgets('an image still decoding is waited for', (tester) async {
    final green = await tester.runAsync(
      () => WidgetRasterizer.render(
        const ColoredBox(color: Color(0xFF00FF00)),
        logicalSize: const Size(4, 4),
        pixelRatio: 1,
      ),
    );
    final raster = await tester.runAsync(
      () => WidgetRasterizer.render(Image.memory(green!.bytes), logicalSize: const Size(4, 4), pixelRatio: 1),
    );
    expect(raster!.settled, isTrue);
    expect(await firstPixel(tester, raster.bytes), [0, 0xFF, 0, 0xFF]);
  });

  testWidgets('a widget waiting on an asset it has not read yet is captured once it painted', (tester) async {
    final raster = await tester.runAsync(
      () => WidgetRasterizer.render(const _LoadedColor(), logicalSize: const Size(4, 4), pixelRatio: 1),
    );
    expect(raster!.settled, isTrue);
    expect(
      await firstPixel(tester, raster.bytes),
      [0, 0xFF, 0, 0xFF],
      reason: 'nothing was scheduled while the load was in flight, and the first capture painted nothing',
    );
  });

  testWidgets('a widget that paints part of itself first is captured once the rest arrived', (tester) async {
    final raster = await tester.runAsync(
      () => WidgetRasterizer.render(const _PartialPaint(), logicalSize: const Size(4, 4), pixelRatio: 1),
    );
    expect(raster!.settled, isTrue);
    expect(await pixelAt(tester, raster.bytes, 0, 0), [0xFF, 0, 0, 0xFF], reason: 'the half painted at once');
    expect(
      await pixelAt(tester, raster.bytes, 0, 3),
      [0, 0xFF, 0, 0xFF],
      reason: 'the half that arrived later: the first capture was not blank, so it used to end the settling',
    );
  });

  testWidgets('a widget that never settles is reported at the deadline', (tester) async {
    final raster = await tester.runAsync(
      () => WidgetRasterizer.render(
        const _NeverSettles(),
        logicalSize: const Size(4, 4),
        pixelRatio: 1,
        settleTime: const Duration(milliseconds: 100),
      ),
    );
    expect(raster!.settled, isFalse);
    expect(_isPng(raster.bytes), isTrue);
  });

  testWidgets('IconCache rasterises an unsettled icon again, up to its attempt limit', (tester) async {
    final cache = IconCache(settleTime: const Duration(milliseconds: 60));
    const size = Size(4, 4);
    final keys = await tester.runAsync(() async {
      final rendered = <String>[];
      for (var i = 0; i < IconCache.maxRenderAttempts + 1; i++) {
        rendered.add((await cache.resolve(key: 'a', child: const _NeverSettles(), size: size, pixelRatio: 1)).key);
      }
      return rendered;
    });
    expect(keys!.toSet(), hasLength(IconCache.maxRenderAttempts), reason: 'one render per attempt, then the cache');
    expect(cache.lookup('a', size, 1)!.key, keys.last, reason: 'the last attempt becomes final');
  });

  testWidgets('IconCache keeps a settled icon on the first render', (tester) async {
    final cache = IconCache();
    const child = ColoredBox(color: Color(0xFF0000FF));
    const size = Size(4, 4);
    final keys = await tester.runAsync(() async {
      final a = await cache.resolve(key: 'a', child: child, size: size, pixelRatio: 1);
      final again = await cache.resolve(key: 'a', child: child, size: size, pixelRatio: 1);
      return [a.key, again.key];
    });
    expect(keys![0], keys[1]);
    expect(cache.lookup('a', size, 1), isNotNull);
  });

  testWidgets('IconCache gives one key per image and reuses it', (tester) async {
    final cache = IconCache(maxEntries: 2);
    const child = ColoredBox(color: Color(0xFF0000FF));
    final icons = await tester.runAsync(() async {
      final a = await cache.resolve(key: 'a', child: child, size: const Size(10, 10), pixelRatio: 1);
      final again = await cache.resolve(key: 'a', child: child, size: const Size(10, 10), pixelRatio: 1);
      final b = await cache.resolve(key: 'b', child: child, size: const Size(10, 10), pixelRatio: 1);
      final c = await cache.resolve(key: 'c', child: child, size: const Size(10, 10), pixelRatio: 1);
      return [a, again, b, c];
    });
    expect(icons![0].key, icons[1].key);
    expect({for (final i in icons) i.key}, hasLength(3));
    expect(cache.length, 2);
    expect(cache.lookup('a', const Size(10, 10), 1), isNull);
    expect(cache.lookup('c', const Size(10, 10), 1), isNotNull);
  });

  testWidgets('IconCache.clear drops renders still in flight', (tester) async {
    final cache = IconCache();
    const child = ColoredBox(color: Color(0xFF0000FF));
    final icons = await tester.runAsync(() async {
      final inFlight = cache.resolve(key: 'a', child: child, size: const Size(10, 10), pixelRatio: 1);
      cache.clear();
      final fresh = cache.resolve(key: 'a', child: child, size: const Size(10, 10), pixelRatio: 1);
      final first = await inFlight;
      final second = await fresh;
      return [first, second];
    });
    expect(icons![0].key, isNot(icons[1].key), reason: 'a render started after clear is not shared with the old one');
    expect(cache.length, 1);
    expect(cache.lookup('a', const Size(10, 10), 1)!.key, icons[1].key);
  });
}

class _LateColor extends StatefulWidget {
  const _LateColor();

  @override
  State<_LateColor> createState() => _LateColorState();
}

class _LateColorState extends State<_LateColor> {
  var _color = const Color(0xFFFF0000);

  @override
  void initState() {
    super.initState();
    Future<void>(() {
      if (mounted) setState(() => _color = const Color(0xFF00FF00));
    });
  }

  @override
  Widget build(BuildContext context) => ColoredBox(color: _color);
}

/// Paints nothing until a load it did not schedule a rebuild for completes, as an SVG read from the asset bundle.
class _LoadedColor extends StatelessWidget {
  const _LoadedColor();

  @override
  Widget build(BuildContext context) => FutureBuilder<Color>(
    future: Future.delayed(const Duration(milliseconds: 60), () => const Color(0xFF00FF00)),
    builder: (context, snapshot) =>
        snapshot.hasData ? ColoredBox(color: snapshot.data!) : const SizedBox.shrink(),
  );
}

/// Paints its top half at once and the bottom half only once a load completes, as a cluster badge whose count shows
/// before the picture behind it: the first capture is neither blank nor finished.
class _PartialPaint extends StatelessWidget {
  const _PartialPaint();

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const Expanded(child: SizedBox.expand(child: ColoredBox(color: Color(0xFFFF0000)))),
      Expanded(
        child: FutureBuilder<Color>(
          future: Future.delayed(const Duration(milliseconds: 60), () => const Color(0xFF00FF00)),
          builder: (context, snapshot) =>
              snapshot.hasData ? SizedBox.expand(child: ColoredBox(color: snapshot.data!)) : const SizedBox.expand(),
        ),
      ),
    ],
  );
}

/// Keeps repainting in a different colour, so two consecutive captures never match.
class _NeverSettles extends StatefulWidget {
  const _NeverSettles();

  @override
  State<_NeverSettles> createState() => _NeverSettlesState();
}

class _NeverSettlesState extends State<_NeverSettles> {
  var _step = 0;

  @override
  void initState() {
    super.initState();
    _tick();
  }

  void _tick() {
    Future<void>(() {
      if (!mounted) return;
      setState(() => _step++);
      _tick();
    });
  }

  @override
  Widget build(BuildContext context) => ColoredBox(color: Color(0xFF000000 | ((_step % 200) * 0x010101)));
}
