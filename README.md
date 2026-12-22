# Kisaan Foods - Customer App

Flutter Customer app for Kisaan Foods, a client's grocery business
with TWO branches (confirmed by Ramesh 2026-12-21):

| Branch | Address | Hours | Phone |
|---|---|---|---|
| Cobblebank (default) | 5/223 Bridge Road, Cobblebank VIC 3338 | 9am-9pm daily | 0468 431 127 |
| Delahey | Shop 1/350 Taylors Rd, Delahey VIC 3037 | 10am-9pm daily | (03) 7300 6703 |

Branch facts are search/social-derived and still owner-to-confirm.
Indian, Pakistani, Fiji and Sri Lankan products. See
`EXTRACTED_DATA.md` in this repo for extracted products/sources.
Companion Admin app: repo `rpgramesh/SRM_Groceries_AdminApp`.
Package / bundle ID: `com.kisaanfoods.customer`.

GitHub repo: `rpgramesh/SRM_Groceries_CustomerApp` (v8, 1.7.0+8). Changes are checked
in to GitHub by Muse; Ramesh pulls on his Mac.

## Run (sample mode, no Firebase needed)

```bash
flutter pub get
flutter run -d chrome --web-port 7360
```

Opens immediately in sample/local mode: 71 extracted real
product/brand names with clearly labelled SAMPLE prices (no real
prices were found; sample prices must never be charged), branch
selector saved on device, cart capped at branch stock with
"Only X left" shown at 5 or less (Maggi sample stock is 4 at
Cobblebank), pickup checkout pay at counter
(no payment taken, no Stripe yet), orders and reorder. In sample
mode Customer and Admin do not share live data yet.

## Firebase

`lib/firebase_options.dart` is a placeholder with
`kFirebaseConfigured = false`. A NEW client-owned Firebase project
is required before live shared data. Never reuse the Delhi Nights
Firebase project, its config files, keys, keystores or assets.
Never commit `.env`, `key.properties`, keystores or service-account
keys. Shared contract with Admin: `products`, `orders`, `offers`,
`store_settings/cobblebank`, `store_settings/delahey`,
`stock_movements` (staff only, Admin), `staff/{uid}`; one identical
merged `firestore.rules` in both apps.

## Assets note

Exact logo supplied by Ramesh 2026-12-21 belongs at
`assets/images/kisaan_logo.png`. Binary files (29: logo + launcher/web/iOS icons)
cannot be pushed by the GitHub connector (UTF-8 text only) and still
need a separate binary upload; until then a clone alone will miss
logo/icons and will not build/run cleanly.

## Loyalty points (v5)

Kisaan Rewards: earn 1 point per A$1 paid on a completed pickup
order, redeem 200 points = A$10 off at cart/checkout (minimum 200
points, maximum 50% of cart). Tiers Bronze / Silver (500 lifetime)
/ Gold (1500 lifetime). Firestore: `loyalty_accounts/{uid}`,
`loyalty_transactions/{id}`, `loyalty_settings/main` in the shared
merged `firestore.rules`. Sample members are labelled SAMPLE.


## POS payment providers (v7)

Admin POS supports Cash, External EFTPOS, Zeller, Square, Bank transfer and Other, including split parts with provider/status/reference/auth. Terminal payments are manual confirmations until merchant API setup is connected server-side; credentials never go in the app. See root README v7 section.

## v9 auth + payments (1.8.0+9)

Google/Facebook/email sign-in pages, guest/sample mode, Stripe test
checkout (Customer) and Admin Payments tab. See root README v9
section for Firebase/Meta/Stripe setup. Secrets never in app/chat.

## Barcode labels (v12, 1.11.0+12)

Tap a product to see its detail with barcode graphic: Kisaan
internal EAN-13 label code (KF ...) plus manufacturer barcode
when known. Admin generates/prints the shelf labels.
