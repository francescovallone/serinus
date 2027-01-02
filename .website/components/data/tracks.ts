export type RoadmapStatus = "done" | "in-progress" | "planned";

export type RoadmapItem = {
  id: string;
  title: string;
  description?: string;
  githubIssueUrl?: string;
  status: RoadmapStatus;
  version?: string;
};

export type RoadmapTrack = {
  id: string;
  label: string;
  color: string;
  items: RoadmapItem[];
  wip?: boolean;
};

export const roadmapTracks: RoadmapTrack[] = [
  {
    id: "core",
    label: "Serinus",
    color: "52 100% 50%",
    items: [
      { id: "c1", title: "Minimal Application & RouteGroup", status: "done", version: "v3.0" },
      { id: "c2", title: "Structured Logging & OpenTelemetry-style Tracing", status: "done", version: "v3.0" },
      { id: "c3", title: "Singleton, Scoped & Transient DI Lifetimes", status: "done", version: "v3.0" },
      { id: "c4", title: "Built-in CSRF, CORS, Rate Limiting & Session Middleware", status: "done", version: "v3.0" },
      { id: "c5", title: "Transport-Agnostic HttpEngine (Dart VM, AOT, JS, WASM)", status: "done", version: "v3.0" },
      { id: "c6", title: "Streaming Responses, FileStorage & Multipart Pipes", status: "done", version: "v3.0" },
      { id: "c7", title: "First-class Guards, Interceptors & RFC 9457 Problem Details", status: "done", version: "v3.0" },
      { id: "c8", title: "Multi-Isolate Clustering (serveCluster) & RouterModule", status: "done", version: "v3.0" },
    ],
  },
  {
    id: "contracts",
    label: "Contracts & Client",
    color: "185 70% 45%",
    items: [
      { id: "ct1", title: "Shared Pure-Dart Contracts (serinus_contract)", status: "done", version: "v0.1" },
      { id: "ct2", title: "Typed Cross-Platform Client (serinus_client)", status: "done", version: "v0.1" },
      { id: "ct3", title: "WebSocket & SSE Contract Codecs", status: "planned", version: "v0.2" },
    ],
  },
  {
    id: "openapi",
    label: "Serinus OpenAPI",
    color: "150 60% 45%",
    items: [
      { id: "s1", title: "Unified OpenAPI 2.0 / 3.0 / 3.1 Generator & Scalar UI", status: "done", version: "v2.0" },
      { id: "s2", title: "Zero-reflection Runtime with Optional Analyzer Companion", status: "done", version: "v2.0" },
    ],
  },
  {
    id: "frontier",
    label: "Serinus Frontier",
    color: "220 70% 55%",
    items: [
      { id: "f1", title: "Stateless JWT/JWKS/OIDC, AuthGuard<T> & PolicyGuard<T>", status: "done", version: "v2.0" },
      { id: "f2", title: "OAuth2 / PKCE Provider Helpers", status: "planned", version: "v2.1" },
    ],
  },
  {
    id: "cli",
    label: "Serinus CLI",
    color: "280 60% 55%",
    items: [
      { id: "cl1", title: "Multi-target Build (exe, wasm, js, aot-snapshot) & Static Embedding", status: "done", version: "v3.0" },
      { id: "cl2", title: "Model Codec Generation & Resource Scaffolding", status: "done", version: "v3.0" },
      { id: "cl3", title: "OpenAPI-to-Contract Scaffolding", status: "planned", version: "v3.1" },
    ],
  },
  {
    id: "microservices",
    label: "Serinus Microservices",
    color: "15 80% 55%",
    items: [
      { id: "m1", title: "TCP, gRPC, Connect/gRPC-Web, HTTP RPC & Channel Transports", status: "done", version: "v2.0" },
      { id: "m2", title: "W3C Trace Context Propagation & gRPC Health/Reflection", status: "done", version: "v2.0" },
    ],
  },
];
