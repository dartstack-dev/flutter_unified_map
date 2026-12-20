import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_unified_map/src/raster/icon_cache.dart';
import 'package:flutter_unified_map/src/raster/widget_rasterizer.dart';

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

  Future<List<int>> pixelAt(WidgetTester tester, Uint8List png, int x, int y) async => (await tester.runAsync(() async {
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
    expect(await firstPixel(tester, raster.bytes), [
      0,
      0xFF,
      0,
      0xFF,
    ], reason: 'nothing was scheduled while the load was in flight, and the first capture painted nothing');
  });

  testWidgets('a widget that paints part of itself first is captured once the rest arrived', (tester) async {
    final raster = await tester.runAsync(
      () => WidgetRasterizer.render(const _PartialPaint(), logicalSize: const Size(4, 4), pixelRatio: 1),
    );
    expect(raster!.settled, isTrue);
    expect(await pixelAt(tester, raster.bytes, 0, 0), [0xFF, 0, 0, 0xFF], reason: 'the half painted at once');
    expect(await pixelAt(tester, raster.bytes, 0, 3), [
      0,
      0xFF,
      0,
      0xFF,
    ], reason: 'the half that arrived later: the first capture was not blank, so it used to end the settling');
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

  testWidgets('the queue starts the most urgent render first, ahead ones last, and drops one no longer wanted', (
    tester,
  ) async {
    final started = await tester.runAsync(() async {
      final started = <String>[];
      Widget recorder(String name) => Builder(
        builder: (context) {
          if (!started.contains(name)) started.add(name);
          return const ColoredBox(color: Color(0xFF00FF00));
        },
      );
      Future<RasterizedWidget> render(Widget child, {RenderRequest? request, int settleMillis = 2000}) =>
          WidgetRasterizer.render(
            child,
            logicalSize: const Size(4, 4),
            pixelRatio: 1,
            settleTime: Duration(milliseconds: settleMillis),
            request: request,
          );

      final blockers = [
        for (var i = 0; i < WidgetRasterizer.maxConcurrentRenders; i++)
          render(const _NeverSettles(), settleMillis: 120),
      ];
      var wanted = true;
      final ahead = render(recorder('ahead'), request: RenderRequest(priority: IconPriority.ahead));
      final background = render(recorder('background'), request: RenderRequest(priority: IconPriority.background));
      final dropped = expectLater(
        render(recorder('dropped'), request: RenderRequest(isWanted: () => wanted)),
        throwsA(isA<RasterizationCancelled>()),
      );
      final visible = render(recorder('visible'));
      wanted = false;
      await Future.wait(blockers);
      await Future.wait([ahead, background, visible]);
      await dropped;
      return started;
    });
    expect(started, ['visible', 'background', 'ahead']);
  });

  testWidgets('renders wanted ahead of time leave a slot free for the others', (tester) async {
    final started = await tester.runAsync(() async {
      final started = <String>[];
      Widget recorder(String name) => Builder(
        builder: (context) {
          if (!started.contains(name)) started.add(name);
          return const ColoredBox(color: Color(0xFF00FF00));
        },
      );
      Future<RasterizedWidget> render(Widget child, IconPriority priority, {int settleMillis = 2000}) =>
          WidgetRasterizer.render(
            child,
            logicalSize: const Size(4, 4),
            pixelRatio: 1,
            settleTime: Duration(milliseconds: settleMillis),
            request: RenderRequest(priority: priority),
          );

      final blockers = [
        for (var i = 0; i < WidgetRasterizer.maxConcurrentAhead; i++)
          render(const _NeverSettles(), IconPriority.ahead, settleMillis: 120),
      ];
      final lateAhead = render(recorder('late ahead'), IconPriority.ahead);
      final visible = render(recorder('visible'), IconPriority.visible);
      await Future.wait([...blockers, lateAhead, visible]);
      return started;
    });
    expect(started, ['visible', 'late ahead']);
  });

  testWidgets('a decoration image is waited for, not only the color under it', (tester) async {
    final pixel = await tester.runAsync(() async {
      final red = await WidgetRasterizer.render(
        const ColoredBox(color: Color(0xFFFF0000)),
        logicalSize: const Size(40, 40),
        pixelRatio: 1,
      );
      return WidgetRasterizer.render(
        CircleAvatar(backgroundColor: Colors.white, backgroundImage: MemoryImage(red.bytes)),
        logicalSize: const Size(40, 40),
        pixelRatio: 1,
      );
    });
    expect(await pixelAt(tester, pixel!.bytes, 20, 20), [0xFF, 0, 0, 0xFF]);
  });

  testWidgets('IconCache renders an icon wanted again while its cancelled render leaves the queue', (tester) async {
    final cache = IconCache();
    final icon = await tester.runAsync(() async {
      final blockers = [
        for (var i = 0; i < WidgetRasterizer.maxConcurrentRenders; i++)
          WidgetRasterizer.render(
            const _NeverSettles(),
            logicalSize: const Size(4, 4),
            pixelRatio: 1,
            settleTime: const Duration(milliseconds: 120),
          ),
      ];
      Future<Object?> resolve(String key, IconDemand demand) => cache
          .resolve(
            key: key,
            child: const ColoredBox(color: Color(0xFF0000FF)),
            size: const Size(4, 4),
            pixelRatio: 1,
            demand: demand,
          )
          .then<Object?>((icon) => icon, onError: (Object _) => null);
      final first = IconDemand();
      final dropped = resolve('back', first);
      first.cancel();
      final second = IconDemand();
      final other = resolve('other', second);
      final back = resolve('back', second);
      await Future.wait([...blockers, dropped, other]);
      return back;
    });
    expect(icon, isNotNull);
  });

  testWidgets('IconCache drops a queued render once every demand for it is cancelled', (tester) async {
    final cache = IconCache();
    final outcome = await tester.runAsync(() async {
      final blockers = [
        for (var i = 0; i < WidgetRasterizer.maxConcurrentRenders; i++)
          WidgetRasterizer.render(
            const _NeverSettles(),
            logicalSize: const Size(4, 4),
            pixelRatio: 1,
            settleTime: const Duration(milliseconds: 120),
          ),
      ];
      const child = ColoredBox(color: Color(0xFF0000FF));
      const size = Size(4, 4);
      final first = IconDemand();
      final second = IconDemand();
      final lonely = IconDemand();
      final shared = cache.resolve(key: 'shared', child: child, size: size, pixelRatio: 1, demand: first);
      final sharedAgain = cache.resolve(key: 'shared', child: child, size: size, pixelRatio: 1, demand: second);
      final alone = expectLater(
        cache.resolve(key: 'alone', child: child, size: size, pixelRatio: 1, demand: lonely),
        throwsA(isA<RasterizationCancelled>()),
      );
      first.cancel();
      lonely.cancel();
      await Future.wait(blockers);
      final icon = await shared;
      expect((await sharedAgain).key, icon.key);
      await alone;
      return cache.lookup('alone', size, 1);
    });
    expect(outcome, isNull, reason: 'the dropped icon was never rasterised');
    expect(cache.lookup('shared', const Size(4, 4), 1), isNotNull, reason: 'still wanted by the second demand');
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
    builder: (context, snapshot) => snapshot.hasData ? ColoredBox(color: snapshot.data!) : const SizedBox.shrink(),
  );
}

/// Paints its top half at once and the bottom half only once a load completes, as a cluster badge whose count shows
/// before the picture behind it: the first capture is neither blank nor finished.
class _PartialPaint extends StatelessWidget {
  const _PartialPaint();

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const Expanded(
        child: SizedBox.expand(child: ColoredBox(color: Color(0xFFFF0000))),
      ),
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
