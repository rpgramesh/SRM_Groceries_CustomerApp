// Shared Kisaan Foods Customer header/footer shell.
//
// The main tabs and every pushed page (barcode scanner, Rewards
// Wallet, sign-in) use this one chrome so the logo, search, mic,
// scan, cart, avatar and bottom navigation look and behave the
// same everywhere. Pushed pages pass actions that pop back to the
// shell tab the customer chose.

import 'package:flutter/material.dart';

import 'account_avatar.dart';
import 'app_theme.dart';
import 'store.dart';

class CustomerChromeActions {
  const CustomerChromeActions({
    required this.selectedTab,
    required this.searchController,
    required this.searchText,
    required this.listening,
    required this.onTab,
    required this.onSearchChanged,
    required this.onSearchSubmitted,
    required this.onVoiceSearch,
    required this.onScan,
  });

  final int selectedTab;
  final TextEditingController searchController;
  final String searchText;
  final bool listening;
  final ValueChanged<int> onTab;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<String> onSearchSubmitted;
  final VoidCallback onVoiceSearch;
  final VoidCallback onScan;

  CustomerChromeActions copyWith({VoidCallback? onScan}) {
    return CustomerChromeActions(
      selectedTab: selectedTab,
      searchController: searchController,
      searchText: searchText,
      listening: listening,
      onTab: onTab,
      onSearchChanged: onSearchChanged,
      onSearchSubmitted: onSearchSubmitted,
      onVoiceSearch: onVoiceSearch,
      onScan: onScan ?? this.onScan,
    );
  }
}

class CustomerPageShell extends StatelessWidget {
  const CustomerPageShell({
    super.key,
    required this.store,
    required this.actions,
    required this.body,
  });

  final CustomerStore store;
  final CustomerChromeActions actions;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final labels = store.labels;
        final compact = MediaQuery.sizeOf(context).width < 620;
        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            toolbarHeight: compact ? 58 : 64,
            titleSpacing: compact ? 8 : 12,
            title: Row(
              children: <Widget>[
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => actions.onTab(0),
                  child: KisaanLogo(
                    compact: true,
                    onDark: true,
                    heightOverride: compact ? 29 : 38,
                    horizontalPaddingOverride: compact ? 5 : 8,
                  ),
                ),
                SizedBox(width: compact ? 6 : 10),
                Expanded(child: _searchBox(context, compact: compact)),
              ],
            ),
            actions: <Widget>[
              IconButton(
                tooltip: labels.cart,
                padding: EdgeInsets.zero,
                constraints: BoxConstraints.tightFor(
                  width: compact ? 38 : 48,
                  height: compact ? 42 : 48,
                ),
                onPressed: () => actions.onTab(2),
                icon: Badge(
                  isLabelVisible: store.cartCount > 0,
                  label: Text('${store.cartCount}'),
                  child: const Icon(Icons.shopping_cart_outlined),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(right: compact ? 8 : 12),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => actions.onTab(4),
                  child: Tooltip(
                    message: store.user?.displayName ?? 'Profile',
                    child: AccountAvatar(
                      photoUrl: store.user?.photoURL,
                      initial:
                          store.user?.displayName?.trim().isNotEmpty == true
                              ? store.user!.displayName!.trim()[0]
                              : 'G',
                      radius: compact ? 16 : 17,
                      backgroundColor: kGold,
                      foregroundColor: kGreen,
                    ),
                  ),
                ),
              ),
            ],
          ),
          body: body,
          bottomNavigationBar: NavigationBar(
            selectedIndex: actions.selectedTab,
            onDestinationSelected: actions.onTab,
            destinations: <NavigationDestination>[
              NavigationDestination(
                icon: const Icon(Icons.home_outlined),
                selectedIcon: const Icon(Icons.home),
                label: labels.home,
              ),
              NavigationDestination(
                icon: const Icon(Icons.storefront_outlined),
                selectedIcon: const Icon(Icons.storefront),
                label: labels.shop,
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: store.cartCount > 0,
                  label: Text('${store.cartCount}'),
                  child: const Icon(Icons.shopping_cart_outlined),
                ),
                selectedIcon: const Icon(Icons.shopping_cart),
                label: labels.cart,
              ),
              NavigationDestination(
                icon: const Icon(Icons.receipt_long_outlined),
                selectedIcon: const Icon(Icons.receipt_long),
                label: labels.orders,
              ),
              NavigationDestination(
                icon: const Icon(Icons.person_outline),
                selectedIcon: const Icon(Icons.person),
                label: labels.profile,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _searchBox(BuildContext context, {required bool compact}) {
    final labels = store.labels;
    final iconButtonSize = compact ? 32.0 : 36.0;
    final hasSearch = actions.searchText.isNotEmpty;
    return SizedBox(
      height: compact ? 40 : 42,
      child: TextField(
        controller: actions.searchController,
        onChanged: actions.onSearchChanged,
        onSubmitted: actions.onSearchSubmitted,
        textInputAction: TextInputAction.search,
        style: const TextStyle(fontSize: 14, color: kInk),
        decoration: InputDecoration(
          hintText: compact ? labels.searchShort : labels.searchHint,
          hintStyle: const TextStyle(fontSize: 13, color: kMuted),
          prefixIcon: Icon(
            Icons.search,
            color: kGreen,
            size: compact ? 19 : 20,
          ),
          prefixIconConstraints: BoxConstraints(
            minWidth: compact ? 30 : 36,
            minHeight: 36,
          ),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (hasSearch)
                IconButton(
                  tooltip: 'Clear search',
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints.tightFor(
                    width: iconButtonSize,
                    height: iconButtonSize,
                  ),
                  onPressed: () {
                    actions.searchController.clear();
                    actions.onSearchChanged('');
                  },
                  icon: const Icon(Icons.close, color: kMuted, size: 18),
                ),
              IconButton(
                tooltip: actions.listening
                    ? 'Listening... tap to stop'
                    : 'Voice search',
                padding: EdgeInsets.zero,
                constraints: BoxConstraints.tightFor(
                  width: iconButtonSize,
                  height: iconButtonSize,
                ),
                onPressed: actions.onVoiceSearch,
                icon: Icon(
                  actions.listening ? Icons.mic : Icons.mic_none,
                  color:
                      actions.listening ? const Color(0xFFB3261E) : kGreen,
                  size: compact ? 20 : 21,
                ),
              ),
              IconButton(
                tooltip: 'Scan price',
                padding: EdgeInsets.zero,
                constraints: BoxConstraints.tightFor(
                  width: iconButtonSize,
                  height: iconButtonSize,
                ),
                onPressed: actions.onScan,
                icon: Icon(
                  Icons.qr_code_scanner,
                  color: kGreen,
                  size: compact ? 20 : 21,
                ),
              ),
            ],
          ),
          suffixIconConstraints: BoxConstraints(
            minWidth: iconButtonSize * (hasSearch ? 3 : 2),
            minHeight: 36,
          ),
          contentPadding: EdgeInsets.symmetric(
            horizontal: compact ? 0 : 4,
            vertical: 8,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(999),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(999),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(999),
            borderSide: const BorderSide(color: kGold, width: 1.6),
          ),
        ),
      ),
    );
  }
}

/// Compact back + page-title row shown inside the shared chrome on
/// pushed pages, so the page keeps its context without a second,
/// different app bar.
class CustomerPageTitle extends StatelessWidget {
  const CustomerPageTitle({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 12, 2),
      child: Row(
        children: <Widget>[
          IconButton(
            tooltip: 'Back',
            visualDensity: VisualDensity.compact,
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back, color: kGreen),
          ),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w900,
                color: kGreen,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
