// Customer smart features (v27): core-label languages, substitution
// options and the order-status timeline. Product/order data stays in
// models.dart/store.dart; this file is labels + small shared widgets.

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'models.dart';

class AppLanguage {
  const AppLanguage(this.code, this.label, this.nativeLabel, this.speechLocale);
  final String code;
  final String label;
  final String nativeLabel;
  final String speechLocale;
}

const List<AppLanguage> kAppLanguages = <AppLanguage>[
  AppLanguage('en', 'English', 'English', 'en_AU'),
  AppLanguage('ta', 'Tamil', 'தமிழ்', 'ta_IN'),
  AppLanguage('te', 'Telugu', 'తెలుగు', 'te_IN'),
  AppLanguage('hi', 'Hindi', 'हिन्दी', 'hi_IN'),
  AppLanguage('pa', 'Punjabi', 'ਪੰਜਾਬੀ', 'pa_IN'),
];

AppLanguage languageByCode(String? code) {
  for (final language in kAppLanguages) {
    if (language.code == code) return language;
  }
  return kAppLanguages.first;
}

/// Core labels only (nav/search/cart/profile/checkout headings and the
/// new smart-feature labels). Product names, prices and long help text
/// stay as supplied by the store.
class AppLabels {
  const AppLabels(this._values);
  final Map<String, String> _values;
  String _get(String key) => _values[key] ?? _en[key] ?? key;

  String get home => _get('home');
  String get shop => _get('shop');
  String get cart => _get('cart');
  String get orders => _get('orders');
  String get profile => _get('profile');
  String get searchHint => _get('searchHint');
  String get searchShort => _get('searchShort');
  String get favourites => _get('favourites');
  String get recentlyViewed => _get('recentlyViewed');
  String get popular => _get('popular');
  String get seeAll => _get('seeAll');
  String get offers => _get('offers');
  String get checkout => _get('checkout');
  String get pickupCheckout => _get('pickupCheckout');
  String get yourCart => _get('yourCart');
  String get items => _get('items');
  String get notifyMe => _get('notifyMe');
  String get soldOut => _get('soldOut');
  String get reorder => _get('reorder');
  String get language => _get('language');
  String get substitutionTitle => _get('substitutionTitle');
  String substitutionLabel(String value) =>
      _get('sub_${normalizeSubstitutionPreference(value)}');

  static AppLabels of(String? code) =>
      AppLabels(_byCode[languageByCode(code).code] ?? _en);

  static const Map<String, String> _en = <String, String>{
    'home': 'Home', 'shop': 'Shop', 'cart': 'Cart', 'orders': 'Orders',
    'profile': 'Profile', 'searchShort': 'Search', 'searchHint': 'Search atta, rice, paneer...',
    'favourites': 'Favourites', 'recentlyViewed': 'Recently viewed',
    'popular': 'Popular groceries', 'seeAll': 'See all', 'offers': 'Offers',
    'checkout': 'Checkout', 'pickupCheckout': 'Pickup checkout',
    'yourCart': 'Your cart', 'items': 'Items', 'notifyMe': 'Notify me',
    'soldOut': 'Sold out', 'reorder': 'Reorder again', 'language': 'Language',
    'substitutionTitle': 'If an item is unavailable',
    'sub_allow_similar': 'Allow similar',
    'sub_call_me': 'Call me',
    'sub_no_substitution': 'No substitution',
  };

