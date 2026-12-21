// Customer app state. Runs in sample/local mode until Kisaan Foods Firebase
// is configured (see firebase_options.dart), then reads products/offers/
// settings from Firestore and writes orders to the shared orders collection.

import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_options.dart';
import 'models.dart';
import 'sample_data.dart';

class CustomerStore extends ChangeNotifier {
  CustomerStore() {
    products = sampleProducts();
    offers = sampleOffers();
    _loadSelectedBranch();
    _loadLocalOrders();
    _loadLocalLoyalty();
    if (kFirebaseConfigured) {
      _startFirestore();
    }
  }

  List<Product> products = <Product>[];
  List<Offer> offers = <Offer>[];

  /// Per-branch settings: store_settings/cobblebank and
  /// store_settings/delahey in Firestore.
  Map<String, StoreSettings> settingsByBranch = defaultBranchSettings();

  /// Selected pickup branch, saved on this device. Default Cobblebank.
  String selectedBranchId = kDefaultBranchId;

  Branch get branch => branchById(selectedBranchId);

  StoreSettings get settings =>
      settingsByBranch[selectedBranchId] ??
      StoreSettings.forBranch(selectedBranchId);

  List<Offer> get visibleOffers =>
      offers.where((offer) => offer.activeAt(selectedBranchId)).toList();

