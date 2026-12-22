// Apple Wallet loyalty pass service.
//
// Real Apple Wallet needs: Apple Developer account, Pass Type ID,
// Pass Type ID certificate + WWDR certificate on a SERVER, signed
// .pkpass returned by AppleWalletConfig.passEndpoint (models.dart).
// Certificates/private keys must never be in the app or Firestore.
// Until configured this returns setup-pending, never fake success.
// iOS native hook: AppDelegate MethodChannel
// com.kisaanfoods.customer/apple_wallet -> PKAddPassesViewController.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'models.dart';

class AppleWalletResult {
  const AppleWalletResult(this.ok, this.message);
  final bool ok;
  final String message;
}

class AppleWalletService {
  static const MethodChannel _channel =
      MethodChannel('com.kisaanfoods.customer/apple_wallet');

  static bool get isConfigured => AppleWalletConfig.isConfigured;

  static const String setupMessage =
      'Apple Wallet setup pending: needs Apple Developer Pass Type ID '
      'certificate and a signed .pkpass server. Your Wallet barcode '
      'below works at POS now.';

  /// Pass data the server will sign. Shown for setup/testing only.
  static String passPayloadJson(
    LoyaltyAccount account,
    LoyaltySettings settings,
  ) =>
      const JsonEncoder.withIndent('  ')
          .convert(appleWalletPassPayload(account, settings));

  static Future<AppleWalletResult> addToAppleWallet(
    LoyaltyAccount account,
    LoyaltySettings settings,
  ) async {
    if (!isConfigured) {
      return const AppleWalletResult(false, setupMessage);
    }
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return const AppleWalletResult(
        false,
        'Add to Apple Wallet works on iPhone. '
        'Use the Wallet barcode on this device.',
      );
    }
    try {
      final result = await _channel.invokeMethod<bool>(
        'addPassFromUrl',
        <String, dynamic>{
          'url': AppleWalletConfig.passEndpoint,
          'memberId': account.memberId,
          'passPayload': appleWalletPassPayload(account, settings),
        },
      );
      return AppleWalletResult(
        result ?? false,
        (result ?? false)
            ? 'Apple Wallet pass opened.'
            : 'Apple Wallet pass could not be added.',
      );
    } on MissingPluginException {
      return const AppleWalletResult(false, setupMessage);
    } on PlatformException catch (error) {
      return AppleWalletResult(
        false,
        error.message ?? 'Apple Wallet pass could not be added.',
      );
    }
  }
}