  static const Map<String, Map<String, String>> _byCode =
      <String, Map<String, String>>{
    'en': _en,
    'ta': <String, String>{
      'home': 'முகப்பு', 'shop': 'கடை', 'cart': 'கூடை', 'orders': 'ஆர்டர்கள்',
      'profile': 'சுயவிவரம்', 'searchShort': 'தேடுக', 'searchHint': 'அட்டா, அரிசி, பன்னீர் தேடுக...',
      'favourites': 'பிடித்தவை', 'recentlyViewed': 'சமீபத்தில் பார்த்தவை',
      'popular': 'பிரபலமான மளிகை', 'seeAll': 'அனைத்தையும் காண்க',
      'offers': 'சலுகைகள்', 'checkout': 'செக்அவுட்',
      'pickupCheckout': 'பிக்கப் செக்அவுட்', 'yourCart': 'உங்கள் கூடை',
      'items': 'பொருட்கள்', 'notifyMe': 'எனக்கு தெரிவி',
      'soldOut': 'விற்றுத் தீர்ந்தது', 'reorder': 'மீண்டும் ஆர்டர்',
      'language': 'மொழி', 'substitutionTitle': 'பொருள் இல்லையெனில்',
      'sub_allow_similar': 'ஒத்த பொருள் சரி',
      'sub_call_me': 'என்னை அழைக்கவும்',
      'sub_no_substitution': 'மாற்று வேண்டாம்',
    },
    'te': <String, String>{
      'home': 'హోమ్', 'shop': 'దుకాణం', 'cart': 'కార్ట్', 'orders': 'ఆర్డర్లు',
      'profile': 'ప్రొఫైల్', 'searchShort': 'వెతకండి', 'searchHint': 'అటా, బియ్యం, పనీర్ వెతకండి...',
      'favourites': 'ఇష్టమైనవి', 'recentlyViewed': 'ఇటీవల చూసినవి',
      'popular': 'ప్రసిద్ధ కిరాణా', 'seeAll': 'అన్నీ చూడండి',
      'offers': 'ఆఫర్లు', 'checkout': 'చెక్అవుట్',
      'pickupCheckout': 'పికప్ చెక్అవుట్', 'yourCart': 'మీ కార్ట్',
      'items': 'వస్తువులు', 'notifyMe': 'నాకు తెలియజేయండి',
      'soldOut': 'అయిపోయింది', 'reorder': 'మళ్లీ ఆర్డర్ చేయండి',
      'language': 'భాష', 'substitutionTitle': 'వస్తువు లేకపోతే',
      'sub_allow_similar': 'ఇలాంటిది సరే',
      'sub_call_me': 'నన్ను కాల్ చేయండి',
      'sub_no_substitution': 'ప్రత్యామ్నాయం వద్దు',
    },
    'hi': <String, String>{
      'home': 'होम', 'shop': 'दुकान', 'cart': 'कार्ट', 'orders': 'ऑर्डर',
      'profile': 'प्रोफ़ाइल', 'searchShort': 'खोजें', 'searchHint': 'आटा, चावल, पनीर खोजें...',
      'favourites': 'पसंदीदा', 'recentlyViewed': 'हाल में देखे गए',
      'popular': 'लोकप्रिय किराना', 'seeAll': 'सभी देखें',
      'offers': 'ऑफ़र', 'checkout': 'चेकआउट',
      'pickupCheckout': 'पिकअप चेकआउट', 'yourCart': 'आपका कार्ट',
      'items': 'सामान', 'notifyMe': 'मुझे सूचित करें',
      'soldOut': 'बिक गया', 'reorder': 'फिर से ऑर्डर करें',
      'language': 'भाषा', 'substitutionTitle': 'सामान न हो तो',
      'sub_allow_similar': 'मिलता-जुलता ठीक है',
      'sub_call_me': 'मुझे कॉल करें',
      'sub_no_substitution': 'कोई विकल्प नहीं',
    },
    'pa': <String, String>{
      'home': 'ਹੋਮ', 'shop': 'ਦੁਕਾਨ', 'cart': 'ਕਾਰਟ', 'orders': 'ਆਰਡਰ',
      'profile': 'ਪ੍ਰੋਫ਼ਾਈਲ', 'searchShort': 'ਖੋਜੋ', 'searchHint': 'ਆਟਾ, ਚਾਵਲ, ਪਨੀਰ ਖੋਜੋ...',
      'favourites': 'ਮਨਪਸੰਦ', 'recentlyViewed': 'ਹਾਲ ਹੀ ਵਿੱਚ ਵੇਖੇ',
      'popular': 'ਪ੍ਰਸਿੱਧ ਕਰਿਆਨਾ', 'seeAll': 'ਸਭ ਵੇਖੋ',
      'offers': 'ਆਫ਼ਰ', 'checkout': 'ਚੈਕਆਉਟ',
      'pickupCheckout': 'ਪਿਕਅੱਪ ਚੈਕਆਉਟ', 'yourCart': 'ਤੁਹਾਡਾ ਕਾਰਟ',
      'items': 'ਵਸਤਾਂ', 'notifyMe': 'ਮੈਨੂੰ ਦੱਸੋ',
      'soldOut': 'ਵਿਕ ਗਿਆ', 'reorder': 'ਮੁੜ ਆਰਡਰ ਕਰੋ',
      'language': 'ਭਾਸ਼ਾ', 'substitutionTitle': 'ਵਸਤੂ ਨਾ ਹੋਵੇ ਤਾਂ',
      'sub_allow_similar': 'ਮਿਲਦੀ-ਜੁਲਦੀ ਠੀਕ ਹੈ',
      'sub_call_me': 'ਮੈਨੂੰ ਕਾਲ ਕਰੋ',
      'sub_no_substitution': 'ਕੋਈ ਬਦਲ ਨਹੀਂ',
    },
  };
}

