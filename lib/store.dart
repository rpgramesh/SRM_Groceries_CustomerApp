// Customer app state. Runs in sample/local mode until Kisaan Foods Firebase
// is configured (see firebase_options.dart), then reads products/offers/
// settings from Firestore and writes orders to the shared orders collection.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_options.dart';
import 'models.dart';
import 'payment_config.dart';
import 'sample_data.dart';
import 'smart_features.dart';

class CustomerStore extends ChangeNotifier {
  CustomerStore() {
    if (!kFirebaseConfigured) {
      products = sampleProducts();
      offers = sampleOffers();
    }
    _restoreBranchAndCart();
    _loadLocalOrders();
    _loadLocalLoyalty();
    _loadSmartPrefs();
    _restoreGuestMode();
    if (kFirebaseConfigured) {
      _startFirestore();
    }
  }

  List<Product> products = <Product>[];
  List<Offer> offers = <Offer>[];

  /// Built-in defaults merged with live Firestore `categories`.
  List<ShopCategory> categories = defaultShopCategories();
  bool categoriesFromFirestore = false;
  String? categoriesError;

  List<ShopCategory> get activeCategories =>
      categories.where((category) => category.isActive).toList();

  /// Active category names for Customer chips. A product category with
  /// no category document yet is still shown so products never become
  /// unreachable; a known disabled category stays hidden (its products
  /// still appear under All and in search).
  List<String> get activeCategoryNames =>
      categoryNamesFromCategoriesAndProducts(
        categories,
        products,
        branchId: selectedBranchId,
      );

  String categoryEmojiFor(String name) {
    for (final category in categories) {
      if (normalizeCategoryName(category.name) ==
          normalizeCategoryName(name)) {
        return categoryIconEmoji(name, category.emoji);
      }
    }
    return categoryIconEmoji(name);
  }


  /// Per-branch settings: store_settings/cobblebank and
  /// store_settings/delahey in Firestore.
  Map<String, StoreSettings> settingsByBranch = defaultBranchSettings();

  /// Selected pickup branch, saved on this device. Default Cobblebank.
  String selectedBranchId = kDefaultBranchId;

  Branch get branch => branchById(selectedBranchId);

  StoreSettings get settings =>
      settingsByBranch[selectedBranchId] ??
      StoreSettings.forBranch(selectedBranchId);

  /// Live offers only. Pricing, cart savings and barcode scan use
  /// this list, so a scheduled offer never discounts early.
  List<Offer> get visibleOffers =>
      offers.where((offer) => offer.activeAt(selectedBranchId)).toList();

  /// Home display: live offers only. Future offers stay hidden
  /// until they start, so no start time is shown to customers.
  List<Offer> get displayOffers => visibleOffers;

  /// Best live offer price for a product at the selected branch.
  /// Offer price/discount comes from Admin-selected offer products;
  /// regular product price is never changed in Firestore.
  Offer? bestOfferForProduct(Product product) {
    Offer? best;
    var bestPrice = product.price;
    for (final offer in visibleOffers) {
      final price = offer.priceForProduct(product);
      if (price != null && price < bestPrice) {
        best = offer;
        bestPrice = price;
      }
    }
    return best;
  }

  double effectivePrice(Product product) =>
      bestOfferForProduct(product)?.priceForProduct(product) ?? product.price;

  double get regularCartTotal {
    var total = 0.0;
    cart.forEach((id, qty) {
      final product = productById(id);
      if (product != null) total += product.price * qty;
    });
    return total;
  }

  double get offerDiscount {
    final saving = regularCartTotal - cartTotal;
    return saving > 0 ? saving : 0;
  }

  List<String> get appliedOfferTitles {
    final titles = <String>{};
    cart.forEach((id, qty) {
      final product = productById(id);
      if (product == null || qty <= 0) return;
      final offer = bestOfferForProduct(product);
      if (offer != null) titles.add(offer.title);
    });
    return titles.toList();
  }

