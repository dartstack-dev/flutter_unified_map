// Repro for the iOS overlay bug: Flutter widgets painted after a second, non-rect-clipped
// platform view vanish when a first platform view covers the background canvas.
//
// Run with: flutter run -t lib/repro_double_map.dart
//
// Expected on iOS with clip = rrect: the INFO CARD and the bottom MENU are invisible.
// Switch to rect (same geometry, rect mutator only) and both come back.
// The controls at the top are painted BEFORE the mini map, so they stay visible either way.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_unified_map/flutter_unified_map.dart';

void main() => runApp(const ReproApp());

enum MiniClip { rrect, rect, none }

class ReproApp extends StatelessWidget {
  const ReproApp({super.key});

  @override
  Widget build(BuildContext context) => const MaterialApp(debugShowCheckedModeBanner: false, home: ReproPage());
}

class ReproPage extends StatefulWidget {
  const ReproPage({super.key});

  @override
  State<ReproPage> createState() => _ReproPageState();
}

class _ReproPageState extends State<ReproPage> {
  MiniClip _clip = MiniClip.rrect;
  bool _showMini = true;

  Widget _mini() {
    final mini = SizedBox(
      width: 160,
      height: 160,
      child: UnifiedMap(
        options: MapOptions(initialCenter: const LatLng(45.76, 4.84), initialZoom: 11),
        children: const [],
      ),
    );
    return switch (_clip) {
      MiniClip.rrect => ClipRRect(borderRadius: BorderRadius.circular(24), child: mini),
      MiniClip.rect => ClipRect(child: mini),
      MiniClip.none => mini,
    };
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        // platform view 0: fullscreen map. It covers the background canvas.
        Positioned.fill(
          child: UnifiedMap(
            options: MapOptions(initialCenter: const LatLng(48.5, 9.0), initialZoom: 5),
            children: const [],
          ),
        ),
        // Controls: painted BEFORE the mini map, so they belong to slices[pv0] and stay visible.
        Positioned(
          left: 8,
          top: 48,
          child: Material(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(8),
            child: Row(
              children: [
                for (final clip in MiniClip.values)
                  TextButton(
                    onPressed: () => setState(() => _clip = clip),
                    child: Text(
                      clip.name,
                      style: TextStyle(
                        color: _clip == clip ? Colors.greenAccent : Colors.white70,
                        fontWeight: _clip == clip ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                  ),
                TextButton(
                  onPressed: () => setState(() => _showMini = !_showMini),
                  child: Text(_showMini ? 'hide mini' : 'show mini', style: const TextStyle(color: Colors.white70)),
                ),
              ],
            ),
          ),
        ),
        // platform view 1: the mini map.
        if (_showMini) Positioned(top: 120, right: 16, child: _mini()),
        // Flutter content painted AFTER platform view 1 -> lands in slices[pv1].
        Positioned(
          left: 16,
          right: 16,
          bottom: 100,
          child: Card(
            color: Colors.white,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text('INFO CARD', style: Theme.of(context).textTheme.titleLarge),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            height: 84,
            color: Colors.deepPurple,
            alignment: Alignment.center,
            child: const Text(
              'MENU',
              style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold),
            ),
          ),
        ),
      ],
    ),
  );
}
