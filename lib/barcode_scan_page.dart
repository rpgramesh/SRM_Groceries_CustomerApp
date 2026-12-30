// In-store barcode price check for Kisaan Foods customers.
//
// Scan the manufacturer barcode printed on a pack, or the Kisaan KF
// shelf-label barcode, and see the live Firestore price, branch stock
// and offers before adding the item to the pickup cart. Camera uses
// mobile_scanner (web + Android + iOS); manual entry always works when
// camera permission is denied or unavailable.

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'app_theme.dart';
import 'barcode_widget.dart';
import 'customer_chrome.dart';
import 'models.dart';
import 'product_thumb.dart';
import 'store.dart';

class BarcodeScanPage extends StatefulWidget {
  const BarcodeScanPage({
    super.key,
    required this.store,
    required this.actions,
  });

  final CustomerStore store;
  final CustomerChromeActions actions;

  @override
  State<BarcodeScanPage> createState() => _BarcodeScanPageState();
}

class _BarcodeScanPageState extends State<BarcodeScanPage> {
  // Restored simple scanner configuration from before the v63
  // clarity revision.
  final MobileScannerController scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  final TextEditingController manualCode = TextEditingController();

  bool cameraOn = true;
  bool lookingUp = false;
  bool handledScan = false;
  String? lastCode;
  String? message;
  Product? product;

  CustomerStore get store => widget.store;

  @override
  void dispose() {
    scanner.dispose();
    manualCode.dispose();
    super.dispose();
  }

  Future<void> _lookup(String rawCode) async {
    final code = normalizeBarcodeCode(
      rawCode.trim().toUpperCase().startsWith('KF ')
          ? rawCode.trim().substring(3)
          : rawCode,
    );
    if (code.isEmpty || lookingUp) return;
    setState(() {
      lookingUp = true;
      lastCode = code;
      message = null;
    });
    final found = await store.lookupBarcode(code);
    if (!mounted) return;
    setState(() {
      lookingUp = false;
      product = found;
      message = found == null
          ? 'Product not found for barcode $code. Check the code, '
              'try the other barcode on the pack, or ask staff at '
              '${store.branch.name}.'
          : null;
    });
  }

