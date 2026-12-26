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
          bottomNavigationBar: _bottomNav(),
        );
      },
    );
  }

  Widget _bottomNav() {
    final labels = store.labels;
    final activeOrders = store.orders
        .where((order) =>
            order.status != 'completed' && order.status != 'cancelled')
        .length;
    final items = <({String label, String emoji, List<Color> colors, int badge})>[
      (
        label: labels.home,
        emoji: '🏠',
        colors: const <Color>[Color(0xFF7DD3FC), Color(0xFF2563EB)],
        badge: 0,
      ),
      (
        label: labels.shop,
        emoji: '🏪',
        colors: const <Color>[Color(0xFF6EE7B7), Color(0xFF059669)],
        badge: 0,
      ),
      (
        label: labels.cart,
        emoji: '🛒',
        colors: const <Color>[Color(0xFFFDBA74), Color(0xFFEA580C)],
        badge: store.cartCount,
      ),
      (
        label: labels.orders,
        emoji: '🧾',
        colors: const <Color>[Color(0xFFF9A8D4), Color(0xFFDB2777)],
        badge: activeOrders,
      ),
      (
        label: labels.profile,
        emoji: '👤',
        colors: const <Color>[Color(0xFFC4B5FD), Color(0xFF7C3AED)],
        badge: 0,
      ),
    ];

    return SafeArea(
      top: false,
      child: SizedBox(
        height: 88,
        child: Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned(
              left: 8,
              right: 8,
              bottom: 6,
              top: 24,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: const Color(0xFFE3D5B8)),
                  boxShadow: const <BoxShadow>[
                    BoxShadow(
                      color: Color(0x22000000),
                      blurRadius: 14,
                      offset: Offset(0, -3),
                    ),
                  ],
                ),
              ),
            ),
            Positioned.fill(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  for (var i = 0; i < items.length; i++)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: actions.selectedTab == i,
                        label: items[i].label,
                        child: InkWell(
                          onTap: () => actions.onTab(i),
                          borderRadius: BorderRadius.circular(20),
                          child: SizedBox(
                            height: 88,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: <Widget>[
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 260),
                                  curve: Curves.easeOutCubic,
                                  width: actions.selectedTab == i ? 54 : 40,
                                  height: actions.selectedTab == i ? 54 : 36,
                                  transform: Matrix4.translationValues(
                                    0,
                                    actions.selectedTab == i ? -10 : 0,
                                    0,
                                  ),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    shape: actions.selectedTab == i
                                        ? BoxShape.circle
                                        : BoxShape.rectangle,
                                    borderRadius: actions.selectedTab == i
                                        ? null
                                        : BorderRadius.circular(11),
                                    gradient: actions.selectedTab == i
                                        ? null
                                        : LinearGradient(
                                            begin: Alignment.topLeft,
                                            end: Alignment.bottomRight,
                                            colors: items[i].colors,
                                          ),
                                    color: actions.selectedTab == i
                                        ? kGreen
                                        : null,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: actions.selectedTab == i ? 4 : 1,
                                    ),
                                    boxShadow: <BoxShadow>[
                                      BoxShadow(
                                        color: actions.selectedTab == i
                                            ? const Color(0x55173D2A)
                                            : items[i]
                                                .colors
                                                .last
                                                .withValues(alpha: 0.28),
                                        blurRadius:
                                            actions.selectedTab == i ? 12 : 6,
                                        offset: Offset(
                                          0,
                                          actions.selectedTab == i ? 5 : 2.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                  child: Stack(
                                    clipBehavior: Clip.none,
                                    alignment: Alignment.center,
                                    children: <Widget>[
                                      Text(
                                        items[i].emoji,
                                        style: TextStyle(
                                          fontSize:
                                              actions.selectedTab == i ? 26 : 20,
                                          height: 1,
                                          shadows: const <Shadow>[
                                            Shadow(
                                              color: Color(0x33000000),
                                              blurRadius: 1.5,
                                              offset: Offset(0, 1),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (items[i].badge > 0)
                                        Positioned(
                                          right:
                                              actions.selectedTab == i ? -8 : -10,
                                          top:
                                              actions.selectedTab == i ? -8 : -7,
                                          child: Container(
                                            constraints: const BoxConstraints(
                                              minWidth: 18,
                                              minHeight: 18,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                            ),
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFB3261E),
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              border: Border.all(
                                                color: Colors.white,
                                                width: 1.5,
                                              ),
                                            ),
                                            child: Text(
                                              items[i].badge > 99
                                                  ? '99+'
                                                  : '${items[i].badge}',
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 10,
                                                fontWeight: FontWeight.w900,
                                                height: 1,
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 220),
                                  style: TextStyle(
                                    color: actions.selectedTab == i
                                        ? kGreen
                                        : kMuted,
                                    fontSize: 11,
                                    height: 1,
                                    fontWeight: actions.selectedTab == i
                                        ? FontWeight.w900
                                        : FontWeight.w700,
                                  ),
                                  child: Text(
                                    items[i].label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(height: 9),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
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
