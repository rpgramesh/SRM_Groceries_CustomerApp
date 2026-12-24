import express from 'express';
import cors from 'cors';
import dotenv from 'dotenv';
import Stripe from 'stripe';
import crypto from 'crypto';

dotenv.config();

const app = express();
app.disable('x-powered-by');

const publishableKey = process.env.STRIPE_PUBLISHABLE_KEY || '';
const secretKey = process.env.STRIPE_SECRET_KEY || '';
const webhookSecret = process.env.STRIPE_WEBHOOK_SECRET || '';
const FIREBASE_PROJECT_ID = process.env.FIREBASE_PROJECT_ID || 'groceriesapps';

// Deliberately TEST MODE ONLY. Live keys are rejected until the client
// Stripe account, live-money approval and webhook-to-Firestore order
// confirmation are in place.
const publishableIsTest = publishableKey.startsWith('pk_test_');
const secretIsTest =
  secretKey.startsWith('sk_test_') || secretKey.startsWith('rk_test_');
const stripe = secretIsTest ? new Stripe(secretKey) : null;

const defaultOrigins = [
  'https://groceriescustomerapp.vercel.app',
  'https://groceriespos.vercel.app',
  'http://localhost:7360',
  'http://localhost:7361',
  'http://127.0.0.1:7360',
  'http://127.0.0.1:7361',
];
const allowedOrigins = new Set([
  ...defaultOrigins,
  ...(process.env.ALLOWED_ORIGINS || '')
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean),
]);

app.use(
  cors({
    origin(origin, callback) {
      if (!origin || allowedOrigins.has(origin)) return callback(null, true);
      return callback(new Error('Origin not allowed'));
    },
    methods: ['GET', 'POST', 'OPTIONS'],
    allowedHeaders: ['Content-Type', 'Authorization', 'Idempotency-Key'],
  }),
);
app.use((req, res, next) => {
  res.set({
    'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'no-referrer',
    'Cache-Control': 'no-store',
  });
  next();
});

function requireStripe(res) {
  if (!stripe || !publishableIsTest) {
    res.status(503).json({
      error:
        'Stripe test mode is not configured on the Kisaan payment server. ' +
        'Add STRIPE_PUBLISHABLE_KEY (pk_test_...) and STRIPE_SECRET_KEY ' +
        '(sk_test_...) in Vercel project groceries-payments Environment ' +
        'Variables, then redeploy.',
      configured: false,
      mode: 'test',
    });
    return false;
  }
  return true;
}

// Webhook must receive the exact raw body, before JSON parsing.
app.post('/webhook', express.raw({ type: '*/*', limit: '1mb' }), (req, res) => {
  if (!requireStripe(res)) return;
  if (!webhookSecret) {
    return res
      .status(503)
      .json({ error: 'STRIPE_WEBHOOK_SECRET is not configured.' });
  }
  let event;
  try {
    event = stripe.webhooks.constructEvent(
      req.body,
      req.headers['stripe-signature'],
      webhookSecret,
    );
  } catch (err) {
    return res
      .status(400)
      .json({ error: 'Webhook signature verification failed.' });
  }
  // Signature verification is real. Firestore order confirmation still
  // needs a Firebase service account / Cloud Function before live money;
  // the Customer return flow verifies the Checkout Session with Stripe
  // through /checkout-session/:id before marking the order paid.
  console.log('Stripe webhook verified:', event.type, event.id);
  return res.json({ received: true, type: event.type });
});

app.use(express.json({ limit: '256kb' }));

app.get('/', (req, res) => {
  res.json({
    ok: true,
    service: 'Kisaan Foods payments',
    mode: 'test',
    stripeConfigured: Boolean(stripe && publishableIsTest),
    webhookConfigured: Boolean(webhookSecret),
  });
});
app.get('/health', (req, res) => res.json({ ok: true, mode: 'test' }));

app.get('/config', (req, res) => {
  if (!publishableIsTest) {
    return res.status(503).json({
      error:
        'Stripe test publishable key is not configured. Add ' +
        'STRIPE_PUBLISHABLE_KEY (pk_test_...) in Vercel and redeploy.',
      configured: false,
      mode: 'test',
    });
  }
  return res.json({ publishableKey, mode: 'test', configured: true });
});

