// Customer sign-in page: Google, Facebook, email, guest/sample.
// Premium cream / dark green / gold, compact one-page layout.
// Setup-pending messages are shown honestly until the client
// Firebase project and providers are enabled; guest ordering and
// sample mode always work. This page never grants staff access.

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'customer_chrome.dart';
import 'firebase_options.dart';
import 'store.dart';

class CustomerSignInPage extends StatefulWidget {
  const CustomerSignInPage({
    super.key,
    required this.store,
    required this.actions,
    this.checkoutGate = false,
  });

  final CustomerStore store;
  final CustomerChromeActions actions;

  /// True when opened from Cart checkout: sign-in is required to
  /// place the order, so the guest option is hidden and the cart
  /// (already saved on this device) is kept for after sign-in.
  final bool checkoutGate;

  @override
  State<CustomerSignInPage> createState() => _CustomerSignInPageState();
}

class _CustomerSignInPageState extends State<CustomerSignInPage> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _email = TextEditingController();
  final TextEditingController _password = TextEditingController();
  bool _busy = false;
  bool _createAccount = false;
  String? _message;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() action) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final message = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    if (message == null) {
      final notice = widget.store.emailVerificationNotice;
      widget.store.emailVerificationNotice = null;
      if (notice != null && notice.isNotEmpty) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            icon: const Icon(Icons.mark_email_read_outlined,
                color: kGreen, size: 44),
            title: const Text('Verify your email'),
            content: Text(notice),
            actions: <Widget>[
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('OK'),
              ),
            ],
          ),
        );
        if (!mounted) return;
      }
      Navigator.of(context).pop(true);
    } else {
      setState(() => _message = message);
    }
  }

  Widget _providerButton({
    required String label,
    required IconData icon,
    required Color background,
    required Color foreground,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: _busy ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: background,
          foregroundColor: foreground,
          padding: const EdgeInsets.symmetric(vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFFE3D5B8)),
          ),
        ),
        icon: Icon(icon),
        label: Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return CustomerPageShell(
      store: store,
      actions: widget.actions,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: <Widget>[
          CustomerPageTitle(
            title: widget.checkoutGate ? 'Sign in to checkout' : 'Sign in',
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const KisaanLogo(),
                  const SizedBox(height: 12),
                  const Text(
                    'Welcome to Kisaan Foods',
                    style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w900,
                      color: kGreen,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.checkoutGate
                        ? 'Please sign in to place this pickup order. '
                            'Your cart is saved and will be ready at '
                            'checkout after sign-in.'
                        : kFirebaseConfigured
                            ? 'Sign in to link orders, loyalty points and '
                                'saved cards to your account.'
                            : 'Sample mode: sign-in setup is pending the '
                                'client Firebase project. Buttons below '
                                'explain the setup; guest mode works now.',
                    style: const TextStyle(color: kMuted),
                  ),
                  const SizedBox(height: 16),
                  _providerButton(
                    label: 'Continue with Google',
                    icon: Icons.g_mobiledata,
                    background: Colors.white,
                    foreground: kGreen,
                    onPressed: () => _run(store.signInWithGoogle),
                  ),
                  const SizedBox(height: 10),
                  _providerButton(
                    label: 'Continue with Facebook',
                    icon: Icons.facebook,
                    background: const Color(0xFF1877F2),
                    foreground: Colors.white,
                    onPressed: () => _run(store.signInWithFacebook),
                  ),
                  const SizedBox(height: 16),
                  const Row(
                    children: <Widget>[
                      Expanded(child: Divider()),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: 10),
                        child: Text('or email', style: TextStyle(color: kMuted)),
                      ),
                      Expanded(child: Divider()),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_createAccount) ...<Widget>[
                    TextField(
                      controller: _name,
                      decoration: const InputDecoration(
                        labelText: 'Your name',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextField(
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Email',
                      prefixIcon: Icon(Icons.email_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Password',
                      prefixIcon: Icon(Icons.lock_outline),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _busy
                          ? null
                          : () => _run(
                                () => _createAccount
                                    ? store.createAccountWithEmail(
                                        _email.text,
                                        _password.text,
                                        _name.text,
                                      )
                                    : store.signInWithEmail(
                                        _email.text,
                                        _password.text,
                                      ),
                              ),
                      child: Text(
                        _busy
                            ? 'Please wait...'
                            : _createAccount
                                ? 'Create account'
                                : 'Sign in with email',
                      ),
                    ),
                  ),
                  if (_createAccount)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        'After creating your account we will email '
                        'you a verification link. Check your inbox '
                        'and Spam / Junk folder.',
                        style: TextStyle(color: kMuted, fontSize: 12.5),
                      ),
                    ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () =>
                            setState(() => _createAccount = !_createAccount),
                    child: Text(
                      _createAccount
                          ? 'Already have an account? Sign in'
                          : 'New customer? Create account',
                    ),
                  ),
                  if (!widget.checkoutGate) ...<Widget>[
                    const Divider(),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () {
                              store.continueAsGuest();
                              Navigator.of(context).pop(true);
                            },
                      icon: const Icon(Icons.shopping_basket_outlined),
                        label: Text(
                          kFirebaseConfigured
                              ? 'Continue as guest'
                              : 'Continue in sample / guest mode',
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Guest can browse and build a cart. Sign-in is '
                      'needed to place a pickup order, earn loyalty '
                      'points and use saved cards. Card details are '
                      'never stored in this app.',
                      style: TextStyle(color: kMuted, fontSize: 12.5),
                    ),
                  ] else
                    const Text(
                      'After sign-in you will return to checkout with '
                      'your name, mobile and email filled from your '
                      'account. You can edit them before placing the '
                      'order.',
                      style: TextStyle(color: kMuted, fontSize: 12.5),
                    ),
                  if (_message != null) ...<Widget>[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF6E3E0),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _message!,
                        style: const TextStyle(
                          color: Color(0xFF7A1F1A),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
