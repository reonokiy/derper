# derper

This public repository builds the official Tailscale `cmd/derper` source into a
non-root, static Linux amd64 container (`gcr.io/distroless/static-debian13:nonroot`).
Both the Go builder and runtime base images, as well as the `TAILSCALE_VERSION`
build argument (`v1.106.4`), are pinned in [`Dockerfile`](Dockerfile).

## Automated build and updates

- **Renovate** (`renovate.json`) tracks upstream `tailscale/tailscale` `v1.x`
  releases, `golang:1.27-alpine` builder digests/minor updates,
  `gcr.io/distroless/static-debian13:nonroot` base digests, and GitHub Actions
  digests, opening and auto-merging PRs once CI passes.
- **CI and smoke tests** (`.github/workflows/image.yaml` and
  [`scripts/smoke-test.sh`](scripts/smoke-test.sh)) validate `renovate.json`,
  build the Linux amd64 image, verify `-version` and required CLI flags, and
  start a locked-down container (`--read-only`, `--cap-drop=ALL`, user `65532`)
  to exercise `/derp/probe`, `/generate_204`, `Upgrade: DERP` (`101`), and
  RFC 5389 UDP/3478 STUN binding responses.
- **Publishing** on `main` pushes `ghcr.io/reonokiy/derper:sha-<commit>`,
  `ghcr.io/reonokiy/derper:<version>`, and `ghcr.io/reonokiy/derper:latest`, then
  verifies anonymous GHCR manifest pulls.

## Production deployment

The production Kubernetes deployment lives in
[`reonokiy/talos`](https://github.com/reonokiy/talos). It pins the resulting
GHCR image by version tag and immutable digest, points `-verify-client-url` at
Headscale's `/verify` endpoint, and explicitly sets
`-verify-client-url-fail-open=false`.

Run `derper -h` to inspect upstream options. The Kubernetes deployment
terminates TLS at Envoy Gateway, so `derper` listens on an internal HTTP port
and exposes STUN directly over UDP/3478.
