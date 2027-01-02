# Deploying to a VPS

You can deploy a compiled Serinus native binary to any Linux server with zero runtime dependencies (no Dart SDK needed on the server) using `systemd` and Caddy or Nginx.

## 1. Compile the Native Executable

On your Linux server (or in CI matching the server's CPU architecture):

```bash
serinus build -t exe -o dist/server
```

Copy `dist/server` to `/opt/my_app/server` and make it executable (`chmod +x /opt/my_app/server`).

## 2. Run as a `systemd` Service

Create `/etc/systemd/system/my-serinus-app.service`:

```ini
[Unit]
Description=My Serinus API
After=network.target

[Service]
Type=simple
User=www-data
WorkingDirectory=/opt/my_app
Environment=HOST=127.0.0.1
Environment=PORT=8080
EnvironmentFile=-/opt/my_app/.env
ExecStart=/opt/my_app/server
Restart=on-failure
RestartSec=3
TimeoutStopSec=30

[Install]
WantedBy=multi-user.target
```

Enable, start, and follow logs:

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now my-serinus-app
sudo journalctl -u my-serinus-app -f
```

## 3. Add HTTPS with Caddy

Point Caddy (or Nginx) at `127.0.0.1:8080` for automatic Let's Encrypt TLS:

```txt
api.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

Pass `trustedProxies: TrustedProxies.loopback` to `serinus.createApplication(...)` so `ctx.request.clientIp` and [`RateLimiterMiddleware`](/security/rate_limiting) read the real client IP from `X-Forwarded-For`.
