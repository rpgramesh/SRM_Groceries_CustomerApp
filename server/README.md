# Kisaan Foods payment server (Stripe TEST only)

Separate Vercel project: groceries-payments. Root Directory: server.
Live keys are rejected. Add STRIPE_PUBLISHABLE_KEY (pk_test_),
STRIPE_SECRET_KEY (sk_test_) and STRIPE_WEBHOOK_SECRET (whsec_)
in Vercel Environment Variables, then redeploy.

Webhook endpoint: https://groceries-payments.vercel.app/webhook
Events: checkout.session.completed, payment_intent.succeeded,
payment_intent.payment_failed, charge.refunded.

Customer uses Stripe hosted Checkout, so card numbers never touch
the Flutter app or Firestore. AU domestic test Visa:
4000 0003 6000 0006, any future expiry and CVC.