// --- Firebase ID token verification (no service account needed) ---
let certCache = { at: 0, certs: null };
async function firebaseCerts() {
  if (certCache.certs && Date.now() - certCache.at < 3600000) {
    return certCache.certs;
  }
  const r = await fetch(
    'https://www.googleapis.com/robot/v1/metadata/x509/securetoken@system.gserviceaccount.com',
  );
  if (!r.ok) throw new Error('Could not fetch Firebase certs');
  certCache = { at: Date.now(), certs: await r.json() };
  return certCache.certs;
}
function b64urlJson(part) {
  return JSON.parse(
    Buffer.from(part.replace(/-/g, '+').replace(/_/g, '/'), 'base64').toString(
      'utf8',
    ),
  );
}
async function verifyFirebaseUser(req) {
  const header = req.headers.authorization || '';
  if (!header.startsWith('Bearer ')) return null;
  const token = header.slice(7);
  const parts = token.split('.');
  if (parts.length !== 3) throw new Error('Invalid sign-in token');
  const head = b64urlJson(parts[0]);
  const payload = b64urlJson(parts[1]);
  const now = Math.floor(Date.now() / 1000);
  if (payload.aud !== FIREBASE_PROJECT_ID) {
    throw new Error('Invalid sign-in token audience');
  }
  if (payload.iss !== 'https://securetoken.google.com/' + FIREBASE_PROJECT_ID) {
    throw new Error('Invalid sign-in token issuer');
  }
  if (!payload.sub || payload.exp <= now || payload.iat > now + 300) {
    throw new Error('Sign-in token expired');
  }
  const certs = await firebaseCerts();
  const cert = certs[head.kid];
  if (!cert) throw new Error('Unknown sign-in token key');
  const verifier = crypto.createVerify('RSA-SHA256');
  verifier.update(parts[0] + '.' + parts[1]);
  const ok = verifier.verify(
    cert,
    Buffer.from(parts[2].replace(/-/g, '+').replace(/_/g, '/'), 'base64'),
  );
  if (!ok) throw new Error('Invalid sign-in token signature');
  return { uid: payload.sub, email: payload.email || '', name: payload.name || '' };
}
async function optionalUser(req, res) {
  try {
    return await verifyFirebaseUser(req);
  } catch (e) {
    res.status(401).json({ error: String(e.message || e) });
    return undefined;
  }
}
async function requireManager(req, res) {
  let user;
  try {
    user = await verifyFirebaseUser(req);
  } catch (e) {
    res.status(401).json({ error: String(e.message || e) });
    return null;
  }
  if (!user) {
    res.status(401).json({ error: 'Manager sign-in required.' });
    return null;
  }
  try {
    const token = (req.headers.authorization || '').slice(7);
    const r = await fetch(
      'https://firestore.googleapis.com/v1/projects/' +
        FIREBASE_PROJECT_ID +
        '/databases/(default)/documents/staff/' +
        encodeURIComponent(user.uid),
      { headers: { Authorization: 'Bearer ' + token } },
    );
    if (!r.ok) {
      res.status(403).json({ error: 'Manager access required.' });
      return null;
    }
    const doc = await r.json();
    const role = doc.fields?.role?.stringValue || '';
    if (role !== 'manager' && role !== 'admin') {
      res.status(403).json({ error: 'Manager access required.' });
      return null;
    }
    return { ...user, role };
  } catch (e) {
    res.status(403).json({ error: 'Could not verify manager access.' });
    return null;
  }
}

function cleanText(value, max) {
  return String(value || '').trim().slice(0, max);
}
function allowedReturnUrl(value) {
  try {
    const url = new URL(String(value || ''));
    return allowedOrigins.has(url.origin) ? url.toString() : null;
  } catch (_) {
    return null;
  }
}

