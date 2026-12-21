# Ports

uds-gvx publishes three host ports:

| Port | Variable | Host address |
| :--- | :--- | :--- |
| Kubernetes API, 6550 | `API_PORT` | 127.0.0.1 |
| HTTP ingress, 80 | `HTTP_PORT` | `INGRESS_ADDR` (127.0.0.1) |
| HTTPS ingress, 443 | `HTTPS_PORT` | `INGRESS_ADDR` (127.0.0.1) |

`*.uds.dev` resolves to 127.0.0.1, so the gateways are reachable at `https://keycloak.admin.uds.dev` and so on.

## macOS

`rungvx` runs as your user. macOS lets a non-root user bind ports below 1024 on `0.0.0.0`, but not on `127.0.0.1`, so the default deploy fails to publish 80 and 443. Pick one:

- **Ports 80 and 443 on all addresses:** `--set-variables INGRESS_ADDR=0.0.0.0`. This also exposes the gateways, Keycloak's admin console among them, to your network. `uds run deploy` does this on macOS unless you set `INGRESS_ADDR` yourself.
- **Other ports on loopback:** `--set-variables HTTP_PORT=8080 --set-variables HTTPS_PORT=8443`, then use `https://keycloak.admin.uds.dev:8443`.

## Linux

A non-root user can't bind ports below 1024 at all by default. Run `sudo sysctl -w net.ipv4.ip_unprivileged_port_start=80`, or use other ports as above.