  /// Switch pickup branch. Each branch keeps its own saved cart on
  /// this device, so switching never mixes a Cobblebank order with a
  /// Delahey order and switching back restores that branch's items.
  Future<void> setBranch(String branchId) async {
    final nextBranchId = branchById(branchId).id;
    if (nextBranchId == selectedBranchId) return;
    await _saveCart();
    selectedBranchId = nextBranchId;
    cart.clear();
    selectedRedeemPoints = 0;
    appliedPromo = null;
    appliedGiftCard = null;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('kisaan_selected_branch', selectedBranchId);
    } catch (_) {
      // Branch choice still applies for this session.
    }
    await _loadCartForCurrentOwner();
  }

  Future<void> _restoreBranchAndCart() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString('kisaan_selected_branch');
      if (saved != null && kAllBranchIds.contains(saved)) {
        selectedBranchId = saved;
      }
    } catch (_) {
      // Keep the Cobblebank default.
    }
    // Firebase may already have restored the signed-in customer.
    // The auth listener also activates the uid cart (merging any
    // guest cart) when the session arrives after this load.
    final currentUser = user;
    if (currentUser != null) {
      await _activateCartOwner(currentUser.uid, mergeGuestCart: true);
    } else {
      await _loadCartForCurrentOwner();
    }
    notifyListeners();
  }

  final Map<String, int> cart = <String, int>{};

  /// Cart persistence is scoped to both the customer and pickup
  /// branch: guest carts merge into the signed-in customer's cart,
  /// while Cobblebank and Delahey carts stay separate. Quantities
  /// and product ids are stored; prices are recalculated from the
  /// live product/offer data after restore, so an active Admin
  /// offer price applies again and an ended offer cannot leave a
  /// stale discount in the cart.
  String _cartOwnerId = 'guest';
  int _cartLoadGeneration = 0;
  String? _loadedCartKey;
  bool _signingOut = false;

  String _cartKey(String ownerId, String branchId) {
    final safeOwner = ownerId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return 'kisaan_cart_v1_${safeOwner}_$branchId';
  }

  Future<void> _saveCart() async {
    final ownerId = _cartOwnerId;
    final branchId = selectedBranchId;
    final snapshot = Map<String, int>.from(cart);
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _cartKey(ownerId, branchId);
      if (snapshot.isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, encodePersistedCart(snapshot));
      }
    } catch (_) {
      // The in-memory cart still applies for this session.
    }
  }

  void _persistCart() {
    unawaited(_saveCart());
  }

  Future<Map<String, int>> _readSavedCart(
      SharedPreferences prefs, String ownerId, String branchId) async {
    return decodePersistedCart(
        prefs.getString(_cartKey(ownerId, branchId)));
  }

  Future<void> _loadCartForCurrentOwner() async {
    final ownerId = _cartOwnerId;
    final branchId = selectedBranchId;
    final loadKey = _cartKey(ownerId, branchId);
    if (_loadedCartKey == loadKey) return;
    final generation = ++_cartLoadGeneration;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = await _readSavedCart(prefs, ownerId, branchId);
      if (ownerId != 'guest') {
        // A guest cart saved for another branch merges when that
        // branch is first opened after sign-in.
        final guest = await _readSavedCart(prefs, 'guest', branchId);
        guest.forEach((id, qty) {
          saved[id] = (saved[id] ?? 0) + qty;
        });
        if (guest.isNotEmpty) {
          await prefs.remove(_cartKey('guest', branchId));
        }
      }
      if (generation != _cartLoadGeneration ||
          ownerId != _cartOwnerId ||
          branchId != selectedBranchId) {
        return;
      }
      cart
        ..clear()
        ..addAll(saved);
      _loadedCartKey = loadKey;
      _reconcileCartWithProducts(save: true);
      if (ownerId != 'guest') await _saveCart();
      notifyListeners();
    } catch (_) {
      // Keep the current in-memory cart if local storage fails.
    }
  }

  /// Move from the guest cart to a signed-in customer's cart.
  /// Guest items are merged (quantities added) into the customer's
  /// saved cart for the same branch, then the guest copy is removed
  /// so the same items cannot merge twice on the next sign-in.
  Future<void> _activateCartOwner(String ownerId,
      {bool mergeGuestCart = false}) async {
    if (_cartOwnerId == ownerId) {
      await _loadCartForCurrentOwner();
      return;
    }
    final previousOwnerId = _cartOwnerId;
    final branchId = selectedBranchId;
    final guestSnapshot = previousOwnerId == 'guest'
        ? Map<String, int>.from(cart)
        : <String, int>{};
    await _saveCart();
    _cartOwnerId = ownerId;
    final generation = ++_cartLoadGeneration;
    try {
      final prefs = await SharedPreferences.getInstance();
      final merged = await _readSavedCart(prefs, ownerId, branchId);
      if (mergeGuestCart && previousOwnerId == 'guest') {
        final savedGuest = await _readSavedCart(prefs, 'guest', branchId);
        final guestIds = <String>{
          ...savedGuest.keys,
          ...guestSnapshot.keys,
        };
        for (final id in guestIds) {
          // guestSnapshot is the live copy of savedGuest once it has
          // loaded; use the larger quantity instead of adding both
          // copies of the same guest cart.
          final savedQty = savedGuest[id] ?? 0;
          final liveQty = guestSnapshot[id] ?? 0;
          final qtyToMerge = savedQty > liveQty ? savedQty : liveQty;
          merged[id] = (merged[id] ?? 0) + qtyToMerge;
        }
        await prefs.remove(_cartKey('guest', branchId));
      }
      if (generation != _cartLoadGeneration ||
          ownerId != _cartOwnerId ||
          branchId != selectedBranchId) {
        return;
      }
      cart
        ..clear()
        ..addAll(merged);
      _loadedCartKey = _cartKey(ownerId, branchId);
      _reconcileCartWithProducts(save: false);
      await _saveCart();
      notifyListeners();
    } catch (_) {
      if (generation == _cartLoadGeneration && ownerId == _cartOwnerId) {
        cart
          ..clear()
          ..addAll(guestSnapshot);
        notifyListeners();
      }
    }
  }

  /// After products load, cap restored quantities at branch stock
  /// and drop products that no longer exist or are unavailable at
  /// this branch. An empty/transient product list never wipes a
  /// restored cart before Firestore has delivered the catalog.
  void _reconcileCartWithProducts({required bool save}) {
    if (products.isEmpty || cart.isEmpty) return;
    var changed = false;
    for (final id in cart.keys.toList()) {
      final product = productById(id);
      if (product == null || !product.availableAt(selectedBranchId)) {
        cart.remove(id);
        changed = true;
        continue;
      }
      final stock = product.stockAt(selectedBranchId);
      if (stock <= 0) {
        cart.remove(id);
        changed = true;
      } else if ((cart[id] ?? 0) > stock) {
        cart[id] = stock;
        changed = true;
      }
    }
    if (changed && save) _persistCart();
  }
  List<ShopOrder> orders = <ShopOrder>[];

  /// Orders for the currently selected pickup branch only. A
  /// Cobblebank order must never show while Delahey is selected
  /// (and vice versa); switching branch rebuilds Orders + badge.
  List<ShopOrder> get branchOrders => orders
      .where((order) => order.branchId == selectedBranchId)
      .toList();

  int get activeBranchOrderCount => branchOrders
      .where((order) =>
          order.status != 'completed' && order.status != 'cancelled')
      .length;

  // ---- Smart features (v27) ----
  // Favourites / recently viewed / language / substitution preference
  // persist on this device (SharedPreferences) and, when signed in,
  // merge with customers/{uid} so they follow the customer.
  Set<String> favouriteIds = <String>{};
  List<String> recentlyViewedIds = <String>[];
  String languageCode = 'en';
  String substitutionPreference = 'allow_similar';

  /// Local back-in-stock keys 'productId|branchId' (guest/sample, or
  /// cloud write failed). Signed-in requests also go to Firestore
  /// back_in_stock_requests; see [requestBackInStock].
  Set<String> backInStockLocal = <String>{};

  /// Cloud request status by 'productId|branchId':
  /// waiting | notified | completed.
  Map<String, String> backInStockStatus = <String, String>{};
  Map<String, String> backInStockRequestIds = <String, String>{};

  /// Guest/local alerts generated when a requested product returns.
  /// Signed-in customers receive Admin-created targeted alerts in
  /// customer_notifications instead.
  List<AppNotification> localBackInStockNotifications =
      <AppNotification>[];

  /// Public Admin notifications are shared documents, so read state
  /// must be per customer/device, never written back to the shared
  /// notification document.
  Set<String> readNotificationIds = <String>{};

  AppLabels get labels => AppLabels.of(languageCode);
  bool isFavourite(String productId) => favouriteIds.contains(productId);
  String _backInStockKey(String productId, String branchId) =>
      '$productId|$branchId';
  bool isBackInStockRequested(Product product) {
    final key = _backInStockKey(product.id, selectedBranchId);
    final status = backInStockStatus[key];
    return status == 'waiting' ||
        status == 'pending' ||
        status == 'notified' ||
        backInStockLocal.contains(key);
  }

  /// Requested item has stock again at the selected branch. The
  /// product card switches to Back in stock / Order now until the
  /// customer orders it (then the request is completed/cleared).
  bool isBackInStockReady(Product product) =>
      isBackInStockRequested(product) &&
      !product.soldOutAt(selectedBranchId) &&
      product.stockAt(selectedBranchId) > 0;

  List<Product> get favouriteProducts => favouriteIds
      .map(productById)
      .whereType<Product>()
      .where((product) => product.availableAt(selectedBranchId))
      .toList();

  List<Product> get recentlyViewedProducts => recentlyViewedIds
      .map(productById)
      .whereType<Product>()
      .where((product) => product.availableAt(selectedBranchId))
      .toList();

  Future<void> _loadSmartPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      favouriteIds =
          (prefs.getStringList('kisaan_favourites') ?? <String>[]).toSet();
      recentlyViewedIds =
          prefs.getStringList('kisaan_recently_viewed') ?? <String>[];
      languageCode =
          languageByCode(prefs.getString('kisaan_language')).code;
      substitutionPreference = normalizeSubstitutionPreference(
          prefs.getString('kisaan_substitution_preference'));
      backInStockLocal =
          (prefs.getStringList('kisaan_back_in_stock') ?? <String>[]).toSet();
      readNotificationIds =
          (prefs.getStringList('kisaan_read_notifications') ?? <String>[])
              .toSet();
      for (final item in notifications) {
        if (readNotificationIds.contains(item.id)) item.isRead = true;
      }
      _refreshLocalBackInStockNotifications();
      notifyListeners();
    } catch (_) {
      // Defaults stay if local preferences cannot be read.
    }
  }

  Future<void> _saveSmartPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
          'kisaan_favourites', favouriteIds.toList());
      await prefs.setStringList(
          'kisaan_recently_viewed', recentlyViewedIds);
      await prefs.setString('kisaan_language', languageCode);
      await prefs.setString(
          'kisaan_substitution_preference', substitutionPreference);
      await prefs.setStringList(
          'kisaan_back_in_stock', backInStockLocal.toList());
      await prefs.setStringList(
          'kisaan_read_notifications', readNotificationIds.toList());
    } catch (_) {
      // In-memory values still apply for this session.
    }
  }

  /// Best-effort merge into customers/{uid}; never blocks the UI.
  Future<void> _saveSmartPrefsToCloud() async {
    final currentUser = user;
    if (!kFirebaseConfigured || currentUser == null) return;
    try {
      await FirebaseFirestore.instance
          .collection('customers')
          .doc(currentUser.uid)
          .set(<String, dynamic>{
        'favouriteProductIds': favouriteIds.toList(),
        'preferredLanguage': languageCode,
        'substitutionPreference': substitutionPreference,
        'updatedAt': DateTime.now().toIso8601String(),
      }, SetOptions(merge: true));
    } catch (_) {
      // Local copy is already saved; cloud merge retries next change.
    }
  }

  /// On sign-in: union local + cloud favourites (nothing is lost),
  /// cloud language/substitution win only when present.
  Future<void> _loadCustomerSmartPrefs() async {
    final currentUser = user;
    if (!kFirebaseConfigured || currentUser == null) return;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('customers')
          .doc(currentUser.uid)
          .get();
      final data = doc.data();
      if (data != null) {
        final cloudFavourites = data['favouriteProductIds'];
        if (cloudFavourites is List) {
          favouriteIds = <String>{
            ...favouriteIds,
            ...cloudFavourites.map((value) => value.toString()),
          };
        }
        if (data['preferredLanguage'] != null) {
          languageCode =
              languageByCode(data['preferredLanguage'].toString()).code;
        }
        if (data['substitutionPreference'] != null) {
          substitutionPreference = normalizeSubstitutionPreference(
              data['substitutionPreference'].toString());
        }
      }
      await _saveSmartPrefs();
      await _saveSmartPrefsToCloud();
      notifyListeners();
    } catch (_) {
      // Local preferences keep working without the cloud merge.
    }
  }

  Future<void> toggleFavourite(Product product) async {
    if (!favouriteIds.remove(product.id)) favouriteIds.add(product.id);
    notifyListeners();
    await _saveSmartPrefs();
    await _saveSmartPrefsToCloud();
  }

  void recordViewed(Product product) {
    recentlyViewedIds = <String>[
      product.id,
      ...recentlyViewedIds.where((id) => id != product.id),
    ].take(12).toList();
    notifyListeners();
    _saveSmartPrefs();
  }

  Future<void> setLanguage(String code) async {
    languageCode = languageByCode(code).code;
    notifyListeners();
    await _saveSmartPrefs();
    await _saveSmartPrefsToCloud();
  }

  Future<void> setSubstitutionPreference(String value) async {
    substitutionPreference = normalizeSubstitutionPreference(value);
    notifyListeners();
    await _saveSmartPrefs();
    await _saveSmartPrefsToCloud();
  }

  /// Notify-me for a sold-out product at the selected branch.
  /// Signed in + Firebase: writes back_in_stock_requests/{uid_product_branch}
  /// {productId, productName, branchId, customerId, email,
  ///  status: 'waiting', createdAt}. Admin stock rising from 0 then
  /// creates a targeted customer_notifications alert automatically.
  /// Guest requests stay on this device and alert in-app here.
  Future<String> requestBackInStock(Product product) async {
    if (!product.soldOutAt(selectedBranchId) &&
        product.stockAt(selectedBranchId) > 0) {
      return '${product.name} is already in stock at ${branch.name}. '
          'Tap Order now to add it to your cart.';
    }
    final key = _backInStockKey(product.id, selectedBranchId);
    backInStockLocal.add(key);
    backInStockStatus[key] = 'waiting';
    notifyListeners();
    await _saveSmartPrefs();
    final currentUser = user;
    if (!kFirebaseConfigured || currentUser == null) {
      return 'Requested. We will show a Back in stock alert in this '
          'app when ${product.name} returns at ${branch.name}. '
          'Sign in for an account notification.';
    }
    final safeId = '${currentUser.uid}_${product.id}_$selectedBranchId'
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    backInStockRequestIds[key] = safeId;
    try {
      await FirebaseFirestore.instance
          .collection('back_in_stock_requests')
          .doc(safeId)
          .set(<String, dynamic>{
        'productId': product.id,
        'productName': product.name,
        'branchId': selectedBranchId,
        'customerId': currentUser.uid,
        'email': currentUser.email ?? '',
        'status': 'waiting',
        'createdAt': DateTime.now().toUtc().toIso8601String(),
        'notifiedAt': null,
        'notificationId': '',
        'stockAtNotification': 0,
        'completedAt': null,
        'completedOrderId': '',
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      }, SetOptions(merge: true));
      return 'Requested. We will notify you in the app when '
          '${product.name} is back at ${branch.name}.';
    } catch (error) {
      return 'Saved on this device. Cloud request failed '
          '(check connection / updated Firestore rules): $error';
    }
  }

  void _refreshLocalBackInStockNotifications() {
    final generated = <AppNotification>[];
    for (final key in backInStockLocal) {
      final parts = key.split('|');
      if (parts.length != 2) continue;
      final product = productById(parts[0]);
      if (product == null || product.stockAt(parts[1]) <= 0) continue;
      if (backInStockStatus[key] == 'completed') continue;
      generated.add(AppNotification(
        id: 'local-back-in-stock-${key.replaceAll('|', '-')}',
        title: 'Back in stock: ${product.name}',
        body: '${product.name} is back in stock at '
            '${branchById(parts[1]).name} '
            '(${product.stockAt(parts[1])} available). '
            'Order now before it sells out again.',
        branchId: parts[1],
        type: 'back_in_stock',
        productId: product.id,
        productName: product.name,
      ));
    }
    localBackInStockNotifications = generated;
  }

  Future<void> markCustomerNotificationRead(
      AppNotification notification) async {
    if (!notification.isRead || !readNotificationIds.contains(notification.id)) {
      notification.isRead = true;
      readNotificationIds.add(notification.id);
      notifyListeners();
      await _saveSmartPrefs();
    }
    if (!kFirebaseConfigured ||
        user == null ||
        notification.customerId.isEmpty) {
      return;
    }
    try {
      await FirebaseFirestore.instance
          .collection('customer_notifications')
          .doc(notification.id)
          .set(<String, dynamic>{
        'isRead': true,
        'readAt': DateTime.now().toUtc().toIso8601String(),
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      }, SetOptions(merge: true));
    } catch (_) {
      // Local read state still applies; cloud retries next change.
    }
  }

  /// After a successful order, complete/clear requests for ordered
  /// items at that branch and mark their alerts read.
  Future<void> _completeBackInStockForOrder(ShopOrder order) async {
    final keys = <String>{
      for (final item in order.items)
        _backInStockKey(item.productId, order.branchId),
    };
    var changed = false;
    for (final key in keys) {
      if (backInStockLocal.remove(key)) changed = true;
      if (backInStockStatus[key] == 'waiting' ||
          backInStockStatus[key] == 'pending' ||
          backInStockStatus[key] == 'notified') {
        backInStockStatus[key] = 'completed';
        changed = true;
      }
    }
    for (final notification in customerNotifications) {
      if (notification.isBackInStock &&
          notification.branchId == order.branchId &&
          order.items.any((item) => item.productId == notification.productId)) {
        notification.isRead = true;
        changed = true;
      }
    }
    _refreshLocalBackInStockNotifications();
    if (changed) {
      notifyListeners();
      await _saveSmartPrefs();
    }
    if (!kFirebaseConfigured || user == null) return;
    try {
      final db = FirebaseFirestore.instance;
      final batch = db.batch();
      var writes = 0;
      for (final item in order.items) {
        final key = _backInStockKey(item.productId, order.branchId);
        final requestId = backInStockRequestIds[key];
        if (requestId == null || requestId.isEmpty) continue;
        batch.set(
          db.collection('back_in_stock_requests').doc(requestId),
          <String, dynamic>{
            'status': 'completed',
            'completedAt': DateTime.now().toUtc().toIso8601String(),
            'completedOrderId': order.id,
            'updatedAt': DateTime.now().toUtc().toIso8601String(),
          },
          SetOptions(merge: true),
        );
        writes++;
      }
      for (final notification in customerNotifications) {
        if (notification.isBackInStock &&
            notification.branchId == order.branchId &&
            order.items
                .any((item) => item.productId == notification.productId)) {
          batch.set(
            db.collection('customer_notifications').doc(notification.id),
            <String, dynamic>{
              'isRead': true,
              'readAt': DateTime.now().toUtc().toIso8601String(),
              'updatedAt': DateTime.now().toUtc().toIso8601String(),
            },
            SetOptions(merge: true),
          );
          writes++;
        }
      }
      if (writes > 0) await batch.commit();
    } catch (error) {
      lastError = 'Order placed, but the back-in-stock request '
          'could not be cleared in Firestore. Publish the updated '
          'firestore.rules in groceriesapps. $error';
      notifyListeners();
    }
  }

  // ---- Loyalty points (v5) ----
  LoyaltySettings loyaltySettings = LoyaltySettings();

  /// Current member account. Sample/local mode starts with the labelled
  /// sample Silver member so redeem/history can be checked; with
  /// Firebase it is replaced by loyalty_accounts/{uid} after sign-in.
  LoyaltyAccount? loyaltyAccount =
      kFirebaseConfigured ? null : sampleLoyaltyAccounts().first;
  List<LoyaltyTransaction> loyaltyTransactions = kFirebaseConfigured
      ? <LoyaltyTransaction>[]
      : sampleLoyaltyTransactions()
          .where((tx) => tx.customerId == 'sample-member-1')
          .toList();

  /// Points the customer chose to redeem on this cart, in whole
  /// redeem blocks (200 points = A$10 by default).
  int selectedRedeemPoints = 0;

  int get loyaltyBalance => loyaltyAccount?.pointsBalance ?? 0;

  bool get canUseLoyalty =>
      loyaltySettings.isEnabled &&
      loyaltyAccount != null &&
      (!kFirebaseConfigured || user != null);

  int get maxRedeemPoints => canUseLoyalty
      ? loyaltySettings.maxRedeemPoints(
          balance: loyaltyBalance, cartTotal: cartTotal)
      : 0;

  /// Selected redeem points clamped to what this cart/balance allows,
  /// so shrinking the cart can never over-redeem.
  int get effectiveRedeemPoints {
    final maxPoints = maxRedeemPoints;
    if (selectedRedeemPoints > maxPoints) return maxPoints;
    return selectedRedeemPoints;
  }

  double get loyaltyDiscount =>
      loyaltySettings.discountForPoints(effectiveRedeemPoints);

  double get payableTotal {
    final total = cartTotal - promoDiscount - loyaltyDiscount - giftCardDiscount;
    return total < 0 ? 0 : total;
  }

  /// Points this order will earn once Admin completes the pickup.
  int get pointsToEarn => canUseLoyalty
      ? loyaltySettings.pointsForAmount(payableTotal)
      : 0;

  void setRedeemPoints(int points) {
    final block = loyaltySettings.redeemPoints;
    var next = points;
    if (block > 0) next = (next ~/ block) * block;
    if (next < 0) next = 0;
    if (next > 0 && next < loyaltySettings.minimumRedeemPoints) next = 0;
    selectedRedeemPoints = next;
    notifyListeners();
  }

  void useMaxRedeemPoints() => setRedeemPoints(maxRedeemPoints);

  // ---- Parity v26: gift cards, promo, referral, notifications, reviews ----
  List<GiftCard> giftCards = <GiftCard>[];
  // Firebase mode starts empty: Admin Firestore promo_codes is the
  // only source of truth, so a disabled/new Admin promo syncs live
  // and hardcoded defaults can never mask it. Defaults are sample
  // mode only (no Firebase configured).
  List<PromoCode> promoCodes = kFirebaseConfigured
      ? <PromoCode>[]
      : <PromoCode>[
          PromoCode(code:'KISAAN10',title:'10% off groceries',percentOff:10,minimumSpend:30),
          PromoCode(code:'WELCOME5',title:'A\$5 off first pickup',amountOff:5,minimumSpend:25),
        ];
  bool promoCodesFromFirestore = false;
  String? promoSyncError;
  int get activePromoCount => promoCodes.where((p)=>p.isActive).length;
  String get promoDiagnostic => promoSyncError != null ? 'Promo sync error: $promoSyncError' : (!promoCodesFromFirestore ? 'Loading promo codes from Admin...' : '$activePromoCount active promo code(s) live from Admin.');
  List<AppNotification> notifications = <AppNotification>[];

  /// Targeted alerts for this signed-in customer only.
  List<AppNotification> customerNotifications = <AppNotification>[];

  List<AppNotification> get allNotifications {
    final byId = <String, AppNotification>{};
    for (final item in <AppNotification>[
      ...customerNotifications,
      ...localBackInStockNotifications,
      ...notifications,
    ]) {
      byId[item.id] = item;
    }
    for (final item in byId.values) {
      if (readNotificationIds.contains(item.id)) item.isRead = true;
    }
    return byId.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  int get unreadCustomerNotificationCount => allNotifications
      .where((item) =>
          !item.isRead &&
          (item.branchId == 'both' || item.branchId == selectedBranchId))
      .length;

  /// Existing active Admin promos stay visible on Home even when
  /// they were created before promo notifications existed.
  List<PromoCode> get visiblePromos {
    final now = DateTime.now();
    final promos = promoCodes
        .where((promo) =>
            promo.isActive &&
            now.isBefore(promo.expiresAt) &&
            (promo.maxUses == 0 || promo.usedCount < promo.maxUses))
        .toList();
    promos.sort((a, b) {
      final unreadA = promoNotificationFor(a.code)?.isRead == false;
      final unreadB = promoNotificationFor(b.code)?.isRead == false;
      if (unreadA != unreadB) return unreadA ? -1 : 1;
      final branchA = a.branchId == 'both' || a.branchId == selectedBranchId;
      final branchB = b.branchId == 'both' || b.branchId == selectedBranchId;
      if (branchA != branchB) return branchA ? -1 : 1;
      return a.expiresAt.compareTo(b.expiresAt);
    });
    return promos;
  }

  AppNotification? promoNotificationFor(String code) {
    final clean = normalizePromoCode(code);
    for (final item in allNotifications) {
      if (item.isPromo && normalizePromoCode(item.promoCode) == clean) {
        return item;
      }
    }
    return null;
  }
  List<ShopReview> reviews = <ShopReview>[];
  List<ReferralRecord> referrals = <ReferralRecord>[];
  PromoCode? appliedPromo;
  GiftCard? appliedGiftCard;
  String? enteredReferralCode;
  double get promoDiscount => appliedPromo != null && appliedPromo!.validFor(cartTotal, selectedBranchId) ? appliedPromo!.discountFor(cartTotal) : 0;
  double get giftCardDiscount {
    final after = cartTotal - promoDiscount - loyaltyDiscount;
    if (appliedGiftCard == null || !appliedGiftCard!.usable || after <= 0) return 0;
    // A branch-specific gift card gives no discount at another
    // branch, even if it was applied before switching branch.
    final giftBranch = appliedGiftCard!.branchId.trim().toLowerCase();
    if (giftBranch.isNotEmpty &&
        giftBranch != 'both' &&
        giftBranch != selectedBranchId) {
      return 0;
    }
    return appliedGiftCard!.balance > after ? after : appliedGiftCard!.balance;
  }
  String get myReferralCode {
    final id = user?.uid ?? loyaltyAccount?.memberId ?? 'GUEST';
    final clean = id.replaceAll(RegExp(r'[^A-Za-z0-9]'),'').toUpperCase();
    return 'KF${clean.length >= 6 ? clean.substring(0,6) : clean}';
  }

  Future<String> applyPromoAsync(String raw) async {
    final first = applyPromo(raw);
    if (!first.startsWith('Promo code not found') || !kFirebaseConfigured) return first;
    final code = normalizePromoCode(raw);
    try {
      final doc = await FirebaseFirestore.instance.collection('promo_codes').doc(code).get();
      if (!doc.exists || doc.data() == null) {
        promoSyncError = '$code is not published yet, so it cannot be applied. Store Admin: open Loyalty, tap Publish defaults to Customer (or toggle $code), then tap Apply again here.';
        notifyListeners();
        return 'Promo code not found. $promoSyncError Active codes live: $activePromoCount.';
      }
      final promo = PromoCode.fromMap(doc.id, doc.data()!);
      promoCodes = <PromoCode>[promo, ...promoCodes.where((p)=>normalizePromoCode(p.code)!=code)];
      promoCodesFromFirestore = true; promoSyncError = null; notifyListeners();
      if (!promo.isActive) return '${promo.code} exists but is disabled in Admin.';
      return applyPromo(raw);
    } catch (e) {
      promoSyncError = '$e';
      notifyListeners();
      return 'Promo lookup failed. Publish firestore.rules in groceriesapps. $e';
    }
  }
  String applyPromo(String raw) {
    final code = normalizePromoCode(raw);
    if (code.isEmpty) return 'Enter a promo code, or tap an active code above.';
    for (final promo in promoCodes.where((p) => p.isActive)) {
      if (normalizePromoCode(promo.code) == code || normalizePromoCode(promo.title) == code) {
        if (cartTotal < promo.minimumSpend) return '${promo.code} needs minimum spend ${money(promo.minimumSpend)}. Cart is ${money(cartTotal)}.';
        if (!(promo.branchId == 'both' || promo.branchId == selectedBranchId)) return '${promo.code} is for ${branchById(promo.branchId).name} only. Switch branch to use it.';
        if (!promo.validFor(cartTotal, selectedBranchId)) return '${promo.code} is expired or fully used.';
        appliedPromo = promo; notifyListeners(); return 'Promo applied: ${promo.code} - ${promo.label}';
      }
    }
    final active = promoCodes.where((p) => p.isActive).map((p) => normalizePromoCode(p.code)).toList();
    if (active.isEmpty) return 'Promo code not found. No active promo codes are live yet.';
    final similar = active.where((c) => c.endsWith(code) || code.endsWith(c) || (code.length >= 3 && c.contains(code.substring(code.length - 3)))).toList();
    final hint = similar.isNotEmpty ? ' Did you mean ${similar.first}?' : '';
    return 'Promo code not found.$hint Active codes: ${active.join(', ')}. Tap a code chip to fill it exactly.';
  }
  void removePromo(){appliedPromo=null;notifyListeners();}
  String applyGiftCard(GiftCard card) {
    if (!card.usable) return 'Gift card has no balance or is disabled.';
    final giftBranch = card.branchId.trim().toLowerCase();
    if (giftBranch.isNotEmpty &&
        giftBranch != 'both' &&
        giftBranch != selectedBranchId) {
      return 'This gift card is for ${branchById(giftBranch).name} '
          'only. Switch branch to use it, or remove it here.';
    }
    appliedGiftCard = card;
    notifyListeners();
    return 'Gift card applied: ${money(card.balance)} balance.';
  }
  void removeGiftCard(){appliedGiftCard=null;notifyListeners();}
  Future<String> buyGiftCardTest(double amount,String recipient) async {
    if (kFirebaseConfigured && user == null) return 'Sign in to buy a gift card.';
    final code='KFGIFT${DateTime.now().millisecondsSinceEpoch % 100000000}';
    final card=GiftCard(code:code,initialAmount:amount,balance:amount,ownerId:user?.uid??'sample-member-1',ownerEmail:user?.email??'',recipientName:recipient,branchId:selectedBranchId,source:'stripe_test',paymentStatus:'test_paid_server_verification_pending',history:<String>['Bought ${money(amount)} - Stripe TEST simulation']);
    giftCards=<GiftCard>[card,...giftCards]; notifyListeners();
    if(kFirebaseConfigured){try{await FirebaseFirestore.instance.collection('gift_cards').doc(code).set(card.toMap());}catch(e){return 'Gift card saved on device. Cloud failed: $e';}}
    return 'Gift card $code created (Stripe test only).';
  }
  Future<String> claimGiftCard(String raw) async {
    final code=raw.trim().toUpperCase(); if(code.isEmpty) return 'Enter gift card code.';
    GiftCard? card; for(final c in giftCards){if(c.code.toUpperCase()==code) card=c;}
    if(card==null && kFirebaseConfigured){
      if(user==null) return 'Sign in to claim a gift card.';
      try{final doc=await FirebaseFirestore.instance.collection('gift_cards').doc(code).get(); if(doc.exists&&doc.data()!=null) card=GiftCard.fromMap(doc.id,doc.data()!);}catch(e){return 'Claim failed: $e';}
    }
    if(card==null) return 'Gift card not found.';
    if(card.ownerId.isNotEmpty && card.ownerId != (user?.uid??'sample-member-1')) return 'Gift card already claimed.';
    card.ownerId=user?.uid??'sample-member-1'; card.ownerEmail=user?.email??card.ownerEmail; card.history=<String>['Claimed by ${card.ownerEmail}',...card.history];
    if(!giftCards.any((c)=>c.code==card!.code)) giftCards=<GiftCard>[card,...giftCards];
    notifyListeners();
    if(kFirebaseConfigured){try{await FirebaseFirestore.instance.collection('gift_cards').doc(card.code).set(card.toMap(),SetOptions(merge:true));}catch(e){return 'Claimed on device. Cloud failed: $e';}}
    return 'Gift card claimed. Balance ${money(card.balance)}.';
  }
  Future<String> submitReferral(String raw) async {
    final code=raw.trim().toUpperCase(); if(code.isEmpty||code==myReferralCode) return 'Enter a friend referral code (not your own).';
    enteredReferralCode=code;
    final rec=ReferralRecord(id:'ref-${user?.uid??'sample'}-$code',referrerCode:code,friendId:user?.uid??'sample-member-1',friendEmail:user?.email??'');
    referrals=<ReferralRecord>[rec,...referrals.where((r)=>r.id!=rec.id)]; notifyListeners();
    if(kFirebaseConfigured && user!=null){try{await FirebaseFirestore.instance.collection('referrals').doc(rec.id).set(rec.toMap());}catch(e){return 'Referral saved on device. Cloud failed: $e';}}
    return 'Referral saved. Friend 100 pts + referrer 200 pts after Admin approves first completed order.';
  }
  Future<String> submitReview(int rating,String text) async {
    if(text.trim().isEmpty) return 'Write a short review.';
    final review=ShopReview(id:'review-${DateTime.now().millisecondsSinceEpoch}',customerId:user?.uid??'sample-member-1',customerName:user?.displayName??loyaltyAccount?.name??'Kisaan customer',rating:rating,text:text.trim(),branchId:selectedBranchId);
    reviews=<ShopReview>[review,...reviews]; notifyListeners();
    if(kFirebaseConfigured){ if(user==null) return 'Sign in to save review to cloud.'; try{await FirebaseFirestore.instance.collection('reviews').doc(review.id).set(review.toMap());}catch(e){return 'Review saved on device. Cloud failed: $e';}}
    return 'Thanks, review published.';
  }


  bool usingSampleData = !kFirebaseConfigured;
  bool catalogLoading = kFirebaseConfigured;
  bool catalogFromFirestore = false;
  bool offersFromFirestore = false;
  bool settingsFromFirestore = false;
  bool ordersFromFirestore = false;
  String? catalogError;
  String? lastError;

  bool get catalogIsEmptyInFirestore =>
      catalogFromFirestore && products.isEmpty;

  /// Guest/sample browsing chosen on the sign-in page. Guests can
  /// order pay-at-counter; loyalty and saved cards need sign-in.
  bool guestMode = false;

  /// True until Firebase Auth reports the restored web session.
  /// Profile/account UI shows restoring instead of flashing guest /
  /// sign-in after hot restart or refresh.
  bool authRestoring = kFirebaseConfigured;
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  /// google | facebook | email | guest | sample
  String authProviderLabel = 'guest';

  void continueAsGuest() {
    guestMode = true;
    authRestoring = false;
    authProviderLabel = kFirebaseConfigured ? 'guest' : 'sample';
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setBool('kisaan_guest_mode', true))
        .catchError((Object _) => false);
    notifyListeners();
  }

  Future<void> _restoreGuestMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('kisaan_guest_mode') == true &&
          user == null &&
          !authRestoring) {
        guestMode = true;
        authProviderLabel = kFirebaseConfigured ? 'guest' : 'sample';
        notifyListeners();
      }
    } catch (_) {}
  }

  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];

  bool get firebaseReady => kFirebaseConfigured;

  /// Web sessions must survive refresh and browser reopen for
  /// email, Google and Facebook alike. Set LOCAL immediately before
  /// every sign-in/account creation as well as at startup.
  Future<void> _ensurePersistentAuth() async {
    if (!kIsWeb || !kFirebaseConfigured) return;
    await FirebaseAuth.instance.setPersistence(Persistence.LOCAL);
  }

  /// One-time guidance shown after email account creation.
  String? emailVerificationNotice;

  bool get emailVerified => user?.emailVerified ?? false;

  bool get isEmailPasswordUser =>
      user?.providerData
          .any((info) => info.providerId == 'password') ??
      false;

  User? get user {
    if (!kFirebaseConfigured) return null;
    try {
      return FirebaseAuth.instance.currentUser;
    } catch (_) {
      return null;
    }
  }

  String get accountProvider {
    final providers = user?.providerData
            .map((info) => info.providerId)
            .toList() ??
        <String>[];
    if (providers.contains('google.com')) return 'Google';
    if (providers.contains('facebook.com')) return 'Facebook';
    if (providers.contains('password')) return 'Email';
    switch (authProviderLabel) {
      case 'google':
        return 'Google';
      case 'facebook':
        return 'Facebook';
      case 'email':
        return 'Email';
      case 'sample':
        return 'Sample';
      default:
        return 'Guest';
    }
  }

  Product? productById(String id) {
    for (final product in products) {
      if (product.id == id) return product;
    }
    return null;
  }

  /// In-store price check: match manufacturer OR Kisaan internal
  /// barcode in the live product list first, then query Firestore
  /// directly so a just-added product is found before the stream
  /// refreshes. UPC-A / EAN-13 leading-zero forms match.
  Product? productByBarcode(String code) {
    for (final product in products) {
      if (barcodeCodesMatch(product.effectiveInternalBarcode, code) ||
          barcodeCodesMatch(product.barcode, code)) {
        return product;
      }
    }
    return null;
  }

  Future<Product?> lookupBarcode(String rawCode) async {
    final code = normalizeBarcodeCode(rawCode);
    if (code.isEmpty) return null;
    final local = productByBarcode(code);
    if (local != null || !kFirebaseConfigured) return local;
    final variants = <String>{code};
    if (code.length == 12) variants.add('0$code');
    if (code.length == 13 && code.startsWith('0')) {
      variants.add(code.substring(1));
    }
    try {
      final db = FirebaseFirestore.instance;
      for (final field in <String>[
        'internalBarcode',
        'manufacturerBarcode',
        'barcode',
      ]) {
        for (final variant in variants) {
          final snapshot = await db
              .collection('products')
              .where(field, isEqualTo: variant)
              .limit(1)
              .get();
          if (snapshot.docs.isNotEmpty) {
            final doc = snapshot.docs.first;
            final product = Product.fromMap(doc.id, doc.data());
            final index = products.indexWhere((item) => item.id == product.id);
            if (index >= 0) {
              products[index] = product;
            } else {
              products = <Product>[...products, product];
            }
            notifyListeners();
            return product;
          }
        }
      }
    } catch (_) {
      // Stream-loaded products above remain the fallback.
    }
    return null;
  }

  int qtyInCart(String productId) => cart[productId] ?? 0;

  int get cartCount => cart.values.fold(0, (sum, qty) => sum + qty);

  double get cartTotal {
    var total = 0.0;
    cart.forEach((id, qty) {
      final product = productById(id);
      if (product != null) total += effectivePrice(product) * qty;
    });
    return total;
  }

  List<OrderItem> get cartItems {
    final items = <OrderItem>[];
    cart.forEach((id, qty) {
      final product = productById(id);
      if (product != null && qty > 0) {
        items.add(
          OrderItem(
            productId: product.id,
            name: product.name,
            unit: product.unit,
            price: effectivePrice(product),
            qty: qty,
            imageUrl: product.imageUrl,
            imageAsset: product.imageAsset,
            emoji: product.emoji,
            category: product.category,
            internalBarcode: product.effectiveInternalBarcode,
            manufacturerBarcode: product.barcode,
          ),
        );
      }
    });
    return items;
  }

  void addToCart(Product product) {
    if (product.soldOutAt(selectedBranchId)) return;
    final current = qtyInCart(product.id);
    if (current >= product.stockAt(selectedBranchId)) return;
    cart[product.id] = current + 1;
    _persistCart();
    notifyListeners();
  }

  void setQty(Product product, int qty) {
    if (qty <= 0) {
      cart.remove(product.id);
    } else {
      final branchStock = product.stockAt(selectedBranchId);
      cart[product.id] = qty > branchStock ? branchStock : qty;
    }
    _persistCart();
    notifyListeners();
  }

  void clearCart() {
    cart.clear();
    selectedRedeemPoints = 0;
    appliedPromo = null;
    appliedGiftCard = null;
    _persistCart();
    notifyListeners();
  }

  /// Restore the exact cart quantities saved before an embedded
  /// Stripe bank-authentication redirect. Used only to recreate the
  /// paid order after the server verifies that PaymentIntent.
  void restoreCartSnapshot(Map<String, int> snapshot) {
    cart
      ..clear()
      ..addAll(snapshot);
    _persistCart();
    notifyListeners();
  }

  /// Re-add an order's available items (capped at branch stock).
  /// Returns how many distinct items were added.
  int reorder(ShopOrder order) {
    var added = 0;
    for (final item in order.items) {
      final product = productById(item.productId);
      if (product != null && !product.soldOutAt(selectedBranchId)) {
        final next = qtyInCart(product.id) + item.qty;
        final branchStock = product.stockAt(selectedBranchId);
        cart[product.id] = next > branchStock ? branchStock : next;
        added++;
      }
    }
    if (added > 0) _persistCart();
    notifyListeners();
    return added;
  }

  Future<ShopOrder> placePickupOrder({
    required String name,
    required String phone,
    String email = '',
    required String pickupTime,
    String paymentProvider = 'counter',
    String paymentStatus = 'pending',
    String? paymentReference,
    String? stripePaymentIntentId,
    String? substitutionPreference,
    String? orderId,
  }) async {
    // Checkout requires sign-in (Cart opens the sign-in page for
    // guests and keeps their cart). Guard here too so no path can
    // write a guest order: promo/gift/loyalty batch writes are
    // signed-in-only in Firestore rules, which previously denied
    // the whole guest order batch with permission-denied.
    if (kFirebaseConfigured && user == null) {
      throw StateError(
          'Please sign in to place your pickup order. '
          'Your cart, promo and points are saved - sign in and '
          'tap Checkout again.');
    }
    // Idempotency: the same orderId must never deduct gift card,
    // loyalty points or promo use twice (double tap, Stripe bank
    // redirect return, or retry after an ambiguous failure).
    if (orderId != null && orderId.isNotEmpty) {
      ShopOrder? existing;
      for (final item in orders) {
        if (item.id == orderId) existing = item;
      }
      if (existing == null && kFirebaseConfigured && user != null) {
        try {
          final doc = await FirebaseFirestore.instance
              .collection('orders')
              .doc(orderId)
              .get();
          if (doc.exists && doc.data() != null) {
            existing = ShopOrder.fromMap(doc.id, doc.data()!);
            orders = <ShopOrder>[
              existing,
              ...orders.where((item) => item.id != existing!.id),
            ];
          }
        } catch (_) {
          // Local check above still applies; a failed lookup must
          // not block a genuinely new order.
        }
      }
      if (existing != null) {
        if (existing.deductionsRestored) {
          throw StateError(
              'This order was cancelled and its discounts were '
              'restored. Place a new order instead.');
        }
        if (paymentStatus == 'paid' &&
            existing.paymentStatus != 'paid') {
          existing.paymentStatus = 'paid';
          existing.paymentReference =
              paymentReference ?? existing.paymentReference;
          existing.stripePaymentIntentId =
              stripePaymentIntentId ?? existing.stripePaymentIntentId;
          existing.amountPaid = existing.total;
          existing.paymentUpdatedAt = DateTime.now();
          await _saveLocalOrders();
          if (kFirebaseConfigured) {
            try {
              await FirebaseFirestore.instance
                  .collection('orders')
                  .doc(existing.id)
                  .set(
                <String, dynamic>{
                  'paymentStatus': 'paid',
                  'paymentReference': existing.paymentReference,
                  'stripePaymentIntentId':
                      existing.stripePaymentIntentId,
                  'amountPaid': existing.amountPaid,
                  'paymentUpdatedAt':
                      existing.paymentUpdatedAt?.toIso8601String(),
                },
                SetOptions(merge: true),
              );
            } catch (error) {
              lastError = 'Order paid, but cloud update failed: $error';
            }
          }
        }
        notifyListeners();
        return existing;
      }
    }
    if (cart.isEmpty || cartItems.isEmpty) {
      throw StateError(
          'Your cart is empty. Add items before placing an order.');
    }
    final chosenSubstitution = normalizeSubstitutionPreference(
        substitutionPreference ?? this.substitutionPreference);
    final items = cartItems;
    final subtotal = cartTotal;
    final redeemPoints = effectiveRedeemPoints;
    final discount = loyaltySettings.discountForPoints(redeemPoints);
    final promoDisc = promoDiscount;
    final giftDisc = giftCardDiscount;
    final payable = subtotal - promoDisc - discount - giftDisc < 0 ? 0.0 : subtotal - promoDisc - discount - giftDisc;
    final account = canUseLoyalty ? loyaltyAccount : null;
    final code =
        'KF-${1000 + (DateTime.now().millisecondsSinceEpoch % 9000)}';
    // Secure random token inside the pickup QR, so a guessed
    // 4-digit pickup code alone cannot fake another order QR.
    final tokenRandom = Random.secure();
    const tokenChars = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
    final pickupToken = List<String>.generate(
      16,
      (_) => tokenChars[tokenRandom.nextInt(tokenChars.length)],
    ).join();
    final order = ShopOrder(
      id: orderId ?? 'order-${DateTime.now().millisecondsSinceEpoch}',
      pickupCode: code,
      pickupToken: pickupToken,
      customerName: name,
      customerPhone: phone,
      customerEmail: email.trim().isNotEmpty
          ? email.trim()
          : (user?.email ?? ''),
      customerId: user?.uid ?? account?.customerId ?? 'guest',
      items: items,
      total: payable,
      pickupTime: pickupTime,
      createdAt: DateTime.now(),
      branchId: branch.id,
      branchName: branch.name,
      branchAddress: branch.address,
      paymentMethod: paymentProvider == 'stripe'
          ? 'Stripe card (test mode)'
          : 'Pay at counter',
      paymentProvider: paymentProvider,
      paymentStatus: paymentStatus,
      paymentReference: paymentReference,
      stripePaymentIntentId: stripePaymentIntentId,
      amountPaid: paymentStatus == 'paid' ? payable : 0,
      paymentUpdatedAt: DateTime.now(),
      isSample: !kFirebaseConfigured,
      subtotal: subtotal,
      memberId: account?.memberId,
      loyaltyDiscount: discount,
      loyaltyPointsRedeemed: redeemPoints,
      // Preview only; Admin credits the real earn once on completion
      // using the settings at that time.
      loyaltyPointsEarned: account == null
          ? 0
          : loyaltySettings.pointsForAmount(payable),
      // Deduct redeemed points now so they cannot be spent twice;
      // Admin restores them once if the order is cancelled.
      loyaltyRedeemApplied: redeemPoints > 0 && account != null,
      promoCode: appliedPromo?.code,
      promoDiscount: promoDisc,
      giftCardCode: appliedGiftCard?.code,
      giftCardAmount: giftDisc,
      referralCode: enteredReferralCode,
      substitutionPreference: chosenSubstitution,
    );
    LoyaltyTransaction? redeemTx;
    if (redeemPoints > 0 && account != null) {
      account.pointsBalance -= redeemPoints;
      account.updatedAt = DateTime.now();
      redeemTx = LoyaltyTransaction(
        // Deterministic id: one redeem entry per order, never twice.
        id: 'redeem-${order.id}',
        customerId: account.customerId,
        memberId: account.memberId,
        type: 'redeem',
        points: -redeemPoints,
        balanceAfter: account.pointsBalance,
        branchId: branch.id,
        reason: 'Redeemed $redeemPoints points for '
            '${money(discount)} off pickup ${order.pickupCode}',
        orderId: order.id,
        createdAt: DateTime.now(),
        createdBy: account.customerId,
        isSample: account.isSample,
      );
      loyaltyTransactions = <LoyaltyTransaction>[
        redeemTx,
        ...loyaltyTransactions
      ];
    }
    if (appliedPromo != null && promoDisc > 0) appliedPromo!.usedCount += 1;
    if (appliedGiftCard != null && giftDisc > 0) {
      appliedGiftCard!.balance -= giftDisc;
      appliedGiftCard!.history = <String>['Used ${money(giftDisc)} on ${order.pickupCode} at ${branch.name}', ...appliedGiftCard!.history];
    }
    // Cloud save FIRST. Only a confirmed save may clear the cart
    // and keep the gift/loyalty/promo deductions. On failure the
    // deductions are rolled back, cart and discount selections
    // stay exactly as they were, and the caller shows the error
    // instead of "Order placed" so the customer can retry.
    if (kFirebaseConfigured) {
      try {
        final db = FirebaseFirestore.instance;
        final batch = db.batch();
        batch.set(db.collection('orders').doc(order.id), order.toMap());
        if (account != null && redeemTx != null && user != null) {
          batch.set(
            db.collection('loyalty_accounts').doc(account.customerId),
            account.toMap(),
          );
          batch.set(
            db.collection('loyalty_transactions').doc(redeemTx.id),
            redeemTx.toMap(),
          );
        }
        if (order.giftCardCode != null && order.giftCardAmount > 0) {
          GiftCard? card; for (final c in giftCards) { if (c.code == order.giftCardCode) card = c; }
          if (card != null) batch.set(db.collection('gift_cards').doc(card.code), card.toMap(), SetOptions(merge: true));
        }
        if (order.promoCode != null && order.promoDiscount > 0) {
          batch.set(db.collection('promo_codes').doc(order.promoCode), <String,dynamic>{'usedCount': FieldValue.increment(1)}, SetOptions(merge: true));
        }
        await batch.commit();
      } catch (error) {
        if (redeemPoints > 0 && account != null) {
          account.pointsBalance += redeemPoints;
          account.updatedAt = DateTime.now();
          if (redeemTx != null) {
            loyaltyTransactions.removeWhere(
                (tx) => tx.id == redeemTx!.id);
          }
        }
        if (appliedPromo != null && promoDisc > 0 &&
            appliedPromo!.usedCount > 0) {
          appliedPromo!.usedCount -= 1;
        }
        if (appliedGiftCard != null && giftDisc > 0) {
          appliedGiftCard!.balance += giftDisc;
          appliedGiftCard!.history = appliedGiftCard!.history
              .where((entry) =>
                  !entry.contains('on ${order.pickupCode} at'))
              .toList();
        }
        final denied = error.toString().contains('permission-denied') ||
            error.toString().contains('PERMISSION_DENIED');
        lastError = denied
            ? 'Order NOT placed: your sign-in could not save this '
                'order. Please sign out, sign in again, then tap '
                'Checkout to retry. Your cart, gift card, points '
                'and promo were kept.'
            : 'Order NOT placed: cloud save failed. '
                'Your cart, gift card, points and promo were kept - '
                'check connection and tap again to retry.';
        notifyListeners();
        throw StateError(lastError!);
      }
    }
    orders = <ShopOrder>[order, ...orders];
    await saveCheckoutProfile(
      name: name,
      phone: phone,
      email: order.customerEmail,
    );
    await _completeBackInStockForOrder(order);
    // Remember the checkout choice as the profile preference.
    await setSubstitutionPreference(chosenSubstitution);
    clearCart();
    await _saveLocalOrders();
    await _saveLocalLoyalty();
    notifyListeners();
    return order;
  }

  /// Restore gift card, loyalty points and promo use for an order
  /// that was created pending but never paid (hosted Stripe cancel
  /// return, or a terminal decline). Marks the order cancelled /
  /// payment failed and sets deductionsRestored so Admin cancel
  /// cannot restore a second time. Restores the cart (with the
  /// same promo/gift/points selections) when the cart is empty,
  /// so the customer can pay at counter or retry Stripe.
  /// Returns a plain message for the UI; a message starting with
  /// "Could not" means nothing was restored and it can be retried.
  Future<String> restoreUnpaidOrderDeductions(
    String orderId, {
    bool restoreCart = true,
  }) async {
    ShopOrder? order;
    for (final item in orders) {
      if (item.id == orderId) order = item;
    }
    if (order == null && kFirebaseConfigured && user != null) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('orders')
            .doc(orderId)
            .get();
        if (doc.exists && doc.data() != null) {
          order = ShopOrder.fromMap(doc.id, doc.data()!);
          orders = <ShopOrder>[order, ...orders];
        }
      } catch (error) {
        return 'Could not load the unpaid order to restore its '
            'discounts: $error';
      }
    }
    if (order == null) {
      return 'Could not find the unpaid order on this device, so '
          'its gift card, points and promo were not restored yet. '
          'Open Orders after sign-in, or contact the store.';
    }
    if (order.paymentStatus == 'paid') {
      return 'This order is already paid; no discounts to restore.';
    }
    if (order.deductionsRestored) {
      return 'Discounts for this cancelled order were already '
          'restored.';
    }
    // Resolve every deduction target BEFORE mutating anything, so
    // a missing gift/loyalty record fails honestly instead of
    // marking the order restored while losing the balance.
    GiftCard? card;
    if (order.giftCardCode != null && order.giftCardAmount > 0) {
      for (final item in giftCards) {
        if (item.code == order.giftCardCode) card = item;
      }
      if (card == null && kFirebaseConfigured && user != null) {
        try {
          final doc = await FirebaseFirestore.instance
              .collection('gift_cards')
              .doc(order.giftCardCode)
              .get();
          if (doc.exists && doc.data() != null) {
            card = GiftCard.fromMap(doc.id, doc.data()!);
            giftCards = <GiftCard>[card, ...giftCards];
          }
        } catch (_) {}
      }
      if (card == null) {
        return 'Could not find gift card ${order.giftCardCode} to '
            'restore ${money(order.giftCardAmount)}. Nothing was '
            'changed; contact the store.';
      }
    }
    LoyaltyAccount? account;
    final redeemPoints = order.loyaltyRedeemApplied
        ? order.loyaltyPointsRedeemed
        : 0;
    if (redeemPoints > 0) {
      if (loyaltyAccount != null &&
          loyaltyAccount!.customerId == order.customerId) {
        account = loyaltyAccount;
      } else if (kFirebaseConfigured && user != null) {
        try {
          final doc = await FirebaseFirestore.instance
              .collection('loyalty_accounts')
              .doc(order.customerId)
              .get();
          if (doc.exists && doc.data() != null) {
            account =
                LoyaltyAccount.fromMap(doc.id, doc.data()!);
          }
        } catch (_) {}
      }
      if (account == null) {
        return 'Could not find the loyalty account to restore '
            '$redeemPoints points. Nothing was changed; '
            'contact the store.';
      }
    }
    PromoCode? promo;
    if (order.promoCode != null && order.promoDiscount > 0) {
      for (final item in promoCodes) {
        if (normalizePromoCode(item.code) ==
            normalizePromoCode(order.promoCode!)) {
          promo = item;
        }
      }
    }
    final oldStatus = order.status;
    final oldPaymentStatus = order.paymentStatus;
    order.status = 'cancelled';
    order.paymentStatus = 'failed';
    order.amountPaid = 0;
    order.deductionsRestored = true;
    if (card != null) {
      order.giftCardRestored = true;
      card.balance += order.giftCardAmount;
      card.history = <String>[
        'Restored ${money(order.giftCardAmount)} - order '
            '${order.pickupCode} not paid',
        ...card.history,
      ];
    }
    LoyaltyTransaction? restoreTx;
    if (account != null && redeemPoints > 0) {
      order.loyaltyRedeemRestored = true;
      account.pointsBalance += redeemPoints;
      account.updatedAt = DateTime.now();
      if (!loyaltyTransactions
          .any((tx) => tx.id == 'restore-${order!.id}')) {
        restoreTx = LoyaltyTransaction(
          // Same deterministic id Admin cancel uses.
          id: 'restore-${order.id}',
          customerId: account.customerId,
          memberId: account.memberId,
          type: 'restore',
          points: redeemPoints,
          balanceAfter: account.pointsBalance,
          branchId: order.branchId,
          reason: 'Redeemed points restored, pickup '
              '${order.pickupCode} not paid at ${order.branchName}',
          orderId: order.id,
          createdAt: DateTime.now(),
          createdBy: account.customerId,
          isSample: account.isSample,
        );
        loyaltyTransactions = <LoyaltyTransaction>[
          restoreTx,
          ...loyaltyTransactions,
        ];
      }
    }
    if (promo != null && promo.usedCount > 0) {
      promo.usedCount -= 1;
    }
    if (kFirebaseConfigured) {
      try {
        final db = FirebaseFirestore.instance;
        final batch = db.batch();
        batch.set(
          db.collection('orders').doc(order.id),
          <String, dynamic>{
            'status': order.status,
            'paymentStatus': order.paymentStatus,
            'amountPaid': 0,
            'deductionsRestored': true,
            'giftCardRestored': order.giftCardRestored,
            'loyaltyRedeemRestored': order.loyaltyRedeemRestored,
            'paymentUpdatedAt': DateTime.now().toIso8601String(),
          },
          SetOptions(merge: true),
        );
        if (card != null) {
          batch.set(db.collection('gift_cards').doc(card.code),
              card.toMap(), SetOptions(merge: true));
        }
        if (account != null && redeemPoints > 0 && user != null) {
          batch.set(
            db.collection('loyalty_accounts')
                .doc(account.customerId),
            account.toMap(),
          );
          if (restoreTx != null) {
            batch.set(
              db.collection('loyalty_transactions')
                  .doc(restoreTx.id),
              restoreTx.toMap(),
            );
          }
        }
        if (order.promoCode != null && order.promoDiscount > 0) {
          batch.set(
            db.collection('promo_codes').doc(order.promoCode),
            <String, dynamic>{
              'usedCount': FieldValue.increment(-1),
            },
            SetOptions(merge: true),
          );
        }
        await batch.commit();
      } catch (error) {
        // Roll the local restore back so it can be retried and
        // never looks restored while Firestore still holds the
        // deductions.
        order.status = oldStatus;
        order.paymentStatus = oldPaymentStatus;
        order.deductionsRestored = false;
        order.giftCardRestored = false;
        order.loyaltyRedeemRestored = false;
        if (card != null) {
          card.balance -= order.giftCardAmount;
          card.history = card.history
              .where((entry) => !entry.contains(
                  'order ${order!.pickupCode} not paid'))
              .toList();
        }
        if (account != null && redeemPoints > 0) {
          account.pointsBalance -= redeemPoints;
          account.updatedAt = DateTime.now();
          if (restoreTx != null) {
            loyaltyTransactions
                .removeWhere((tx) => tx.id == restoreTx!.id);
          }
        }
        if (promo != null) promo.usedCount += 1;
        lastError = 'Could not restore discounts for the unpaid '
            'order yet: $error';
        notifyListeners();
        return lastError!;
      }
    }
    await _saveLocalOrders();
    await _saveLocalLoyalty();
    var cartRestored = false;
    if (restoreCart && cart.isEmpty && order.items.isNotEmpty) {
      if (order.branchId != selectedBranchId) {
        await setBranch(order.branchId);
      }
      if (cart.isEmpty) {
        restoreCartSnapshot(<String, int>{
          for (final item in order.items) item.productId: item.qty,
        });
        if (order.promoCode != null) applyPromo(order.promoCode!);
        if (card != null) applyGiftCard(card);
        if (redeemPoints > 0) setRedeemPoints(redeemPoints);
        cartRestored = cart.isNotEmpty;
      }
    }
    notifyListeners();
    return 'Stripe payment not completed. Order ${order.pickupCode} '
        'is marked unpaid/cancelled and its gift card, points and '
        'promo were restored.'
        '${cartRestored ? ' Your cart is back - pay at counter or try Stripe again.' : ''}';
  }

  String _authSetupMessage(Object error, String provider) {
    final text = error.toString();
    if (text.contains('operation-not-allowed')) {
      return '$provider sign-in setup is pending: enable $provider in '
          'Firebase Console > Authentication > Sign-in method, then '
          'try again.';
    }
    if (text.contains('unauthorized-domain')) {
      final host = kIsWeb ? Uri.base.host : 'this app domain';
      return '$provider sign-in setup is pending: add $host to '
          'Firebase project groceriesapps > Authentication > Settings > '
          'Authorized domains, then wait a few minutes and retry.';
    }
    if (text.contains('popup-blocked')) {
      return '$provider sign-in popup was blocked. Allow popups for '
          'this site in Chrome, then tap Continue with $provider again.';
    }
    if (text.contains('popup-closed-by-user')) {
      return '$provider sign-in popup closed before it finished. '
          'Tap Continue with $provider again, select the account, and '
          'keep the popup open until it closes by itself. If it repeats, '
          'allow popups for this site and wait 5-10 minutes after any '
          'domain change.';
    }
    if (text.contains('cancelled-popup-request')) {
      return 'Another $provider sign-in popup is already open. '
          'Finish that popup or close it, then try again.';
    }
    if (text.contains('network-request-failed')) {
      return '$provider sign-in could not reach Firebase. Check the '
          'internet connection, disable VPN/ad-block for this site, '
          'then retry.';
    }
    if (text.contains('account-exists-with-different-credential')) {
      return 'This email already uses another sign-in method. '
          'Sign in with that method first.';
    }
    if (text.contains('cancelled') || text.contains('canceled')) {
      return 'Sign-in cancelled.';
    }
    if (text.contains('wrong-password') ||
        text.contains('invalid-credential') ||
        text.contains('user-not-found')) {
      return 'Email or password is not correct. Check and try again, '
          'or create an account.';
    }
    if (text.contains('email-already-in-use')) {
      return 'This email already has an account. Sign in instead.';
    }
    if (text.contains('weak-password')) {
      return 'Password is too weak. Use at least 6 characters.';
    }
    return '$provider sign-in failed: $error';
  }

  /// Signed-in checkout details from the account: customers/{uid}
  /// profile first, then loyalty member, then Firebase Auth user.
  /// Empty strings when a field is not known yet (checkout then
  /// falls back to the device-saved contact and stays editable).
  Future<({String name, String phone, String email})>
      checkoutProfile() async {
    final currentUser = user;
    var name = currentUser?.displayName?.trim() ?? '';
    var phone = currentUser?.phoneNumber?.trim() ?? '';
    var email = currentUser?.email?.trim() ?? '';
    final account = loyaltyAccount;
    if (account != null &&
        (currentUser == null || account.customerId == currentUser.uid)) {
      if (name.isEmpty) name = account.name.trim();
      if (email.isEmpty) email = account.email.trim();
    }
    if (kFirebaseConfigured && currentUser != null) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('customers')
            .doc(currentUser.uid)
            .get();
        final data = doc.data();
        if (data != null) {
          final profileName = (data['name'] ?? '').toString().trim();
          final profilePhone = (data['phone'] ?? '').toString().trim();
          final profileEmail = (data['email'] ?? '').toString().trim();
          if (profileName.isNotEmpty) name = profileName;
          if (profilePhone.isNotEmpty) phone = profilePhone;
          if (profileEmail.isNotEmpty) email = profileEmail;
        }
      } catch (_) {
        // Auth/loyalty values above still prefill checkout.
      }
    }
    return (name: name, phone: phone, email: email);
  }

  /// Remember the edited checkout contact on the signed-in profile
  /// so the next checkout prefills it. Best-effort: never fails an
  /// already-placed order.
  Future<void> saveCheckoutProfile({
    required String name,
    required String phone,
    required String email,
  }) async {
    final currentUser = user;
    if (!kFirebaseConfigured || currentUser == null) return;
    try {
      await FirebaseFirestore.instance
          .collection('customers')
          .doc(currentUser.uid)
          .set(<String, dynamic>{
        if (name.trim().isNotEmpty) 'name': name.trim(),
        if (phone.trim().isNotEmpty) 'phone': phone.trim(),
        if (email.trim().isNotEmpty) 'email': email.trim(),
        'role': 'customer',
        'homeBranchId': selectedBranchId,
        'updatedAt': DateTime.now().toIso8601String(),
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  /// Create/update customers/{uid} profile. Role is always customer;
  /// this app never grants staff/admin access.
  Future<void> _saveCustomerProfile(String provider) async {
    final currentUser = user;
    if (!kFirebaseConfigured || currentUser == null) return;
    authProviderLabel = provider;
    guestMode = false;
    try {
      await FirebaseFirestore.instance
          .collection('customers')
          .doc(currentUser.uid)
          .set(<String, dynamic>{
        // Only write known values: a Google/email sign-in with no
        // phone must not erase the mobile saved at checkout.
        if ((currentUser.displayName ?? '').trim().isNotEmpty)
          'name': currentUser.displayName!.trim(),
        if ((currentUser.email ?? '').trim().isNotEmpty)
          'email': currentUser.email!.trim(),
        if ((currentUser.phoneNumber ?? '').trim().isNotEmpty)
          'phone': currentUser.phoneNumber!.trim(),
        if ((currentUser.photoURL ?? '').trim().isNotEmpty)
          'photoUrl': currentUser.photoURL!.trim(),
        'role': 'customer',
        'provider': provider,
        'homeBranchId': selectedBranchId,
        'updatedAt': DateTime.now().toIso8601String(),
      }, SetOptions(merge: true));
    } catch (_) {
      // Profile save is best-effort; sign-in itself already worked.
    }
  }

  Future<String?> _afterSignIn(String provider) async {
    await _saveCustomerProfile(provider);
    await _loadCustomerSmartPrefs();
    _startCustomerOrders();
    _startFirebaseLoyalty(); _startParityForUser();
    notifyListeners();
    return null;
  }

  Future<String?> signInWithGoogle() async {
    if (!kFirebaseConfigured) {
      return 'Google sign-in setup is pending: add the Kisaan Foods '
          'Firebase config and enable Google in Firebase '
          'Authentication. Sample/guest mode works now.';
    }
    try {
      await _ensurePersistentAuth();
      if (kIsWeb) {
        // Web: Firebase popup uses the Firebase project's Google
        // provider directly. google_sign_in on web would need a
        // separate OAuth web Client ID in index.html, which caused
        // 'ClientID not set'; do not use it on web.
        final provider = GoogleAuthProvider()
          ..addScope('email')
          ..addScope('profile')
          ..setCustomParameters(
              <String, String>{'prompt': 'select_account'});
        await FirebaseAuth.instance.signInWithPopup(provider);
      } else {
        final googleUser = await GoogleSignIn().signIn();
        if (googleUser == null) return 'Sign-in cancelled.';
        final googleAuth = await googleUser.authentication;
        final credential = GoogleAuthProvider.credential(
          accessToken: googleAuth.accessToken,
          idToken: googleAuth.idToken,
        );
        await FirebaseAuth.instance.signInWithCredential(credential);
      }
      return _afterSignIn('google');
    } catch (error) {
      return _authSetupMessage(error, 'Google');
    }
  }

  Future<String?> signInWithFacebook() async {
    if (!kFirebaseConfigured) {
      return 'Facebook sign-in setup is pending: create the Meta app, '
          'enable Facebook in Firebase Authentication with the Meta '
          'App ID/secret (secret only in Firebase, never in chat), '
          'and add the Firebase config. Guest mode works now.';
    }
    try {
      await _ensurePersistentAuth();
      final provider = FacebookAuthProvider()
        ..addScope('email')
        ..addScope('public_profile');
      if (kIsWeb) {
        await FirebaseAuth.instance.signInWithPopup(provider);
      } else {
        await FirebaseAuth.instance.signInWithProvider(provider);
      }
      return _afterSignIn('facebook');
    } catch (error) {
      return _authSetupMessage(error, 'Facebook');
    }
  }

  Future<String?> signInWithEmail(String email, String password) async {
    if (!kFirebaseConfigured) {
      return 'Email sign-in setup is pending: add the Kisaan Foods '
          'Firebase config and enable Email/Password in Firebase '
          'Authentication. Guest mode works now.';
    }
    try {
      await _ensurePersistentAuth();
      await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      return _afterSignIn('email');
    } catch (error) {
      return _authSetupMessage(error, 'Email');
    }
  }


  /// Send the verification email. First choice is our server, which
  /// generates the Firebase link and sends it from the Kisaan domain
  /// via Resend - Firebase's default noreply@groceriesapps.
  /// firebaseapp.com mail is often spam-filtered or rejected, so
  /// customers may never see it. If the server sender is not set up
  /// yet (503), fall back to Firebase's own email with a continue
  /// URL back to the shop. Returns (sent, viaServer, errorCode).
  Future<(bool, bool, String)> _sendVerificationEmail(User target) async {
    try {
      final token = await target.getIdToken();
      final response = await http
          .post(
            Uri.parse(
                '$kPaymentServerBaseUrl/customer-email/resend-verification'),
            headers: {
              'Content-Type': 'application/json',
              if (token != null && token.isNotEmpty)
                'Authorization': 'Bearer $token',
            },
            body: '{}',
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 200) return (true, true, '');
      if (response.statusCode == 429) {
        return (false, true, 'too-many-requests');
      }
      // 503 = custom sender not configured yet; other errors also
      // fall through to the Firebase email below.
    } catch (_) {
      // Network/server problem: fall through to Firebase email.
    }
    try {
      await FirebaseAuth.instance.setLanguageCode('en');
      await target.sendEmailVerification(
        ActionCodeSettings(
          url: 'https://groceriescustomerapp.vercel.app/',
          handleCodeInApp: false,
        ),
      );
      return (true, false, '');
    } on FirebaseAuthException catch (error) {
      if (error.code == 'unauthorized-continue-uri' ||
          error.code == 'invalid-continue-uri') {
        // Continue URL domain not in Firebase Authorized domains:
        // retry with the default Firebase action URL.
        try {
          await target.sendEmailVerification();
          return (true, false, '');
        } on FirebaseAuthException catch (retryError) {
          return (false, false, retryError.code);
        }
      }
      return (false, false, error.code);
    } catch (_) {
      return (false, false, 'unknown');
    }
  }

  String _verificationSentMessage(String email, bool viaServer) {
    if (viaServer) {
      return 'Verification email sent to $email from Kisaan Foods. '
          'Open it and tap Verify my email. If you cannot see it in '
          'a few minutes, check Spam / Junk and mark it Not spam.';
    }
    return 'Verification email sent to $email. It comes from '
        'noreply@groceriesapps.firebaseapp.com with subject '
        '"Verify your email for Kisaan Foods" - search All Mail and '
        'Spam / Junk for that sender, and mark it Not spam.';
  }

  Future<String?> createAccountWithEmail(
      String email, String password, String name) async {
    if (!kFirebaseConfigured) {
      return 'Email account setup is pending: add the Kisaan Foods '
          'Firebase config and enable Email/Password in Firebase '
          'Authentication. Guest mode works now.';
    }
    try {
      await _ensurePersistentAuth();
      final result =
          await FirebaseAuth.instance.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      if (name.trim().isNotEmpty) {
        await result.user?.updateDisplayName(name.trim());
      }
      // Send Firebase verification email straight away. Account
      // still works for ordering; Account details shows the
      // verified / not verified status with a resend button.
      var verificationSent = false;
      var viaServer = false;
      final newUser = result.user;
      if (newUser != null) {
        final outcome = await _sendVerificationEmail(newUser);
        verificationSent = outcome.$1;
        viaServer = outcome.$2;
      }
      emailVerificationNotice = verificationSent
          ? 'Account created. '
              '${_verificationSentMessage(email.trim(), viaServer)} '
              'You can resend it any time from Profile - Account '
              'details.'
          : 'Account created, but the verification email could '
              'not be sent just now. Go to Profile - Account '
              'details and tap Resend verification.';
      return _afterSignIn('email');
    } catch (error) {
      return _authSetupMessage(error, 'Email');
    }
  }

  /// Resend the Firebase verification email to the signed-in
  /// email/password user. Returns a plain message to show.
  Future<String> resendEmailVerification() async {
    final current = user;
    if (current == null) {
      return 'Please sign in first, then resend verification.';
    }
    try {
      await current.reload();
    } catch (_) {
      // Reload failure should not block a resend attempt.
    }
    final refreshed = FirebaseAuth.instance.currentUser ?? current;
    if (refreshed.emailVerified) {
      notifyListeners();
      return 'Your email is already verified.';
    }
    final outcome = await _sendVerificationEmail(refreshed);
    notifyListeners();
    if (outcome.$1) {
      return _verificationSentMessage(
          refreshed.email ?? '', outcome.$2);
    }
    if (outcome.$3 == 'too-many-requests') {
      return 'Too many verification emails requested. Wait a few '
          'minutes, check All Mail and Spam / Junk for '
          'noreply@groceriesapps.firebaseapp.com, then try again.';
    }
    return 'Could not send verification email just now '
        '(error: ${outcome.$3}). Wait a minute and try again.';
  }

  /// Reload the user after they tap the verify link in email,
  /// so Account details flips to Verified without re-login.
  Future<String> refreshEmailVerification() async {
    final current = user;
    if (current == null) return 'Please sign in first.';
    try {
      await current.reload();
      notifyListeners();
      final verified =
          FirebaseAuth.instance.currentUser?.emailVerified ?? false;
      return verified
          ? 'Email verified. Thank you.'
          : 'Not verified yet. Open the verification email and '
              'tap the link, check Spam / Junk if you cannot '
              'find it, then tap I have verified again.';
    } catch (error) {
      return 'Could not check verification just now. $error';
    }
  }

  Future<Map<String, String>> _paymentHeaders() async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    final current = user;
    if (current != null) {
      final token = await current.getIdToken();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }
    return headers;
  }

  /// Create a real Stripe TEST PaymentIntent for the embedded Stripe
  /// Payment Element inside the Kisaan website. The card form is a
  /// Stripe iframe; card numbers never enter Flutter or Firestore.
  Future<Map<String, dynamic>> createEmbeddedStripePaymentIntent({
    required String orderId,
    required int amountCents,
    String customerName = '',
  }) async {
    final headers = await _paymentHeaders();
    headers['Idempotency-Key'] =
        'kisaan-embedded-$orderId-$amountCents';
    final response = await http
        .post(
          Uri.parse(
              '$kPaymentServerBaseUrl/create-embedded-payment-intent'),
          headers: headers,
          body: jsonEncode(<String, dynamic>{
            'orderId': orderId,
            'amountCents': amountCents,
            'branchId': selectedBranchId,
            'customerEmail': user?.email ?? '',
            'customerName': customerName,
          }),
        )
        .timeout(const Duration(seconds: 30));
    final decoded = jsonDecode(response.body);
    final data = decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{};
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(data['error']?.toString() ??
          'Embedded Stripe payment could not start.');
    }
    return data;
  }

  /// Verify an embedded PaymentIntent with Stripe through the server
  /// before creating or marking any order paid.
  Future<Map<String, dynamic>> verifyStripePaymentIntent(
      String paymentIntentId) async {
    final response = await http
        .get(
          Uri.parse(
              '$kPaymentServerBaseUrl/payment-intent/${Uri.encodeComponent(paymentIntentId)}'),
          headers: await _paymentHeaders(),
        )
        .timeout(const Duration(seconds: 30));
    final decoded = jsonDecode(response.body);
    final data = decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{};
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(data['error']?.toString() ??
          'Stripe payment could not be verified.');
    }
    return data;
  }

  /// Check a verified embedded payment matches this checkout. Returns
  /// an error message, or null when it is safe to create the paid
  /// order. This never trusts the browser success callback alone.
  Future<String?> verifyEmbeddedStripePayment({
    required String orderId,
    required String paymentIntentId,
    required int amountCents,
  }) async {
    final verified = await verifyStripePaymentIntent(paymentIntentId);
    if (verified['paid'] != true) {
      return 'Stripe payment is not completed yet. '
          'Status: ${verified['status'] ?? 'unknown'}.';
    }
    if (verified['orderId']?.toString() != orderId) {
      return 'Stripe payment does not match this order.';
    }
    final amountTotal = (verified['amountTotal'] as num?)?.toInt();
    if (amountTotal != amountCents) {
      return 'Stripe paid amount does not match the order total.';
    }
    if (verified['currency']?.toString().toLowerCase() != 'aud') {
      return 'Stripe payment currency does not match this order.';
    }
    return null;
  }

  /// Mark an existing pending order paid after embedded-payment
  /// server verification. Used when a bank authentication redirect
  /// returns after a pending order was already created.
  Future<String?> confirmStripePaymentIntentOrderPaid({
    required String orderId,
    required String paymentIntentId,
  }) async {
    ShopOrder? order;
    for (final item in orders) {
      if (item.id == orderId) order = item;
    }
    final amountCents =
        order == null ? null : (order.total * 100).round();
    final verified = await verifyStripePaymentIntent(paymentIntentId);
    if (verified['paid'] != true) {
      final status = verified['status']?.toString() ?? 'unknown';
      // Terminal decline/cancel: restore deductions + cart.
      // Processing/requires_action may still succeed, so those
      // keep the pending order and deductions until verified.
      if (status == 'canceled' ||
          status == 'cancelled' ||
          status == 'requires_payment_method') {
        final restored =
            await restoreUnpaidOrderDeductions(orderId);
        return 'Stripe payment was not completed (status: '
            '$status). $restored';
      }
      return 'Stripe payment is not completed yet. '
          'Status: $status.';
    }
    if (verified['orderId']?.toString() != orderId) {
      return 'Stripe payment does not match this order.';
    }
    final amountTotal = (verified['amountTotal'] as num?)?.toInt();
    if (amountCents != null && amountTotal != amountCents) {
      return 'Stripe paid amount does not match the order total.';
    }
    if (order != null) {
      order.paymentStatus = 'paid';
      order.paymentReference = paymentIntentId;
      order.stripePaymentIntentId = paymentIntentId;
      order.amountPaid = order.total;
      order.paymentUpdatedAt = DateTime.now();
      await _saveLocalOrders();
    }
    if (kFirebaseConfigured) {
      await FirebaseFirestore.instance.collection('orders').doc(orderId).set(
        <String, dynamic>{
          'paymentStatus': 'paid',
          'paymentReference': paymentIntentId,
          'stripePaymentIntentId': paymentIntentId,
          'amountPaid': order?.total,
          'paymentUpdatedAt': DateTime.now().toIso8601String(),
        },
        SetOptions(merge: true),
      );
    }
    notifyListeners();
    return null;
  }

  /// Create a real Stripe TEST hosted Checkout session on the Kisaan
  /// payment server. This is now the native-app fallback; the website
  /// uses the embedded Payment Element above.
  Future<Map<String, dynamic>> createStripeCheckoutSession({
    required String orderId,
    required int amountCents,
    required String successUrl,
    required String cancelUrl,
  }) async {
    final response = await http
        .post(
          Uri.parse('$kPaymentServerBaseUrl/create-checkout-session'),
          headers: await _paymentHeaders(),
          body: jsonEncode(<String, dynamic>{
            'orderId': orderId,
            'amountCents': amountCents,
            'branchId': selectedBranchId,
            'customerEmail': user?.email ?? '',
            'successUrl': successUrl,
            'cancelUrl': cancelUrl,
          }),
        )
        .timeout(const Duration(seconds: 30));
    final decoded = jsonDecode(response.body);
    final data = decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{};
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(
          data['error']?.toString() ?? 'Stripe checkout could not start.');
    }
    return data;
  }

  /// Verify a returned Checkout Session with Stripe through the server
  /// before marking the order paid.
  Future<Map<String, dynamic>> verifyStripeCheckoutSession(
      String sessionId) async {
    final response = await http
        .get(
          Uri.parse(
              '$kPaymentServerBaseUrl/checkout-session/${Uri.encodeComponent(sessionId)}'),
          headers: await _paymentHeaders(),
        )
        .timeout(const Duration(seconds: 30));
    final decoded = jsonDecode(response.body);
    final data = decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{};
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(
          data['error']?.toString() ?? 'Stripe payment could not be verified.');
    }
    return data;
  }

  /// Mark a pending Stripe order paid only after server verification
  /// of the Checkout Session and PaymentIntent amount.
  Future<String?> confirmStripeOrderPaid({
    required String orderId,
    required String sessionId,
  }) async {
    final verified = await verifyStripeCheckoutSession(sessionId);
    if (verified['paid'] != true) {
      final status = verified['status']?.toString() ?? '';
      if (status == 'expired' ||
          status == 'canceled' ||
          status == 'cancelled') {
        final restored =
            await restoreUnpaidOrderDeductions(orderId);
        return 'Stripe checkout $status before payment. $restored';
      }
      return 'Stripe payment is not completed yet. '
          'Status: ${verified['paymentStatus'] ?? verified['status'] ?? 'unknown'}.';
    }
    if (verified['orderId']?.toString() != orderId) {
      return 'Stripe payment does not match this order.';
    }
    ShopOrder? order;
    for (final item in orders) {
      if (item.id == orderId) order = item;
    }
    final amountTotal = (verified['amountTotal'] as num?)?.toInt();
    if (order != null &&
        amountTotal != null &&
        amountTotal != (order.total * 100).round()) {
      return 'Stripe paid amount does not match the order total.';
    }
    final paymentIntentId = verified['paymentIntentId']?.toString();
    if (order != null) {
      order.paymentStatus = 'paid';
      order.paymentReference = sessionId;
      order.stripePaymentIntentId = paymentIntentId;
      order.amountPaid = order.total;
      order.paymentUpdatedAt = DateTime.now();
      await _saveLocalOrders();
    }
    if (kFirebaseConfigured) {
      await FirebaseFirestore.instance.collection('orders').doc(orderId).set(
        <String, dynamic>{
          'paymentStatus': 'paid',
          'paymentReference': sessionId,
          'stripePaymentIntentId': paymentIntentId,
          'amountPaid': order?.total,
          'paymentUpdatedAt': DateTime.now().toIso8601String(),
        },
        SetOptions(merge: true),
      );
    }
    notifyListeners();
    return null;
  }

  Future<void> signOut() async {
    _signingOut = true;
    final signedInOwnerId = _cartOwnerId;
    cart.clear();
    selectedRedeemPoints = 0;
    appliedPromo = null;
    appliedGiftCard = null;
    _cartOwnerId = 'guest';
    _loadedCartKey = null;
    _cartLoadGeneration++;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (signedInOwnerId != 'guest') {
        for (final branchId in kAllBranchIds) {
          await prefs.remove(_cartKey(signedInOwnerId, branchId));
        }
      }
    } catch (_) {}
    guestMode = false;
    authRestoring = false;
    authProviderLabel = 'guest';
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('kisaan_guest_mode');
    } catch (_) {}
    if (kFirebaseConfigured) {
      try {
        if (!kIsWeb) await GoogleSignIn().signOut();
        await FirebaseAuth.instance.signOut();
      } catch (_) {
        // Ignore sign-out errors in the prototype phase.
      }
    }
    selectedRedeemPoints = 0;
    _ordersSub?.cancel();
    _ordersSub = null;
    _stopUserStreams();
    ordersFromFirestore = false;
    loyaltyAccount = null;
    loyaltyTransactions = <LoyaltyTransaction>[];
    await _loadLocalOrders();
    await _loadCartForCurrentOwner();
    _signingOut = false;
    notifyListeners();
  }

  StreamSubscription<dynamic>? _ordersSub;

  void _startCustomerOrders() {
    final currentUser = user;
    if (!kFirebaseConfigured || currentUser == null) return;
    _ordersSub?.cancel();
    _ordersSub = FirebaseFirestore.instance
        .collection('orders')
        .where('customerId', isEqualTo: currentUser.uid)
        .snapshots()
        .listen((snapshot) {
      orders = snapshot.docs
          .map((doc) => ShopOrder.fromMap(doc.id, doc.data()))
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      ordersFromFirestore = true;
      notifyListeners();
    }, onError: (Object error) {
      lastError = 'Orders load failed: $error';
      notifyListeners();
    });
  }

  void _startFirestore() {
    try {
      final db = FirebaseFirestore.instance;
      _subs.add(
        FirebaseAuth.instance.authStateChanges().listen((authUser) {
          authRestoring = false;
          if (authUser != null) {
            guestMode = false;
            SharedPreferences.getInstance()
                .then((prefs) => prefs.remove('kisaan_guest_mode'))
                .catchError((Object _) => false);
            unawaited(_activateCartOwner(authUser.uid,
                mergeGuestCart: true));
            final providers = authUser.providerData
                .map((info) => info.providerId)
                .toList();
            authProviderLabel = providers.contains('google.com')
                ? 'google'
                : providers.contains('facebook.com')
                    ? 'facebook'
                    : providers.contains('password')
                        ? 'email'
                        : authProviderLabel;
            _startCustomerOrders();
            _startFirebaseLoyalty();
            _startParityForUser();
            _loadCustomerSmartPrefs();
          } else {
            _stopUserStreams();
            if (!_signingOut && _cartOwnerId != 'guest') {
              // Session ended outside the sign-out button: do not
              // leave the previous customer's cart visible as guest.
              _cartOwnerId = 'guest';
              _loadedCartKey = null;
              cart.clear();
              unawaited(_loadCartForCurrentOwner());
            }
          }
          notifyListeners();
        }, onError: (Object error) {
          authRestoring = false;
          lastError = 'Session restore failed: $error';
          notifyListeners();
        }),
      );
      _subs.add(
        db.collection('products').snapshots().listen((snapshot) {
          products = snapshot.docs
              .map((doc) => Product.fromMap(doc.id, doc.data()))
              .toList()
            ..sort((a, b) => a.name.compareTo(b.name));
          catalogLoading = false;
          catalogFromFirestore = true;
          catalogError = null;
          usingSampleData = products.any((product) => product.isSample);
          _refreshLocalBackInStockNotifications();
          _reconcileCartWithProducts(save: true);
          notifyListeners();
        }, onError: (Object error) {
          catalogLoading = false;
          catalogError = 'Products could not load from Firestore: $error';
          lastError = catalogError;
          notifyListeners();
        }),
      );
      _subs.add(
        db.collection('categories').snapshots().listen((snapshot) {
          categories = mergeShopCategories(
            snapshot.docs
                .map((doc) => ShopCategory.fromMap(doc.id, doc.data()))
                .toList(),
          );
          categoriesFromFirestore = true;
          categoriesError = null;
          notifyListeners();
        }, onError: (Object error) {
          // Defaults keep chips working until updated rules publish.
          categoriesError = 'Categories load failed: $error';
          notifyListeners();
        }),
      );
      _subs.add(
        db.collection('offers').snapshots().listen((snapshot) {
          offers = snapshot.docs
              .map((doc) => Offer.fromMap(doc.id, doc.data()))
              .where((offer) => offer.isActive)
              .toList();
          offersFromFirestore = true;
          notifyListeners();
        }, onError: (Object error) {
          lastError = 'Offers load failed: $error';
          notifyListeners();
        }),
      );
      _subs.add(
        db
            .collection('loyalty_settings')
            .doc('main')
            .snapshots()
            .listen((snapshot) {
          final data = snapshot.data();
          if (data != null) {
            loyaltySettings = LoyaltySettings.fromMap(data);
            notifyListeners();
          }
        }, onError: (Object _) {}),
      );
      if (user != null) {
        _startCustomerOrders();
        _startFirebaseLoyalty();
        _startParityForUser();
      }
      // Rule-safe live queries: Firestore rules are not filters, so
      // query only documents Customer may read (active promos /
      // notifications, approved reviews). A disabled Admin item
      // leaves the query result and disappears here immediately;
      // a newly created active item appears without restart.
      _subs.add(db.collection('promo_codes').snapshots().listen((snap) {
        promoCodes = snap.docs.map((d) => PromoCode.fromMap(d.id, d.data())).where((p) => p.isActive).toList()
          ..sort((x, y) => x.code.compareTo(y.code));
        promoCodesFromFirestore = true; promoSyncError = null;
        final applied = appliedPromo;
        if (applied != null) {
          final match = promoCodes.where((p) => normalizePromoCode(p.code) == normalizePromoCode(applied.code)).toList();
          appliedPromo = match.isEmpty ? null : match.first;
        }
        notifyListeners();
      }, onError: (Object error) {
        promoCodes = <PromoCode>[];
        appliedPromo = null;
        promoSyncError = '$error'; lastError = 'Promo codes could not sync from Admin. Publish the updated firestore.rules in groceriesapps, then reopen Customer. $error';
        notifyListeners();
      }));
      _subs.add(db.collection('notifications').where('isActive', isEqualTo: true).snapshots().listen((snap) {
        notifications = snap.docs.map((d) => AppNotification.fromMap(d.id, d.data())).where((n) => n.isActive).toList()
          ..sort((x, y) => y.createdAt.compareTo(x.createdAt));
        for (final item in notifications) {
          if (readNotificationIds.contains(item.id)) item.isRead = true;
        }
        notifyListeners();
      }, onError: (Object error) {
        notifications = <AppNotification>[];
        lastError = 'Notifications could not sync from Admin. Publish the updated firestore.rules in groceriesapps. $error';
        notifyListeners();
      }));
      _subs.add(db.collection('reviews').where('status', isEqualTo: 'approved').snapshots().listen((snap) {
        reviews = snap.docs.map((d) => ShopReview.fromMap(d.id, d.data())).where((r) => r.status == 'approved').toList()
          ..sort((x, y) => y.createdAt.compareTo(x.createdAt));
        notifyListeners();
      }, onError: (Object error) {
        reviews = <ShopReview>[];
        lastError = 'Reviews could not sync. Publish the updated firestore.rules in groceriesapps. $error';
        notifyListeners();
      }));
      _subs.add(
        db.collection('store_settings').snapshots().listen(
          (snapshot) {
            settingsFromFirestore = snapshot.docs.isNotEmpty;
            for (final doc in snapshot.docs) {
              if (kAllBranchIds.contains(doc.id)) {
                settingsByBranch[doc.id] =
                    StoreSettings.fromMap(doc.id, doc.data());
              }
            }
            notifyListeners();
          },
          onError: (Object error) {
            lastError = 'Store settings load failed: $error';
            notifyListeners();
          },
        ),
      );
    } catch (error) {
      catalogLoading = false;
      catalogError = 'Firebase start failed: $error';
      lastError = catalogError;
    }
  }

  StreamSubscription<dynamic>? _loyaltyAccountSub;
  StreamSubscription<dynamic>? _loyaltyTxSub;
  StreamSubscription<dynamic>? _giftCardsSub;
  StreamSubscription<dynamic>? _referralsSub;
  StreamSubscription<dynamic>? _customerNotificationsSub;
  StreamSubscription<dynamic>? _backInStockRequestsSub;
  String? _userStreamsUid;

  void _stopUserStreams() {
    _loyaltyAccountSub?.cancel(); _loyaltyAccountSub = null;
    _loyaltyTxSub?.cancel(); _loyaltyTxSub = null;
    _giftCardsSub?.cancel(); _giftCardsSub = null;
    _referralsSub?.cancel(); _referralsSub = null;
    _customerNotificationsSub?.cancel(); _customerNotificationsSub = null;
    _backInStockRequestsSub?.cancel(); _backInStockRequestsSub = null;
    _userStreamsUid = null;
    customerNotifications = <AppNotification>[];
    backInStockStatus = <String, String>{};
    backInStockRequestIds = <String, String>{};
    giftCards = <GiftCard>[];
    referrals = <ReferralRecord>[];
    appliedGiftCard = null;
  }

  /// Live loyalty account + history: Admin point adjustments and
  /// earn/restore on completed/cancelled orders appear without
  /// restarting Customer. Creates a zero account once if missing.
  void _startFirebaseLoyalty() {
    final currentUser = user;
    if (!kFirebaseConfigured || currentUser == null) return;
    if (_userStreamsUid == currentUser.uid && _loyaltyAccountSub != null) return;
    final db = FirebaseFirestore.instance;
    final ref = db.collection('loyalty_accounts').doc(currentUser.uid);
    _loyaltyAccountSub?.cancel();
    var creating = false;
    _loyaltyAccountSub = ref.snapshots().listen((snapshot) async {
      if (snapshot.exists && snapshot.data() != null) {
        loyaltyAccount = LoyaltyAccount.fromMap(currentUser.uid, snapshot.data()!);
        notifyListeners();
      } else if (!creating) {
        creating = true;
        final suffix = currentUser.uid.length >= 4
            ? currentUser.uid.substring(0, 4).toUpperCase()
            : currentUser.uid.toUpperCase();
        loyaltyAccount = LoyaltyAccount(
          customerId: currentUser.uid,
          memberId: 'KF-M-$suffix',
          name: currentUser.displayName ?? 'Kisaan member',
          email: currentUser.email ?? '',
          homeBranchId: selectedBranchId,
        );
        try { await ref.set(loyaltyAccount!.toMap()); } catch (error) {
          lastError = 'Loyalty account could not be created. Publish the updated firestore.rules in groceriesapps. $error';
        }
        notifyListeners();
      }
    }, onError: (Object error) {
      lastError = 'Loyalty could not sync from Admin. Publish the updated firestore.rules in groceriesapps. $error';
      notifyListeners();
    });
    _loyaltyTxSub?.cancel();
    _loyaltyTxSub = db.collection('loyalty_transactions')
        .where('customerId', isEqualTo: currentUser.uid)
        .snapshots().listen((snapshot) {
      loyaltyTransactions = snapshot.docs
          .map((doc) => LoyaltyTransaction.fromMap(doc.id, doc.data()))
          .toList()
        ..sort((x, y) => y.createdAt.compareTo(x.createdAt));
      notifyListeners();
    }, onError: (Object error) {
      lastError = 'Loyalty history could not sync. $error';
      notifyListeners();
    });
  }

  /// Live owned gift cards + referrals: Admin creating, disabling
  /// or changing the balance of a claimed card, and approving a
  /// referral, update Customer immediately. Unclaimed Admin cards
  /// are claimed by code in Profile (rules: list is owner-only).
  void _startParityForUser() {
    final currentUser = user;
    if (!kFirebaseConfigured || currentUser == null) return;
    if (_userStreamsUid == currentUser.uid && _giftCardsSub != null) return;
    _userStreamsUid = currentUser.uid;
    final db = FirebaseFirestore.instance;
    _giftCardsSub?.cancel();
    _giftCardsSub = db.collection('gift_cards')
        .where('ownerId', isEqualTo: currentUser.uid)
        .snapshots().listen((snap) {
      giftCards = snap.docs.map((d) => GiftCard.fromMap(d.id, d.data())).toList()
        ..sort((x, y) => y.createdAt.compareTo(x.createdAt));
      final applied = appliedGiftCard;
      if (applied != null) {
        final match = giftCards.where((card) => card.code == applied.code && card.usable).toList();
        appliedGiftCard = match.isEmpty ? null : match.first;
      }
      notifyListeners();
    }, onError: (Object error) {
      lastError = 'Gift cards could not sync from Admin. Publish the updated firestore.rules in groceriesapps. $error';
      notifyListeners();
    });
    _referralsSub?.cancel();
    _referralsSub = db.collection('referrals')
        .where('friendId', isEqualTo: currentUser.uid)
        .snapshots().listen((snap) {
      referrals = snap.docs.map((d) => ReferralRecord.fromMap(d.id, d.data())).toList()
        ..sort((x, y) => y.createdAt.compareTo(x.createdAt));
      notifyListeners();
    }, onError: (Object error) {
      lastError = 'Referrals could not sync from Admin. Publish the updated firestore.rules in groceriesapps. $error';
      notifyListeners();
    });
    _customerNotificationsSub?.cancel();
    _customerNotificationsSub = db.collection('customer_notifications')
        .where('customerId', isEqualTo: currentUser.uid)
        .snapshots().listen((snap) {
      customerNotifications = snap.docs
          .map((d) => AppNotification.fromMap(d.id, d.data()))
          .where((item) => item.isActive)
          .toList()
        ..sort((x, y) => y.createdAt.compareTo(x.createdAt));
      notifyListeners();
    }, onError: (Object error) {
      lastError = 'Back-in-stock notifications could not sync. '
          'Publish the updated firestore.rules in groceriesapps. $error';
      notifyListeners();
    });
    _backInStockRequestsSub?.cancel();
    _backInStockRequestsSub = db.collection('back_in_stock_requests')
        .where('customerId', isEqualTo: currentUser.uid)
        .snapshots().listen((snap) {
      final nextStatus = <String, String>{};
      final nextIds = <String, String>{};
      for (final doc in snap.docs) {
        final data = doc.data();
        final productId = (data['productId'] ?? '').toString();
        final branchId = (data['branchId'] ?? '').toString();
        if (productId.isEmpty || branchId.isEmpty) continue;
        final key = _backInStockKey(productId, branchId);
        nextStatus[key] = (data['status'] ?? 'waiting').toString();
        nextIds[key] = doc.id;
        if (nextStatus[key] == 'waiting' ||
            nextStatus[key] == 'pending' ||
            nextStatus[key] == 'notified') {
          backInStockLocal.add(key);
        } else if (nextStatus[key] == 'completed') {
          backInStockLocal.remove(key);
        }
      }
      backInStockStatus = nextStatus;
      backInStockRequestIds = nextIds;
      _refreshLocalBackInStockNotifications();
      _saveSmartPrefs();
      notifyListeners();
    }, onError: (Object error) {
      lastError = 'Back-in-stock requests could not sync. '
          'Publish the updated firestore.rules in groceriesapps. $error';
      notifyListeners();
    });
  }

  Future<void> _loadLocalLoyalty() async {
    if (kFirebaseConfigured) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawAccount = prefs.getString('kisaan_loyalty_account');
      if (rawAccount != null && rawAccount.isNotEmpty) {
        final decoded = jsonDecode(rawAccount);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          loyaltyAccount = LoyaltyAccount.fromMap(
            (map['customerId'] ?? 'sample-member-1').toString(),
            map,
          );
        }
      }
      final rawTx = prefs.getString('kisaan_loyalty_transactions');
      if (rawTx != null && rawTx.isNotEmpty) {
        final decoded = jsonDecode(rawTx);
        if (decoded is List) {
          loyaltyTransactions = decoded
              .whereType<Map<dynamic, dynamic>>()
              .map((map) => LoyaltyTransaction.fromMap(
                    (map['id'] ?? '').toString(),
                    Map<String, dynamic>.from(map),
                  ))
              .toList();
        }
      }
      notifyListeners();
    } catch (_) {
      // Sample member defaults stay if local loyalty cannot be read.
    }
  }

  Future<void> _saveLocalLoyalty() async {
    if (kFirebaseConfigured) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final account = loyaltyAccount;
      if (account != null) {
        await prefs.setString(
          'kisaan_loyalty_account',
          jsonEncode(<String, dynamic>{
            'customerId': account.customerId,
            ...account.toMap(),
          }),
        );
      }
      await prefs.setString(
        'kisaan_loyalty_transactions',
        jsonEncode(
          loyaltyTransactions
              .map((tx) => <String, dynamic>{'id': tx.id, ...tx.toMap()})
              .toList(),
        ),
      );
    } catch (_) {
      // Ignore local save failures.
    }
  }

  Future<void> _loadLocalOrders() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('kisaan_customer_orders');
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        orders = decoded
            .whereType<Map<dynamic, dynamic>>()
            .map(
              (map) => ShopOrder.fromMap(
                (map['id'] ?? '').toString(),
                Map<String, dynamic>.from(map),
              ),
            )
            .toList();
        notifyListeners();
      }
    } catch (_) {
      // Local order history is best-effort in sample mode.
    }
  }

  Future<void> _saveLocalOrders() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(
        orders
            .map((order) => <String, dynamic>{'id': order.id, ...order.toMap()})
            .toList(),
      );
      await prefs.setString('kisaan_customer_orders', encoded);
    } catch (_) {
      // Ignore local save failures.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ordersSub?.cancel();
    for (final sub in _subs) {
      sub.cancel();
    }
    super.dispose();
  }
}

