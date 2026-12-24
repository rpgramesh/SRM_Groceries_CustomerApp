// Kisaan Rewards Wallet, Flybuys-style: redemption code, member
// barcode for POS scan, member number copy, points worth, and
// Add to Apple Wallet (setup pending until signed .pkpass server).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'apple_wallet_service.dart';
import 'app_theme.dart';
import 'barcode_widget.dart';
import 'customer_chrome.dart';
import 'models.dart';
import 'store.dart';

class WalletPage extends StatelessWidget {
  const WalletPage({super.key, required this.store, required this.actions});

  final CustomerStore store;
  final CustomerChromeActions actions;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        final account = store.loyaltyAccount;
        final settings = store.loyaltySettings;
        return CustomerPageShell(
          store: store,
          actions: actions,
          body: Column(
            children: <Widget>[
              const CustomerPageTitle(title: 'Rewards Wallet'),
              Expanded(
                child: account == null
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'Sign in to see your Kisaan Rewards Wallet, '
                            'member barcode and points.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                        children: <Widget>[
                    _walletCard(context, account, settings),
                    const SizedBox(height: 14),
                    _pointsCard(context, account, settings),
                    const SizedBox(height: 14),
                    const Text(
                      'Show this barcode at the counter. Staff scan it '
                      'in Admin POS to find your points and redeem.',
                          style: TextStyle(color: kMuted),
                        ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _walletCard(
    BuildContext context,
    LoyaltyAccount account,
    LoyaltySettings settings,
  ) {
    final barcode = memberBarcodeCode(account.memberId);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFD9F2F7),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Image.asset(
                  'assets/images/kisaan_logo.png',
                  height: 34,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Text(
                    'KISAAN FOODS',
                    style: TextStyle(
                      color: kGreen,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${account.tier(settings)} member'
                  '${account.isSample ? ' - SAMPLE' : ''}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    color: kGreen,
                    fontSize: 16,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFFDCE9FF),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              children: <Widget>[
                const Icon(Icons.redeem_outlined, color: kGreen),
                const SizedBox(width: 10),
                const Text('Redemption code'),
                const SizedBox(width: 10),
                Text(
                  memberRedemptionCode(account.memberId),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 3,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Copy redemption code',
                  onPressed: () => _copy(
                    context,
                    memberRedemptionCode(account.memberId),
                    'Redemption code copied',
                  ),
                  icon: const Icon(Icons.copy_outlined),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              children: <Widget>[
                Ean13Barcode(code: barcode, height: 92, textSize: 15),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        barcode,
                        style: const TextStyle(
                          letterSpacing: 2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Copy member barcode',
                      onPressed: () =>
                          _copy(context, barcode, 'Member barcode copied'),
                      icon: const Icon(Icons.copy_outlined),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            'Trouble scanning? Staff can type your member number.',
            textAlign: TextAlign.center,
            style: TextStyle(color: kGreen, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            onPressed: () async {
              final result =
                  await AppleWalletService.addToAppleWallet(account, settings);
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(result.message)),
              );
            },
            icon: const Icon(Icons.wallet_outlined),
            label: const Text(
              'Add to Apple Wallet',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
            ),
          ),
          if (!AppleWalletService.isConfigured) ...<Widget>[
            const SizedBox(height: 8),
            const Text(
              'Apple Wallet setup pending: Pass Type ID certificate + '
              'signed .pkpass server needed. Barcode above works now.',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted, fontSize: 12.5),
            ),
          ],
        ],
      ),
    );
  }

  Widget _pointsCard(
    BuildContext context,
    LoyaltyAccount account,
    LoyaltySettings settings,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        account.memberId,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                        ),
                      ),
                      const Text(
                        'Member number',
                        style: TextStyle(color: kMuted),
                      ),
                    ],
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: 'Copy member number',
                  onPressed: () => _copy(
                    context,
                    account.memberId,
                    'Member number copied',
                  ),
                  icon: const Icon(Icons.copy_outlined),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              '${account.pointsBalance} points',
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w900,
                color: kGreen,
              ),
            ),
            Text(
              'worth ${money(loyaltyPointsWorth(account.pointsBalance, settings))} '
              'Kisaan Rewards (${settings.redeemPoints} points = '
              '${money(settings.redeemValue)} off)',
              style: const TextStyle(color: kMuted, fontSize: 15),
            ),
            const SizedBox(height: 8),
            Text(
              account.name,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _copy(
    BuildContext context,
    String value,
    String message,
  ) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
}
