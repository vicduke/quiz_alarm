/// The Arena tab: Challenge (live multiplayer rooms) and Squads
/// (persistent async groups).
library;

import 'package:material_ui/material_ui.dart';

import '../arena/arena_challenge_view.dart';
import '../arena/arena_squads_view.dart';

class ArenaTab extends StatefulWidget {
  const ArenaTab({super.key});

  @override
  State<ArenaTab> createState() => _ArenaTabState();
}

class _ArenaTabState extends State<ArenaTab> {
  int _inner = 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              style: ButtonStyle(
                visualDensity: VisualDensity.comfortable,
                textStyle: WidgetStatePropertyAll(theme.textTheme.labelLarge),
              ),
              segments: const [
                ButtonSegment(
                  value: 0,
                  icon: Icon(Icons.bolt_rounded),
                  label: Text('Challenge'),
                ),
                ButtonSegment(
                  value: 1,
                  icon: Icon(Icons.groups_rounded),
                  label: Text('Squads'),
                ),
              ],
              selected: {_inner},
              onSelectionChanged: (v) => setState(() => _inner = v.first),
            ),
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _inner,
            sizing: StackFit.expand,
            children: const [ArenaChallengeView(), ArenaSquadsView()],
          ),
        ),
      ],
    );
  }
}
