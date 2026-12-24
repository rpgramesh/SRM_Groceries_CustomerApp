// In-store barcode price check for Kisaan Foods customers.
//
// Scan the manufacturer barcode printed on a pack, or the Kisaan KF
// shelf-label barcode, and see the live Firestore price, branch stock
// and offers before adding the item to the pickup cart. Camera uses
// mobile_scanner (web + Android + iOS); manual entry always works when
// camera permission is denied or unavailable.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'app_theme.dart';
import 'barcode_widget.dart';
import 'models.dart';
import 'product_thumb.dart';
import 'store.dart';

class BarcodeScanPage extends StatefulWidget {
  const BarcodeScanPage({
    super.key,
    required this.store,
    required this.onViewCart,
  });

  final CustomerStore store;
  final VoidCallback onViewCart;

  @override
  State<BarcodeScanPage> createState() => _BarcodeScanPageState();
}

class _BarcodeScanPageState extends State<BarcodeScanPage> {
  // Retail formats only. Leaving every format enabled makes the web
  // decoder try QR/Aztec/PDF417/etc on every frame as well, which is
  // slower and less reliable for a shelf-label EAN-13. The KF label is
  // EAN-13; pack codes are EAN/UPC (Code 128/39 kept for some packs).
  final MobileScannerController scanner = MobileScannerController(
    facing: CameraFacing.back,
    formats: const <BarcodeFormat>[
      BarcodeFormat.ean13,
      BarcodeFormat.ean8,
      BarcodeFormat.upcA,
      BarcodeFormat.upcE,
      BarcodeFormat.code128,
      BarcodeFormat.code39,
    ],
    // Normal + a short timeout keeps re-trying while the customer
    // steadies the phone, instead of waiting on duplicate filtering.
    detectionSpeed: DetectionSpeed.normal,
    detectionTimeoutMs: 100,
    // Android uses this directly (its default is only 640x480, too
    // blurry for thin EAN bars); newer web builds use it as the ideal
    // resolution hint. Browsers that ignore it are unaffected.
    cameraResolution: const Size(1920, 1080),
    // Android only; ignored on web/iOS.
    autoZoom: true,
  );
  final TextEditingController manualCode = TextEditingController();

  bool cameraOn = true;
  bool lookingUp = false;
  bool handledScan = false;
  bool torchOn = false;
  double zoomScale = 0;
  bool showSlowTips = false;
  Timer? _slowTimer;
  String? lastCode;
  String? message;
  Product? product;

  CustomerStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    _armSlowTips();
  }

  void _armSlowTips() {
    _slowTimer?.cancel();
    showSlowTips = false;
    _slowTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && cameraOn && !handledScan) {
        setState(() => showSlowTips = true);
      }
    });
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    scanner.dispose();
    manualCode.dispose();
    super.dispose();
  }

  void _cameraNote(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text)),
    );
  }

  Future<void> _toggleTorch() async {
    try {
      await scanner.toggleTorch();
      if (mounted) setState(() => torchOn = !torchOn);
    } catch (_) {
      _cameraNote(
        'Torch is not available in this browser. '
        'Move to brighter light instead.',
      );
    }
  }

  Future<void> _setZoom(double value) async {
    setState(() => zoomScale = value);
    try {
      await scanner.setZoomScale(value);
    } catch (_) {
      // Zoom is not exposed to web video tracks in most browsers;
      // moving the phone is the reliable control there.
    }
  }

  Future<void> _focusAt(Offset local, Size size) async {
    if (size.width <= 0 || size.height <= 0) return;
    try {
      await scanner.setFocusPoint(
        Offset(local.dx / size.width, local.dy / size.height),
      );
    } catch (_) {
      // Tap-to-focus is native-only; web autofocus keeps running.
    }
  }

  Future<void> _lookup(String rawCode) async {
    final code = normalizeBarcodeCode(
      rawCode.trim().toUpperCase().startsWith('KF ')
          ? rawCode.trim().substring(3)
          : rawCode,
    );
    if (code.isEmpty || lookingUp) return;
    if (code.length == 13 &&
        RegExp(r'^\d{13}$').hasMatch(code) &&
        !isValidEan13(code)) {
      setState(() {
        lastCode = code;
        product = null;
        message = 'That 13-digit code is not a valid EAN-13 barcode. '
            'Check the digits under the bars and try again.';
      });
      return;
    }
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
        _slowTimer?.cancel();
        scanner.stop();
        setState(() {
          cameraOn = false;
          torchOn = false;
          showSlowTips = false;
        });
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
      torchOn = false;
      zoomScale = 0;
    });
    manualCode.clear();
    _armSlowTips();
    await scanner.start();
  }

  Rect _scanWindow(Size size) {
    // Wide and short, matching an EAN-13 label: the whole barcode plus
    // its white quiet zones must sit inside. Native platforms use this
    // as the real scan window; on web it is the visual guide only
    // (mobile_scanner does not support scanWindow on web), so the
    // guide is deliberately generous rather than restrictive.
    return Rect.fromCenter(
      center: Offset(size.width / 2, size.height / 2),
      width: size.width * 0.9,
      height: 150,
    );
  }

  Widget _scanOverlay(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    final window = _scanWindow(size);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (details) => _focusAt(details.localPosition, size),
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: CustomPaint(painter: _ScanGuidePainter(window)),
          ),
          Positioned(
            left: 12,
            right: 12,
            top: 10,
            child: Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.68),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Text(
                  'Keep the WHOLE barcode + white edges inside the frame',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 10,
            child: Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.68),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Text(
                  'Move back 15-20 cm if blurry - tap barcode to focus',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white, fontSize: 12.5),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: const Text('Scan barcode'),
          actions: <Widget>[
            IconButton(
              tooltip: 'Cart',
              onPressed: () {
                Navigator.of(context).pop();
                widget.onViewCart();
              },
              icon: Badge(
                isLabelVisible: store.cartCount > 0,
                label: Text('${store.cartCount}'),
                child: const Icon(Icons.shopping_cart_outlined),
              ),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          children: <Widget>[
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
                child: Container(
                  height: 340,
                  color: Colors.black,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = constraints.biggest;
                      return MobileScanner(
                        controller: scanner,
                        onDetect: _onDetect,
                        // Contain, not the default cover: cover crops the
                        // preview edges, so a barcode can look complete
                        // on screen while its left guard bars are outside
                        // the camera frame and can never decode.
                        fit: BoxFit.contain,
                        scanWindow: _scanWindow(size),
                        overlayBuilder: _scanOverlay,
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
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  IconButton.filledTonal(
                    tooltip: torchOn ? 'Torch off' : 'Torch on',
                    onPressed: _toggleTorch,
                    icon: Icon(
                      torchOn ? Icons.flashlight_on : Icons.flashlight_off,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.zoom_in, color: kGreen),
                  Expanded(
                    child: Slider(
                      value: zoomScale,
                      max: 0.6,
                      divisions: 12,
                      label: 'Zoom',
                      onChanged: _setZoom,
                    ),
                  ),
                  TextButton(
                    onPressed: () => _setZoom(0),
                    child: const Text('Reset'),
                  ),
                ],
              ),
              if (kIsWeb)
                const Text(
                  'Torch and zoom depend on the browser; if they do '
                  'nothing, use brighter light and move the phone back '
                  'until the bars look sharp.',
                  style: TextStyle(color: kMuted, fontSize: 12.5),
                ),
              if (showSlowTips) ...<Widget>[
                const SizedBox(height: 10),
                Card(
                  color: const Color(0xFFFFF4D6),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        const Icon(Icons.lightbulb_outline, color: kGold),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'Still scanning? 1) Move back so the whole '
                            'barcode and white edges fit inside the frame - '
                            'a cropped left edge cannot decode. 2) Hold '
                            'steady and tap the barcode to focus. 3) Avoid '
                            'glare if scanning a screen; printed label is '
                            'best. Or type the KF number below.',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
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
                internalBarcodeLabel(item.internalBarcode),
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
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.onViewCart();
                  },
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

/// Dimmed surround with gold corner brackets and a centre line, so the
/// customer can see exactly where the whole barcode must sit.
class _ScanGuidePainter extends CustomPainter {
  const _ScanGuidePainter(this.window);

  final Rect window;

  @override
  void paint(Canvas canvas, Size size) {
    final surround = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(
        RRect.fromRectAndRadius(window, const Radius.circular(16)),
      )
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(
      surround,
      Paint()..color = Colors.black.withValues(alpha: 0.45),
    );

    final corner = Paint()
      ..color = kGold
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    const len = 30.0;
    final r = window;
    // Top-left, top-right, bottom-right, bottom-left corners.
    canvas.drawLine(Offset(r.left, r.top + len), Offset(r.left, r.top), corner);
    canvas.drawLine(Offset(r.left, r.top), Offset(r.left + len, r.top), corner);
    canvas.drawLine(
        Offset(r.right - len, r.top), Offset(r.right, r.top), corner);
    canvas.drawLine(
        Offset(r.right, r.top), Offset(r.right, r.top + len), corner);
    canvas.drawLine(
        Offset(r.right, r.bottom - len), Offset(r.right, r.bottom), corner);
    canvas.drawLine(
        Offset(r.right, r.bottom), Offset(r.right - len, r.bottom), corner);
    canvas.drawLine(
        Offset(r.left + len, r.bottom), Offset(r.left, r.bottom), corner);
    canvas.drawLine(
        Offset(r.left, r.bottom), Offset(r.left, r.bottom - len), corner);

    canvas.drawLine(
      Offset(r.left + 14, r.center.dy),
      Offset(r.right - 14, r.center.dy),
      Paint()
        ..color = const Color(0xFFE5484D).withValues(alpha: 0.85)
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_ScanGuidePainter oldDelegate) =>
      oldDelegate.window != window;
}
