// Kisaan Foods Customer app (separate app, package com.kisaanfoods.customer).
// Run: flutter run -d chrome --web-port 7360

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:url_launcher/url_launcher.dart';

import 'account_avatar.dart';
import 'app_theme.dart';
import 'barcode_scan_page.dart';
import 'barcode_widget.dart';
import 'customer_chrome.dart';
import 'firebase_options.dart';
import 'models.dart';
import 'offer_countdown.dart';
import 'payment_config.dart';
import 'product_thumb.dart';
import 'sign_in_page.dart';
import 'smart_features.dart';
import 'store.dart';
import 'stripe_embedded_payment.dart';
import 'wallet_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Flutter Web debug can turn a normal layout/image error into a
  // LegacyJavaScriptObject / DiagnosticsNode scheduler exception while
  // building the default red error widget. A plain bounded fallback
  // keeps the app usable and lets the real error stay in the console.
  ErrorWidget.builder = (details) => const Material(
        color: Color(0xFFF3E8C8),
        child: SizedBox(
          height: 48,
          child: Center(
            child: Text(
              'This section could not display. Please refresh.',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: kGreen, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      );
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
      home: const SplashGate(child: CustomerShell()),
    );
  }
}

String normalizeAuMobile(String value) {
  var digits = value.replaceAll(RegExp(r'\D'), '');
  if (digits.startsWith('610') && digits.length == 12) {
    digits = digits.substring(2);
  } else if (digits.startsWith('61') && digits.length == 11) {
    digits = '0${digits.substring(2)}';
  }
  return digits;
}

String formatAuMobile(String value) {
  final digits = normalizeAuMobile(value);
  final capped = digits.length > 10 ? digits.substring(0, 10) : digits;
  if (capped.length <= 4) return capped;
  if (capped.length <= 7) {
    return '${capped.substring(0, 4)} ${capped.substring(4)}';
  }
  return '${capped.substring(0, 4)} ${capped.substring(4, 7)} '
      '${capped.substring(7)}';
}

bool isValidAuMobile(String value) {
  return RegExp(r'^04\d{8}$').hasMatch(normalizeAuMobile(value));
}

/// Australian mobile entry: 04xx xxx xxx (10 digits), or
/// +61 4xx xxx xxx which is normalised to the 04 form on submit.
class AuMobileInputFormatter extends TextInputFormatter {
  const AuMobileInputFormatter();

  static String _group(String digits, List<int> groupSizes) {
    final parts = <String>[];
    var start = 0;
    for (final size in groupSizes) {
      if (start >= digits.length) break;
      final end = start + size > digits.length ? digits.length : start + size;
      parts.add(digits.substring(start, end));
      start = end;
    }
    if (start < digits.length) parts.add(digits.substring(start));
    return parts.join(' ');
  }

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final raw = newValue.text.trimLeft();
    final hasPlus = raw.startsWith('+');
    var digits = raw.replaceAll(RegExp(r'\D'), '');
    String text;
    if (hasPlus) {
      if (digits.startsWith('61')) {
        var subscriber = digits.length > 2 ? digits.substring(2) : '';
        if (subscriber.startsWith('0')) {
          subscriber = subscriber.substring(1);
        }
        if (subscriber.length > 9) {
          subscriber = subscriber.substring(0, 9);
        }
        text = subscriber.isEmpty
            ? '+61'
            : '+61 ${_group(subscriber, const <int>[3, 3, 3])}';
      } else {
        if (digits.length > 11) digits = digits.substring(0, 11);
        text = '+$digits';
      }
    } else {
      if (digits.startsWith('610') && digits.length > 10) {
        digits = digits.substring(2);
      } else if (digits.startsWith('61') && digits.length > 10) {
        digits = '0${digits.substring(2)}';
      }
      if (digits.length > 10) digits = digits.substring(0, 10);
      text = _group(digits, const <int>[4, 3, 3]);
    }
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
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
  final ScrollController _categoryScrollController = ScrollController();
  final Map<String, GlobalKey> _categoryChipKeys = <String, GlobalKey>{};
  String? _lastScrolledCategory;
  Timer? _branchStatusTimer;
  String _branchStatusSignature = '';
  bool _verificationBusy = false;
  String? _verificationMessage;


  AppLabels get labels => store.labels;

  @override
  void dispose() {
    _branchStatusTimer?.cancel();
    _speech.stop();
    _categoryScrollController.dispose();
    _searchController.dispose();
    store.dispose();
    super.dispose();
  }

  /// Popular is Admin-selected in Products. Until Admin selects any,
  /// use this customer's own completed/placed order quantities if
  /// available; otherwise Home honestly labels the catalog Featured.
  List<Product> get popularProducts {
    final branchProducts = store.products
        .where((product) => product.availableAt(store.selectedBranchId))
        .toList();
    final selected = branchProducts.where((p) => p.isPopular).toList()
      ..sort(comparePopularProducts);
    if (selected.isNotEmpty) return selected;
    final quantities = <String, int>{};
    for (final order in store.orders) {
      if (order.status == 'cancelled') continue;
      for (final item in order.items) {
        quantities[item.productId] =
            (quantities[item.productId] ?? 0) + item.qty;
      }
    }
    final ordered = branchProducts
        .where((p) => (quantities[p.id] ?? 0) > 0)
        .toList()
      ..sort((a, b) {
        final byQty = (quantities[b.id] ?? 0).compareTo(quantities[a.id] ?? 0);
        return byQty != 0 ? byQty : comparePopularProducts(a, b);
      });
    return ordered;
  }

  bool get hasPopularProducts => popularProducts.isNotEmpty;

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

  String _currentBranchStatusSignature() {
    return kBranches.map((branch) {
      final settings = store.settingsByBranch[branch.id] ??
          StoreSettings.forBranch(branch.id);
      return '${branch.id}:${settings.openNow}:${settings.openHour}:'
          '${settings.closeHour}';
    }).join('|');
  }