/// Encode a cart as productId -> quantity JSON for local storage.
/// Prices are deliberately not stored: restored items are priced
/// from live product/offer data, including current offer prices.
String encodePersistedCart(Map<String, int> cart) {
  final clean = <String, int>{};
  cart.forEach((id, qty) {
    if (id.trim().isNotEmpty && qty > 0) {
      clean[id] = qty > 999 ? 999 : qty;
    }
  });
  return jsonEncode(clean);
}

/// Decode a locally saved cart. Corrupt or legacy values return an
/// empty cart instead of crashing the restored session.
Map<String, int> decodePersistedCart(String? raw) {
  if (raw == null || raw.trim().isEmpty) return <String, int>{};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return <String, int>{};
    final cart = <String, int>{};
    decoded.forEach((key, value) {
      final id = key.toString().trim();
      final qty = value is num
          ? value.toInt()
          : int.tryParse(value.toString()) ?? 0;
      if (id.isNotEmpty && qty > 0) {
        cart[id] = qty > 999 ? 999 : qty;
      }
    });
    return cart;
  } catch (_) {
    return <String, int>{};
  }
}

/// Initialise Firebase only when real Kisaan Foods config is present.
/// Never crash the app on missing or placeholder config.
Future<void> initFirebaseIfConfigured() async {
  if (!kFirebaseConfigured) return;
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    if (kIsWeb) {
      await FirebaseAuth.instance.setPersistence(Persistence.LOCAL);
    }
  } catch (_) {
    // App continues in sample/local mode; fix config and restart.
  }
}
