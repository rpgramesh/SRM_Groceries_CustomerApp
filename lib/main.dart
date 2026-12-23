// Kisaan Foods Customer app (separate app, package com.kisaanfoods.customer).
// Run: flutter run -d chrome --web-port 7360

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'account_avatar.dart';
import 'app_theme.dart';
import 'barcode_scan_page.dart';
import 'barcode_widget.dart';
import 'firebase_options.dart';
import 'models.dart';
import 'offer_countdown.dart';
import 'payment_config.dart';
import 'product_thumb.dart';
import 'sign_in_page.dart';
import 'smart_features.dart';
import 'store.dart';
import 'wallet_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initFirebaseIfConfigured();
  runApp(const KisaanCustomerApp());
}

class KisaanCustomerApp extends StatelessWidget {
  const KisaanCustomerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kisaan Foods',
      debugShowCheckedModeBanner: false,
      theme: kisaanTheme(),
      home: const CustomerShell(),
    );
  }
}

class CustomerShell extends StatefulWidget {
  const CustomerShell({super.key});

  @override
  State<CustomerShell> createState() => _CustomerShellState();
}

class _CustomerShellState extends State<CustomerShell> {
  final Set<String> _failedOfferImageUrls = <String>{};
  final CustomerStore store = CustomerStore();
  int tab = 0;
  final TextEditingController _searchController = TextEditingController();
  String search = '';
  final TextEditingController _promoController = TextEditingController();
  final TextEditingController _giftController = TextEditingController();
  final TextEditingController _referralController = TextEditingController();
  final TextEditingController _reviewController = TextEditingController();
  int _reviewRating = 5;
  String category = 'All';
  final SpeechToText _speech = SpeechToText();
  bool _listening = false;
  final PageController _offerPageController =
      PageController(viewportFraction: 0.94);
  Timer? _offerAutoTimer;
  int _offerPage = 0;
  bool _offerInteracting = false;

