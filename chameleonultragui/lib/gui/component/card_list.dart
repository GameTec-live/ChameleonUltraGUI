import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

enum SearchFilter { all, hf, lf }

/// Called with the tapped card. The picker stays open until [close] is called.
typedef CardTapCallback = void Function(
  CardSave card,
  void Function(BuildContext context, String result) close,
  AppLocalizations localizations,
);

class CardSearchDelegate extends SearchDelegate<String> {
  final List<CardSave> cards;
  final CardTapCallback onTap;
  final ValueNotifier<SearchFilter> _filter;

  CardSearchDelegate({
    required this.cards,
    required this.onTap,
    SearchFilter filter = SearchFilter.all,
  }) : _filter = ValueNotifier(filter);

  @override
  List<Widget> buildActions(BuildContext context) {
    var localizations = AppLocalizations.of(context)!;

    return [
      ValueListenableBuilder(
        valueListenable: _filter,
        builder: (context, filter, _) {
          return DropdownButton(
            items: [
              DropdownMenuItem(
                value: SearchFilter.all,
                child: Text(
                  localizations.all,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              DropdownMenuItem(
                value: SearchFilter.hf,
                child: Text(
                  localizations.hf,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              DropdownMenuItem(
                value: SearchFilter.lf,
                child: Text(
                  localizations.lf,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            onChanged: (SearchFilter? value) {
              if (value != null) {
                _filter.value = value;
              }
            },
            value: filter,
          );
        },
      ),
      IconButton(
        tooltip: localizations.clear_search,
        icon: const Icon(Icons.clear),
        onPressed: () {
          query = '';
        },
      ),
    ];
  }

  @override
  Widget buildLeading(BuildContext context) {
    return IconButton(
      tooltip: AppLocalizations.of(context)!.back,
      icon: const Icon(Icons.arrow_back),
      onPressed: () {
        close(context, '');
      },
    );
  }

  @override
  Widget buildResults(BuildContext context) => buildSuggestions(context);

  @override
  Widget buildSuggestions(BuildContext context) {
    var localizations = AppLocalizations.of(context)!;
    final search = query.toLowerCase();

    return ValueListenableBuilder(
      valueListenable: _filter,
      builder: (context, filter, _) {
        final results = cards.where((card) {
          final frequency = chameleonTagToFrequency(card.tag);
          return switch (filter) {
                SearchFilter.all => true,
                SearchFilter.hf => frequency == TagFrequency.hf,
                SearchFilter.lf => frequency == TagFrequency.lf,
              } &&
              (card.name.toLowerCase().contains(search) ||
                  chameleonTagToString(
                    card.tag,
                    localizations,
                  ).toLowerCase().contains(search));
        }).toList();

        return ListView.builder(
          itemCount: results.length,
          itemBuilder: (BuildContext context, int index) {
            final card = results[index];
            return ListTile(
              leading: Icon(
                (chameleonTagToFrequency(card.tag) == TagFrequency.hf)
                    ? Icons.credit_card
                    : Icons.wifi,
                color: card.color,
              ),
              title: Text(card.name),
              subtitle: Text(
                chameleonCardToString(card, localizations),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => onTap(card, close, localizations),
            );
          },
        );
      },
    );
  }
}