/// Timeline step index for an existing order status, or -1 cancelled.
/// Existing flow: new -> packing -> ready -> completed / cancelled.
/// Accepted/confirmed (if Admin adds it) sits between Placed and Packing.
int orderTimelineStep(String status) {
  switch (status.trim().toLowerCase()) {
    case 'new':
    case 'placed':
    case 'pending':
      return 0;
    case 'accepted':
    case 'confirmed':
      return 1;
    case 'packing':
    case 'preparing':
    case 'in_progress':
      return 2;
    case 'ready':
    case 'ready_for_pickup':
      return 3;
    case 'completed':
    case 'complete':
    case 'picked_up':
      return 4;
    case 'cancelled':
    case 'canceled':
      return -1;
    default:
      return 0;
  }
}

String orderStatusLabel(String status) {
  switch (orderTimelineStep(status)) {
    case -1:
      return 'Cancelled';
    case 1:
      return 'Accepted';
    case 2:
      return 'Packing';
    case 3:
      return 'Ready';
    case 4:
      return 'Completed';
    default:
      return 'Placed';
  }
}

class OrderStatusTimeline extends StatelessWidget {
  const OrderStatusTimeline({super.key, required this.status});
  final String status;

  static const List<String> _steps = <String>[
    'Placed', 'Accepted', 'Packing', 'Ready', 'Completed',
  ];

  @override
  Widget build(BuildContext context) {
    final current = orderTimelineStep(status);
    if (current < 0) {
      return const Row(
        children: <Widget>[
          Icon(Icons.cancel_outlined, size: 18, color: Color(0xFFB3261E)),
          SizedBox(width: 6),
          Text(
            'Cancelled',
            style: TextStyle(
              color: Color(0xFFB3261E),
              fontWeight: FontWeight.w900,
              fontSize: 12.5,
            ),
          ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (var i = 0; i < _steps.length; i++) ...<Widget>[
          Expanded(
            child: Column(
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Container(
                        height: 2,
                        color: i == 0
                            ? Colors.transparent
                            : (i <= current ? kGreen : const Color(0xFFE8DCC0)),
                      ),
                    ),
                    Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i <= current ? kGreen : Colors.white,
                        border: Border.all(
                          color: i <= current ? kGreen : kGold,
                          width: 1.4,
                        ),
                      ),
                      child: Icon(
                        i < current
                            ? Icons.check
                            : (i == current
                                ? Icons.circle
                                : Icons.circle_outlined),
                        size: i == current ? 8 : 12,
                        color: i <= current ? Colors.white : kGold,
                      ),
                    ),
                    Expanded(
                      child: Container(
                        height: 2,
                        color: i == _steps.length - 1
                            ? Colors.transparent
                            : (i < current ? kGreen : const Color(0xFFE8DCC0)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  _steps[i],
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight:
                        i == current ? FontWeight.w900 : FontWeight.w600,
                    color: i <= current ? kGreen : kMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