  @override
  void initState() {
    super.initState();
    _offerAutoTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      final offers = store.displayOffers;
      if (!mounted ||
          tab != 0 ||
          _offerInteracting ||
          offers.length < 2 ||
          !_offerPageController.hasClients) {
        return;
      }
      final next = (_offerPage + 1) % offers.length;
      _offerPageController.animateToPage(
        next,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
      );
    });
  }

  AppLabels get labels => store.labels;

  @override
  void dispose() {
    _offerAutoTimer?.cancel();
    _offerPageController.dispose();
    _speech.stop();
    _searchController.dispose();
    store.dispose();
    super.dispose();
  }

  List<Product> get visibleProducts {
    final query = search.trim().toLowerCase();
    return store.products.where((product) {
      final inBranch = product.availableAt(store.selectedBranchId);
      final effectiveCategory = category == 'Favourites' ||
              store.activeCategoryNames.contains(category)
          ? category
          : 'All';
      final inCategory = effectiveCategory == 'All' ||
          (effectiveCategory == 'Favourites'
              ? store.isFavourite(product.id)
              : normalizeCategoryName(product.category) ==
                  normalizeCategoryName(effectiveCategory));
      final inSearch = query.isEmpty ||
          product.name.toLowerCase().contains(query) ||
          product.category.toLowerCase().contains(query);
      return inBranch && inCategory && inSearch;
    }).toList();
  }

  void goTo(int index) => setState(() => tab = index);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final pages = <Widget>[
          _homePage(),
          _shopPage(),
          _cartPage(),
          _ordersPage(),
          _profilePage(),
        ];
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 64,
            titleSpacing: 12,
            title: Row(
              children: <Widget>[
                const KisaanLogo(compact: true, onDark: true),
                const SizedBox(width: 10),
                if (tab == 0 || tab == 1)
                  Expanded(child: _headerSearchBox())
                else
                  const Spacer(),
              ],
            ),
            actions: <Widget>[
              IconButton(
                tooltip: labels.cart,
                onPressed: () => goTo(2),
                icon: Badge(
                  isLabelVisible: store.cartCount > 0,
                  label: Text('${store.cartCount}'),
                  child: const Icon(Icons.shopping_cart_outlined),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => goTo(4),
                  child: Tooltip(
                    message: store.user?.displayName ?? 'Profile',
                    child: AccountAvatar(
                      photoUrl: store.user?.photoURL,
                      initial: store.user?.displayName?.trim().isNotEmpty == true
                          ? store.user!.displayName!.trim()[0]
                          : 'G',
                      radius: 17,
                      backgroundColor: kGold,
                      foregroundColor: kGreen,
                    ),
                  ),
                ),
              ),
            ],
          ),
          body: Column(
            children: <Widget>[
              if (!kFirebaseConfigured)
                const SampleBanner(
                  text:
                      'Sample mode: extracted products, sample prices. No payment is taken.',
                ),
              if (kFirebaseConfigured && store.catalogLoading)
                const SampleBanner(
                  text: 'Loading products from Firestore...',
                ),
              if (kFirebaseConfigured && store.catalogError != null)
                SampleBanner(text: store.catalogError!),
              if (kFirebaseConfigured && store.catalogIsEmptyInFirestore)
                const SampleBanner(
                  text:
                      'Firestore products are empty. Manager: open Admin > Products > Import catalog to Firestore.',
                ),
              if (kFirebaseConfigured &&
                  store.catalogFromFirestore &&
                  store.products.isNotEmpty &&
                  store.usingSampleData)
                const SampleBanner(
                  text:
                      'Products loaded from Firestore. Extracted prices are sample until owner confirms.',
                ),
              Expanded(child: pages[tab]),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: goTo,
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

  Future<void> _switchBranch(String branchId) async {
    if (branchId == store.selectedBranchId) return;
    final target = branchById(branchId);
    if (store.cartCount > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: Text('Switch to ${target.name}?'),
            content: Text(
              'Your cart has ${store.cartCount} item(s) for '
              '${store.branch.name} pickup. Switching branch will clear '
              'the cart so your order goes to the correct branch.',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Stay'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Clear cart and switch'),
              ),
            ],
          );
        },
      );
      if (confirmed != true) return;
    }
    await store.setBranch(branchId);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Pickup branch: ${target.name}')),
    );
  }

  Widget _branchSelector() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'Pickup branch',
            style: TextStyle(fontWeight: FontWeight.w900, color: kGreen),
          ),
          const SizedBox(height: 5),
          Row(
            children: <Widget>[
              for (final branch in kBranches) ...<Widget>[
                Expanded(
                  child: ChoiceChip(
                    label: SizedBox(
                      width: double.infinity,
                      child: Text(
                        '${branch.name}\n'
                        '${Branch.hourLabel(branch.openHour)} - '
                        '${Branch.hourLabel(branch.closeHour)}',
                        textAlign: TextAlign.center,
                      ),
                    ),
                    selected: store.selectedBranchId == branch.id,
                    onSelected: (_) => _switchBranch(branch.id),
                  ),
                ),
                if (branch.id != kBranches.last.id)
                  const SizedBox(width: 8),
              ],
            ],
          ),
        ],
      ),
    );
  }

  void _openBarcodeScan() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BarcodeScanPage(
          store: store,
          onViewCart: () => goTo(2),
        ),
      ),
    );
  }

  Widget _headerSearchBox() {
    return SizedBox(
      height: 42,
      child: TextField(
        controller: _searchController,
        onChanged: (value) => setState(() => search = value),
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: labels.searchHint,
          hintStyle: const TextStyle(fontSize: 13),
          prefixIcon: const Icon(Icons.search, color: kGreen, size: 20),
          prefixIconConstraints:
              const BoxConstraints(minWidth: 36, minHeight: 36),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (search.isNotEmpty)
                IconButton(
                  tooltip: 'Clear search',
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints.tightFor(width: 36, height: 36),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => search = '');
                  },
                  icon: const Icon(Icons.close, color: kMuted, size: 19),
                ),
              IconButton(
                tooltip: _listening ? 'Listening... tap to stop' : 'Voice search',
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 36, height: 36),
                onPressed: _toggleVoiceSearch,
                icon: Icon(
                  _listening ? Icons.mic : Icons.mic_none,
                  color: _listening ? const Color(0xFFB3261E) : kGreen,
                  size: 21,
                ),
              ),
              IconButton(
                tooltip: 'Scan price',
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 36, height: 36),
                onPressed: _openBarcodeScan,
                icon: const Icon(
                  Icons.qr_code_scanner,
                  color: kGreen,
                  size: 21,
                ),
              ),
            ],
          ),
          suffixIconConstraints: BoxConstraints(
            minWidth: search.isEmpty ? 72 : 108,
            minHeight: 36,
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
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

  Future<void> _toggleVoiceSearch() async {
    if (_listening) {
      await _speech.stop();
      if (mounted) setState(() => _listening = false);
      return;
    }
    try {
      final available = await _speech.initialize(
        onError: (error) {
          if (!mounted) return;
          setState(() => _listening = false);
          _snack('Voice search unavailable (${error.errorMsg}). '
              'Allow microphone permission, or type your search.');
        },
        onStatus: (status) {
          if (mounted && (status == 'done' || status == 'notListening')) {
            setState(() => _listening = false);
          }
        },
      );
      if (!available) {
        if (mounted) {
          _snack('Voice search is not available on this device/browser, '
              'or microphone permission was denied. Type your search.');
        }
        return;
      }
      if (mounted) setState(() => _listening = true);
      await _speech.listen(
        localeId: languageByCode(store.languageCode).speechLocale,
        onResult: (result) {
          final words = result.recognizedWords.trim();
          if (words.isEmpty || !mounted) return;
          _searchController.text = words;
          _searchController.selection =
              TextSelection.collapsed(offset: words.length);
          setState(() {
            search = words;
            if (result.finalResult) _listening = false;
          });
        },
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _listening = false);
      _snack('Voice search could not start. Allow microphone '
          'permission, or type your search.');
    }
  }

  Widget _favouriteButton(Product product, {VoidCallback? onChanged}) {
    final favourite = store.isFavourite(product.id);
    return IconButton(
      tooltip: favourite ? 'Remove from favourites' : 'Add to favourites',
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
      onPressed: () async {
        await store.toggleFavourite(product);
        onChanged?.call();
        if (mounted) {
          _snack(favourite
              ? 'Removed ${product.name} from favourites.'
              : 'Added ${product.name} to ${labels.favourites}.');
        }
      },
      icon: Icon(
        favourite ? Icons.favorite : Icons.favorite_border,
        size: 21,
        color: favourite ? const Color(0xFFB3261E) : kMuted,
      ),
    );
  }

  Widget _notifyMeButton(Product product) {
    final requested = store.isBackInStockRequested(product);
    return FilledButton.icon(
      onPressed: requested
          ? null
          : () async => _snack(await store.requestBackInStock(product)),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        backgroundColor: kGold,
        foregroundColor: kGreen,
        textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900),
      ),
      icon: Icon(requested ? Icons.notifications_active : Icons.notifications_outlined,
          size: 16),
      label: Text(requested ? 'Requested' : labels.notifyMe),
    );
  }

  Widget _categoryChips() {
    final all = <String>['All', 'Favourites', ...store.activeCategoryNames];
    // Wrap (not horizontal scroll) so a new category at the end, such as
    // Vessels after Festival, is visible without swiping sideways.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: <Widget>[
          for (final name in all)
            CategoryImageChip(
              category: name,
              label: name == 'Favourites' ? labels.favourites : name,
              emoji: name == 'Favourites'
                  ? '❤️'
                  : store.categoryEmojiFor(name),
              selected: category == name,
              onSelected: (_) => setState(() => category = name),
            ),
        ],
      ),
    );
  }

  Widget _productCard(Product product) {
    final qty = store.qtyInCart(product.id);
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _showProductDetail(product),
        child: _productCardBody(product, qty),
      ),
    );
  }

  void _showProductDetail(Product product) {
    store.recordViewed(product);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                ProductThumb(product: product, size: 48),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    product.name,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                      color: kGreen,
                    ),
                  ),
                ),
                _favouriteButton(product,
                    onChanged: () => setSheetState(() {})),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${product.category} - ${product.unit} - '
              '${branchById(store.selectedBranchId).name}',
              style: const TextStyle(color: kMuted),
            ),
            const SizedBox(height: 10),
            Text(
              money(product.price),
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w900,
                color: kGreen,
              ),
            ),
            if (product.isSample)
              const Text(
                'Extracted product - sample price, owner to confirm',
                style: TextStyle(color: kGold, fontWeight: FontWeight.w800),
              ),
            const SizedBox(height: 14),
            const Text(
              'Barcode',
              style: TextStyle(fontWeight: FontWeight.w900, color: kGreen),
            ),
            const SizedBox(height: 6),
            Ean13Barcode(code: product.labelBarcode, height: 52),
            if (product.hasInternalBarcode)
              Text(
                internalBarcodeLabel(product.internalBarcode),
                style: const TextStyle(color: kMuted, fontSize: 12.5),
              ),
            if (product.barcode != null)
              Text(
                'Manufacturer barcode: ${product.barcode}',
                style: const TextStyle(color: kMuted, fontSize: 12.5),
              ),
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                _favouriteButton(product,
                    onChanged: () => setSheetState(() {})),
                Text(
                  store.isFavourite(product.id)
                      ? labels.favourites
                      : 'Add to ${labels.favourites}',
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, color: kGreen),
                ),
                const Spacer(),
                if (product.soldOutAt(store.selectedBranchId))
                  _notifyMeButton(product)
                else
                  FilledButton.icon(
                    onPressed: () {
                      store.addToCart(product);
                      setSheetState(() {});
                      _snack('Added ${product.name} to ${labels.cart}.');
                    },
                    icon: const Icon(Icons.add_shopping_cart, size: 18),
                    label: Text(
                        '${labels.cart} (${store.qtyInCart(product.id)})'),
                  ),
              ],
            ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _productCardBody(Product product, int qty) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                ProductThumb(product: product, size: 42),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        product.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          height: 1.05,
                          fontWeight: FontWeight.w800,
                          color: kInk,
                        ),
                      ),
                      Text(
                        '${product.category} - ${product.unit}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: kMuted, fontSize: 11, height: 1.05),
                      ),
                      if (product.isSample)
                        const Text(
                          'Sample price - owner to confirm',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: kGold,
                            fontSize: 10,
                            height: 1.05,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                    ],
                  ),
                ),
                _favouriteButton(product),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(
              child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        money(product.price),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          color: kGreen,
                        ),
                      ),
                      if (product.oldPrice != null)
                        Text(
                          money(product.oldPrice!),
                          style: const TextStyle(
                            color: kMuted,
                            decoration: TextDecoration.lineThrough,
                            fontSize: 12.5,
                          ),
                        ),
                      if (product.lowAt(store.selectedBranchId))
                        Text(
                          'Only ${product.stockAt(store.selectedBranchId)} '
                          'left at ${store.branch.name}',
                          style: const TextStyle(
                            color: Color(0xFFB3261E),
                            fontSize: 12,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                    ],
                  ),
                ),
                if (product.soldOutAt(store.selectedBranchId))
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      Text(
                        labels.soldOut,
                        style: const TextStyle(
                          color: Color(0xFFB3261E),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 2),
                      _notifyMeButton(product),
                    ],
                  )
                else if (qty == 0)
                  IconButton.filled(
                    tooltip: 'Add ${product.name}',
                    onPressed: () => store.addToCart(product),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(38, 38),
                      maximumSize: const Size(38, 38),
                      padding: EdgeInsets.zero,
                      backgroundColor: kGreen,
                      foregroundColor: Colors.white,
                      shape: const CircleBorder(),
                    ),
                    icon: const Icon(Icons.add),
                  )
                else
                  _qtyStepper(product, qty),
              ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _qtyStepper(Product product, int qty) {
    final atStockCap = qty >= product.stockAt(store.selectedBranchId);
    return Container(
      decoration: BoxDecoration(
        color: kGreen,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          IconButton(
            visualDensity: VisualDensity.compact,
            color: Colors.white,
            onPressed: () => store.setQty(product, qty - 1),
            icon: const Icon(Icons.remove, size: 18),
          ),
          Text(
            '$qty',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w900,
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            color: atStockCap ? Colors.white38 : Colors.white,
            tooltip: atStockCap
                ? 'Only ${product.stockAt(store.selectedBranchId)} in stock '
                    'at ${store.branch.name}'
                : 'Add one more',
            onPressed: atStockCap ? null : () => store.addToCart(product),
            icon: const Icon(Icons.add, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _productGrid(List<Product> products, {bool shrinkWrap = false}) {
    if (products.isEmpty) {
      if (store.catalogLoading) {
        return const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      return EmptyState(
        icon: category == 'Favourites'
            ? Icons.favorite_border
            : Icons.search_off,
        title: store.catalogIsEmptyInFirestore
            ? 'No products in Firestore yet'
            : category == 'Favourites'
                ? 'No ${labels.favourites} yet'
                : 'No products found',
        message: store.catalogIsEmptyInFirestore
            ? 'Manager must import the catalog in Admin > Products. '
                'No prototype products are shown as live data.'
            : category == 'Favourites'
                ? 'Tap the heart on any product to save it here.'
                : 'Try another search or category.',
      );
    }
    return GridView.builder(
      shrinkWrap: shrinkWrap,
      physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 340,
        mainAxisExtent: 140,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: products.length,
      itemBuilder: (context, index) => _productCard(products[index]),
    );
  }

  Widget _loyaltyStrip() {
    final account = store.loyaltyAccount;
    if (account == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Card(
        color: const Color(0xFFF3E8C8),
        child: ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => WalletPage(store: store),
            ),
          ),
          leading: const CircleAvatar(
            backgroundColor: kGreen,
            child: Icon(Icons.card_membership, color: Colors.white),
          ),
          title: Text(
            '${account.pointsBalance} points - '
            '${account.tier(store.loyaltySettings)} member',
            style: const TextStyle(
              fontWeight: FontWeight.w900,
              color: kGreen,
            ),
          ),
          subtitle: Text(
            '${store.loyaltySettings.redeemPoints} points = '
            '${money(store.loyaltySettings.redeemValue)} off pickup. '
            'Tap for Wallet barcode. Member ${account.memberId}'
            '${account.isSample ? ' (sample member)' : ''}',
          ),
          trailing: const Icon(Icons.chevron_right, color: kGreen),
        ),
      ),
    );
  }

  Widget _productStrip(String title, List<Product> products,
      {VoidCallback? onSeeAll}) {
    if (products.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionTitle(
          title: title,
          trailing: onSeeAll == null
              ? null
              : TextButton(
                  onPressed: onSeeAll, child: Text(labels.seeAll)),
        ),
        SizedBox(
          height: 78,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: products.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final product = products[index];
              return SizedBox(
                width: 196,
                child: Card(
                  margin: EdgeInsets.zero,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => _showProductDetail(product),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        children: <Widget>[
                          ProductThumb(product: product, size: 44),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  product.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    height: 1.05,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                Text(
                                  product.soldOutAt(store.selectedBranchId)
                                      ? labels.soldOut
                                      : money(product.price),
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w900,
                                    color: product.soldOutAt(
                                            store.selectedBranchId)
                                        ? const Color(0xFFB3261E)
                                        : kGreen,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _favouriteButton(product),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _homePage() {
    final open = store.settings.openNow;
    final branch = store.branch;
    return ListView(
      children: <Widget>[
        _branchSelector(),
        _loyaltyStrip(),
        Container(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 2),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: kGreen,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                open ? Icons.check_circle : Icons.schedule,
                size: 18,
                color: Colors.white,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  open
                      ? '${branch.name} open now - pickup in about '
                          '${store.settings.prepMinutes} mins - ${branch.hoursLabel}'
                      : '${branch.name} closed - opens '
                          '${Branch.hourLabel(store.settings.openHour)} - '
                          '${branch.hoursLabel}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (store.settings.announcement.isNotEmpty)
                Tooltip(
                  message: store.settings.announcement,
                  child: const Icon(
                    Icons.campaign_outlined,
                    size: 18,
                    color: Color(0xFFF3E8C8),
                  ),
                ),
            ],
          ),
        ),
        _categoryChips(),
        if (category == 'All' && search.trim().isEmpty) ...<Widget>[
          _productStrip(labels.favourites, store.favouriteProducts,
              onSeeAll: () => setState(() {
                    category = 'Favourites';
                    tab = 1;
                  })),
          _productStrip(labels.recentlyViewed, store.recentlyViewedProducts),
        ],
        if (store.displayOffers.isNotEmpty) ...<Widget>[
          SectionTitle(title: labels.offers),
          _offersCarousel(store.displayOffers),
        ],
        SectionTitle(
          title: category == 'Favourites'
              ? labels.favourites
              : category == 'All' ||
                      !store.activeCategoryNames.contains(category)
                  ? labels.popular
                  : category,
          trailing: TextButton(
            onPressed: () => goTo(1),
            child: Text(labels.seeAll),
          ),
        ),
        _productGrid(visibleProducts.take(6).toList(), shrinkWrap: true),
      ],
    );
  }


  void _goToOfferPage(int page, int count) {
    if (count < 2 || !_offerPageController.hasClients) return;
    _offerPageController.animateToPage(
      page.clamp(0, count - 1),
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _offersCarousel(List<Offer> offers) {
    final current = _offerPage.clamp(0, offers.length - 1);
    return Column(
      children: <Widget>[
        SizedBox(
          height: 118,
          child: Stack(
            children: <Widget>[
              Listener(
                onPointerDown: (_) => _offerInteracting = true,
                onPointerUp: (_) => _offerInteracting = false,
                onPointerCancel: (_) => _offerInteracting = false,
                child: PageView.builder(
                  controller: _offerPageController,
                  padEnds: false,
                  itemCount: offers.length,
                  onPageChanged: (page) {
                    if (mounted) setState(() => _offerPage = page);
                  },
                  itemBuilder: (context, index) => Padding(
                    padding: EdgeInsets.fromLTRB(
                        index == 0 ? 12 : 4, 0, 8, 0),
                    child: _offerCard(offers[index]),
                  ),
                ),
              ),
              if (offers.length > 1) ...<Widget>[
                Positioned(
                  left: 4,
                  top: 42,
                  child: _offerArrow(
                    icon: Icons.chevron_left,
                    tooltip: 'Previous offer',
                    onPressed: current == 0
                        ? null
                        : () => _goToOfferPage(current - 1, offers.length),
                  ),
                ),
                Positioned(
                  right: 4,
                  top: 42,
                  child: _offerArrow(
                    icon: Icons.chevron_right,
                    tooltip: 'Next offer',
                    onPressed: current == offers.length - 1
                        ? null
                        : () => _goToOfferPage(current + 1, offers.length),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (offers.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                for (var i = 0; i < offers.length; i++)
                  GestureDetector(
                    onTap: () => _goToOfferPage(i, offers.length),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      width: i == current ? 18 : 7,
                      height: 7,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        color: i == current
                            ? kGreen
                            : kGreen.withValues(alpha: 0.25),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _offerArrow({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    return Material(
      color: Colors.white.withValues(alpha: 0.92),
      shape: const CircleBorder(),
      elevation: 2,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints.tightFor(width: 34, height: 34),
        padding: EdgeInsets.zero,
        icon: Icon(icon, size: 22, color: kGreen),
      ),
    );
  }

  List<Product> _offerProducts(Offer offer) => store.products
      .where((product) => offer.productIds.contains(product.id))
      .toList();

  String _offerPriceText(Offer offer, Product? product) {
    if (product != null) {
      final price = offer.priceForProduct(product);
      if (price != null && price < product.price) {
        return '${money(price)}  (was ${money(product.price)})';
      }
    }
    return offer.priceLabel;
  }

  Widget _offerCard(Offer offer) {
    final products = _offerProducts(offer);
    final first = products.isEmpty ? null : products.first;
    final scheduled = offer.scheduledAt(store.selectedBranchId);
    final priceText = _offerPriceText(offer, first);
    final productNames = products.isNotEmpty
        ? products.map((product) => product.name).join(', ')
        : offer.productNames.join(', ');
    final customUrl = offer.effectiveCustomImageUrl;
    final useCustom = customUrl != null &&
        directImageUrlError(customUrl) == null &&
        !_failedOfferImageUrls.contains(customUrl);
    return Card(
      margin: EdgeInsets.zero,
      color: const Color(0xFFF3E8C8),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _openOffer(offer),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: <Widget>[
              // Custom image is a compact side image in the carousel;
              // relevant product image/logo is the honest fallback.
              ProductThumb(
                product: first,
                imageUrl: useCustom ? customUrl : null,
                imageAsset: offer.imageAsset,
                name: first?.name ?? offer.title,
                category: first?.category,
                size: 88,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            offer.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15,
                              height: 1.05,
                              fontWeight: FontWeight.w900,
                              color: kGreen,
                            ),
                          ),
                        ),
                        if (priceText.isNotEmpty) ...<Widget>[
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              priceText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                color: Color(0xFFB3261E),
                                fontSize: 14,
                                height: 1.05,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (productNames.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        productNames,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: kGreen,
                          fontSize: 11.5,
                          height: 1.05,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                    const SizedBox(height: 4),
                    OfferCountdown(
                      offer: offer,
                      compact: true,
                      onBoundary: () {
                        if (mounted) setState(() {});
                      },
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: OutlinedButton.icon(
                          onPressed: () => _openOffer(offer),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 30),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 0),
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: const Icon(Icons.visibility_outlined,
                              size: 15),
                          label: Text(
                            products.length > 1
                                ? 'View products'
                                : 'View product',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          ),
                        ),
                        const SizedBox(width: 7),
                        if (scheduled)
                          Flexible(
                            child: FilledButton.icon(
                            onPressed: null,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 30),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 0),
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: const Icon(Icons.schedule, size: 15),
                            label: const Text('Starts soon',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            ),
                          )
                        else if (first != null &&
                            !first.soldOutAt(store.selectedBranchId))
                          Flexible(
                            child: FilledButton.icon(
                            onPressed: () {
                              store.addToCart(first);
                              _snack('Added ${first.name} to ${labels.cart}.');
                            },
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 30),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 0),
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: const Icon(Icons.add_shopping_cart,
                                size: 15),
                            label: const Text('Add to cart',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openOffer(Offer offer) {
    final products = _offerProducts(offer);
    if (products.isEmpty) {
      setState(() {
        category = 'All';
        tab = 1;
      });
      return;
    }
    if (products.length == 1) {
      _showProductDetail(products.first);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                offer.title,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: kGreen,
                ),
              ),
              if (offer.detail.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(offer.detail, style: const TextStyle(color: kMuted)),
              ],
              const SizedBox(height: 8),
              OfferCountdown(
                offer: offer,
                onBoundary: () => setSheetState(() {}),
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.55,
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: products.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final product = products[index];
                    final priceText = _offerPriceText(offer, product);
                    return Card(
                      margin: EdgeInsets.zero,
                      child: ListTile(
                        leading: ProductThumb(product: product, size: 48),
                        title: Text(
                          product.name,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        subtitle: Text(
                          '${product.category} - ${product.unit}'
                          '${priceText.isEmpty ? '\\n${money(product.price)}' : '\\n$priceText'}',
                        ),
                        isThreeLine: true,
                        trailing: offer.scheduledAt(store.selectedBranchId)
                            ? const Text(
                                'Starts soon',
                                style: TextStyle(
                                  color: kGreen,
                                  fontWeight: FontWeight.w900,
                                ),
                              )
                            : product.soldOutAt(store.selectedBranchId)
                            ? const Text(
                                'Sold out',
                                style: TextStyle(
                                  color: Color(0xFFB3261E),
                                  fontWeight: FontWeight.w900,
                                ),
                              )
                            : FilledButton(
                                onPressed: () {
                                  store.addToCart(product);
                                  setSheetState(() {});
                                  _snack(
                                      'Added ${product.name} to ${labels.cart}.');
                                },
                                child: Text(
                                    'Add (${store.qtyInCart(product.id)})'),
                              ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _showProductDetail(product);
                        },
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    setState(() {
                      category = products.first.category;
                      search = '';
                      _searchController.clear();
                      tab = 1;
                    });
                  },
                  icon: const Icon(Icons.storefront_outlined),
                  label: Text('Shop ${products.first.category}'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _shopPage() {
    return Column(
      children: <Widget>[
        _branchSelector(),
        _categoryChips(),
        Expanded(child: _productGrid(visibleProducts)),
      ],
    );
  }

  List<String> _pickupSlots() {
    final slots = <String>[];
    final now = DateTime.now();
    final earliest = now.add(Duration(minutes: store.settings.prepMinutes));
    for (var dayOffset = 0; dayOffset < 2; dayOffset++) {
      final day = DateTime(now.year, now.month, now.day + dayOffset);
      for (var hour = store.settings.openHour;
          hour < store.settings.closeHour;
          hour++) {
        for (final minute in <int>[0, 30]) {
          final slot = DateTime(day.year, day.month, day.day, hour, minute);
          if (slot.isAfter(earliest)) {
            final label = dayOffset == 0 ? 'Today' : 'Tomorrow';
            slots.add(
              '$label ${DateFormat('h:mm a').format(slot).toLowerCase()}',
            );
          }
        }
      }
      if (slots.length >= 12) break;
    }
    return slots.take(16).toList();
  }

  Widget _cartPage() {
    final items = store.cartItems;
    if (items.isEmpty) {
      return Column(
        children: <Widget>[
          const Expanded(
            child: EmptyState(
              icon: Icons.shopping_cart_outlined,
              title: 'Your cart is empty',
              message: 'Add groceries from Home or Shop, then place a pickup order.',
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: FilledButton(
              onPressed: () => goTo(1),
              child: const Text('Browse groceries'),
            ),
          ),
        ],
      );
    }
    return Column(
      children: <Widget>[
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            children: <Widget>[
              Text(
                '${labels.yourCart} - ${store.branch.name} pickup',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: kGreen,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${store.branch.address} - ${store.branch.hoursLabel}',
                style: const TextStyle(color: kMuted),
              ),
              const SizedBox(height: 12),
              Text(
                labels.items,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: kGreen,
                ),
              ),
              const SizedBox(height: 12),
              for (final item in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Card(
                    child: ListTile(
                      leading: OrderItemThumb(item: item, size: 40),
                      title: Text(
                        item.name,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      subtitle: Text(
                        '${item.unit} - ${money(item.price)} each'
                        '${store.productById(item.productId) != null && store.productById(item.productId)!.lowAt(store.selectedBranchId) ? '\nOnly ${store.productById(item.productId)!.stockAt(store.selectedBranchId)} left at ${store.branch.name}' : ''}',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            money(item.lineTotal),
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              color: kGreen,
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (store.productById(item.productId) != null)
                            _qtyStepper(
                              store.productById(item.productId)!,
                              item.qty,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              _loyaltyCartCard(),
              const SizedBox(height: 12),
              _promoGiftCartCard(),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: <Widget>[
                      _totalRow('Items (${store.cartCount})',
                          store.regularCartTotal),
                      if (store.offerDiscount > 0)
                        _totalRow(
                          'Offer savings'
                          '${store.appliedOfferTitles.isEmpty ? '' : ' (${store.appliedOfferTitles.join(', ')})'}',
                          -store.offerDiscount,
                        ),
                      if (store.effectiveRedeemPoints > 0)
                        _totalRow(
                          'Loyalty discount '
                          '(${store.effectiveRedeemPoints} points)',
                          -store.loyaltyDiscount,
                        ),
                      if (store.promoDiscount > 0) _totalRow('Promo ${store.appliedPromo?.code ?? ''}', -store.promoDiscount),
                      if (store.giftCardDiscount > 0) _totalRow('Gift card ${store.appliedGiftCard?.code ?? ''}', -store.giftCardDiscount),
                      _totalRow('Pickup', 0, freeLabel: 'FREE'),
                      const Divider(),
                      _totalRow(
                          'Total payable', store.payableTotal,
                          bold: true),
                      const SizedBox(height: 6),
                      Text(
                        'Pay at counter or Stripe test card at '
                        'checkout. You will earn about '
                        '${store.pointsToEarn} points when this pickup '
                        'is completed.',
                        style:
                            const TextStyle(color: kMuted, fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _showCheckout,
                child: Text('${labels.checkout} - ${money(store.payableTotal)}'),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _loyaltyCartCard() {
    final account = store.loyaltyAccount;
    final settings = store.loyaltySettings;
    final selected = store.effectiveRedeemPoints;
    final maxPoints = store.maxRedeemPoints;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Icon(Icons.card_membership, color: kGold),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Kisaan Rewards',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      color: kGreen,
                      fontSize: 16,
                    ),
                  ),
                ),
                if (account != null)
                  Chip(
                    label: Text(
                      '${account.tier(settings)} - '
                      '${account.pointsBalance} pts',
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (!store.canUseLoyalty)
              const Text(
                'Sign in to earn and redeem loyalty points.',
                style: TextStyle(color: kMuted),
              )
            else if (maxPoints == 0)
              Text(
                'You have ${store.loyaltyBalance} points. Redeem from '
                '${settings.minimumRedeemPoints} points '
                '(${settings.redeemPoints} points = '
                '${money(settings.redeemValue)} off, maximum '
                '${settings.maximumRedeemPercent}% of the cart). '
                'Earn ${settings.earnLabel} point per A\$1 '
                'on completed pickup orders.',
                style: const TextStyle(color: kMuted),
              )
            else ...<Widget>[
              Text(
                'Use points on this order: ${settings.redeemPoints} '
                'points = ${money(settings.redeemValue)} off. '
                'Maximum ${settings.maximumRedeemPercent}% of cart.',
                style: const TextStyle(color: kMuted),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  IconButton.filled(
                    tooltip: 'Use fewer points',
                    onPressed: selected == 0
                        ? null
                        : () => store.setRedeemPoints(
                              selected - settings.redeemPoints,
                            ),
                    style: IconButton.styleFrom(
                      backgroundColor: kGreen,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.remove),
                  ),
                  Expanded(
                    child: Text(
                      selected == 0
                          ? 'No points used'
                          : '$selected points = '
                              '-${money(store.loyaltyDiscount)}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        color: kGreen,
                      ),
                    ),
                  ),
                  IconButton.filled(
                    tooltip: 'Use more points',
                    onPressed: selected >= maxPoints
                        ? null
                        : () => store.setRedeemPoints(
                              selected + settings.redeemPoints,
                            ),
                    style: IconButton.styleFrom(
                      backgroundColor: kGreen,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  OutlinedButton(
                    onPressed: store.useMaxRedeemPoints,
                    child: Text('Use max ($maxPoints pts)'),
                  ),
                  if (selected > 0)
                    TextButton(
                      onPressed: () => store.setRedeemPoints(0),
                      child: const Text('Remove points'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }


  void _snack(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  Widget _promoGiftCartCard() {
    return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      const Row(children: <Widget>[Icon(Icons.card_giftcard, color: kGold), SizedBox(width: 8), Text('Promo code & gift card', style: TextStyle(fontWeight: FontWeight.w900, color: kGreen, fontSize: 16))]),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: <Widget>[for (final promo in store.promoCodes) Chip(label: Text('${promo.code} - ${promo.label}'))]),
      Row(children: <Widget>[Expanded(child: TextField(controller: _promoController, decoration: const InputDecoration(labelText: 'Promo code'))), const SizedBox(width: 8), FilledButton(onPressed: () => _snack(store.applyPromo(_promoController.text)), child: const Text('Apply'))]),
      if (store.appliedPromo != null) TextButton(onPressed: store.removePromo, child: Text('Remove ${store.appliedPromo!.code} (-${money(store.promoDiscount)})')),
      const Divider(),
      if (store.giftCards.isEmpty) const Text('No gift cards yet. Buy or claim in Profile.', style: TextStyle(color: kMuted))
      else for (final card in store.giftCards) ListTile(dense: true, leading: const Icon(Icons.card_giftcard, color: kGold), title: Text('${card.code} - ${money(card.balance)}'), subtitle: Text(card.isActive ? 'Balance available' : 'Disabled'), trailing: FilledButton(onPressed: card.usable ? () => _snack(store.applyGiftCard(card)) : null, child: const Text('Use'))),
      if (store.appliedGiftCard != null) TextButton(onPressed: store.removeGiftCard, child: Text('Remove gift card (-${money(store.giftCardDiscount)})')),
    ])));
  }
  Widget _parityProfileSection() {
    final avg = store.reviews.isEmpty ? 0.0 : store.reviews.fold(0,(a,r)=>a+r.rating)/store.reviews.length;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      const SectionTitle(title: 'Gift cards, referral & more'),
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        Row(children: <Widget>[const KisaanLogo(), const SizedBox(width: 12), Expanded(child: Text('Gift card balance: ${money(store.giftCards.where((c)=>c.isActive).fold(0.0,(a,c)=>a+c.balance))}', style: const TextStyle(fontWeight: FontWeight.w900, color: kGreen)))]),
        const Text('Buy is Stripe TEST simulation only. Live gift cards need server payment verification. Saved cards are held by Stripe via server, never in app.', style: TextStyle(color: kMuted, fontSize: 12.5)),
        Wrap(spacing: 8, children: <Widget>[for (final amt in <double>[25,50,100]) FilledButton(onPressed: () async => _snack(await store.buyGiftCardTest(amt,'')), child: Text('Buy ${money(amt)} test'))]),
        Row(children: <Widget>[Expanded(child: TextField(controller: _giftController, decoration: const InputDecoration(labelText: 'Claim gift card code'))), const SizedBox(width: 8), OutlinedButton(onPressed: () async => _snack(await store.claimGiftCard(_giftController.text)), child: const Text('Claim'))]),
        for (final card in store.giftCards) ListTile(dense:true, leading: const Icon(Icons.card_giftcard,color:kGold), title: Text('${card.code} - ${money(card.balance)}'), subtitle: Text(card.history.isEmpty?'No history':card.history.first)),
      ]))),
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        Text('Refer a friend: ${store.myReferralCode}', style: const TextStyle(fontWeight: FontWeight.w900,color:kGreen,fontSize:16)),
        const Text('Friend gets 100 points, you get 200 points after Admin approves first completed order.', style: TextStyle(color:kMuted)),
        Row(children: <Widget>[Expanded(child: TextField(controller:_referralController,decoration:const InputDecoration(labelText:'Friend referral code'))),const SizedBox(width:8),FilledButton(onPressed:() async=>_snack(await store.submitReferral(_referralController.text)),child:const Text('Save'))]),
        for(final r in store.referrals) Text('Referral ${r.referrerCode}: ${r.status}'),
      ]))),
      const SectionTitle(title: 'Notifications & offers'),
      if(store.notifications.isEmpty) const Card(child:ListTile(leading:Icon(Icons.notifications,color:kGold),title:Text('No notifications yet'),subtitle:Text('Admin offers and announcements will appear here.')))
      else for(final n in store.notifications.where((n)=>n.branchId=='both'||n.branchId==store.selectedBranchId)) Card(child:ListTile(leading:const Icon(Icons.notifications,color:kGold),title:Text(n.title,style:const TextStyle(fontWeight:FontWeight.w800)),subtitle:Text(n.body))),
      SectionTitle(title: 'Reviews ${store.reviews.isEmpty?'':'(${avg.toStringAsFixed(1)} stars)'}'),
      Card(child:Padding(padding:const EdgeInsets.all(16),child:Column(children:<Widget>[
        Row(children:<Widget>[for(int i=1;i<=5;i++) IconButton(onPressed:()=>setState(()=>_reviewRating=i),icon:Icon(i<=_reviewRating?Icons.star:Icons.star_border,color:kGold))]),
        TextField(controller:_reviewController,decoration:const InputDecoration(labelText:'Write a review')),
        const SizedBox(height:8), SizedBox(width:double.infinity,child:FilledButton(onPressed:() async=>_snack(await store.submitReview(_reviewRating,_reviewController.text)),child:const Text('Publish review'))),
      ]))),
      for(final r in store.reviews.take(10)) Card(child:ListTile(leading:const Icon(Icons.star,color:kGold),title:Text('${r.rating} stars - ${r.customerName}'),subtitle:Text('${r.text}${r.adminReply.isEmpty?'':'\nKisaan reply: ${r.adminReply}'}'))),
      const Card(child:ListTile(leading:Icon(Icons.credit_card,color:kGold),title:Text('Saved payment methods'),subtitle:Text('Stripe test card 4242 at checkout. Real saved cards need Stripe Customer + server setup; card numbers are never stored in this app.'))),
    ]);
  }
  Widget _totalRow(String label, double value,
      {bool bold = false, String? freeLabel}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontWeight: bold ? FontWeight.w900 : FontWeight.w600,
                color: bold ? kGreen : kInk,
              ),
            ),
          ),
          Text(
            freeLabel ?? money(value),
            style: TextStyle(
              fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
              color: bold ? kGreen : kInk,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showCheckout() async {
    final nameController = TextEditingController(
      text: store.user?.displayName ?? '',
    );
    final phoneController = TextEditingController();
    final slots = _pickupSlots();
    var selectedSlot = slots.isEmpty ? 'Today 6:30 pm' : slots.first;
    final formKey = GlobalKey<FormState>();
    var paymentProvider = 'counter';
    final cardController =
        TextEditingController(text: '4242 4242 4242 4242');
    final expiryController = TextEditingController(text: '12/34');
    final cvcController = TextEditingController(text: '123');
    var saveCard = false;
    var substitution = store.substitutionPreference;
    String? paymentError;

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return SingleChildScrollView(
              child: Padding(
              padding: EdgeInsets.only(
                left: 20,
                right: 20,
                top: 20,
                bottom: MediaQuery.of(context).viewInsets.bottom + 20,
              ),
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      labels.pickupCheckout,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: kGreen,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Pickup from ${store.branch.name}: '
                      '${store.branch.address}. Choose pay at counter '
                      'or Stripe card test mode.',
                      style: const TextStyle(color: kMuted),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: nameController,
                      decoration: const InputDecoration(labelText: 'Your name'),
                      validator: (value) =>
                          (value == null || value.trim().isEmpty)
                              ? 'Enter your name'
                              : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: phoneController,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Mobile number',
                      ),
                      validator: (value) =>
                          (value == null || value.trim().length < 8)
                              ? 'Enter a valid mobile number'
                              : null,
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Pickup time (${store.branch.name} hours '
                      '${Branch.hourLabel(store.settings.openHour)} - '
                      '${Branch.hourLabel(store.settings.closeHour)})',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final slot in slots.take(8))
                          ChoiceChip(
                            label: Text(slot),
                            selected: selectedSlot == slot,
                            onSelected: (_) =>
                                setSheetState(() => selectedSlot = slot),
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Text(
                      labels.substitutionTitle,
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'If we cannot pack an item, what should we do?',
                      style: TextStyle(color: kMuted, fontSize: 12.5),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final value in kSubstitutionPreferences)
                          ChoiceChip(
                            label: Text(labels.substitutionLabel(value)),
                            selected: substitution == value,
                            onSelected: (_) =>
                                setSheetState(() => substitution = value),
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      'Payment method',
                      style: TextStyle(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 8),
                    RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: 'counter',
                      groupValue: paymentProvider,
                      onChanged: (value) => setSheetState(
                          () => paymentProvider = value ?? 'counter'),
                      title: const Text('Pay at counter'),
                      subtitle: const Text(
                          'Cash, EFTPOS, Zeller or Square at pickup. '
                          'Payment status: pending.'),
                    ),
                    RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: 'stripe',
                      groupValue: paymentProvider,
                      onChanged: (value) => setSheetState(
                          () => paymentProvider = value ?? 'counter'),
                      title: const Text('Stripe card - test mode'),
                      subtitle: Text(stripeStatusLabel),
                    ),
                    if (paymentProvider == 'stripe') ...<Widget>[
                      TextField(
                        controller: cardController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Test card number',
                          helperText:
                              '4242... approves, 4000...0002 declines. '
                              'Never enter a real card in test mode.',
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: TextField(
                              controller: expiryController,
                              decoration: const InputDecoration(
                                  labelText: 'Expiry MM/YY'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: cvcController,
                              keyboardType: TextInputType.number,
                              decoration:
                                  const InputDecoration(labelText: 'CVC'),
                            ),
                          ),
                        ],
                      ),
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: saveCard,
                        onChanged: (value) =>
                            setSheetState(() => saveCard = value ?? false),
                        title: const Text(
                            'Save card for future orders (Stripe)'),
                        subtitle: const Text(
                            'Saved securely by Stripe via the payment '
                            'server after setup. Card numbers are never '
                            'stored in this app.'),
                      ),
                      if (paymentError != null)
                        Text(
                          paymentError!,
                          style: const TextStyle(
                            color: Color(0xFFB3261E),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                    ],
                    const SizedBox(height: 8),
                    _totalRow('Items', store.cartTotal),
                    if (store.effectiveRedeemPoints > 0)
                      _totalRow(
                        'Loyalty (${store.effectiveRedeemPoints} points)',
                        -store.loyaltyDiscount,
                      ),
                    if (store.promoDiscount > 0) _totalRow('Promo ${store.appliedPromo?.code ?? ''}', -store.promoDiscount),
                    if (store.giftCardDiscount > 0) _totalRow('Gift card', -store.giftCardDiscount),
                    _totalRow(
                        paymentProvider == 'stripe'
                            ? 'Pay now (Stripe test)'
                            : 'Pay at counter',
                        store.payableTotal,
                        bold: true),
                    Text(
                      'Earn about ${store.pointsToEarn} points when '
                      'pickup is completed.',
                      style: const TextStyle(color: kMuted, fontSize: 12.5),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: () {
                          if (!(formKey.currentState?.validate() ?? false)) {
                            return;
                          }
                          if (paymentProvider == 'stripe') {
                            final error = store.simulateStripeTestPayment(
                                cardController.text);
                            if (error != null) {
                              setSheetState(() => paymentError = error);
                              return;
                            }
                          }
                          Navigator.of(sheetContext).pop(true);
                        },
                        child: Text(
                          paymentProvider == 'stripe'
                              ? 'Pay ${money(store.payableTotal)} (test) '
                                  'and place order'
                              : 'Place pickup order - '
                                  '${money(store.payableTotal)}',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              ),
            );
          },
        );
      },
    );

    if (confirmed != true || !mounted) return;
    final isStripe = paymentProvider == 'stripe';
    final order = await store.placePickupOrder(
      name: nameController.text.trim(),
      phone: phoneController.text.trim(),
      pickupTime: selectedSlot,
      paymentProvider: paymentProvider,
      paymentStatus: isStripe ? 'paid' : 'pending',
      paymentReference: isStripe
          ? 'stripe-test-${DateTime.now().millisecondsSinceEpoch}'
          : null,
      stripePaymentIntentId: isStripe
          ? 'pi_test_simulated_${DateTime.now().millisecondsSinceEpoch}'
          : null,
      substitutionPreference: substitution,
    );
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          icon: const Icon(Icons.check_circle, color: kGreen, size: 48),
          title: const Text('Order placed'),
          content: Text(
            'Pickup code: ${order.pickupCode}\n'
            'Branch: ${order.branchName}\n'
            '${order.branchAddress}\n'
            'Pickup: ${order.pickupTime}\n'
            'Payment: ${order.paymentMethod} - '
            '${order.paymentStatusLabel}\n'
            'Total: ${money(order.total)}\n'
            '${labels.substitutionTitle}: '
            '${labels.substitutionLabel(order.substitutionPreference)}\n'
            '${order.promoDiscount > 0 ? 'Promo ${order.promoCode}: -${money(order.promoDiscount)}\n' : ''}'
            '${order.giftCardAmount > 0 ? 'Gift card ${order.giftCardCode}: -${money(order.giftCardAmount)}\n' : ''}'
            '${order.loyaltyPointsRedeemed > 0 ? 'Points redeemed: ${order.loyaltyPointsRedeemed} (-${money(order.loyaltyDiscount)})\n' : ''}'
            '${order.loyaltyPointsEarned > 0 ? 'Points to earn on pickup: about ${order.loyaltyPointsEarned}\n' : ''}'
            '\n'
            'Show the pickup code at Kisaan Foods, ${order.branchName}.',
          ),
          actions: <Widget>[
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Done'),
            ),
          ],
        );
      },
    );
    if (mounted) goTo(3);
  }

  Widget _ordersPage() {
    if (store.orders.isEmpty) {
      return EmptyState(
        icon: Icons.receipt_long_outlined,
        title: 'No ${labels.orders} yet',
        message: 'Your pickup orders will appear here. ${labels.reorder} in one tap.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: store.orders.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final order = store.orders[index];
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        'Pickup code ${order.pickupCode}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          color: kGreen,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    Chip(
                      label: Text(orderStatusLabel(order.status)),
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '${order.branchName} pickup - ${order.pickupTime} - '
                  '${order.itemCount} items - ${money(order.total)}',
                  style: const TextStyle(color: kMuted),
                ),
                Text(
                  order.branchAddress,
                  style: const TextStyle(color: kMuted, fontSize: 12.5),
                ),
                Text(
                  'Payment: ${order.paymentMethod} - '
                  '${order.paymentStatusLabel}'
                  '${order.refundAmount > 0 ? ' - refund ${money(order.refundAmount)}' : ''}',
                  style: const TextStyle(
                    color: kGreen,
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 10),
                OrderStatusTimeline(status: order.status),
                const SizedBox(height: 8),
                Text(
                  '${labels.substitutionTitle}: '
                  '${labels.substitutionLabel(order.substitutionPreference)}',
                  style: const TextStyle(
                    color: kMuted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                for (final item in order.items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      children: <Widget>[
                        OrderItemThumb(item: item, size: 32),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                              '${item.qty} x ${item.name} (${item.unit})'),
                        ),
                      ],
                    ),
                  ),
                if (order.loyaltyPointsRedeemed > 0)
                  Text(
                    'Loyalty: ${order.loyaltyPointsRedeemed} points '
                    'redeemed (-${money(order.loyaltyDiscount)})'
                    '${order.loyaltyRedeemRestored ? ' - restored' : ''}',
                    style: const TextStyle(
                      color: kGold,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                if (order.loyaltyPointsEarned > 0)
                  Text(
                    order.status == 'completed' &&
                            order.loyaltyEarnApplied &&
                            !order.loyaltyEarnReversed
                        ? 'Loyalty: ${order.loyaltyPointsEarned} points earned'
                        : 'Loyalty: about ${order.loyaltyPointsEarned} '
                            'points on completed pickup',
                    style: const TextStyle(
                      color: kGreen,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () {
                    final added = store.reorder(order);
                    goTo(2);
                    _snack(added == 0
                        ? 'Nothing from this order is available at '
                            '${store.branch.name} right now.'
                        : '$added item(s) added to ${store.branch.name} '
                            '${labels.cart}. Sold-out items were skipped.');
                  },
                  icon: const Icon(Icons.replay),
                  label: Text(labels.reorder),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _memberCardSection() {
    final account = store.loyaltyAccount;
    final settings = store.loyaltySettings;
    if (account == null) {
      return const Column(
        children: <Widget>[
          SectionTitle(title: 'Kisaan Rewards'),
          Card(
            child: ListTile(
              leading: Icon(Icons.card_membership, color: kGold),
              title: Text('Sign in to see your member card and points'),
            ),
          ),
        ],
      );
    }
    final tier = account.tier(settings);
    final nextTier = tier == 'Bronze'
        ? 'Silver at ${settings.silverLifetimePoints} lifetime points'
        : tier == 'Silver'
            ? 'Gold at ${settings.goldLifetimePoints} lifetime points'
            : 'Top tier reached';
    final progressTarget = tier == 'Bronze'
        ? settings.silverLifetimePoints
        : settings.goldLifetimePoints;
    final progress = progressTarget <= 0
        ? 1.0
        : (account.lifetimePoints / progressTarget).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const SectionTitle(title: 'Kisaan Rewards'),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: kGreen,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: kGold, width: 1.6),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text(
                      'KISAAN FOODS MEMBER',
                      style: TextStyle(
                        color: Color(0xFFF3E8C8),
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.2,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      account.name,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      '${account.memberId} - $tier'
                      '${account.isSample ? ' - SAMPLE MEMBER' : ''}',
                      style: const TextStyle(color: Color(0xFFF3E8C8)),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '${account.pointsBalance} points',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 26,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      '${settings.redeemPoints} points = '
                      '${money(settings.redeemValue)} off pickup. '
                      'Lifetime ${account.lifetimePoints} points. '
                      '$nextTier.',
                      style: const TextStyle(color: Color(0xFFF3E8C8)),
                    ),
                    const SizedBox(height: 10),
                    LinearProgressIndicator(
                      value: progress.toDouble(),
                      backgroundColor: Colors.white24,
                      valueColor:
                          const AlwaysStoppedAnimation<Color>(kGold),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Column(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: CustomPaint(
                      size: const Size(84, 84),
                      painter: _MemberCodePainter(account.memberId),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    account.memberId,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'Earn ${settings.earnLabel} point per A\$1 '
              'paid on a completed pickup order at Cobblebank or '
              'Delahey. Redeem in ${settings.redeemPoints}-point '
              'blocks from ${settings.minimumRedeemPoints} points, '
              'maximum ${settings.maximumRedeemPercent}% of the cart. '
              'Show this member card at the counter.',
              style: const TextStyle(color: kMuted),
            ),
          ),
        ),
        const SectionTitle(title: 'Points history'),
        if (store.loyaltyTransactions.isEmpty)
          const Card(
            child: ListTile(
              leading: Icon(Icons.history, color: kGold),
              title: Text('No points history yet'),
              subtitle: Text(
                'Earned, redeemed and adjusted points will appear here.',
              ),
            ),
          )
        else
          for (final tx in store.loyaltyTransactions.take(20))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Card(
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: tx.points >= 0
                        ? const Color(0xFFF3E8C8)
                        : const Color(0xFFF6E3E0),
                    child: Icon(
                      tx.points >= 0 ? Icons.add : Icons.remove,
                      color: tx.points >= 0 ? kGreen : const Color(0xFFB3261E),
                    ),
                  ),
                  title: Text(
                    '${tx.typeLabel} ${tx.points > 0 ? '+' : ''}'
                    '${tx.points} points - ${tx.branchName}',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    '${tx.reason}\n'
                    '${DateFormat('d MMM yyyy h:mm a').format(tx.createdAt)}'
                    ' - Balance ${tx.balanceAfter}'
                    '${tx.isSample ? ' - sample' : ''}',
                  ),
                  isThreeLine: true,
                ),
              ),
            ),
      ],
    );
  }


  Widget _accountDetailRow(IconData icon, String label, String value,
      {VoidCallback? onCopy}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 19, color: kGold),
          const SizedBox(width: 10),
          SizedBox(
            width: 112,
            child: Text(label,
                style: const TextStyle(
                    color: kMuted, fontWeight: FontWeight.w700)),
          ),
          Expanded(
            child: Text(value.isEmpty ? '-' : value,
                style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
          if (onCopy != null)
            IconButton(
              tooltip: 'Copy UID',
              visualDensity: VisualDensity.compact,
              onPressed: onCopy,
              icon: const Icon(Icons.copy, size: 18),
            ),
        ],
      ),
    );
  }

  Widget _accountCard() {
    final user = store.user;
    final name = user?.displayName?.trim().isNotEmpty == true
        ? user!.displayName!.trim()
        : user == null
            ? 'Guest customer'
            : 'Kisaan customer';
    final email = user?.email ?? '';
    final photo = user?.photoURL;
    final uid = user?.uid ?? '';
    final maskedUid = uid.length > 10
        ? '${uid.substring(0, 6)}...${uid.substring(uid.length - 4)}'
        : uid;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text('Account details',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: kGreen)),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                AccountAvatar(
                  photoUrl: photo,
                  initial: name,
                  radius: 30,
                  backgroundColor: kGreen,
                  foregroundColor: Colors.white,
                  fontSize: 24,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(name,
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w900)),
                      Text(
                        email.isEmpty
                            ? store.guestMode
                                ? 'Guest mode - pay at counter'
                                : 'Sign in to link orders to your account'
                            : email,
                        style: const TextStyle(color: kMuted),
                      ),
                    ],
                  ),
                ),
                const Chip(
                  avatar: Icon(Icons.person, size: 17),
                  label: Text('Customer'),
                ),
              ],
            ),
            const Divider(height: 24),
            _accountDetailRow(Icons.person_outline, 'Name', name),
            _accountDetailRow(Icons.email_outlined, 'Email', email),
            _accountDetailRow(Icons.badge_outlined, 'Role', 'customer'),
            _accountDetailRow(
                Icons.login_outlined, 'Provider', store.accountProvider),
            _accountDetailRow(Icons.storefront_outlined, 'Pickup branch',
                store.branch.name),
            _accountDetailRow(Icons.card_membership_outlined, 'Member ID',
                store.loyaltyAccount?.memberId ?? ''),
            if (uid.isNotEmpty)
              _accountDetailRow(Icons.fingerprint, 'UID', maskedUid,
                  onCopy: () async {
                await Clipboard.setData(ClipboardData(text: uid));
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('UID copied.')),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _shoppingPreferencesCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              labels.language,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w900,
                color: kGreen,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final language in kAppLanguages)
                  ChoiceChip(
                    label: Text(language.code == 'en'
                        ? language.label
                        : '${language.nativeLabel} (${language.label})'),
                    selected: store.languageCode == language.code,
                    onSelected: (_) => store.setLanguage(language.code),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              labels.substitutionTitle,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w900,
                color: kGreen,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final value in kSubstitutionPreferences)
                  ChoiceChip(
                    label: Text(labels.substitutionLabel(value)),
                    selected: store.substitutionPreference == value,
                    onSelected: (_) => store.setSubstitutionPreference(value),
                  ),
              ],
            ),
            const Divider(height: 24),
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.favorite, color: Color(0xFFB3261E)),
              title: Text(
                '${labels.favourites} (${store.favouriteProducts.length})',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Text(store.recentlyViewedProducts.isEmpty
                  ? 'Tap the heart on any product to save it.'
                  : '${labels.recentlyViewed}: '
                      '${store.recentlyViewedProducts.length} product(s)'),
              trailing: const Icon(Icons.chevron_right, color: kGreen),
              onTap: () => setState(() {
                category = 'Favourites';
                tab = 1;
              }),
            ),
          ],
        ),
      ),
    );
  }

  Widget _profilePage() {
    final user = store.user;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        _accountCard(),
        const SizedBox(height: 12),
        if (user == null)
          FilledButton.icon(
            onPressed: () async {
              await Navigator.of(context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) => CustomerSignInPage(store: store),
                ),
              );
              if (mounted) setState(() {});
            },
            icon: const Icon(Icons.login),
            label: const Text('Sign in - Google / Facebook / Email'),
          )
        else
          OutlinedButton.icon(
            onPressed: store.signOut,
            icon: const Icon(Icons.logout),
            label: const Text('Sign out'),
          ),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => WalletPage(store: store),
            ),
          ),
          icon: const Icon(Icons.wallet_outlined),
          label: const Text('Open Rewards Wallet'),
        ),
        const SizedBox(height: 12),
        _shoppingPreferencesCard(),
        const SizedBox(height: 12),
        _memberCardSection(),
        _parityProfileSection(),
        _branchSelector(),
        const SectionTitle(title: 'Store information'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const KisaanLogo(),
                const SizedBox(height: 12),
                const Text(
                  kTagline,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: kGreen,
                  ),
                ),
                for (final branch in kBranches) ...<Widget>[
                  const SizedBox(height: 12),
                  Text(
                    branch.name,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      color: kGreen,
                    ),
                  ),
                  Text(branch.address),
                  Text(branch.hoursLabel),
                  Text('Phone: ${branch.phone}'),
                  if (store.selectedBranchId == branch.id)
                    const Text(
                      'Selected pickup branch',
                      style: TextStyle(
                        color: kGold,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                ],
                const SizedBox(height: 10),
                const Text(
                  'Pickup only in this first release. Delivery to be '
                  'confirmed with the store owner.',
                  style: TextStyle(color: kMuted),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// QR-like member code pattern drawn from the member ID. It is a
/// visual member card code for staff to type/scan later; it does not
/// claim to be a standard QR barcode.
class _MemberCodePainter extends CustomPainter {
  _MemberCodePainter(this.code);

  final String code;

  @override
  void paint(Canvas canvas, Size size) {
    const cells = 12;
    final cell = size.width / cells;
    final paint = Paint()..color = kGreen;
    var seed = 0;
    for (final unit in code.codeUnits) {
      seed = (seed * 31 + unit) & 0x7fffffff;
    }
    bool filled(int x, int y) {
      // Finder squares in three corners, like a QR code.
      bool inFinder(int fx, int fy) =>
          x >= fx && x < fx + 3 && y >= fy && y < fy + 3;
      if (inFinder(0, 0) || inFinder(cells - 3, 0) || inFinder(0, cells - 3)) {
        final lx = x % (cells - 3) == x ? x : x - (cells - 3);
        final ly = y % (cells - 3) == y ? y : y - (cells - 3);
        return lx == 0 || lx == 2 || ly == 0 || ly == 2;
      }
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return (seed >> 8) % 2 == 0;
    }

    for (var y = 0; y < cells; y++) {
      for (var x = 0; x < cells; x++) {
        if (filled(x, y)) {
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell, cell),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_MemberCodePainter oldDelegate) =>
      oldDelegate.code != code;
}
