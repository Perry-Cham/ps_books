import 'package:flutter/material.dart';

/// The placeholder shown on the notes screen's right side while no note is
/// selected.
///
/// [dimensionFraction] is the fraction of the screen (both axes) the
/// placeholder box occupies; it is centered inside whatever pane holds it.
class NotesEmptySelection extends StatelessWidget {
  final double dimensionFraction;

  const NotesEmptySelection({
    super.key,
    this.dimensionFraction = 1 / 4,
  });

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final boxSize = Size(
      size.width * dimensionFraction,
      size.height * dimensionFraction,
    );

    return Center(
      child: Container(
        key: const Key('notes_empty_selection'),
        width: boxSize.width,
        height: boxSize.height,
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).dividerColor),
          borderRadius: BorderRadius.circular(16),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.sticky_note_2_outlined,
              size: boxSize.height * 0.35,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            SizedBox(height: 12),
            Text(
              'Nothing is selected',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}
