import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/downloads/services/provider_registry.dart';
import 'package:ps_books/features/downloads/state/download_state.dart';

/// The provider choice chips (Libgen / Standard Ebooks / Manga / Gutenberg).
///
/// Selecting a chip is capability aware:
///  * a chip whose parser implements CatalogCapable immediately triggers the
///    catalogue scrape (`getCatalogue`) and shows the collection list,
///  * everything else waits for a keyword search.
class ProviderChips extends ConsumerWidget {
  const ProviderChips({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(DownloadStateProvider).downloadProvider;

    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 10,
      runSpacing: 4,
      children: DownloadProvider.values
          .map((provider) => _ProviderChip(
                provider: provider,
                selected: provider == selected,
              ))
          .toList(),
    );
  }
}

class _ProviderChip extends ConsumerWidget {
  final DownloadProvider provider;
  final bool selected;

  const _ProviderChip({required this.provider, required this.selected});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Capability badge: providers with a catalogue get a tiny marker so the
    // "chip click → catalogue list" behaviour is discoverable. Probed once
    // via the registry cache (no parser churn on rebuilds).
    final isCatalogCapable =
        ParserRegistry.isCatalogCapableProvider(provider);

    return ChoiceChip(
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isCatalogCapable) ...[
            Icon(Icons.collections_bookmark, size: 14,
                color: selected ? Colors.white : Theme.of(context).colorScheme.primary),
            const SizedBox(width: 4),
          ],
          Text(_label(provider)),
        ],
      ),
      tooltip: isCatalogCapable
          ? 'Catalogue provider — selecting shows the collection list'
          : null,
      selected: selected,
      onSelected: (bool sel) {
        if (sel) {
          ref.read(DownloadStateProvider.notifier).selectProvider(provider);
        }
      },
    );
  }

  String _label(DownloadProvider provider) {
    switch (provider) {
      case DownloadProvider.libgen:
        return 'Libgen';
      case DownloadProvider.steb:
        return 'Standard Ebooks';
      case DownloadProvider.manga:
        return 'Manga';
      case DownloadProvider.gutenberg:
        return 'Gutenberg';
    }
  }
}