  /// Switch pickup branch. The caller confirms first when the cart has
  /// items; switching always clears the cart so an order can never be
  /// silently sent to the wrong branch.
  Future<void> setBranch(String branchId) async {
    if (branchId == selectedBranchId) return;
    selectedBranchId = branchById(branchId).id;
    cart.clear();
    selectedRedeemPoints = 0;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('kisaan_selected_branch', selectedBranchId);
    } catch (_) {
      // Branch choice still applies for this session.
    }
  }

  Future<void> _loadSelectedBranch() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString('kisaan_selected_branch');
      if (saved != null && kAllBranchIds.contains(saved)) {
        selectedBranchId = saved;
        notifyListeners();
      }
    } catch (_) {
      // Keep the Cobblebank default.
    }
  }
  final Map<String, int> cart = <String, int>{};
  List<ShopOrder> orders = <ShopOrder>[];

  // ---- Loyalty points (v5) ----
  LoyaltySettings loyaltySettings = LoyaltySettings();

  /// Current member account. Sample/local mode starts with the labelled
  /// sample Silver member so redeem/history can be checked; with
  /// Firebase it is replaced by loyalty_accounts/{uid} after sign-in.
  LoyaltyAccount? loyaltyAccount = sampleLoyaltyAccounts().first;
  List<LoyaltyTransaction> loyaltyTransactions =
      sampleLoyaltyTransactions()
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
    final total = cartTotal - loyaltyDiscount;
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

  bool usingSampleData = true;
  String? lastError;

  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];

  bool get firebaseReady => kFirebaseConfigured;

  User? get user {
    if (!kFirebaseConfigured) return null;
    try {
      return FirebaseAuth.instance.currentUser;
    } catch (_) {
      return null;
    }
  }

  Product? productById(String id) {
    for (final product in products) {
      if (product.id == id) return product;
    }
    return null;
  }

  int qtyInCart(String productId) => cart[productId] ?? 0;

  int get cartCount => cart.values.fold(0, (sum, qty) => sum + qty);

  double get cartTotal {
    var total = 0.0;
    cart.forEach((id, qty) {
      final product = productById(id);
      if (product != null) total += product.price * qty;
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
            price: product.price,
            qty: qty,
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
    notifyListeners();
  }

  void setQty(Product product, int qty) {
    if (qty <= 0) {
      cart.remove(product.id);
    } else {
      final branchStock = product.stockAt(selectedBranchId);
      cart[product.id] = qty > branchStock ? branchStock : qty;
    }
    notifyListeners();
  }

  void clearCart() {
    cart.clear();
    selectedRedeemPoints = 0;
    notifyListeners();
  }

  void reorder(ShopOrder order) {
    for (final item in order.items) {
      final product = productById(item.productId);
      if (product != null && !product.soldOutAt(selectedBranchId)) {
        final next = qtyInCart(product.id) + item.qty;
        final branchStock = product.stockAt(selectedBranchId);
        cart[product.id] = next > branchStock ? branchStock : next;
      }
    }
    notifyListeners();
  }

  Future<ShopOrder> placePickupOrder({
    required String name,
    required String phone,
    required String pickupTime,
  }) async {
    final items = cartItems;
    final subtotal = cartTotal;
    final redeemPoints = effectiveRedeemPoints;
    final discount = loyaltySettings.discountForPoints(redeemPoints);
    final payable = subtotal - discount < 0 ? 0.0 : subtotal - discount;
    final account = canUseLoyalty ? loyaltyAccount : null;
    final code =
        'KF-${1000 + (DateTime.now().millisecondsSinceEpoch % 9000)}';
    final order = ShopOrder(
      id: 'order-${DateTime.now().millisecondsSinceEpoch}',
      pickupCode: code,
      customerName: name,
      customerPhone: phone,
      customerId: user?.uid ?? account?.customerId ?? 'guest',
      items: items,
      total: payable,
      pickupTime: pickupTime,
      createdAt: DateTime.now(),
      branchId: branch.id,
      branchName: branch.name,
      branchAddress: branch.address,
      paymentMethod: 'Pay at counter',
      isSample: usingSampleData,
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
    orders = <ShopOrder>[order, ...orders];
    clearCart();
    await _saveLocalOrders();
    await _saveLocalLoyalty();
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
        await batch.commit();
      } catch (error) {
        lastError = 'Order saved on this device. Cloud save failed: $error';
      }
    }
    notifyListeners();
    return order;
  }

  Future<String?> signInWithGoogle() async {
    if (!kFirebaseConfigured) {
      return 'Sample mode: add Kisaan Foods Firebase config to enable sign-in.';
    }
    try {
      final googleUser = await GoogleSignIn().signIn();
      if (googleUser == null) return 'Sign-in cancelled.';
      final googleAuth = await googleUser.authentication;
      final credential = GoogleAuthProvider.credential(
        accessToken: googleAuth.accessToken,
        idToken: googleAuth.idToken,
      );
      await FirebaseAuth.instance.signInWithCredential(credential);
      await _loadFirebaseLoyalty();
      notifyListeners();
      return null;
    } catch (error) {
      return 'Google sign-in failed: $error';
    }
  }

  Future<void> signOut() async {
    if (!kFirebaseConfigured) return;
    try {
      await GoogleSignIn().signOut();
      await FirebaseAuth.instance.signOut();
    } catch (_) {
      // Ignore sign-out errors in the prototype phase.
    }
    selectedRedeemPoints = 0;
    notifyListeners();
  }

  void _startFirestore() {
    try {
      final db = FirebaseFirestore.instance;
      _subs.add(
        db.collection('products').snapshots().listen((snapshot) {
          if (snapshot.docs.isNotEmpty) {
            products = snapshot.docs
                .map((doc) => Product.fromMap(doc.id, doc.data()))
                .toList();
            usingSampleData = products.any((product) => product.isSample);
            notifyListeners();
          }
        }, onError: (Object error) {
          lastError = 'Products load failed: $error';
          notifyListeners();
        }),
      );
      _subs.add(
        db.collection('offers').snapshots().listen((snapshot) {
          if (snapshot.docs.isNotEmpty) {
            offers = snapshot.docs
                .map((doc) => Offer.fromMap(doc.id, doc.data()))
                .where((offer) => offer.isActive)
                .toList();
            notifyListeners();
          }
        }, onError: (Object _) {}),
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
        _loadFirebaseLoyalty();
      }
      _subs.add(
        db.collection('store_settings').snapshots().listen(
          (snapshot) {
            for (final doc in snapshot.docs) {
              if (kAllBranchIds.contains(doc.id)) {
                settingsByBranch[doc.id] =
                    StoreSettings.fromMap(doc.id, doc.data());
              }
            }
            notifyListeners();
          },
          onError: (Object _) {},
        ),
      );
    } catch (error) {
      lastError = 'Firebase start failed: $error';
    }
  }

  /// Load (or create with zero balance) this member's loyalty account
  /// and history from Firestore. New members start at 0 points; points
  /// are only added by Admin completing orders or adjusting.
  Future<void> _loadFirebaseLoyalty() async {
    final currentUser = user;
    if (!kFirebaseConfigured || currentUser == null) return;
    try {
      final db = FirebaseFirestore.instance;
      final ref = db.collection('loyalty_accounts').doc(currentUser.uid);
      final snapshot = await ref.get();
      if (snapshot.exists && snapshot.data() != null) {
        loyaltyAccount =
            LoyaltyAccount.fromMap(currentUser.uid, snapshot.data()!);
      } else {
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
        await ref.set(loyaltyAccount!.toMap());
      }
      final txSnapshot = await db
          .collection('loyalty_transactions')
          .where('customerId', isEqualTo: currentUser.uid)
          .get();
      loyaltyTransactions = txSnapshot.docs
          .map((doc) => LoyaltyTransaction.fromMap(doc.id, doc.data()))
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      notifyListeners();
    } catch (error) {
      lastError = 'Loyalty load failed: $error';
      notifyListeners();
    }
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
    for (final sub in _subs) {
      sub.cancel();
    }
    super.dispose();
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
  } catch (_) {
    // App continues in sample/local mode; fix config and restart.
  }
}