// Stripe hosted Checkout: card numbers are entered on Stripe, never in
// the Flutter app. AU domestic test Visa 4000 0003 6000 0006 works here
// once test keys are added in Vercel.
app.post('/create-checkout-session', async (req, res) => {
  if (!requireStripe(res)) return;
  const user = await optionalUser(req, res);
  if (user === undefined) return;
  const amountCents = Math.round(Number(req.body?.amountCents || 0));
  const orderId = cleanText(req.body?.orderId, 80);
  const branchId = cleanText(req.body?.branchId, 40);
  const pickupCode = cleanText(req.body?.pickupCode, 40);
  const successUrl = allowedReturnUrl(req.body?.successUrl);
  const cancelUrl = allowedReturnUrl(req.body?.cancelUrl);
  if (!Number.isFinite(amountCents) || amountCents < 50 || amountCents > 500000) {
    return res.status(400).json({ error: 'Amount must be A$0.50 to A$5,000.' });
  }
  if (!orderId || !successUrl || !cancelUrl) {
    return res.status(400).json({ error: 'Missing order or return URL.' });
  }
  const metadata = {
    orderId,
    branchId,
    pickupCode,
    firebaseUid: user?.uid || 'guest',
    source: 'kisaan_customer',
  };
  try {
    const session = await stripe.checkout.sessions.create(
      {
        mode: 'payment',
        payment_method_types: ['card'],
        customer_email: user?.email || cleanText(req.body?.customerEmail, 120) || undefined,
        line_items: [
          {
            quantity: 1,
            price_data: {
              currency: 'aud',
              unit_amount: amountCents,
              product_data: {
                name: 'Kisaan Foods pickup order',
                description: pickupCode
                  ? 'Pickup code ' + pickupCode + ' - ' + branchId
                  : 'Pickup - ' + branchId,
              },
            },
          },
        ],
        metadata,
        payment_intent_data: { metadata },
        success_url: successUrl,
        cancel_url: cancelUrl,
      },
      {
        idempotencyKey:
          cleanText(req.headers['idempotency-key'], 120) || undefined,
      },
    );
    return res.json({
      sessionId: session.id,
      url: session.url,
      mode: 'test',
    });
  } catch (e) {
    return res.status(502).json({
      error: 'Stripe could not create the checkout session: ' + String(e.message || e),
    });
  }
});

app.get('/checkout-session/:id', async (req, res) => {
  if (!requireStripe(res)) return;
  try {
    const session = await stripe.checkout.sessions.retrieve(req.params.id, {
      expand: ['payment_intent'],
    });
    const intent =
      session.payment_intent && typeof session.payment_intent === 'object'
        ? session.payment_intent
        : null;
    return res.json({
      sessionId: session.id,
      status: session.status,
      paymentStatus: session.payment_status,
      paid: session.payment_status === 'paid' && intent?.status === 'succeeded',
      paymentIntentId: intent?.id || session.payment_intent || null,
      amountTotal: session.amount_total,
      currency: session.currency,
      orderId: session.metadata?.orderId || null,
      branchId: session.metadata?.branchId || null,
      mode: 'test',
    });
  } catch (e) {
    return res.status(404).json({
      error: 'Checkout session not found: ' + String(e.message || e),
    });
  }
});

app.get('/admin/payments', async (req, res) => {
  if (!requireStripe(res)) return;
  const manager = await requireManager(req, res);
  if (!manager) return;
  try {
    const charges = await stripe.charges.list({ limit: 50 });
    const payments = charges.data.map((charge) => ({
      id: charge.id,
      paymentIntentId: charge.payment_intent,
      amount: charge.amount,
      amountRefunded: charge.amount_refunded,
      currency: charge.currency,
      status: charge.status,
      paid: charge.paid,
      created: charge.created,
      orderId: charge.metadata?.orderId || null,
      branchId: charge.metadata?.branchId || null,
      cardBrand: charge.payment_method_details?.card?.brand || null,
      cardLast4: charge.payment_method_details?.card?.last4 || null,
      cardCountry: charge.payment_method_details?.card?.country || null,
    }));
    return res.json({ mode: 'test', payments });
  } catch (e) {
    return res.status(502).json({ error: String(e.message || e) });
  }
});

app.post('/admin/refunds', async (req, res) => {
  if (!requireStripe(res)) return;
  const manager = await requireManager(req, res);
  if (!manager) return;
  const paymentIntentId = cleanText(req.body?.paymentIntentId, 80);
  const amountCents = Math.round(Number(req.body?.amountCents || 0));
  const reason = cleanText(req.body?.reason, 200);
  if (!paymentIntentId.startsWith('pi_')) {
    return res.status(400).json({ error: 'Missing Stripe PaymentIntent.' });
  }
  if (!Number.isFinite(amountCents) || amountCents <= 0) {
    return res.status(400).json({ error: 'Enter a refund amount.' });
  }
  try {
    const refund = await stripe.refunds.create(
      {
        payment_intent: paymentIntentId,
        amount: amountCents,
        metadata: { reason, refundedBy: manager.uid, source: 'kisaan_admin' },
      },
      {
        idempotencyKey:
          cleanText(req.headers['idempotency-key'], 120) || undefined,
      },
    );
    return res.json({
      refundId: refund.id,
      status: refund.status,
      amount: refund.amount,
      mode: 'test',
    });
  } catch (e) {
    return res.status(502).json({
      error: 'Stripe refund failed: ' + String(e.message || e),
    });
  }
});

app.use((req, res) => res.status(404).json({ error: 'Not found' }));

export default app;