  void _onDetect(BarcodeCapture capture) {
    if (handledScan || lookingUp) return;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value != null && value.trim().isNotEmpty) {
        handledScan = true;
        scanner.stop();
        setState(() => cameraOn = false);
        _lookup(value);
        break;
      }
    }
  }

  Future<void> _scanAgain() async {
    setState(() {
      handledScan = false;
      product = null;
      message = null;
      lastCode = null;
      cameraOn = true;
    });
    manualCode.clear();
    await scanner.start();
  }

  @override
  Widget build(BuildContext context) {
    return CustomerPageShell(
      store: store,
      // Tapping scan in the header while already scanning restarts
      // the camera instead of pushing a second scanner page.
      actions: widget.actions.copyWith(
        onScan: () {
          if (!cameraOn) _scanAgain();
        },
      ),
      body: ListView(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
          children: <Widget>[
            const CustomerPageTitle(title: 'Scan barcode'),
            Card(
              color: kGreen,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Image.asset(
                        'assets/images/kisaan_logo.png',
                        width: 92,
                        fit: BoxFit.contain,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Price and stock for ${store.branch.name}. '
                        'A shelf label printed for the other branch still '
                        'scans - the code is the same.',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          height: 1.25,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                const Text(
                  'Branch:',
                  style: TextStyle(fontWeight: FontWeight.w900, color: kGreen),
                ),
                const SizedBox(width: 8),
                for (final branch in kBranches) ...<Widget>[
                  ChoiceChip(
                    label: Text(branch.name),
                    selected: store.selectedBranchId == branch.id,
                    onSelected: (_) => store.setBranch(branch.id),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
            const SizedBox(height: 12),
            if (cameraOn) ...<Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: SizedBox(
                  height: 300,
                  child: MobileScanner(
                    controller: scanner,
                    onDetect: _onDetect,
                    errorBuilder: (context, error) => Container(
                      color: Colors.white,
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          const Icon(
                            Icons.no_photography_outlined,
                            size: 42,
                            color: kGreen,
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            'Camera is not available or permission was '
                            'denied. Allow camera access for price '
                            'scanning, or type the barcode below.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: kMuted),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            error.errorCode.name,
                            style: const TextStyle(
                              color: kMuted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Point the camera at the barcode. On Chrome, camera works '
                'on localhost or HTTPS after you allow permission.',
                style: TextStyle(color: kMuted, fontSize: 12.5),
              ),
            ] else
              FilledButton.icon(
                onPressed: _scanAgain,
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan another barcode'),
              ),
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: manualCode,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.search,
                    decoration: const InputDecoration(
                      labelText: 'Or type barcode',
                      hintText: 'Manufacturer or KF code',
                      prefixIcon: Icon(Icons.barcode_reader, color: kGreen),
                    ),
                    onSubmitted: _lookup,
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  onPressed: lookingUp
                      ? null
                      : () => _lookup(manualCode.text),
                  child: Text(lookingUp ? 'Checking...' : 'Check price'),
                ),
              ],
            ),
            if (lookingUp) ...<Widget>[
              const SizedBox(height: 18),
              const Center(child: CircularProgressIndicator()),
              const SizedBox(height: 8),
              const Center(child: Text('Checking Firestore price...')),
            ],
            if (message != null) ...<Widget>[
              const SizedBox(height: 14),
              Card(
                color: const Color(0xFFFDECEA),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const Icon(Icons.search_off, color: Color(0xFFB3261E)),
                      const SizedBox(width: 10),
                      Expanded(child: Text(message!)),
                    ],
                  ),
                ),
              ),
            ],
            if (product != null) ...<Widget>[
              const SizedBox(height: 14),
              _productResult(product!),
            ],
          ],
        ),
    );
  }

  Widget _productResult(Product item) {
    final branch = store.branch;
    final stock = item.stockAt(store.selectedBranchId);
    final soldOut = item.soldOutAt(store.selectedBranchId);
    final qty = store.qtyInCart(item.id);
    final offers = store.visibleOffers;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ProductThumb(product: item, size: 58),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        item.name,
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w900,
                          color: kGreen,
                        ),
                      ),
                      Text(
                        '${item.category} - ${item.unit}',
                        style: const TextStyle(color: kMuted),
                      ),
                      if (lastCode != null)
                        Text(
                          'Scanned: $lastCode',
                          style: const TextStyle(
                            color: kMuted,
                            fontSize: 12.5,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Text(
                  money(item.price),
                  style: const TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w900,
                    color: kGreen,
                  ),
                ),
                if (item.oldPrice != null && item.oldPrice! > item.price) ...<Widget>[
                  const SizedBox(width: 10),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Text(
                      money(item.oldPrice!),
                      style: const TextStyle(
                        color: kMuted,
                        decoration: TextDecoration.lineThrough,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        'Save ${money(item.oldPrice! - item.price)}',
                      ),
                    ),
                  ),
                ],
              ],
            ),
            if (item.isSample)
              const Text(
                'Extracted product - sample price, owner to confirm',
                style: TextStyle(color: kGold, fontWeight: FontWeight.w800),
              ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                Chip(
                  avatar: const Icon(Icons.storefront_outlined, size: 18),
                  label: Text(branch.name),
                ),
                Chip(
                  avatar: Icon(
                    soldOut ? Icons.cancel_outlined : Icons.check_circle,
                    size: 18,
                    color: soldOut ? const Color(0xFFB3261E) : kGreen,
                  ),
                  label: Text(
                    !item.availableAt(store.selectedBranchId)
                        ? 'Not sold at ${branch.name}'
                        : soldOut
                            ? 'Sold out at ${branch.name}'
                            : stock <= kLowStockThreshold
                                ? 'Only $stock left at ${branch.name}'
                                : 'In stock at ${branch.name} ($stock)',
                  ),
                ),
              ],
            ),
            if (offers.isNotEmpty) ...<Widget>[
              const SizedBox(height: 14),
              const Text(
                'Offers at this branch',
                style: TextStyle(fontWeight: FontWeight.w900, color: kGreen),
              ),
              const SizedBox(height: 6),
              for (final offer in offers)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const Icon(Icons.local_offer, size: 18, color: kGreen),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('${offer.title} - ${offer.detail}'),
                      ),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 12),
            Ean13Barcode(code: item.labelBarcode, height: 48),
            if (item.hasInternalBarcode)
              Text(
                internalBarcodeLabel(item.effectiveInternalBarcode),
                style: const TextStyle(color: kMuted, fontSize: 12.5),
              ),
            if (item.barcode != null)
              Text(
                'Manufacturer barcode: ${item.barcode}',
                style: const TextStyle(color: kMuted, fontSize: 12.5),
              ),
            const SizedBox(height: 16),
            Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton.icon(
                    onPressed: soldOut || qty >= stock
                        ? null
                        : () {
                            store.addToCart(item);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  '${item.name} added to ${branch.name} cart.',
                                ),
                              ),
                            );
                          },
                    icon: const Icon(Icons.add_shopping_cart),
                    label: Text(
                      soldOut
                          ? 'Sold out'
                          : qty > 0
                              ? 'Add one more ($qty in cart)'
                              : 'Add to cart',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: () => widget.actions.onTab(2),
                  child: const Text('View cart'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

