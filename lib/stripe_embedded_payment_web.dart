// Embedded Stripe Payment Element for Flutter Web.
//
// The card form is Stripe's own iframe mounted inside the Kisaan
// Foods checkout sheet. Card numbers go directly to Stripe and never
// enter Flutter, Firestore or the payment server.

import 'dart:async';
// ignore: deprecated_member_use
import 'dart:html' as html;
// ignore: deprecated_member_use
import 'dart:js_util' as js_util;
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';

import 'app_theme.dart';

typedef StripeEmbeddedCreateIntent = Future<Map<String, dynamic>> Function();

typedef StripeEmbeddedConfirm = Future<Map<String, dynamic>> Function({
  required String returnUrl,
  required String customerName,
  required String customerEmail,
});

class StripeEmbeddedPayment extends StatefulWidget {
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
  State<StripeEmbeddedPayment> createState() =>
      _StripeEmbeddedPaymentState();
}

class _StripeEmbeddedPaymentState extends State<StripeEmbeddedPayment> {
  late final html.DivElement _container;
  late final html.DivElement _mount;
  late final String _viewType;

  dynamic _stripe;
  dynamic _elements;
  dynamic _paymentElement;
  String? _clientSecret;
  String? _paymentIntentId;
  bool _loading = true;
  bool _ready = false;
  bool _confirming = false;
  String? _error;
  int _setupGeneration = 0;

