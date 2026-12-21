// Kisaan Foods Firebase configuration.
//
// Web is configured for the GroceriesApps Firebase project
// (projectId: groceriesapps) from the registered Kisaan Customer Web app.
// Android and iOS are still placeholders until those apps are registered
// in the same project; kFirebaseConfigured is true on web only, so native
// builds stay in sample/local mode and never initialise with placeholders.
//
// Still required in Firebase Console before sign-in works:
// Authentication > enable Google, Facebook and Email/Password,
// create Firestore, publish firestore.rules. Facebook needs a Meta app:
// redirect URI https://groceriesapps.firebaseapp.com/__/auth/handler
// and the Meta App Secret goes only in Firebase Console, never in the app.

import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// True on web (configured). False on Android/iOS until their real
/// Firebase apps are registered and the placeholder values below replaced.
const bool kFirebaseConfigured = kIsWeb;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) return web;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      default:
        return web;
    }
  }

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyAlly9ZNFyHJjpLTpnCAYsL8lFBkeWsKaE',
    appId: '1:260599259499:web:e64373487e141c6966ac2e',
    messagingSenderId: '260599259499',
    projectId: 'groceriesapps',
    authDomain: 'groceriesapps.firebaseapp.com',
    storageBucket: 'groceriesapps.firebasestorage.app',
    measurementId: 'G-EK74BC8CTC',
  );

  // TODO: register Android app com.kisaanfoods.customer in the
  // groceriesapps project and replace every REPLACE_WITH value.
  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'REPLACE_WITH_ANDROID_API_KEY',
    appId: 'REPLACE_WITH_ANDROID_APP_ID',
    messagingSenderId: 'REPLACE_WITH_SENDER_ID',
    projectId: 'REPLACE_WITH_PROJECT_ID',
    storageBucket: 'REPLACE_WITH_PROJECT_ID.appspot.com',
  );

  // TODO: register iOS app com.kisaanfoods.customer in the
  // groceriesapps project and replace every REPLACE_WITH value.
  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: 'REPLACE_WITH_IOS_API_KEY',
    appId: 'REPLACE_WITH_IOS_APP_ID',
    messagingSenderId: 'REPLACE_WITH_SENDER_ID',
    projectId: 'REPLACE_WITH_PROJECT_ID',
    storageBucket: 'REPLACE_WITH_PROJECT_ID.appspot.com',
    iosBundleId: 'com.kisaanfoods.customer',
  );
}
