import 'package:flutter/material.dart';

typedef StripeEmbeddedCreateIntent = Future<Map<String, dynamic>> Function();

typedef StripeEmbeddedConfirm = Future<Map<String, dynamic>> Function({
  required String returnUrl,
  required String customerName,
  required String customerEmail,
});

/// Native fallback placeholder. The checkout uses Stripe hosted
/// Checkout on Android/iOS; the embedded Payment Element is web-only
/// in this build.
class StripeEmbeddedPayment extends StatelessWidget {
  const StripeEmbeddedPayment({
    super.key,
    required this.createIntent,
    this.onConfirmReady,
    this.onReadyChanged,
    this.onIntentCreated,
    this.onError,
  });

  final StripeEmbeddedCreateIntent createIntent;
  final ValueChanged<StripeEmbeddedConfirm?>? onConfirmReady;
  final ValueChanged<bool>? onReadyChanged;
  final ValueChanged<String>? onIntentCreated;
  final ValueChanged<String>? onError;

  @override
  Widget build(BuildContext context) {
    return const SizedBox.shrink();
  }
}