  @override
  void initState() {
    super.initState();
    _mount = html.DivElement()
      ..style.width = '100%'
      ..style.boxSizing = 'border-box';
    _container = html.DivElement()
      ..style.width = '100%'
      ..style.minHeight = '100%'
      ..style.boxSizing = 'border-box'
      ..style.padding = '14px'
      ..style.backgroundColor = '#FFFFFF'
      ..style.border = '1px solid #E8DCC0'
      ..style.borderRadius = '16px'
      ..style.fontFamily = 'Arial, sans-serif'
      ..append(_mount);
    _viewType =
        'kisaan-stripe-payment-element-${DateTime.now().microsecondsSinceEpoch}';
    // ignore: undefined_prefixed_name
    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int viewId) => _container,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _setup());
  }

  @override
  void dispose() {
    _setupGeneration++;
    try {
      if (_paymentElement != null) {
        js_util.callMethod(_paymentElement, 'destroy', <dynamic>[]);
      }
    } catch (_) {
      // The iframe is being removed with the checkout sheet anyway.
    }
    super.dispose();
  }

  Future<void> _setup() async {
    final generation = ++_setupGeneration;
    _setReady(false);
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    _mount.text = 'Loading secure Stripe card form...';
    _mount.style
      ..color = '#173D2A'
      ..fontWeight = '700'
      ..padding = '18px 4px';
    try {
      final intent = await widget.createIntent();
      if (!mounted || generation != _setupGeneration) return;
      final publishableKey = intent['publishableKey']?.toString() ?? '';
      final clientSecret = intent['clientSecret']?.toString() ?? '';
      final paymentIntentId =
          intent['paymentIntentId']?.toString() ?? '';
      if (!publishableKey.startsWith('pk_test_') ||
          clientSecret.isEmpty ||
          paymentIntentId.isEmpty) {
        throw StateError(
            'Stripe test payment is not configured correctly.');
      }
      _clientSecret = clientSecret;
      _paymentIntentId = paymentIntentId;
      widget.onIntentCreated?.call(paymentIntentId);

      await _ensureStripeJsLoaded();
      if (!mounted || generation != _setupGeneration) return;
      _stripe = js_util.callMethod(
        html.window,
        'Stripe',
        <dynamic>[publishableKey],
      );
      _elements = js_util.callMethod(
        _stripe,
        'elements',
        <dynamic>[
          js_util.jsify(<String, dynamic>{
            'clientSecret': clientSecret,
            'appearance': <String, dynamic>{
              'theme': 'stripe',
              'variables': <String, dynamic>{
                'colorPrimary': '#173D2A',
                'colorBackground': '#FFFFFF',
                'colorText': '#21312A',
                'colorDanger': '#B3261E',
                'fontFamily': 'Arial, sans-serif',
                'borderRadius': '12px',
              },
              'rules': <String, dynamic>{
                '.Input': <String, dynamic>{
                  'border': '1px solid #E8DCC0',
                  'boxShadow': 'none',
                },
                '.Input:focus': <String, dynamic>{
                  'border': '1px solid #C9A227',
                  'boxShadow': '0 0 0 1px #C9A227',
                },
                '.Label': <String, dynamic>{
                  'fontWeight': '700',
                },
              },
            },
          }),
        ],
      );
      _paymentElement = js_util.callMethod(
        _elements,
        'create',
        <dynamic>[
          'payment',
          js_util.jsify(<String, dynamic>{
            'layout': <String, dynamic>{
              'type': 'tabs',
              'defaultCollapsed': false,
            },
            'wallets': <String, dynamic>{
              'applePay': 'never',
              'googlePay': 'never',
            },
            'fields': <String, dynamic>{
              'billingDetails': <String, dynamic>{
                'name': 'never',
                'email': 'never',
                'address': <String, dynamic>{
                  'country': 'auto',
                  'postalCode': 'auto',
                },
              },
            },
          }),
        ],
      );
      _mount.text = '';
      _mount.style.padding = '0';
      js_util.callMethod(
        _paymentElement,
        'mount',
        <dynamic>[_mount],
      );
      widget.onConfirmReady?.call(_confirmPayment);
      _setReady(true);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
        });
      }
    } catch (error) {
      if (!mounted || generation != _setupGeneration) return;
      final message = _readableError(error);
      _mount.text = 'Secure card form could not load.';
      widget.onConfirmReady?.call(null);
      _setReady(false);
      widget.onError?.call(message);
      setState(() {
        _loading = false;
        _error = message;
      });
    }
  }

  void _setReady(bool ready) {
    _ready = ready;
    widget.onReadyChanged?.call(ready);
  }

  Future<void> _ensureStripeJsLoaded() async {
    if (js_util.hasProperty(html.window, 'Stripe')) return;
    final script = html.ScriptElement()
      ..src = 'https://js.stripe.com/v3'
      ..async = true;
    html.document.head?.append(script);
    await Future.any(<Future<void>>[
      script.onLoad.first.then((_) {}),
      script.onError.first.then((_) {
        throw StateError(
            'Stripe.js did not load. Check the connection, disable any blocker for js.stripe.com, and refresh.');
      }),
    ]).timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        throw StateError(
            'Stripe.js did not load. Check the connection, disable any blocker for js.stripe.com, and refresh.');
      },
    );
    if (!js_util.hasProperty(html.window, 'Stripe')) {
      throw StateError(
          'Stripe.js did not load. Check the connection, disable any blocker for js.stripe.com, and refresh.');
    }
  }

  Future<Map<String, dynamic>> _confirmPayment({
    required String returnUrl,
    required String customerName,
    required String customerEmail,
  }) async {
    if (!_ready || _stripe == null || _elements == null) {
      throw StateError('Secure card form is still loading.');
    }
    if (_confirming) {
      throw StateError('Payment is already being processed.');
    }
    _confirming = true;
    try {
      final submitResult = await js_util.promiseToFuture<dynamic>(
        js_util.callMethod(_elements, 'submit', <dynamic>[]),
      );
      final submitError = js_util.getProperty(submitResult, 'error');
      if (submitError != null) {
        throw StateError(
            js_util.getProperty(submitError, 'message')?.toString() ??
                'Check the card details and try again.');
      }

      final billingDetails = <String, dynamic>{
        if (customerName.trim().isNotEmpty) 'name': customerName.trim(),
        if (customerEmail.trim().isNotEmpty)
          'email': customerEmail.trim(),
      };
      final confirmParams = <String, dynamic>{
        'return_url': returnUrl,
        if (billingDetails.isNotEmpty)
          'payment_method_data': <String, dynamic>{
            'billing_details': billingDetails,
          },
      };
      final confirmOptions = js_util.newObject();
      js_util.setProperty(confirmOptions, 'elements', _elements);
      js_util.setProperty(
          confirmOptions, 'clientSecret', _clientSecret);
      js_util.setProperty(
        confirmOptions,
        'confirmParams',
        js_util.jsify(confirmParams),
      );
      js_util.setProperty(confirmOptions, 'redirect', 'if_required');
      final result = await js_util.promiseToFuture<dynamic>(
        js_util.callMethod(
          _stripe,
          'confirmPayment',
          <dynamic>[confirmOptions],
        ),
      );
      final error = js_util.getProperty(result, 'error');
      if (error != null) {
        throw StateError(
            js_util.getProperty(error, 'message')?.toString() ??
                'Payment could not be completed.');
      }
      final paymentIntent = js_util.getProperty(result, 'paymentIntent');
      if (paymentIntent == null) {
        throw StateError('Payment could not be completed.');
      }
      return <String, dynamic>{
        'paymentIntentId':
            js_util.getProperty(paymentIntent, 'id')?.toString() ??
                _paymentIntentId,
        'status':
            js_util.getProperty(paymentIntent, 'status')?.toString() ??
                'unknown',
      };
    } finally {
      _confirming = false;
    }
  }

  String _readableError(Object error) {
    final message = error.toString();
    return message.startsWith('Bad state: ')
        ? message.substring('Bad state: '.length)
        : message;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: 390,
          child: HtmlElementView(viewType: _viewType),
        ),
        if (_loading) ...<Widget>[
          const SizedBox(height: 8),
          const LinearProgressIndicator(color: kGold),
        ],
        if (_error != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _error!,
            style: const TextStyle(
              color: Color(0xFFB3261E),
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _setup,
            icon: const Icon(Icons.refresh),
            label: const Text('Reload secure card form'),
          ),
        ],
      ],
    );
  }
}
