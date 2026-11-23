# Changelog

## 1.0.0 - 2026-11-23
- Initial release (stage: experimental).
- Runs the official `cloudflare/mesh` client in the HAOS host network namespace.
- Persistent registration in `/data/warp`; token change / reset-counter clears it.
- Health monitoring, exponential backoff, restart-loop protection, default-route protection.
- Custom AppArmor profile, redacted diagnostics (`mesh-diag`, `status.json`).
- English and Polish documentation and translations.