  @override
  void initState() {
    super.initState();
    _branchStatusSignature = _currentBranchStatusSignature();
    // Refresh only when a branch crosses its opening/closing time,
    // so the Cart/Home/Shop selector stays live without rebuilding
    // the whole shell every minute.
    _branchStatusTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      final nextSignature = _currentBranchStatusSignature();
      if (!mounted || nextSignature == _branchStatusSignature) return;
      setState(() => _branchStatusSignature = nextSignature);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _handleStripeReturn();
    });
    SharedPreferences.getInstance().then((prefs) {
      final saved = prefs.getInt('kisaan_customer_tab') ?? 0;
      if (mounted && saved >= 0 && saved <= 4 && saved != tab) {
        setState(() => tab = saved);
      }
    }, onError: (Object _) {});
  }


  String get _checkoutContactScope =>
      store.user?.uid.trim().isNotEmpty == true
          ? store.user!.uid.trim()
          : 'guest';

  Future<({String name, String phone})> _savedCheckoutContact() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final scope = _checkoutContactScope;
      var name =
          prefs.getString('kisaan_checkout_name_$scope')?.trim() ?? '';
      var phone =
          prefs.getString('kisaan_checkout_phone_$scope')?.trim() ?? '';
      // A guest checkout on this device can seed the first signed-in
      // checkout; after that the account-scoped value wins.
      if (scope != 'guest' && name.isEmpty && phone.isEmpty) {
        name = prefs.getString('kisaan_checkout_name_guest')?.trim() ?? '';
        phone =
            prefs.getString('kisaan_checkout_phone_guest')?.trim() ?? '';
      }
      return (name: name, phone: phone);
    } catch (_) {
      return (name: '', phone: '');
    }
  }

  Future<void> _saveCheckoutContact(String name, String phone) async {
    final cleanName = name.trim();
    final cleanPhone = phone.trim();
    if (cleanName.isEmpty || cleanPhone.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final scope = _checkoutContactScope;
      await prefs.setString('kisaan_checkout_name_$scope', cleanName);
      await prefs.setString('kisaan_checkout_phone_$scope', cleanPhone);
    } catch (_) {
      // Saving checkout details must never fail a completed order.
    }
  }

  String _compactPickupSlotLabel(String slot) {
    return slot
        .replaceFirst('Tomorrow ', 'Tmrw ')
        .replaceAll(':00 ', '')
        .replaceAll(' am', 'am')
        .replaceAll(' pm', 'pm');
  }

  Future<void> _handleStripeReturn() async {
    final params = Uri.base.queryParameters;
    final sessionId = params['stripe_session_id'];
    final paymentIntentId = params['payment_intent'];
    final cancelled = params['stripe_cancelled'] == '1';
    if (sessionId == null && paymentIntentId == null && !cancelled) {
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    if (cancelled) {
      final pendingOrderId =
          prefs.getString('kisaan_stripe_pending_order');
      var message = 'Stripe payment cancelled. Your order is '
          'not paid; pay at counter or try Stripe again.';
      if (pendingOrderId != null && pendingOrderId.isNotEmpty) {
        // Local orders / Firestore stream may still be loading
        // after the full-page Stripe redirect.
        for (var attempt = 0; attempt < 10; attempt++) {
          if (store.orders
              .any((item) => item.id == pendingOrderId)) {
            break;
          }
          await Future<void>.delayed(
              const Duration(milliseconds: 500));
          if (!mounted) return;
        }
        message = await store
            .restoreUnpaidOrderDeductions(pendingOrderId);
      }
      if (!message.startsWith('Could not')) {
        await prefs.remove('kisaan_stripe_pending_order');
        await prefs.remove('kisaan_stripe_pending_session');
        await prefs.remove('kisaan_stripe_embedded_pending');
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 10),
        ),
      );
      goTo(store.cart.isNotEmpty ? 2 : 3);
      return;
    }

    // Embedded Payment Element return after bank authentication.
    // The normal AU test-card path finishes inside checkout without
    // leaving Kisaan Foods; this path only recreates or updates the
    // order after the payment server verifies the PaymentIntent.
    if (paymentIntentId != null && paymentIntentId.isNotEmpty) {
      try {
        final rawSnapshot =
            prefs.getString('kisaan_stripe_embedded_pending');
        Map<String, dynamic>? snapshot;
        if (rawSnapshot != null && rawSnapshot.isNotEmpty) {
          final decoded = jsonDecode(rawSnapshot);
          if (decoded is Map<String, dynamic>) snapshot = decoded;
        }
        final orderId = snapshot?['orderId']?.toString() ??
            prefs.getString('kisaan_stripe_pending_order');
        if (orderId == null || orderId.isEmpty) {
          throw StateError(
              'Paid Stripe reference found, but the checkout details '
              'are missing on this device. Please contact the store.');
        }

        ShopOrder? existingOrder;
        for (final item in store.orders) {
          if (item.id == orderId) existingOrder = item;
        }
        String? error;
        if (existingOrder != null) {
          error = await store.confirmStripePaymentIntentOrderPaid(
            orderId: orderId,
            paymentIntentId: paymentIntentId,
          );
        } else {
          if (snapshot == null) {
            throw StateError(
                'Paid Stripe reference found, but the checkout details '
                'are missing on this device. Please contact the store.');
          }
          final amountCents =
              (snapshot['amountCents'] as num?)?.toInt() ?? 0;
          error = await store.verifyEmbeddedStripePayment(
            orderId: orderId,
            paymentIntentId: paymentIntentId,
            amountCents: amountCents,
          );
          if (error == null) {
            // Firestore streams, auth and the persisted cart can take
            // a moment after a full-page bank redirect. Wait briefly
            // for the catalog/cart before recreating the paid order.
            final branchId = snapshot['branchId']?.toString() ?? '';
            if (branchId.isNotEmpty &&
                branchId != store.selectedBranchId) {
              await store.setBranch(branchId);
            }
            for (var attempt = 0; attempt < 20; attempt++) {
              if (store.products.isNotEmpty && store.cart.isNotEmpty) {
                break;
              }
              await Future<void>.delayed(
                  const Duration(milliseconds: 500));
              if (!mounted) return;
            }
            final rawCart = snapshot['cart'];
            if (rawCart is Map) {
              store.restoreCartSnapshot(<String, int>{
                for (final entry in rawCart.entries)
                  entry.key.toString():
                      (entry.value as num?)?.toInt() ?? 0,
              });
            }
            final promoCode = snapshot['promoCode']?.toString() ?? '';
            if (promoCode.isNotEmpty) {
              for (var attempt = 0;
                  attempt < 20 && store.appliedPromo == null;
                  attempt++) {
                store.applyPromo(promoCode);
                if (store.appliedPromo != null) break;
                await Future<void>.delayed(
                    const Duration(milliseconds: 500));
                if (!mounted) return;
              }
            }
            final giftCardCode =
                snapshot['giftCardCode']?.toString() ?? '';
            if (giftCardCode.isNotEmpty) {
              for (var attempt = 0;
                  attempt < 20 && store.appliedGiftCard == null;
                  attempt++) {
                for (final card in store.giftCards) {
                  if (card.code.toUpperCase() ==
                      giftCardCode.toUpperCase()) {
                    store.applyGiftCard(card);
                    break;
                  }
                }
                if (store.appliedGiftCard != null) break;
                await Future<void>.delayed(
                    const Duration(milliseconds: 500));
                if (!mounted) return;
              }
            }
            store.setRedeemPoints(
                (snapshot['redeemPoints'] as num?)?.toInt() ?? 0);
            if ((store.payableTotal * 100).round() != amountCents) {
              error = 'Stripe payment verified, but the restored cart '
                  'total does not match. Please contact the store '
                  'before placing another order.';
            } else {
              await store.placePickupOrder(
                name: snapshot['name']?.toString() ?? 'Customer',
                phone: snapshot['phone']?.toString() ?? '',
                email: snapshot['email']?.toString() ?? '',
                pickupTime:
                    snapshot['pickupTime']?.toString() ?? 'Today',
                paymentProvider: 'stripe',
                paymentStatus: 'paid',
                paymentReference: paymentIntentId,
                stripePaymentIntentId: paymentIntentId,
                substitutionPreference:
                    snapshot['substitutionPreference']?.toString(),
                orderId: orderId,
              );
            }
          }
        }
        if (!mounted) return;
        if (error == null) {
          await _saveCheckoutContact(
            snapshot?['name']?.toString() ??
                existingOrder?.customerName ??
                '',
            snapshot?['phone']?.toString() ??
                existingOrder?.customerPhone ??
                '',
          );
          await prefs.remove('kisaan_stripe_embedded_pending');
          await prefs.remove('kisaan_stripe_pending_order');
          await prefs.remove('kisaan_stripe_pending_session');
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content:
                    Text('Stripe test payment verified. Order paid.')),
          );
          goTo(3);
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(error)),
          );
        }
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Stripe verification failed: $error')),
        );
      }
      return;
    }

    // Legacy/native hosted Checkout return.
    final pendingOrderId = prefs.getString('kisaan_stripe_pending_order');
    if (sessionId == null || pendingOrderId == null) return;
    try {
      final error = await store.confirmStripeOrderPaid(
        orderId: pendingOrderId,
        sessionId: sessionId,
      );
      if (!mounted) return;
      if (error == null) {
        for (final item in store.orders) {
          if (item.id == pendingOrderId) {
            await _saveCheckoutContact(
                item.customerName, item.customerPhone);
            break;
          }
        }
        await prefs.remove('kisaan_stripe_pending_order');
        await prefs.remove('kisaan_stripe_pending_session');
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Stripe test payment verified. Order paid.')),
        );
        goTo(3);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error)),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Stripe verification failed: $error')),
      );
    }
  }

  void goTo(int index) {
    setState(() => tab = index);
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setInt('kisaan_customer_tab', index))
        .catchError((Object _) => false);
  }

  void _setHeaderSearch(String value, {bool navigateToShop = false}) {
    final shouldNavigate =
        navigateToShop && value.trim().isNotEmpty && tab != 1;
    setState(() {
      search = value;
      if (shouldNavigate) tab = 1;
    });
    if (shouldNavigate) {
      SharedPreferences.getInstance()
          .then((prefs) => prefs.setInt('kisaan_customer_tab', 1))
          .catchError((Object _) => false);
    }
  }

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
        return CustomerPageShell(
          store: store,
          actions: CustomerChromeActions(
            selectedTab: tab,
            searchController: _searchController,
            searchText: search,
            listening: _listening,
            onTab: goTo,
            onSearchChanged: (value) =>
                _setHeaderSearch(value, navigateToShop: tab != 1),
            onSearchSubmitted: (value) =>
                _setHeaderSearch(value, navigateToShop: true),
            onVoiceSearch: _toggleVoiceSearch,
            onScan: _openBarcodeScan,
            onBranchChanged: (branchId) => _switchBranch(branchId),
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
              if (kFirebaseConfigured && store.lastError != null && store.lastError != store.catalogError)
                SampleBanner(text: store.lastError!),
              if (kFirebaseConfigured && store.catalogIsEmptyInFirestore)
                const SampleBanner(
                  text:
                      'Firestore products are empty. Manager: open Admin > Products > Import catalog to Firestore.',
                ),
              Expanded(child: pages[tab]),
            ],
          ),
        );
      },
    );
  }

  /// Chrome actions for a pushed page (scanner, wallet, sign-in):
  /// header/footer controls pop back to the chosen shell tab.
  CustomerChromeActions _pushedChromeActions() {
    void popToTab(int index) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      goTo(index);
    }

    return CustomerChromeActions(
      selectedTab: tab,
      searchController: _searchController,
      searchText: search,
      listening: _listening,
      onTab: popToTab,
      onSearchChanged: (value) => setState(() => search = value),
      onSearchSubmitted: (value) {
        setState(() => search = value);
        popToTab(1);
      },
      onVoiceSearch: () {
        Navigator.of(context).popUntil((route) => route.isFirst);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _toggleVoiceSearch();
        });
      },
      onScan: () {
        Navigator.of(context).popUntil((route) => route.isFirst);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _openBarcodeScan();
        });
      },
      onBranchChanged: (branchId) {
        Navigator.of(context).popUntil((route) => route.isFirst);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _switchBranch(branchId);
        });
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
              '${store.branch.name} pickup. It will be saved for '
              '${store.branch.name}; ${target.name} has its own cart.',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Stay'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Save cart and switch'),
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

  void _openBarcodeScan() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BarcodeScanPage(
          store: store,
          actions: _pushedChromeActions(),
        ),
      ),
    );
  }

  Future<void> _toggleVoiceSearch() async {
    if (tab != 1) goTo(1);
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
            tab = 1;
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

  Future<void> _orderNowBackInStock(
    Product product, {
    String? branchId,
    AppNotification? notification,
  }) async {
    if (branchId != null && branchId != store.selectedBranchId) {
      await store.setBranch(branchId);
    }
    if (product.soldOutAt(store.selectedBranchId)) {
      _snack('${product.name} has sold out again at '
          '${store.branch.name}.');
      return;
    }
    if (store.qtyInCart(product.id) == 0) {
      store.addToCart(product);
    }
    if (notification != null) {
      await store.markCustomerNotificationRead(notification);
    }
    if (!mounted) return;
    _snack('Back in stock: ${product.name} added to cart.');
    goTo(2);
  }

  Widget _notifyMeButton(Product product) {
    final ready = store.isBackInStockReady(product);
    final requested = store.isBackInStockRequested(product);
    return FilledButton.icon(
      onPressed: ready
          ? () => _orderNowBackInStock(product)
          : requested
              ? null
              : () async =>
                  _snack(await store.requestBackInStock(product)),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        backgroundColor: ready ? kGreen : kGold,
        foregroundColor: ready ? Colors.white : kGreen,
        textStyle:
            const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900),
      ),
      icon: Icon(
          ready
              ? Icons.shopping_cart
              : requested
                  ? Icons.notifications_active
                  : Icons.notifications_outlined,
          size: 16),
      label: Text(ready
          ? 'Order now'
          : requested
              ? 'Requested'
              : labels.notifyMe),
    );
  }

  Widget _backInStockBanner() {
    final alerts = store.allNotifications
        .where((item) => item.isBackInStock && !item.isRead)
        .toList();
    if (alerts.isEmpty) return const SizedBox.shrink();
    final alert = alerts.first;
    final product = store.productById(alert.productId);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
      child: Card(
        color: const Color(0xFFE8F5E9),
        child: ListTile(
          dense: true,
          leading: const Icon(Icons.notifications_active, color: kGreen),
          title: Text(alert.title,
              style: const TextStyle(fontWeight: FontWeight.w900)),
          subtitle: Text(alert.body),
          trailing: product == null
              ? null
              : FilledButton(
                  onPressed: () => _orderNowBackInStock(
                    product,
                    branchId: alert.branchId,
                    notification: alert,
                  ),
                  child: const Text('Order now'),
                ),
        ),
      ),
    );
  }


  String _promoBranchLabel(PromoCode promo) => promo.branchId == 'both'
      ? 'Cobblebank and Delahey'
      : '${branchById(promo.branchId).name} only';

  String _promoExpiryLabel(DateTime expiry) {
    final local = expiry.toLocal();
    return 'Expires ${local.day}/${local.month}/${local.year}';
  }

  String _promoDetails(PromoCode promo) =>
      'Min spend ${money(promo.minimumSpend)} - '
      '${_promoBranchLabel(promo)} - ${_promoExpiryLabel(promo.expiresAt)}';

  Future<void> _openPromo(
    PromoCode promo, {
    AppNotification? notification,
    bool fromCart = false,
  }) async {
    final matching = notification ?? store.promoNotificationFor(promo.code);
    if (matching != null) {
      await store.markCustomerNotificationRead(matching);
    }
    _promoController.text = normalizePromoCode(promo.code);
    if (promo.branchId != 'both' &&
        promo.branchId != store.selectedBranchId) {
      await store.setBranch(promo.branchId);
      if (!mounted) return;
      _snack('Switched to ${branchById(promo.branchId).name} '
          'for ${promo.code}.');
    }
    if (store.cartTotal >= promo.minimumSpend) {
      final message = await store.applyPromoAsync(promo.code);
      if (!mounted) return;
      _snack(message);
      if (store.appliedPromo?.code == promo.code) goTo(2);
      return;
    }
    final needed = promo.minimumSpend - store.cartTotal;
    _snack('${promo.code} filled in Cart. Add ${money(needed)} more '
        'to reach ${money(promo.minimumSpend)} minimum spend.');
    if (!fromCart) goTo(1);
  }

  Widget _promoHomeSection() {
    final promos = store.visiblePromos;
    if (promos.isEmpty) return const SizedBox.shrink();
    final unread = promos
        .where((promo) =>
            store.promoNotificationFor(promo.code)?.isRead == false)
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionTitle(
          title: unread == 0
              ? 'Promotions'
              : 'Promotions ($unread new)',
        ),
        SizedBox(
          height: 142,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            itemCount: promos.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final promo = promos[index];
              final notification = store.promoNotificationFor(promo.code);
              final isUnread = notification?.isRead == false;
              final applied = store.appliedPromo?.code == promo.code;
              return SizedBox(
                width: 292,
                child: Card(
                  margin: EdgeInsets.zero,
                  color: isUnread
                      ? const Color(0xFFFFF4E0)
                      : const Color(0xFFF3E8C8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                    side: BorderSide(
                      color: isUnread ? kGold : const Color(0xFFE3D5B8),
                      width: isUnread ? 2 : 1,
                    ),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => _openPromo(promo, notification: notification),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              const Icon(Icons.local_offer, color: kGold),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${promo.code} - ${promo.label}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: kGreen,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                              if (isUnread)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFB3261E),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: const Text(
                                    'NEW',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            promo.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w800, color: kGreen),
                          ),
                          Text(
                            _promoDetails(promo),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: kMuted, fontSize: 12, height: 1.2),
                          ),
                          const Spacer(),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: applied
                                  ? () => goTo(2)
                                  : () => _openPromo(promo,
                                      notification: notification),
                              icon: Icon(applied
                                  ? Icons.check_circle
                                  : Icons.shopping_cart_outlined,
                                  size: 17),
                              label: Text(applied
                                  ? 'Applied - view Cart'
                                  : store.cartTotal >= promo.minimumSpend
                                      ? 'Apply in Cart'
                                      : 'Shop and use code'),
                            ),
                          ),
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

  /// One compact horizontal row of category chips (Home + Shop).
  /// Saves the vertical space the old multi-row wrap used; every
  /// category stays reachable by swiping sideways, and the selected
  /// chip is scrolled into view when the selection changes.
  Widget _categoryChips() {
    final all = <String>['All', 'Favourites', ...store.activeCategoryNames];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollSelectedCategoryIntoView();
    });
    return SizedBox(
      height: 42,
      child: ListView.separated(
        controller: _categoryScrollController,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        itemCount: all.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final name = all[index];
          return KeyedSubtree(
            key: _categoryChipKeys.putIfAbsent(name, () => GlobalKey()),
            child: CategoryImageChip(
              category: name,
              label: name == 'Favourites' ? labels.favourites : name,
              emoji: name == 'Favourites'
                  ? '❤️'
                  : store.categoryEmojiFor(name),
              selected: category == name,
              onSelected: (_) => setState(() => category = name),
            ),
          );
        },
      ),
    );
  }

  void _scrollSelectedCategoryIntoView() {
    if (!mounted || _lastScrolledCategory == category) return;
    _lastScrolledCategory = category;
    if (!_categoryScrollController.hasClients) return;
    final chipContext = _categoryChipKeys[category]?.currentContext;
    final chipBox = chipContext?.findRenderObject();
    if (chipBox is! RenderBox || !chipBox.hasSize) return;
    final chipRect = chipBox.localToGlobal(Offset.zero) & chipBox.size;
    // The chip row spans the full screen width.
    final screenWidth = MediaQuery.sizeOf(context).width;
    if (chipRect.left >= 8 && chipRect.right <= screenWidth - 8) {
      return; // Already fully visible; do not fight manual scrolling.
    }
    final position = _categoryScrollController.position;
    final target = (position.pixels + chipRect.center.dx - screenWidth / 2)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    _categoryScrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOut,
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
            if (product.hasLocationAt(store.selectedBranchId)) ...<Widget>[
              const SizedBox(height: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3E8C8),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: kGold),
                ),
                child: Text(
                  '📍 In store: '
                  '${product.locationLabelAt(store.selectedBranchId)}',
                  style: const TextStyle(
                    color: kGreen,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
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
                internalBarcodeLabel(product.effectiveInternalBarcode),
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
                if (product.soldOutAt(store.selectedBranchId) ||
                    store.isBackInStockReady(product))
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
        padding: const EdgeInsets.fromLTRB(7, 6, 7, 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                ProductThumb(product: product, size: 40),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        product.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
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
                      if (store.isBackInStockReady(product))
                        const Text(
                          'Back in stock',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: kGreen,
                            fontSize: 10,
                            height: 1.05,
                            fontWeight: FontWeight.w900,
                          ),
                        )
                      else if (product.rating > 0)
                        Text(
                          '★ ${product.ratingLabel}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: kGold,
                            fontSize: 10,
                            height: 1.05,
                            fontWeight: FontWeight.w900,
                          ),
                        )
                      else if (product.soldOutAt(store.selectedBranchId))
                        Text(
                          labels.soldOut,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFB3261E),
                            fontSize: 10,
                            height: 1.05,
                            fontWeight: FontWeight.w900,
                          ),
                        )
                      else if (product.isSample)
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
            const SizedBox(height: 3),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Row(
                    children: <Widget>[
                      Text(
                        money(product.price),
                        style: const TextStyle(
                          fontSize: 15.5,
                          height: 1,
                          fontWeight: FontWeight.w900,
                          color: kGreen,
                        ),
                      ),
                      if (product.oldPrice != null) ...<Widget>[
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                          money(product.oldPrice!),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: kMuted,
                            decoration: TextDecoration.lineThrough,
                            fontSize: 11.5,
                            height: 1,
                          ),
                          ),
                        ),
                      ],
                      if (product.lowAt(store.selectedBranchId)) ...<Widget>[
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                          'Only ${product.stockAt(store.selectedBranchId)} left',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFB3261E),
                            fontSize: 10.5,
                            height: 1,
                            fontWeight: FontWeight.w900,
                          ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (product.soldOutAt(store.selectedBranchId) ||
                    (store.isBackInStockReady(product) && qty == 0))
                  _notifyMeButton(product)
                else if (qty == 0)
                  IconButton.filled(
                    tooltip: 'Add ${product.name}',
                    onPressed: () => store.addToCart(product),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(36, 36),
                      maximumSize: const Size(36, 36),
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
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 34, height: 36),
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
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 34, height: 36),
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
        mainAxisExtent: 106,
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
              builder: (_) => WalletPage(store: store, actions: _pushedChromeActions()),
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
    return ListView(
      children: <Widget>[
        _backInStockBanner(),
        _promoHomeSection(),
        _loyaltyStrip(),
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
          _offersGrid(store.displayOffers),
        ],
        SectionTitle(
          title: category == 'Favourites'
              ? labels.favourites
              : category == 'All' ||
                      !store.activeCategoryNames.contains(category)
                  ? (search.trim().isEmpty && hasPopularProducts
                      ? labels.popular
                      : search.trim().isEmpty
                          ? 'Featured groceries'
                          : labels.popular)
                  : category,
          trailing: TextButton(
            onPressed: () => goTo(1),
            child: Text(labels.seeAll),
          ),
        ),
        _productGrid(
          (category == 'All' && search.trim().isEmpty && hasPopularProducts
                  ? popularProducts
                  : visibleProducts)
              .take(6)
              .toList(),
          shrinkWrap: true,
        ),
      ],
    );
  }


  /// Compact offer grid: at least three cards are visible in one row
  /// on phone and desktop. Extra offers continue in rows below and
  /// scroll with the Home page. No slideshow or auto-advance.
  Widget _offersGrid(List<Offer> offers) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 1100 ? 4 : 3;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
            mainAxisExtent: constraints.maxWidth < 430 ? 196 : 186,
          ),
          itemCount: offers.length,
          itemBuilder: (context, index) => _offerCard(offers[index]),
        );
      },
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
    final priceText = _offerPriceText(offer, first);
    final productNames = products.isNotEmpty
        ? products.map((product) => product.name).join(', ')
        : offer.productNames.join(', ');
    final customUrl = offer.effectiveCustomImageUrl;
    final useCustom = customUrl != null &&
        directImageUrlError(customUrl) == null &&
        !_failedOfferImageUrls.contains(customUrl);
    final canAdd = first != null &&
        !first.soldOutAt(store.selectedBranchId);
    return Card(
      margin: EdgeInsets.zero,
      color: const Color(0xFFF3E8C8),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _openOffer(offer),
        child: Padding(
          padding: const EdgeInsets.all(7),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Center(
                child: ProductThumb(
                  product: first,
                  imageUrl: useCustom ? customUrl : null,
                  imageAsset: offer.imageAsset,
                  name: first?.name ?? offer.title,
                  category: first?.category,
                  size: 48,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                offer.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12.5,
                  height: 1.05,
                  fontWeight: FontWeight.w900,
                  color: kGreen,
                ),
              ),
              if (productNames.isNotEmpty)
                Text(
                  productNames,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: kGreen,
                    fontSize: 10.5,
                    height: 1.05,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              if (priceText.isNotEmpty)
                Text(
                  priceText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFFB3261E),
                    fontSize: 13,
                    height: 1.05,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              const SizedBox(height: 4),
              OfferCountdown(
                offer: offer,
                compact: true,
                showExactEndTime: false,
                onBoundary: () {
                  if (mounted) setState(() {});
                },
              ),
              const Spacer(),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _openOffer(offer),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        visualDensity: VisualDensity.compact,
                        textStyle: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      child: const Text('View',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: FilledButton(
                      onPressed: canAdd
                          ? () {
                              store.addToCart(first);
                              _snack(
                                  'Added ${first.name} to ${labels.cart}.');
                            }
                          : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        visualDensity: VisualDensity.compact,
                        textStyle: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      child: Text(
                        first != null &&
                                first.soldOutAt(store.selectedBranchId)
                            ? 'Sold out'
                            : 'Add',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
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
                showExactEndTime: false,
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
                        trailing: product.soldOutAt(store.selectedBranchId)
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
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            children: <Widget>[
              Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: <Widget>[
                    for (var index = 0; index < items.length; index++) ...<Widget>[
                      if (index > 0)
                        const Divider(height: 1, indent: 62, endIndent: 12),
                      ListTile(
                        dense: true,
                        visualDensity: const VisualDensity(vertical: -1),
                        contentPadding:
                            const EdgeInsets.fromLTRB(12, 4, 12, 4),
                        leading: OrderItemThumb(item: items[index], size: 38),
                        title: Text(
                          items[index].name,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        subtitle: Text(
                          '${items[index].unit} - ${money(items[index].price)} each'
                          '${store.productById(items[index].productId) != null && store.productById(items[index].productId)!.lowAt(store.selectedBranchId) ? '\nOnly ${store.productById(items[index].productId)!.stockAt(store.selectedBranchId)} left at ${store.branch.name}' : ''}',
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              money(items[index].lineTotal),
                              style: const TextStyle(
                                fontWeight: FontWeight.w900,
                                color: kGreen,
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (store.productById(items[index].productId) != null)
                              _qtyStepper(
                                store.productById(items[index].productId)!,
                                items[index].qty,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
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
      Wrap(spacing: 8, runSpacing: 8, children: <Widget>[for (final promo in store.visiblePromos.where((p) => p.branchId == 'both' || p.branchId == store.selectedBranchId)) ActionChip(avatar: Icon(store.promoNotificationFor(promo.code)?.isRead == false ? Icons.notifications_active : Icons.local_offer, size: 16), label: Text('${normalizePromoCode(promo.code)} - ${promo.label} - min ${money(promo.minimumSpend)}'), onPressed: () => _openPromo(promo, fromCart: true))]),
      for (final promo in store.visiblePromos.where((p) => p.branchId == 'both' || p.branchId == store.selectedBranchId)) Text('${promo.code}: ${_promoDetails(promo)}', style: const TextStyle(color: kMuted, fontSize: 12, fontWeight: FontWeight.w700)),
      Text(store.promoDiagnostic, style: TextStyle(color: store.promoSyncError == null ? kMuted : Colors.red, fontSize: 12, fontWeight: FontWeight.w700)),
      const Text('Tap an active code to fill and apply it exactly. Spaces and small letters are OK.', style: TextStyle(color: kMuted, fontSize: 12)),
      Row(children: <Widget>[Expanded(child: TextField(controller: _promoController, decoration: const InputDecoration(labelText: 'Promo code', hintText: 'e.g. KICKSTART101'))), const SizedBox(width: 8), FilledButton(onPressed: () async => _snack(await store.applyPromoAsync(_promoController.text)), child: const Text('Apply'))]),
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
      SectionTitle(title: store.unreadCustomerNotificationCount == 0 ? 'Notifications & offers' : 'Notifications & offers (${store.unreadCustomerNotificationCount} unread)'),
      if(store.allNotifications.where((n)=>n.branchId=='both'||n.branchId==store.selectedBranchId).isEmpty) const Card(child:ListTile(leading:Icon(Icons.notifications,color:kGold),title:Text('No notifications yet'),subtitle:Text('Promotions, back-in-stock alerts and Admin announcements will appear here. Push/email are setup pending.')))
      else for(final n in store.allNotifications.where((n)=>n.branchId=='both'||n.branchId==store.selectedBranchId)) Builder(builder: (context) {
        final promo = n.isPromo
            ? store.visiblePromos.where((p) => normalizePromoCode(p.code) == normalizePromoCode(n.promoCode)).firstOrNull
            : null;
        final details = n.isPromo
            ? '\n${n.promoCode} - min spend ${money(n.minimumSpend)} - ${n.branchId == 'both' ? 'Cobblebank and Delahey' : '${branchById(n.branchId).name} only'}${n.expiresAt == null ? '' : ' - ${_promoExpiryLabel(n.expiresAt!)}'}${promo == null ? ' - no longer active' : ''}'
            : '';
        return Card(
          color: n.isRead ? null : const Color(0xFFFFF4E0),
          child: ListTile(
            leading: Icon(
              n.isPromo
                  ? Icons.local_offer
                  : n.isBackInStock
                      ? Icons.notifications_active
                      : Icons.notifications,
              color: n.isRead ? kMuted : kGold,
            ),
            title: Text(
              n.isRead ? n.title : '${n.title}  • NEW',
              style: TextStyle(
                  fontWeight: n.isRead ? FontWeight.w600 : FontWeight.w900),
            ),
            subtitle: Text('${n.body}$details'),
            isThreeLine: n.isPromo,
            trailing: promo != null
                ? FilledButton(
                    onPressed: () => _openPromo(promo, notification: n),
                    child: Text(store.cartTotal >= promo.minimumSpend
                        ? 'Apply'
                        : 'Shop'),
                  )
                : n.isBackInStock && store.productById(n.productId) != null
                    ? FilledButton(
                        onPressed: () => _orderNowBackInStock(
                            store.productById(n.productId)!,
                            branchId: n.branchId,
                            notification: n),
                        child: const Text('Order now'))
                    : null,
            onTap: () async {
              if (promo != null) {
                await _openPromo(promo, notification: n);
              } else {
                await store.markCustomerNotificationRead(n);
              }
            },
          ),
        );
      }),
      SectionTitle(title: 'Reviews ${store.reviews.isEmpty?'':'(${avg.toStringAsFixed(1)} stars)'}'),
      Card(child:Padding(padding:const EdgeInsets.all(16),child:Column(children:<Widget>[
        Row(children:<Widget>[for(int i=1;i<=5;i++) IconButton(onPressed:()=>setState(()=>_reviewRating=i),icon:Icon(i<=_reviewRating?Icons.star:Icons.star_border,color:kGold))]),
        TextField(controller:_reviewController,decoration:const InputDecoration(labelText:'Write a review')),
        const SizedBox(height:8), SizedBox(width:double.infinity,child:FilledButton(onPressed:() async=>_snack(await store.submitReview(_reviewRating,_reviewController.text)),child:const Text('Publish review'))),
      ]))),
      for(final r in store.reviews.take(10)) Card(child:ListTile(leading:const Icon(Icons.star,color:kGold),title:Text('${r.rating} stars - ${r.customerName}'),subtitle:Text('${r.text}${r.adminReply.isEmpty?'':'\nKisaan reply: ${r.adminReply}'}'))),
      const Card(child:ListTile(leading:Icon(Icons.credit_card,color:kGold),title:Text('Saved payment methods'),subtitle:Text('Secure Stripe card form inside Kisaan Foods on web. Card numbers are never stored in this app.'))),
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
    // Sign-in gate: guests sign in first, cart preserved. Wait for
    // a restoring session so a signed-in customer is never sent to
    // sign-in by a refresh/hot-restart race.
    if (store.firebaseReady) {
      for (var attempt = 0;
          attempt < 120 && store.authRestoring && store.user == null;
          attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (!mounted) return;
      }
      if (store.user == null) {
        await Navigator.of(context).push<bool>(
          MaterialPageRoute<bool>(
            builder: (_) => CustomerSignInPage(
              store: store,
              actions: _pushedChromeActions(),
              checkoutGate: true,
            ),
          ),
        );
        if (!mounted) return;
        if (store.user == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Please sign in to place your pickup order. '
                'Your cart is saved.',
              ),
              duration: Duration(seconds: 6),
            ),
          );
          return;
        }
        // Guest cart merges into the signed-in cart on sign-in;
        // give that merge a moment before reading totals.
        for (var attempt = 0;
            attempt < 20 && store.cart.isEmpty;
            attempt++) {
          await Future<void>.delayed(
              const Duration(milliseconds: 250));
          if (!mounted) return;
        }
        if (store.cart.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Signed in. Your cart looks empty - add items, '
                'then tap Checkout again.',
              ),
              duration: Duration(seconds: 6),
            ),
          );
          return;
        }
      }
    }
    final profile = await store.checkoutProfile();
    final savedContact = await _savedCheckoutContact();
    if (!mounted) return;
    final nameController = TextEditingController(
      text: profile.name.isNotEmpty
          ? profile.name
          : savedContact.name,
    );
    final emailController = TextEditingController(text: profile.email);
    final initialPhone = profile.phone.isNotEmpty
        ? profile.phone
        : savedContact.phone;
    final phoneController = TextEditingController(
      text: initialPhone.trim().startsWith('+61')
          ? initialPhone.trim()
          : formatAuMobile(initialPhone),
    );
    final slots = _pickupSlots();
    var selectedSlot = slots.isEmpty ? 'Today 6:30 pm' : slots.first;
    final formKey = GlobalKey<FormState>();
    var paymentProvider = 'counter';
    var paying = false;
    var substitution = store.substitutionPreference;
    String? paymentError;
    final stripeOrderId =
        'order-${DateTime.now().millisecondsSinceEpoch}';
    final checkoutAmountCents = (store.payableTotal * 100).round();
    final checkoutPayableTotal = checkoutAmountCents / 100;
    StripeEmbeddedConfirm? embeddedConfirm;
    var embeddedReady = false;
    String? embeddedPaymentIntentId;
    ShopOrder? paidStripeOrder;

    final confirmed = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 680),
      backgroundColor: kCream,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final viewInsetsBottom =
                MediaQuery.of(context).viewInsets.bottom;
            // Name, mobile and email in one 3-column row on
            // desktop, tablet and narrow windows. Only phones
            // (under 440px) stack them.
            final checkoutDesktop =
                MediaQuery.sizeOf(context).width >= 440;
            final nameField = TextFormField(
              controller: nameController,
              decoration: InputDecoration(
                labelText: 'Your name',
                isDense: checkoutDesktop,
              ),
              validator: (value) =>
                  (value == null || value.trim().isEmpty)
                      ? 'Enter your name'
                      : null,
            );
            final phoneField = TextFormField(
              controller: phoneController,
              keyboardType: TextInputType.phone,
              textInputAction: TextInputAction.done,
              autofillHints: const <String>[
                AutofillHints.telephoneNumber,
              ],
              inputFormatters: const <TextInputFormatter>[
                AuMobileInputFormatter(),
              ],
              decoration: InputDecoration(
                labelText: 'Mobile number',
                isDense: checkoutDesktop,
                hintText: '04xx xxx xxx',
                helperText: checkoutDesktop
                    ? '10 digits'
                    : 'Australian mobile - 10 digits',
              ),
              validator: (value) => isValidAuMobile(value ?? '')
                  ? null
                  : 'Enter a 10-digit Australian mobile '
                      'starting with 04',
            );
            final emailField = TextFormField(
              controller: emailController,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.done,
              autofillHints: const <String>[
                AutofillHints.email,
              ],
              decoration: InputDecoration(
                labelText: 'Email',
                isDense: checkoutDesktop,
                hintText: 'you@example.com',
                helperText: checkoutDesktop
                    ? 'Edit if needed'
                    : 'From your account - edit if needed',
              ),
              validator: (value) {
                final email = (value ?? '').trim();
                final valid = RegExp(
                  r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                ).hasMatch(email);
                return valid
                    ? null
                    : 'Enter a valid email address';
              },
            );
            return Padding(
              padding: EdgeInsets.only(bottom: viewInsetsBottom),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.94,
                ),
                child: Form(
                  key: formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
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
                    if (store.user != null) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        'Signed in'
                        '${profile.name.isNotEmpty ? ' as ${profile.name}' : ''}'
                        ' - details filled from your account, '
                        'edit before placing the order.',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: kMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          height: 1.1,
                        ),
                      ),
                    ],
                    const SizedBox(height: 2),
                    Text(
                      'Pickup from ${store.branch.name}',
                      style: const TextStyle(color: kMuted, fontSize: 12.5),
                    ),
                    const SizedBox(height: 8),
                    if (checkoutDesktop)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(flex: 3, child: nameField),
                          const SizedBox(width: 8),
                          Expanded(flex: 3, child: phoneField),
                          const SizedBox(width: 8),
                          Expanded(flex: 4, child: emailField),
                        ],
                      )
                    else ...<Widget>[
                      nameField,
                      const SizedBox(height: 10),
                      phoneField,
                      const SizedBox(height: 10),
                      emailField,
                    ],
                    const SizedBox(height: 10),
                    Text(
                      'Pickup time - ${store.branch.name} '
                      '${Branch.hourLabel(store.settings.openHour)}-'
                      '${Branch.hourLabel(store.settings.closeHour)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        height: 1.1,
                      ),
                    ),
                    const SizedBox(height: 6),
                    GridView.count(
                      crossAxisCount: 3,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      mainAxisExtent: 40,
                      children: <Widget>[
                        for (final slot in slots.take(9))
                          Material(
                            color: selectedSlot == slot
                                ? kGreen
                                : Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                              side: BorderSide(
                                color: selectedSlot == slot
                                    ? kGreen
                                    : const Color(0xFFE3D5B8),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () =>
                                  setSheetState(() => selectedSlot = slot),
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 4),
                                child: Center(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      _compactPickupSlotLabel(slot),
                                      maxLines: 1,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: selectedSlot == slot
                                            ? Colors.white
                                            : kGreen,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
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
                      contentPadding:
                          const EdgeInsets.only(left: 2, right: 8),
                      value: 'counter',
                      groupValue: paymentProvider,
                      onChanged: (value) => setSheetState(
                          () => paymentProvider = value ?? 'counter'),
                      title: const Text('Pay at counter'),
                      subtitle: const Text(
                          'Cash, EFTPOS, Zeller or Square at pickup.',
                          style: TextStyle(fontSize: 12)),
                    ),
                    RadioListTile<String>(
                      dense: true,
                      contentPadding:
                          const EdgeInsets.only(left: 2, right: 8),
                      value: 'stripe',
                      groupValue: paymentProvider,
                      onChanged: (value) => setSheetState(
                          () => paymentProvider = value ?? 'counter'),
                      title: const Text('Pay by card'),
                      subtitle: Text(stripeStatusLabel),
                    ),
                    if (paymentProvider == 'stripe') ...<Widget>[
                      const Padding(
                        padding: EdgeInsets.only(left: 4, bottom: 8),
                        child: Text(
                          'Test mode - AU Visa 4000 0003 6000 0006, '
                          'any future expiry / CVC.',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF8A6D1A),
                          ),
                        ),
                      ),
                      if (kIsWeb && checkoutAmountCents >= 50) ...<Widget>[
                        StripeEmbeddedPayment(
                          key: ValueKey<String>(
                              '$stripeOrderId-$checkoutAmountCents'),
                          createIntent: () =>
                              store.createEmbeddedStripePaymentIntent(
                            orderId: stripeOrderId,
                            amountCents: checkoutAmountCents,
                            customerName: nameController.text.trim(),
                          ),
                          onConfirmReady: (confirm) {
                            embeddedConfirm = confirm;
                          },
                          onReadyChanged: (ready) {
                            if (embeddedReady == ready) return;
                            WidgetsBinding.instance
                                .addPostFrameCallback((_) {
                              if (sheetContext.mounted) {
                                setSheetState(
                                    () => embeddedReady = ready);
                              }
                            });
                          },
                          onIntentCreated: (paymentIntentId) {
                            embeddedPaymentIntentId = paymentIntentId;
                          },
                          onError: (message) {
                            WidgetsBinding.instance
                                .addPostFrameCallback((_) {
                              if (sheetContext.mounted) {
                                setSheetState(
                                    () => paymentError = message);
                              }
                            });
                          },
                        ),
                      ],
                      if (paymentError != null) ...<Widget>[
                        const SizedBox(height: 8),
                        Text(
                          paymentError!,
                          style: const TextStyle(
                            color: Color(0xFFB3261E),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ],
                            ],
                          ),
                        ),
                      ),
                      Container(
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          border: Border(
                            top: BorderSide(color: Color(0xFFE8DCC0)),
                          ),
                        ),
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                        child: SafeArea(
                          top: false,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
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
                        onPressed: paying ||
                                (paymentProvider == 'stripe' &&
                                    kIsWeb &&
                                    checkoutAmountCents >= 50 &&
                                    !embeddedReady)
                            ? null
                            : () async {
                                if (!(formKey.currentState?.validate() ??
                                    false)) {
                                  return;
                                }
                                // Store/save one consistent AU format,
                                // including +61 numbers entered above.
                                final normalizedPhone =
                                    formatAuMobile(phoneController.text);
                                phoneController.value = TextEditingValue(
                                  text: normalizedPhone,
                                  selection: TextSelection.collapsed(
                                    offset: normalizedPhone.length,
                                  ),
                                );
                                if (paymentProvider != 'stripe') {
                                  Navigator.of(sheetContext).pop('counter');
                                  return;
                                }
                                if (store.payableTotal < 0.50) {
                                  setSheetState(() => paymentError =
                                      'Stripe needs at least A\$0.50 to pay. '
                                      'Use pay at counter for this order.');
                                  return;
                                }
                                if (kIsWeb &&
                                    (embeddedConfirm == null ||
                                        !embeddedReady)) {
                                  setSheetState(() => paymentError =
                                      'Secure card form is still loading. '
                                      'Wait a moment, then tap Pay again.');
                                  return;
                                }
                                setSheetState(() {
                                  paying = true;
                                  paymentError = null;
                                });
                                try {
                                  final orderId = stripeOrderId;
                                  if (kIsWeb) {
                                    final amountCents =
                                        checkoutAmountCents;
                                    final origin = Uri.base.scheme
                                            .startsWith('http')
                                        ? Uri.base.origin
                                        : 'https://groceriescustomerapp.vercel.app';
                                    final prefs =
                                        await SharedPreferences
                                            .getInstance();
                                    await prefs.setString(
                                      'kisaan_stripe_embedded_pending',
                                      jsonEncode(<String, dynamic>{
                                        'orderId': orderId,
                                        'paymentIntentId':
                                            embeddedPaymentIntentId,
                                        'amountCents': amountCents,
                                        'branchId':
                                            store.selectedBranchId,
                                        'name':
                                            nameController.text.trim(),
                                        'phone':
                                            phoneController.text.trim(),
                                        'email':
                                            emailController.text.trim(),
                                        'pickupTime': selectedSlot,
                                        'substitutionPreference':
                                            substitution,
                                        'cart': Map<String, int>.from(
                                            store.cart),
                                        'promoCode':
                                            store.appliedPromo?.code,
                                        'giftCardCode':
                                            store.appliedGiftCard?.code,
                                        'redeemPoints':
                                            store.effectiveRedeemPoints,
                                      }),
                                    );
                                    final result =
                                        await embeddedConfirm!(
                                      returnUrl:
                                          '$origin/?stripe_embedded_return=1',
                                      customerName:
                                          nameController.text.trim(),
                                      customerEmail: emailController.text.trim(),
                                    );
                                    final paymentIntentId =
                                        result['paymentIntentId']
                                                ?.toString() ??
                                            embeddedPaymentIntentId ??
                                            '';
                                    final status =
                                        result['status']?.toString() ??
                                            '';
                                    if (paymentIntentId.isEmpty) {
                                      throw StateError(
                                          'Stripe payment reference was not returned.');
                                    }
                                    if (status == 'processing' ||
                                        status == 'requires_action') {
                                      // Not paid yet: do NOT place
                                      // the order, clear the cart
                                      // or deduct gift/loyalty/
                                      // promo. The embedded
                                      // snapshot stays saved so a
                                      // bank-authentication return
                                      // can recreate the order
                                      // only after the server
                                      // verifies payment.
                                      await prefs.setString(
                                          'kisaan_stripe_pending_order',
                                          orderId);
                                      if (sheetContext.mounted) {
                                        setSheetState(() {
                                          paying = false;
                                          paymentError =
                                              'Stripe is still '
                                              'processing / bank '
                                              'authentication is not '
                                              'finished (status: '
                                              '$status). Order NOT '
                                              'placed yet and no gift '
                                              'card, points or promo '
                                              'were deducted - your '
                                              'cart is kept. Finish '
                                              'bank authentication, '
                                              'then tap Pay again.';
                                        });
                                      }
                                      return;
                                    }
                                    if (status != 'succeeded') {
                                      await prefs.remove(
                                          'kisaan_stripe_embedded_pending');
                                      throw StateError(
                                          'Payment was not completed '
                                          '(status: $status). No '
                                          'order placed; your cart, '
                                          'gift card, points and '
                                          'promo are kept. Try '
                                          'another card or pay at '
                                          'counter.');
                                    }
                                    final verifyError = await store
                                        .verifyEmbeddedStripePayment(
                                      orderId: orderId,
                                      paymentIntentId:
                                          paymentIntentId,
                                      amountCents: amountCents,
                                    );
                                    if (verifyError != null) {
                                      throw StateError(verifyError);
                                    }
                                    paidStripeOrder =
                                        await store.placePickupOrder(
                                      name:
                                          nameController.text.trim(),
                                      phone:
                                          phoneController.text.trim(),
                                      email:
                                          emailController.text.trim(),
                                      pickupTime: selectedSlot,
                                      paymentProvider: 'stripe',
                                      paymentStatus: 'paid',
                                      paymentReference:
                                          paymentIntentId,
                                      stripePaymentIntentId:
                                          paymentIntentId,
                                      substitutionPreference:
                                          substitution,
                                      orderId: orderId,
                                    );
                                    await _saveCheckoutContact(
                                      nameController.text,
                                      phoneController.text,
                                    );
                                    await prefs.remove(
                                        'kisaan_stripe_embedded_pending');
                                    if (sheetContext.mounted) {
                                      Navigator.of(sheetContext)
                                          .pop('stripe_paid');
                                    }
                                    return;
                                  }
                                  final origin =
                                      Uri.base.scheme.startsWith('http')
                                          ? Uri.base.origin
                                          : 'https://groceriescustomerapp.vercel.app';
                                  final session =
                                      await store.createStripeCheckoutSession(
                                    orderId: orderId,
                                    amountCents:
                                        (store.payableTotal * 100).round(),
                                    successUrl:
                                        '$origin/?stripe_session_id={CHECKOUT_SESSION_ID}',
                                    cancelUrl:
                                        '$origin/?stripe_cancelled=1',
                                  );
                                  final url = session['url']?.toString() ?? '';
                                  final sessionId =
                                      session['sessionId']?.toString() ?? '';
                                  if (url.isEmpty || sessionId.isEmpty) {
                                    throw StateError(
                                        'Stripe checkout URL was not returned.');
                                  }
                                  final order =
                                      await store.placePickupOrder(
                                    name: nameController.text.trim(),
                                    phone: phoneController.text.trim(),
                                    email: emailController.text.trim(),
                                    pickupTime: selectedSlot,
                                    paymentProvider: 'stripe',
                                    paymentStatus: 'pending',
                                    paymentReference: sessionId,
                                    substitutionPreference: substitution,
                                    orderId: orderId,
                                  );
                                  final prefs =
                                      await SharedPreferences.getInstance();
                                  await prefs.setString(
                                      'kisaan_stripe_pending_order', order.id);
                                  await prefs.setString(
                                      'kisaan_stripe_pending_session',
                                      sessionId);
                                  final launched = await launchUrl(
                                    Uri.parse(url),
                                    mode: LaunchMode.externalApplication,
                                    webOnlyWindowName: '_self',
                                  );
                                  if (!launched) {
                                    await store
                                        .restoreUnpaidOrderDeductions(
                                            order.id);
                                    throw StateError(
                                        'Could not open the Stripe '
                                        'page. Order cancelled and '
                                        'gift card, points, promo '
                                        'and cart restored.');
                                  }
                                } catch (error) {
                                  if (kIsWeb &&
                                      paidStripeOrder == null) {
                                    final prefs =
                                        await SharedPreferences
                                            .getInstance();
                                    await prefs.remove(
                                        'kisaan_stripe_embedded_pending');
                                  }
                                  if (sheetContext.mounted) {
                                    setSheetState(() {
                                      paying = false;
                                      paymentError =
                                          '$error'.replaceFirst(
                                              'Bad state: ', '');
                                    });
                                  }
                                }
                              },
                        child: Text(
                          paying
                              ? kIsWeb
                                  ? 'Processing secure payment...'
                                  : 'Opening secure Stripe page...'
                              : paymentProvider == 'stripe'
                                  ? kIsWeb && checkoutAmountCents >= 50 && !embeddedReady
                                      ? 'Loading secure card form...'
                                      : 'Pay ${money(checkoutPayableTotal)} with Stripe test'
                                  : 'Place pickup order - '
                                      '${money(store.payableTotal)}',
                        ),
                      ),
                    ),
                            ],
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

    if (confirmed == null || !mounted) return;
    ShopOrder? order = paidStripeOrder;
    if (confirmed == 'counter') {
      try {
        order = await store.placePickupOrder(
          name: nameController.text.trim(),
          phone: phoneController.text.trim(),
          email: emailController.text.trim(),
          pickupTime: selectedSlot,
          paymentProvider: 'counter',
          paymentStatus: 'pending',
          substitutionPreference: substitution,
        );
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                '$error'.replaceFirst('Bad state: ', '')),
            duration: const Duration(seconds: 10),
          ),
        );
        goTo(2);
        return;
      }
    }
    if (order == null || !mounted) return;
    await _saveCheckoutContact(
      nameController.text,
      phoneController.text,
    );
    if (!mounted) return;
    final placedOrder = order;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          icon: const Icon(Icons.check_circle, color: kGreen, size: 48),
          title: Text(
              placedOrder.paymentProvider == 'stripe' &&
                      placedOrder.paymentStatus != 'paid'
                  ? 'Order placed - payment pending'
                  : 'Order placed'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                QrImageView(
                  data: placedOrder.pickupQrPayload,
                  size: 168,
                  backgroundColor: Colors.white,
                ),
                const SizedBox(height: 6),
                Text(
                  'Show this QR at the counter. Staff scan it to '
                  'verify your order before pickup.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: kGreen,
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
            'Pickup code: ${placedOrder.pickupCode}\n'
            'Branch: ${placedOrder.branchName}\n'
            '${placedOrder.branchAddress}\n'
            'Pickup: ${placedOrder.pickupTime}\n'
            'Payment: ${placedOrder.paymentMethod} - '
            '${placedOrder.paymentStatusLabel}\n'
            'Total: ${money(placedOrder.total)}\n'
            '${labels.substitutionTitle}: '
            '${labels.substitutionLabel(placedOrder.substitutionPreference)}\n'
            '${placedOrder.promoDiscount > 0 ? 'Promo ${placedOrder.promoCode}: -${money(placedOrder.promoDiscount)}\n' : ''}'
            '${placedOrder.giftCardAmount > 0 ? 'Gift card ${placedOrder.giftCardCode}: -${money(placedOrder.giftCardAmount)}\n' : ''}'
            '${placedOrder.loyaltyPointsRedeemed > 0 ? 'Points redeemed: ${placedOrder.loyaltyPointsRedeemed} (-${money(placedOrder.loyaltyDiscount)})\n' : ''}'
            '${placedOrder.loyaltyPointsEarned > 0 ? 'Points to earn on pickup: about ${placedOrder.loyaltyPointsEarned}\n' : ''}'
            '\n'
            'Show the pickup code at Kisaan Foods, ${placedOrder.branchName}.',
                ),
              ],
            ),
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

  /// Pickup QR for this order. Staff scan it at the counter to
  /// verify the order and customer before completing pickup.
  /// The pickup code stays visible for manual entry.
  Future<void> _showPickupQrPopup(ShopOrder order) {
    final width = MediaQuery.sizeOf(context).width;
    final qrSize = width < 420 ? width - 112 : 320.0;
    return showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text('Pickup QR - ${order.pickupCode}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFE3D5B8)),
                ),
                child: QrImageView(
                  data: order.pickupQrPayload,
                  size: qrSize,
                  backgroundColor: Colors.white,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                order.pickupCode,
                style: const TextStyle(
                  color: kGreen,
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Show this big QR at pickup for staff to scan.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
          actions: <Widget>[
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  Widget _pickupQrPanel(ShopOrder order, {bool compact = false}) {
    final finished =
        order.status == 'completed' || order.status == 'cancelled';
    return InkWell(
      onTap: () => _showPickupQrPopup(order),
      borderRadius: BorderRadius.circular(14),
      child: Container(
      width: compact ? 112 : 132,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFFF2F7F2),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE3D5B8)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE3D5B8)),
            ),
            child: QrImageView(
              data: order.pickupQrPayload,
              size: compact ? 88 : 104,
              backgroundColor: Colors.white,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            finished ? 'Pickup QR' : 'Show at pickup',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: kGreen,
              fontSize: 13,
              fontWeight: FontWeight.w900,
            ),
          ),
          Text(
            order.pickupCode,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: kGreen,
              fontSize: 12,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
            ),
          ),
          if (order.pickupVerified)
            const Padding(
              padding: EdgeInsets.only(top: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(Icons.verified,
                      size: 14, color: Color(0xFF166534)),
                  SizedBox(width: 3),
                  Text(
                    'Verified',
                    style: TextStyle(
                      color: Color(0xFF166534),
                      fontWeight: FontWeight.w900,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 2),
          const Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.zoom_in, size: 13, color: kGreen),
              SizedBox(width: 2),
              Text(
                'Tap to enlarge',
                style: TextStyle(
                  color: kGreen,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          if (order.loyaltyPointsRedeemed > 0 ||
              order.loyaltyPointsEarned > 0) ...<Widget>[
            const Padding(
              padding: EdgeInsets.only(top: 6, bottom: 5),
              child: Divider(height: 1, color: Color(0xFFE3D5B8)),
            ),
            const Icon(Icons.star, size: 16, color: kGold),
            const SizedBox(height: 2),
            if (order.loyaltyPointsRedeemed > 0)
              Text(
                '${order.loyaltyPointsRedeemed} pts redeemed\n'
                '(-${money(order.loyaltyDiscount)})'
                '${order.loyaltyRedeemRestored ? ' restored' : ''}',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: kGold,
                  fontSize: 11,
                  height: 1.15,
                  fontWeight: FontWeight.w900,
                ),
              ),
            if (order.loyaltyPointsRedeemed > 0 &&
                order.loyaltyPointsEarned > 0)
              const SizedBox(height: 4),
            if (order.loyaltyPointsEarned > 0)
              Text(
                order.status == 'completed' &&
                        order.loyaltyEarnApplied &&
                        !order.loyaltyEarnReversed
                    ? '${order.loyaltyPointsEarned} pts earned'
                    : 'About ${order.loyaltyPointsEarned} pts\n'
                        'on completed pickup',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: kGreen,
                  fontSize: 11,
                  height: 1.15,
                  fontWeight: FontWeight.w900,
                ),
              ),
          ],
        ],
      ),
      ),
    );
  }

  /// Parse "Today 3:30 pm" / "Tomorrow 10:00 am" pickup labels
  /// relative to the day the order was placed.
  DateTime? _pickupDateTime(ShopOrder order) {
    final label = order.pickupTime.trim().toLowerCase();
    final match = RegExp(
      r'^(today|tomorrow|tmrw)\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)$',
    ).firstMatch(label);
    if (match == null) return null;
    var hour = int.parse(match.group(2)!);
    final minute = int.parse(match.group(3) ?? '0');
    final meridiem = match.group(4)!;
    if (meridiem == 'pm' && hour < 12) hour += 12;
    if (meridiem == 'am' && hour == 12) hour = 0;
    final base = DateTime(
      order.createdAt.year,
      order.createdAt.month,
      order.createdAt.day,
    );
    final dayOffset = match.group(1) == 'today' ? 0 : 1;
    return base.add(Duration(days: dayOffset, hours: hour, minutes: minute));
  }

  String? _pickupCountdownLabel(ShopOrder order) {
    if (order.status == 'completed' || order.status == 'cancelled') {
      return null;
    }
    if (order.status == 'ready') return 'Ready for pickup now';
    final pickupAt = _pickupDateTime(order);
    if (pickupAt == null) return null;
    final remaining = pickupAt.difference(DateTime.now());
    if (remaining.isNegative) return 'Pickup time reached';
    final days = remaining.inDays;
    final hours = remaining.inHours % 24;
    final minutes = remaining.inMinutes % 60;
    if (days > 0) return 'Pickup in ${days}d ${hours}h';
    if (hours > 0) return 'Pickup in ${hours}h ${minutes}m';
    if (minutes > 0) return 'Pickup in ${minutes}m';
    return 'Pickup in under 1m';
  }

  Widget _orderItemRow(OrderItem item) {
    return Row(
      children: <Widget>[
        OrderItemThumb(item: item, size: 26),
        const SizedBox(width: 7),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                '${item.qty} x ${item.name}${item.unit.isEmpty ? '' : ' (${item.unit})'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                'Barcode: '
                '${internalBarcodeLabel(item.effectiveInternalBarcode)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: kMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _ordersPage() {
    // Orders are account-specific AND branch-specific: the live
    // listener queries orders where customerId == signed-in uid,
    // and this page shows only the selected branch, so a
    // Cobblebank order never shows under Delahey. Switching the
    // top branch selector updates this list immediately. Show
    // loading until the first snapshot instead of flashing empty.
    final branchOrders = store.branchOrders;
    final otherBranchOrders = store.orders.length - branchOrders.length;
    if (store.user != null &&
        !store.ordersFromFirestore &&
        store.orders.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            CircularProgressIndicator(color: kGreen),
            SizedBox(height: 12),
            Text('Loading your orders...',
                style: TextStyle(
                    color: kMuted, fontWeight: FontWeight.w700)),
          ],
        ),
      );
    }
    if (branchOrders.isEmpty) {
      return Column(
        children: <Widget>[
          Expanded(
            child: EmptyState(
            icon: Icons.receipt_long_outlined,
            title: 'No ${store.branch.name} ${labels.orders} yet',
            message: store.user == null
                ? 'Sign in to see your ${store.branch.name} '
                    'pickup orders here.'
                : otherBranchOrders > 0
                    ? 'You have $otherBranchOrders order(s) at the '
                        'other branch. Switch branch at the top to '
                        'see them. Only ${store.branch.name} orders '
                        'show here.'
                    : 'This account has no ${store.branch.name} '
                        'pickup orders yet. Orders placed with '
                        'another account will not appear here. Your '
                        'first ${store.branch.name} order will show '
                        'here live, with ${labels.reorder} in one tap.',
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 24),
            child: FilledButton.icon(
            onPressed: () => goTo(1),
            icon: const Icon(Icons.storefront_outlined),
              label: const Text('Start shopping'),
            ),
          ),
        ],
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: branchOrders.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final order = branchOrders[index];
        return Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                // Header: code + status + Reorder together at top.
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      'Pickup code ${order.pickupCode}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        color: kGreen,
                        fontSize: 16,
                      ),
                    ),
                    Chip(
                      label: Text(orderStatusLabel(order.status)),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize:
                          MaterialTapTargetSize.shrinkWrap,
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                      ),
                      onPressed: () {
                        final added = store.reorder(order);
                        goTo(2);
                        _snack(added == 0
                            ? 'Nothing from this order is available at '
                                '${store.branch.name} right now.'
                            : '$added item(s) added to ${store.branch.name} '
                                '${labels.cart}. Sold-out items were skipped.');
                      },
                      icon: const Icon(Icons.replay, size: 16),
                      label: Text(labels.reorder),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                // Status progress right under the header.
                OrderStatusTimeline(status: order.status),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, cardConstraints) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                // Big clock pickup time + countdown + big price.
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    const Icon(Icons.schedule,
                        size: 34, color: kGreen),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                            order.pickupTime,
                            maxLines: 1,
                            style: const TextStyle(
                              fontSize: 22,
                              height: 1.05,
                              fontWeight: FontWeight.w900,
                              color: kGreen,
                            ),
                            ),
                          ),
                          StreamBuilder<int>(
                            stream: Stream<int>.periodic(
                              const Duration(seconds: 30),
                              (tick) => tick,
                            ),
                            builder: (context, snapshot) {
                              final countdown =
                                  _pickupCountdownLabel(order);
                              if (countdown == null) {
                                return const SizedBox.shrink();
                              }
                              return Text(
                                countdown,
                                style: const TextStyle(
                                  color: Color(0xFFB45309),
                                  fontSize: 13,
                                  fontWeight: FontWeight.w900,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          money(order.total),
                          style: const TextStyle(
                            fontSize: 22,
                            height: 1.05,
                            fontWeight: FontWeight.w900,
                            color: kGreen,
                          ),
                        ),
                        Text(
                          '${order.itemCount} items',
                          style: const TextStyle(
                            color: kMuted,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${order.branchName} pickup - ${order.branchAddress}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: kMuted, fontSize: 12.5),
                ),
                Text(
                  'Payment: ${order.paymentMethod} - '
                  '${order.paymentStatusLabel}'
                  '${order.refundAmount > 0 ? ' - refund ${money(order.refundAmount)}' : ''}'
                  ' - ${labels.substitutionTitle}: '
                  '${labels.substitutionLabel(order.substitutionPreference)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: kGreen,
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 6),
                // Items: fixed-height area so the card never grows
                // with many items. Extra items scroll up/down
                // inside this area only (two columns on desktop,
                // one column on mobile).
                LayoutBuilder(
                  builder: (context, constraints) {
                    final twoColumns = constraints.maxWidth >= 520;
                    final rows = twoColumns
                        ? (order.items.length + 1) ~/ 2
                        : order.items.length;
                    final visibleRows = rows > 4 ? 4 : rows;
                    final areaHeight = visibleRows * 43.0;
                    final Widget itemsView = twoColumns
                        ? GridView.builder(
                            primary: false,
                            physics: const ClampingScrollPhysics(),
                            padding: const EdgeInsets.only(right: 8),
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: 14,
                              mainAxisSpacing: 5,
                              mainAxisExtent: 38,
                            ),
                            itemCount: order.items.length,
                            itemBuilder: (context, itemIndex) =>
                                _orderItemRow(order.items[itemIndex]),
                          )
                        : ListView.builder(
                            primary: false,
                            physics: const ClampingScrollPhysics(),
                            padding: const EdgeInsets.only(right: 8),
                            itemCount: order.items.length,
                            itemBuilder: (context, itemIndex) => Padding(
                              padding: const EdgeInsets.only(bottom: 5),
                              child: _orderItemRow(order.items[itemIndex]),
                            ),
                          );
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        SizedBox(
                          height: areaHeight,
                          child: Scrollbar(
                            thumbVisibility: rows > 4,
                            child: itemsView,
                          ),
                        ),
                        if (rows > 4)
                          const Padding(
                            padding: EdgeInsets.only(top: 2),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(Icons.unfold_more,
                                    size: 14, color: kMuted),
                                SizedBox(width: 2),
                                Text(
                                  'Scroll items up / down',
                                  style: TextStyle(
                                    color: kMuted,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        _pickupQrPanel(
                          order,
                          compact: cardConstraints.maxWidth < 560,
                        ),
                      ],
                    );
                  },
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
            ? (store.authRestoring
                ? 'Restoring your session...'
                : 'Guest customer')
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
                                : store.authRestoring
                                    ? 'Please wait - no need to sign in again'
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
            if (user != null && email.isNotEmpty) ...<Widget>[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      store.emailVerified
                          ? Icons.verified
                          : Icons.mark_email_unread_outlined,
                      size: 19,
                      color: store.emailVerified
                          ? const Color(0xFF166534)
                          : const Color(0xFFB45309),
                    ),
                    const SizedBox(width: 10),
                    const SizedBox(
                      width: 112,
                      child: Text('Email status',
                          style: TextStyle(
                              color: kMuted,
                              fontWeight: FontWeight.w700)),
                    ),
                    Expanded(
                      child: Text(
                        store.emailVerified
                            ? 'Verified'
                            : 'Not verified',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          color: store.emailVerified
                              ? const Color(0xFF166534)
                              : const Color(0xFFB45309),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (!store.emailVerified) ...<Widget>[
                const Padding(
                  padding: EdgeInsets.only(left: 29, bottom: 6),
                  child: Text(
                    'Open the verification email we sent and tap '
                    'the verify link. Cannot find it? Check '
                    'Spam / Junk and mark it Not spam.',
                    style: TextStyle(color: kMuted, fontSize: 12.5),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 29, bottom: 6),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: _verificationBusy
                            ? null
                            : () async {
                                setState(() {
                                  _verificationBusy = true;
                                  _verificationMessage = null;
                                });
                                final message = await store
                                    .resendEmailVerification();
                                if (!mounted) return;
                                setState(() {
                                  _verificationBusy = false;
                                  _verificationMessage = message;
                                });
                              },
                        icon: const Icon(Icons.send_outlined, size: 17),
                        label: Text(_verificationBusy
                            ? 'Please wait...'
                            : 'Resend verification'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _verificationBusy
                            ? null
                            : () async {
                                setState(() {
                                  _verificationBusy = true;
                                  _verificationMessage = null;
                                });
                                final message = await store
                                    .refreshEmailVerification();
                                if (!mounted) return;
                                setState(() {
                                  _verificationBusy = false;
                                  _verificationMessage = message;
                                });
                              },
                        icon: const Icon(Icons.refresh, size: 17),
                        label: const Text('I have verified'),
                      ),
                    ],
                  ),
                ),
              ],
              if (_verificationMessage != null)
                Padding(
                  padding: const EdgeInsets.only(left: 29, bottom: 6),
                  child: Text(
                    _verificationMessage!,
                    style: const TextStyle(
                      color: kGreen,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
            ],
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
        if (user == null && store.authRestoring)
          FilledButton.icon(
            onPressed: null,
            icon: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            label: Text('Restoring your session...'),
          )
        else if (user == null)
          FilledButton.icon(
            onPressed: () async {
              await Navigator.of(context).push<bool>(
                MaterialPageRoute<bool>(
                  builder: (_) => CustomerSignInPage(store: store, actions: _pushedChromeActions()),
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
              builder: (_) => WalletPage(store: store, actions: _pushedChromeActions()),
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

// ---------------------------------------------------------------------------
// Splash: scooter rider delivering groceries, exact Kisaan logo, premium
// green/gold. Tap or Skip to enter early; honours reduced-motion setting.
// ---------------------------------------------------------------------------

class SplashGate extends StatefulWidget {
  const SplashGate({super.key, required this.child});
  final Widget child;

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Timer? _timer;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final reduceMotion = MediaQuery.of(context).disableAnimations;
      if (reduceMotion) {
        _controller.value = 1;
        _timer = Timer(const Duration(milliseconds: 900), _finish);
      } else {
        _controller.forward();
        _timer = Timer(const Duration(milliseconds: 2800), _finish);
      }
    });
  }

  void _finish() {
    if (!mounted || _done) return;
    setState(() => _done = true);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_done) return widget.child;
    return Scaffold(
      body: GestureDetector(
        onTap: _finish,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF173D2A), Color(0xFF0F2B1D)],
            ),
          ),
          child: SafeArea(
            child: Stack(
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 22, vertical: 14),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFFBF2),
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(
                                  color: const Color(0xFFC9A227), width: 1.6),
                              boxShadow: const [
                                BoxShadow(
                                    color: Color(0x55000000),
                                    blurRadius: 24,
                                    offset: Offset(0, 10)),
                              ],
                            ),
                            child: Image.asset(
                              'assets/images/kisaan_logo.png',
                              height: 74,
                              fit: BoxFit.contain,
                            ),
                          ),
                          const SizedBox(height: 10),
                          AnimatedBuilder(
                            animation: _controller,
                            builder: (context, _) {
                              final t = _controller.value;
                              return LayoutBuilder(
                                builder: (context, constraints) {
                                  final w = constraints.maxWidth;
                                  final scale = (w / 400).clamp(0.62, 1.0);
                                  final vehicleW = 340 * scale;
                                  final travel =
                                      Curves.easeOutCubic.transform(t);
                                  final left = -370 * scale +
                                      travel *
                                          ((w - vehicleW) / 2 + 370 * scale);
                                  final bob = t < 0.92
                                      ? (t * 36 % 1 - 0.5).abs() * -3
                                      : 0.0;
                                  return SizedBox(
                                    height: 228,
                                    child: Stack(
                                      clipBehavior: Clip.none,
                                      children: [
                                        Positioned.fill(
                                          child: CustomPaint(
                                            painter: _VehicleBackdropPainter(t),
                                          ),
                                        ),
                                        Positioned(
                                          left: left,
                                          bottom: 8 + bob,
                                          child: Transform.scale(
                                            scale: scale,
                                            alignment: Alignment.bottomLeft,
                                            child: SizedBox(
                                              width: 340,
                                              height: 210,
                                              child: Stack(
                                                children: [
                                                  Positioned.fill(
                                                    child: CustomPaint(
                                                      painter:
                                                          _Vehicle3DPainter(t),
                                                    ),
                                                  ),
                                                  // Exact company logo on
                                                  // the vehicle cargo side.
                                                  Positioned(
                                                    left: 42,
                                                    top: 58,
                                                    width: 126,
                                                    height: 62,
                                                    child: Transform(
                                                      transform: Matrix4.identity()
                                                        ..setEntry(3, 2, 0.0012)
                                                        ..rotateY(-0.10)
                                                        ..setEntry(1, 0, -0.035),
                                                      alignment: Alignment.center,
                                                      child: Container(
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                                horizontal: 7,
                                                                vertical: 5),
                                                        decoration: BoxDecoration(
                                                          color: const Color(
                                                              0xFFFFFBF2),
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(10),
                                                          border: Border.all(
                                                              color: const Color(
                                                                  0xFFC9A227),
                                                              width: 1.4),
                                                          boxShadow: const [
                                                            BoxShadow(
                                                                color: Color(
                                                                    0x33000000),
                                                                blurRadius: 7,
                                                                offset:
                                                                    Offset(3, 4)),
                                                          ],
                                                        ),
                                                        child: Image.asset(
                                                          'assets/images/kisaan_logo.png',
                                                          fit: BoxFit.contain,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                          const Text(
                            'Fresh groceries, on the way',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Color(0xFFFFFBF2),
                              fontSize: 21,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.2,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Cobblebank  •  Delahey  •  Pickup',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Color(0xFFC9A227),
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.1,
                            ),
                          ),
                          const SizedBox(height: 22),
                          SizedBox(
                            width: 150,
                            child: AnimatedBuilder(
                              animation: _controller,
                              builder: (context, _) =>
                                  LinearProgressIndicator(
                                value: _controller.value,
                                minHeight: 4,
                                backgroundColor: const Color(0x33FFFFFF),
                                valueColor: const AlwaysStoppedAnimation(
                                    Color(0xFFC9A227)),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 18,
                  bottom: 16,
                  child: TextButton(
                    onPressed: _finish,
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFFFFFBF2),
                      side: const BorderSide(color: Color(0x66C9A227)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999)),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 8),
                    ),
                    child: const Text('Skip',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VehicleBackdropPainter extends CustomPainter {
  _VehicleBackdropPainter(this.t);
  final double t;
  static const _gold = Color(0xFFC9A227);
  static const _cream = Color(0xFFFFFBF2);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final roadY = size.height - 24;
    canvas.drawCircle(Offset(w * 0.84, 38), 42,
        Paint()..color = _gold.withValues(alpha: 0.16));
    canvas.drawCircle(Offset(w * 0.84, 38), 25,
        Paint()..color = _gold.withValues(alpha: 0.9));
    final shop = Paint()..color = _cream.withValues(alpha: 0.13);
    for (var i = 0; i < 4; i++) {
      final x = 10.0 + i * (w - 20) / 4;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x, roadY - 82, (w - 56) / 4, 82),
            const Radius.circular(9)),
        shop,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x - 3, roadY - 90, (w - 56) / 4 + 6, 14),
            const Radius.circular(7)),
        Paint()..color = _gold.withValues(alpha: 0.35),
      );
    }
    // Perspective road.
    final road = Path()
      ..moveTo(0, roadY)
      ..lineTo(w, roadY - 8)
      ..lineTo(w, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(road, Paint()..color = _cream.withValues(alpha: 0.16));
    final dash = Paint()
      ..color = _gold
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    final offset = (t * 300) % 58;
    for (var x = -58.0 + offset; x < w; x += 58) {
      canvas.drawLine(
          Offset(x, roadY + 10), Offset(x + 30, roadY + 9), dash);
    }
  }

  @override
  bool shouldRepaint(_VehicleBackdropPainter old) => old.t != t;
}

class _Vehicle3DPainter extends CustomPainter {
  _Vehicle3DPainter(this.t);
  final double t;
  static const _green = Color(0xFF2E7D52);
  static const _midGreen = Color(0xFF1E5B3B);
  static const _darkGreen = Color(0xFF123524);
  static const _gold = Color(0xFFC9A227);
  static const _cream = Color(0xFFFFFBF2);
  static const _glass = Color(0xFFBFE3E8);

  Path _poly(List<Offset> pts) {
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final p in pts.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Soft ground shadow gives the vehicle lift/depth.
    canvas.drawOval(
      const Rect.fromLTWH(18, 178, 304, 24),
      Paint()
        ..color = const Color(0x66000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );

    // Motion lines while travelling.
    if (t > 0.06 && t < 0.9) {
      final line = Paint()
        ..color = _cream.withValues(alpha: 0.5)
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round;
      for (var i = 0; i < 3; i++) {
        final y = 72.0 + i * 28;
        final shift = t * 120 % 24;
        canvas.drawLine(Offset(-34 - shift, y), Offset(2 - shift, y), line);
      }
    }

    // Cargo box: top face (lighter), rear depth face, then side face.
    final cargoTop = _poly(const [
      Offset(28, 48), Offset(58, 26), Offset(218, 26), Offset(190, 48),
    ]);
    canvas.drawPath(cargoTop, Paint()..color = const Color(0xFF57A773));
    final cargoRear = _poly(const [
      Offset(28, 48), Offset(58, 26), Offset(58, 126), Offset(28, 148),
    ]);
    canvas.drawPath(cargoRear, Paint()..color = _darkGreen);
    final cargoSide = RRect.fromRectAndCorners(
      const Rect.fromLTWH(28, 48, 162, 100),
      topRight: const Radius.circular(8),
      bottomRight: const Radius.circular(6),
    );
    final sidePaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF3E9163), _midGreen],
      ).createShader(const Rect.fromLTWH(28, 48, 162, 100));
    canvas.drawRRect(cargoSide, sidePaint);
    // Gold edge highlights for a bevelled 3D look.
    final edge = Paint()
      ..color = _gold
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(28, 48), const Offset(190, 48), edge);
    canvas.drawLine(const Offset(28, 148), const Offset(190, 148), edge);
    canvas.drawLine(const Offset(190, 48), const Offset(218, 26), edge);
    // Small grocery crate on roof.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(76, 8, 58, 24), const Radius.circular(6)),
      Paint()..color = _gold,
    );
    canvas.drawCircle(const Offset(92, 10), 11,
        Paint()..color = const Color(0xFF66BB6A));
    canvas.drawCircle(const Offset(114, 8), 10,
        Paint()..color = const Color(0xFFFF7043));
    canvas.drawCircle(const Offset(128, 12), 9,
        Paint()..color = const Color(0xFF81C784));

    // Cab: side, sloped front and roof depth.
    final cabRoof = _poly(const [
      Offset(190, 76), Offset(214, 54), Offset(258, 54), Offset(240, 76),
    ]);
    canvas.drawPath(cabRoof, Paint()..color = const Color(0xFF57A773));
    final cabSide = _poly(const [
      Offset(190, 76), Offset(240, 76), Offset(282, 112),
      Offset(306, 122), Offset(306, 148), Offset(190, 148),
    ]);
    final cabPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [_green, _darkGreen],
      ).createShader(const Rect.fromLTWH(190, 76, 116, 72));
    canvas.drawPath(cabSide, cabPaint);
    // Front face depth.
    final cabFront = _poly(const [
      Offset(282, 112), Offset(306, 122), Offset(306, 148), Offset(282, 140),
    ]);
    canvas.drawPath(cabFront, Paint()..color = _darkGreen);
    // Windshield with diagonal glass shine.
    final windshield = _poly(const [
      Offset(202, 84), Offset(236, 84), Offset(266, 110), Offset(202, 110),
    ]);
    canvas.drawPath(windshield, Paint()..color = _glass);
    canvas.drawLine(
      const Offset(216, 108),
      const Offset(240, 86),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.75)
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round,
    );
    // Door outline, handle, grille and headlight.
    final door = Paint()
      ..color = _cream.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(198, 82, 62, 60), const Radius.circular(7)),
      door,
    );
    canvas.drawLine(const Offset(238, 120), const Offset(252, 120),
        Paint()
          ..color = _gold
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(284, 126, 18, 14), const Radius.circular(4)),
      Paint()..color = const Color(0xFFFFE9A8),
    );
    canvas.drawCircle(const Offset(300, 133), 18,
        Paint()..color = const Color(0xFFFFE9A8).withValues(alpha: 0.22));

    // Wheel arches.
    for (final x in [76.0, 248.0]) {
      canvas.drawCircle(Offset(x, 150), 31, Paint()..color = _darkGreen);
    }
    void wheel(Offset c) {
      canvas.drawOval(
        Rect.fromCenter(center: c, width: 52, height: 56),
        Paint()..color = const Color(0xFF0B1D14),
      );
      canvas.drawOval(
        Rect.fromCenter(center: c, width: 38, height: 42),
        Paint()
          ..color = _cream
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
      final spoke = Paint()
        ..color = _gold
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round;
      final spin = t * 24;
      for (var i = 0; i < 3; i++) {
        final a = spin + i * 2.094;
        canvas.drawLine(
          c,
          c + Offset(16 * math.cos(a), 18 * math.sin(a)),
          spoke,
        );
      }
      canvas.drawCircle(c, 6, Paint()..color = _gold);
    }

    wheel(const Offset(76, 154));
    wheel(const Offset(248, 154));
  }

  @override
  bool shouldRepaint(_Vehicle3DPainter old) => old.t != t;
}
