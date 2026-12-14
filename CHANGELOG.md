# Changelog

## 0.1.1 (unreleased)

- `dryRun` writes nothing to storage (no version marker, install id or opt-out).
- `setDimension(key, value)`: a custom dimension added as a prop to every later event (`null` removes it).
- `webViewUrl(url)`: the URL with the consented visitor id (`adnek_xd`), so a web page in a web view continues the
  visitor.

## 0.1.0

First release (wire protocol v1).

- Screen views (`trackScreen`, `AdnekNavigatorObserver` for Navigator and go_router), custom events, manual goals,
  in-app search, outlinks, downloads, content impressions and interactions.
- Ecommerce: product views, cart updates, orders.
- Deep link campaigns (`trackDeepLink`), automatic `app_install` and `app_update`.
- Exceptions and crash capture (`trackException`, `Adnek.captureErrors`), with e-mail and number scrubbing.
- Cookieless by default; consent, opt-out and user id.
- Persistent offline queue (1000 events, 24 h), batching, retries with backoff, `flush`, `debug`, `dryRun`.
- Clock skew correction: every request carries `sent` (device time at sending), so the server corrects event times
  of devices with a wrong clock.
- Idempotent retries: every event carries a random UUID v4 (`eid`), kept with the queued event.
- `400` responses: only the events listed as invalid are dropped, the rest is resent at once.
