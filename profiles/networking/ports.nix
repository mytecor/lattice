{
  llm-gateway = 9208;
  mac-llama-embeddings-tunnel = 9227;
  cpu-max = 9228;
  telegram-gateway = 9229;
  gliner-server = 9230;
  knowledge = 9231;
  mac-depot-media-tunnel = 9232;
  depot-api = 9233;
  parser = 9234;
  nats = 4222;
  pi-acp = 55514;
  radicle-node = 8776;
  radicle-httpd = 8080;
  rns-auto-discovery = 29716;
  rns-auto-data = 42671;
  rns-tcp = 4242;
  git-cache-proxy = 9211;
  verdaccio = 9212;
  # F12 observability (loopback-only, non-public by design).
  prometheus = 9213;
  loki = 9214;
  grafana = 9215;
  alloy = 9216;
  # Go node-status API and Prometheus exporter (loopback-only behind Caddy).
  node-status = 9217;
  # Prometheus blackbox exporter for external/Yggdrasil readiness probes (loopback-only).
  blackbox-exporter = 9218;
  # F14: central SSO (Authentik). Loopback-only; the `auth` Caddy site is the ingress.
  authentik = 9220;
  # F18: browser agent stack (loopback-only).
  foxbridge-cdp = 9222;
  moli-cdp = 9223;
  browser-ingress = 9224;
  jev-inspector = 8766;
  # agentrun-openai: OpenAI-compatible gateway over agentrun (loopback-only).
  agentrun-openai = 8787;
}
