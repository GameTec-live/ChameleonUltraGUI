import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/view.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Finds saved cards in all folders by name or UID. A result opens the same
/// menu as the card's tile, and the search stays open behind it.
class SavedCardSearchDelegate extends SearchDelegate<void> {
  final Future<void> Function(CardSave card) onMove;

  SavedCardSearchDelegate({
    required this.onMove,
    required super.searchFieldLabel,
  });

  @override
  List<Widget> buildActions(BuildContext context) => [
    IconButton(
      tooltip: AppLocalizations.of(context)!.clear_search,
      icon: const Icon(Icons.clear),
      onPressed: () => query = '',
    ),
  ];

  @override
  Widget buildLeading(BuildContext context) =>
      BackButton(onPressed: () => close(context, null));

  @override
  Widget buildResults(BuildContext context) => buildSuggestions(context);

  @override
  Widget buildSuggestions(BuildContext context) =>
      _SearchResults(query: query, onMove: onMove);
}

class _SearchResults extends StatefulWidget {
  final String query;
  final Future<void> Function(CardSave card) onMove;

  const _SearchResults({required this.query, required this.onMove});

  @override
  State<_SearchResults> createState() => _SearchResultsState();
}

class _SearchResultsState extends State<_SearchResults> {
  static final _uidSeparators = RegExp(r'[\s:-]');

  late List<CardSave> _cards;
  late Map<String, CardFolder> _folders;

  /// Runs when the saved data changes, but not when typing. Decoding every
  /// card on each keystroke would be slow.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final preferences = context
        .watch<ChameleonGUIState>()
        .sharedPreferencesProvider;
    _cards = preferences.getCards()..sort((a, b) => a.name.compareTo(b.name));
    _folders = {
      for (final folder in preferences.getCardFolders()) folder.id: folder,
    };
  }

  static String _normalizeUid(String uid) =>
      uid.replaceAll(_uidSeparators, '').toLowerCase();

  /// For example "Building / Second floor". Empty outside of folders.
  String _folderPath(CardSave card) {
    // Syncing can leave folders that contain each other
    final path = <CardFolder>{};
    var folder = _folders[card.folderId];
    while (folder != null && path.add(folder)) {
      folder = _folders[folder.parentId];
    }
    return path.toList().reversed.map((folder) => folder.name).join(' / ');
  }

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    final name = widget.query.trim().toLowerCase();
    final uid = _normalizeUid(widget.query);
    final results = _cards
        .where(
          (card) =>
              card.name.toLowerCase().contains(name) ||
              (uid.isNotEmpty && _normalizeUid(card.uid).contains(uid)),
        )
        .toList();

    if (results.isEmpty) {
      return Center(child: Text(localizations.no_matching_cards));
    }

    return ListView.builder(
      itemCount: results.length,
      itemBuilder: (context, index) {
        final card = results[index];
        final folderPath = _folderPath(card);
        return ListTile(
          leading: Icon(
            chameleonTagToFrequency(card.tag) == TagFrequency.hf
                ? Icons.credit_card
                : Icons.wifi,
            color: card.color,
          ),
          title: Text(card.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${chameleonCardToString(card, localizations)} · ${card.uid}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (folderPath.isNotEmpty)
                Row(
                  children: [
                    Icon(
                      Icons.folder,
                      size: 16,
                      color: _folders[card.folderId]?.color,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        folderPath,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
            ],
          ),
          onTap: () => showDialog<void>(
            context: context,
            builder: (_) => CardViewMenu(tagSave: card, onMove: widget.onMove),
          ),
        );
      },
    );
  }
}
