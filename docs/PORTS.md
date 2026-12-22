# Ports

uds-gvx publishes three host ports:

| Port | Variable | Host address |
| :--- | :--- | :--- |
| Kubernetes API, 6550 | `API_PORT` | 127.0.0.1 |
| HTTP ingress, 80 | `HTTP_PORT` | `INGRESS_ADDR` (0.0.0.0) |
| HTTPS ingress, 443 | `HTTPS_PORT` | `INGRESS_ADDR` (0.0.0.0) |

`*.uds.dev` resolves to 127.0.0.1, so the gateways are reachable at `https://keycloak.admin.uds.dev` and so on.

Ingress listens on all addresses, as in uds-k3d, so the gateways, Keycloak's admin console among them, are also reachable from your network. To keep them on loopback, use `--set-variables INGRESS_ADDR=127.0.0.1` (with `uds run deploy`, `--set INGRESS_ADDR=127.0.0.1`).

If another program already listens on port 80 or 443 at any address, the node exits with `address already in use`. Use `INGRESS_ADDR=127.0.0.1` or other ports.

## macOS

`rungvx` runs as your user. macOS lets a non-root user bind ports below 1024 on `0.0.0.0`, but not on `127.0.0.1`. With `INGRESS_ADDR=127.0.0.1`, use other ports too: `--set-variables HTTP_PORT=8080 --set-variables HTTPS_PORT=8443`, then `https://keycloak.admin.uds.dev:8443`.

## Linux

A non-root user can't bind ports below 1024 at all by default. Run `sudo sysctl -w net.ipv4.ip_unprivileged_port_start=80`, or use other ports as above.
