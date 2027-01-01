# AI Pipeline Configuration

## Architecture

The pipeline spans two tiers: a **development environment** (local machine or homelab dev container) where agents run, and a **remote server** (OCI cloud) where the LLM pipeline, tool registry, agent memory, and egress firewall live. treg is deployed on the OCI cloud server (`cno`), not on `dtop202311`; its current implementation is a standalone Traefik-exposed service with direct upstream egress, while the Iron-Proxy-gated tool-call integration remains pending.

```mermaid
flowchart LR
    subgraph Clients["Client Devices"]
        IPH["Orca app\n(iPhone)"]
        AND["Orca app\n(Android)"]
        MLP["Orca app\n(Mac laptop)"]
    end

    subgraph DevEnv["Development Environment (local/homelab container)"]
        VSC["VS Code\n(local editor)"]
        ORCASRV["Orca server\n(local Mac)\nagent multiplexer"]
        CLIS["Agent harnesses\npi · claude code · codex · cursor-cli\ngrok · hermes · devin-cli"]
        HERDR["herdr\nTerminal runtime\n(always-running)"]
        ACRYL["acryl\nPersistent dev env\n+ project context"]
        PI["Pi\nCoding harness\n+ context-mode plugin"]
        PAXM["paxm\nLocal agent memory\n(SQLite)"]
        OMN["Omnigent\nOrchestrator\n(server, goals/work)"]

        VSC -- "remote-SSH" --> HERDR
        ORCASRV --> CLIS
        HERDR --> ACRYL
        ACRYL --> PI
        ACRYL --> PAXM
        OMN -- "RPC (JSONL)" --> PI
    end

    IPH <-- "paired sync\n(mobile ↔ local Mac)" --> ORCASRV
    AND <-- "paired sync" --> ORCASRV
    MLP <-- "paired sync" --> ORCASRV

    subgraph Origins["Request Origin Peers"]
        BUZZ["Buzz\n(Nostr relay)"]
        PAPER["Paperclip\n(agent orchestration)"]
        DEVINC["Devin Cloud\n(cloud-hosted agent service)"]
    end

    subgraph PrivateNode["kckinai — Private LLM Terminal Node (NVIDIA DGX Spark, GB10)"]
        STT["STT — whisper-server\n(deployed, :8178)"]
        TTS["TTS\ntext-to-speech\n(planned)"]
        DECIDE["Decision model\ngeneral-purpose decisioning\nsupport for agents (planned)"]
        PLLM["Private LLM\nkckinai-vllm :8002\n+ abliterated :8008"]
        EMB["Embeddings\njina-embeddings-v5-small\n(vLLM pooling, ~2 GB VRAM)"]
        DORY["Dory2.0 4B\nlooped LLM, 1-4 loops\n(EVALUATE — decision/private)"]
        NS["NeuralSplice :18092\ninference compositor\n(EVALUATE)"]
        HKV["HorizonKV\ntiered KV cache offload\n(EVALUATE — vLLM connector)"]
        VRTR["vLLM Router\ncache-aware LB + P/D disaggregation\n(DEFER — needs 2nd inference host)"]
        STT --> DECIDE --> PLLM --> TTS
        NS -. "wraps unmodified\nvLLM/SGLang" .-> PLLM
        HKV -. "vLLM v1 connector:\nGPU→host→NVMe KV tiering" .-> PLLM
        VRTR -. "if deployed: routes to leaf\nworkers incl. future hosts" .-> PLLM
        DORY -. "candidate weights for\ndecision model / private LLM" .-> DECIDE
    end

    subgraph FutureInfra["Future Inference Hardware"]
        MACST["Mac Studio\nhigh-bandwidth unified memory\n(DEFER — not purchased)\ndecode node for P/D split"]
    end

    VRTR -. "decode workers\n(P/D disaggregation)" .-> MACST

    subgraph Remote["Remote Server (OCI cloud)"]
        subgraph Memory["Agent Memory"]
            AMEM["agentmemory\nServer-side persistent memory\n(MCP, iii-engine, SQLite)"]
        end

        subgraph Tools["Tool Call Path"]
            TREG["treg\nTool registry + credential relay\n(OpenRouter for tools)"]
            AGW["agentgateway\nMCP aggregation + per-tool RBAC\n(EVALUATE)"]
        end

        subgraph Pipeline["LLM Pipeline (Phase 1 MVP)"]
            LIT["LiteLLM — aigate\nEntry: auth, keys,\nPII masking (Presidio),\nspend, Langfuse traces"]
            HEAD["Headroom\nContext compression\n(RTK+Caveman)"]
            OR["OmniRoute — airoute\nProvider fanout\n4-tier fallback"]
            FREE["FreeLLMAPI — freellmapi\nFree-tier aggregator\n34+ providers\n(direct egress)"]
            CPA["CLIProxyAPI\nOAuth-subscription proxy\n(EVALUATE — provider leaf)"]
            IP["Iron-Proxy\nEgress firewall\nMITM TLS inspection"]
        end

        subgraph Observability["Parallel Observability Sink"]
            LF["Langfuse\nweb → postgres +\nclickhouse + redis + minio"]
        end
    end

    subgraph Egress["Direct Egress"]
        NET(("Internet"))
    end

    PI -- "LLM requests\nOpenAI-compatible\nhttp://litellm:4000/v1" --> LIT
    PI -- "tool calls\n/call/{upstream_url}" --> TREG
    PI -. "memory read/write" .-> AMEM
    PAXM -. "memory sync" .-> AMEM
    BUZZ -. "events/requests" .-> LIT
    PAPER -. "agent tasks" .-> LIT
    CLIS -- "LLM requests\nOpenAI-compatible" --> LIT
    CLIS -. "decisioning support" .-> DECIDE
    DEVINC -. "memory + tool calls\n(planned — no pipeline use)" .-> AMEM
    DEVINC -. "tool calls (planned)" .-> TREG
    OR -. "private inference leaf\n(local, no egress)" .-> PLLM
    OR -. "if adopted: leaf repoints\nto :18092 (evaluate)" .-> NS
    OR -. "leaf-local layer, never serial\n(DEFER)" .-> VRTR
    AMEM -. "memory embeddings\n(planned)" .-> EMB
    ORCASRV <-. "voice round-trip\nmic in / audio out" .-> STT
    TTS -. "spoken responses" .-> ORCASRV
    LIT -- "forwards traces" -.-> LF
    LIT --> HEAD --> OR --> IP --> NET
    OR -. "free-tier leaf\nfreellmapi/* models" .-> FREE
    OR -. "if adopted: subscription-tier leaf\n(evaluate)" .-> CPA
    FREE -- "aggregates 34+\nfree providers" --> NET
    PI -. "MCP traffic (if adopted:\nfederated, per-tool RBAC)" .-> AGW
    AGW -. "fronts MCP servers" .-> AMEM
    AGW -. "fronts MCP servers" .-> TREG
    TREG -- "credential-injected relay\ncurrent direct egress" --> NET
    TREG -. "planned gated egress" .-> IP
```

### Future Evolution (Deferred)

```mermaid
flowchart LR
    subgraph Future["Future Evolution — Deferred to Later Phases"]
        FORGE["Forge\nTool-call repair\n(Phase 2)"]
        NORD["NordVPN\nVPN tunnel\n(Phase 3)"]
        DASH["AI Dashboard Proxy 1/2 + DB\nAnalytics collectors\n(Phase 4)"]
        PRIV["Privacy Orchestrator\nStandalone PII service\n(Phase 5)"]
        TREGPHASE["Iron-Proxy-gated treg integration\n(Phase 6 remainder — tool call\nkey management)"]
        VRTRDEF["vLLM Router + 2nd inference host\n(Mac Studio decode node,\nP/D disaggregation — DEFER)"]
        MACSTDEF["Mac Studio inference machine\n(DEFER — hardware not yet purchased;\nhigh-memory-bandwidth decode node,\n10GbE+ LAN link preferred)"]
    end
```

### Web Proxy Chain Relationship (Undecided)

Agent LLM requests currently egress through Iron-Proxy directly to the Internet. treg tool calls currently egress directly from the standalone treg service; once the planned Iron-Proxy integration is complete, they will share the same egress topology decision as LLM requests. The web proxy chain (MITM → Privoxy → Varnish → Gost → Direct/Tor) is a separate egress system for general LAN traffic. Two options are documented:

- **Option A (Iron-Proxy only)**: Agent traffic goes through Iron-Proxy directly to the Internet. The web proxy chain is for general LAN traffic only (browsers, IoT). Simpler, fewer hops, no cache/filter interference with API calls.
- **Option B (Chain through both)**: Agent traffic goes through Iron-Proxy, then through the web proxy chain (Gost egress) for Tor/anonymity routing. Adds filtering and caching but may interfere with API responses.

This is a topology decision, not a pipeline architecture decision. See `shared/docs/pipelines/web/complete-web-proxy-chain.md` for the web proxy chain details.

## Recent Changes

**2027-01-01**: Documented the OmniRoute ↔ CLIProxyAPI lineage and added CLIProxyAPI + Management Center as an evaluation candidate provider leaf
- OmniRoute (https://github.com/cheaper-inference/OmniRoute) began as a fork of 9router and a TypeScript port of the Go project CLIProxyAPI (https://github.com/router-for-me/CLIProxyAPI) — lineage noted on the OmniRoute pipeline stage. CLIProxyAPI remains actively developed upstream and exposes CLI subscription accounts (Gemini CLI, Antigravity, Codex OAuth, Claude, Kimi, Grok, Devin) as API-compatible endpoints, managed via its official single-file Management Center UI (https://github.com/router-for-me/Cli-Proxy-API-Management-Center)
- Status: **EVALUATE** — candidate provider leaf for OmniRoute's otherwise-empty "Subscription" fallback tier; never a serial pipeline stage. ToS gray zone caps it below primary tiers. See the "CLIProxyAPI + Management Center (Evaluation Candidate)" section

**2027-01-01**: Added HorizonKV as an evaluation candidate for KV cache tiering at the kckinai leaf
- HorizonKV (https://github.com/ashhart/HKV, MIT) is a tiered KV-cache offload/compression library that attaches to frozen pretrained models and keeps the active GPU KV working set roughly flat as context grows, spilling cold KV through host RAM to compressed NVMe blocks — directly relevant to long agent contexts on the memory-constrained GB10 leaf. Ships a live vLLM v1 connector (verified against vLLM 0.36, NVMe cold-reload across server restart with output parity)
- Status: **EVALUATE** — diagrammed as a dashed candidate node attached to the private LLM endpoints. Not a serial pipeline stage; cloud/free-tier providers never see it. Overlaps NeuralSplice's xkv-bridge and vLLM's native KV features, so the same measure-native-first discipline applies — see the "HorizonKV (Evaluation Candidate)" section

**2026-12-27**: Added agentgateway as an evaluation candidate for the MCP aggregation/governance layer
- agentgateway (https://github.com/agentgateway/agentgateway, Linux Foundation, Apache-2.0) evaluated against the pipeline: its LLM-gateway, guardrail, and inference-routing features overlap with (and are weaker than) LiteLLM + OmniRoute + Presidio + the deferred vLLM Router — no advantage there. Its **MCP gateway** fills a genuine gap: the pipeline is accumulating MCP surface area (agentmemory `:3111`, treg `/mcp/`, local context-mode MCP, paxm providers) with no aggregation endpoint, no per-tool authorization, and nothing between agents and MCP servers
- Status: **EVALUATE** — candidate MCP aggregation/governance layer in front of the MCP servers, complementary to treg (treg brokers credentials; agentgateway would govern which agent may call which MCP tool). Not a serial LLM pipeline stage. Adopt only when the MCP server count or untrusted-agent access actually justifies it. See the "agentgateway (Evaluation Candidate)" section

**2026-12-25**: Added the Mac Studio as a DEFER future-inference-hardware node
- Diagrammed as its own "Future Inference Hardware" node (not purchased): high-memory-bandwidth decode node for the eventual prefill/decode split, fed by the deferred vLLM Router. Includes the networking caveat: P/D KV transfer rides NIXL/Mooncake-class connectors over the LAN, so both nodes should share a wired 10GbE+ segment — Wi-Fi or gigabit weakens the disaggregation story

**2026-12-25**: Added vLLM Router as a DEFER leaf-local layer keyed to a future second inference host
- vLLM Router (https://github.com/vllm-project/router) evaluated: cache-aware load balancing, prefill/decode disaggregation, admission control — but useless on a single-worker leaf and overlapping with OmniRoute. Status: **DEFER**, diagrammed as a leaf-local node under OmniRoute (never a serial pipeline stage)
- **Revisit trigger**: the eventual Mac Studio inference machine. P/D disaggregation then becomes architecturally natural — prefill is compute-bound (GB10's Blackwell tensor cores + NVFP4), decode is memory-bandwidth-bound (Mac Studio's high unified-memory bandwidth) — see the "vLLM Router (Deferred)" section

**2026-12-25**: Added embedding model selection and NVIDIA Dory2.0 as kckinai node components
- **Embedding model**: `jinaai/jina-embeddings-v5-text-small` selected — 677M params, ~2 GB VRAM, highest MTEB score of any sub-1B multilingual embedder (71.7 English v2 / 67.7 MMTEB), 32K context, 1024-dim Matryoshka-truncatable vectors, native vLLM pooling support. Runs on kckinai alongside the LLM endpoints; serves agent memory (agentmemory/paxm), RAG, and decisioning support. Alternative if it disappoints: Qwen3-Embedding-0.6B (0.64 GB at Q8_0). See the "Embedding Model (kckinai)" section
- **Dory2.0 4B** (https://research.nvidia.com/labs/nemotron/dory2.0/, published 2026-12-22) documented as an EVALUATE candidate for the node's decision model and/or private LLM slots: a looped 4B hybrid GDP-attention model whose accuracy scales with per-request loop count (1-4 loops, 43.3→58.6 average; SWE-bench 47.1→65.5), 256K context, weights in BF16/NVFP4/GGUF — NVFP4 is native to Blackwell, making it a natural GB10 fit. See the "Dory2.0 (Evaluation Candidate)" section

**2026-12-25**: Added NeuralSplice as an evaluation candidate at the kckinai leaf
- NeuralSplice (https://github.com/joshuaswarren/neuralsplice) is an inference compositor/control plane that wraps unmodified local engines (vLLM, SGLang, llama.cpp, MLX…) behind one OpenAI-compatible port (`:18092`), adding adaptive speculative decoding (Neural Reflex), cross-engine KV-cache reuse/splicing (xkv-bridge), and Apple-ANE acceleration (Neural Conductor — irrelevant on GB10)
- Status: **EVALUATE** — diagrammed as a dashed candidate node on kckinai in front of `kckinai-vllm`/SGLang; if adopted, OmniRoute's kckinai leaf would repoint from `:8002` to `:18092`. Not a serial pipeline stage; cloud/free-tier providers bypass it entirely
- Prerequisite experiment before adopting: enable vLLM/SGLang native prefix caching + speculative decoding first (free, no new infrastructure) and measure; see the "NeuralSplice (Evaluation Candidate)" section for the full assessment

**2026-12-25**: Identified the DGX Spark terminal node as kckinai; dropped the redundant `dgxspark` provider
- **kckinai IS the NVIDIA DGX Spark** (GB10 Grace Blackwell) — the private LLM terminal node and the existing kckinai inference host are the same machine, not two nodes
- The node's **private LLM** is the already-deployed `kckinai-vllm` endpoint (`:8002/v1`, plus the opt-in abliterated SGLang endpoint on `:8008`); the separate `dgxspark` OmniRoute provider/combo/LiteLLM entries from 2026-12-24 are removed as redundant
- The node's **STT** is the already-deployed whisper-server (`ai-whisper-server` role, CUDA whisper.cpp, `:8178`, Silero VAD — currently consumed by the bffdwn audio pipeline); the Orca voice path reuses it rather than adding a second STT deployment
- **TTS** and the **Decision model** have no deployment yet — both are planned components of the node

**2026-12-25**: Corrected Orca harness topology, Devin Cloud placement, and DGX Spark node composition
- **Orca drives harnesses as peers, not through pi**: the Orca server multiplexes across agent harnesses — pi, claude code, codex, cursor-cli, grok, hermes, and devin-cli — each of which makes its own LLM requests into the pipeline at LiteLLM. pi remains the harness inside the herdr/acryl/Omnigent stack as well; it is not a layer beneath the other harnesses
- **hermes** is NousResearch/hermes-agent (https://github.com/NousResearch/hermes-agent), already in this repo: the `ai-nous-hermes` Ansible role installs it user-level on macOS hosts (currently lzkmm2026) pointed at the LiteLLM gateway as an OpenAI-compatible endpoint — see `deploy-nous-hermes.yml` / `validate-nous-hermes.yml`. (Distinct from the older isolation-VM `hermes-agent` container, which is a Docker-in-Docker remote-terminal environment, not the Nous agent.)
- **Devin Cloud corrected**: Devin Cloud is on the Internet directly and does NOT use the LLM pipeline — devin-cli (the local harness under Orca) is a client of Devin Cloud. The planned integration is narrower: Devin Cloud sessions may use server-side agent memory (agentmemory) and tool calls (treg), not LiteLLM/OmniRoute routing
- **TTS added** to the DGX Spark terminal node, completing the voice round-trip: STT (mic in) → Decision model → private LLM → TTS (spoken responses back to the Orca clients)
- **Decision model scope corrected**: it is a general-purpose model that agents call for decisioning support, not a routing-internal component of the node

**2026-12-24**: Added Orca client layer, agent CLI fanout, DGX Spark private LLM terminal node, Gemini provider, and Devin Cloud origin peer
- **Orca client layer**: the Orca app on iPhone, Android, and Mac laptop pairs with the Orca server running on the local Mac; all clients stay in sync with each other through the server. The Orca server multiplexes work across the local agent CLIs — claude, codex, devin-cli, grok, cursor, and hermes — which in turn drive pi; pi's LLM requests flow through the LiteLLM → Headroom → OmniRoute pipeline and its traces land in Langfuse as before
- **Private LLM terminal node**: an NVIDIA DGX Spark hosts the private terminal node running three local models — STT (speech-to-text), a Decision model (local routing/orchestration), and the private LLM itself. OmniRoute reaches the private LLM as a local provider leaf (no Internet egress); voice input from the Orca clients can enter the node at the STT stage
- **Google Gemini** is one of the OmniRoute provider models (managed provider alongside xAI, cursor-api, openrouter, kckinai, and freellmapi)
- **Devin Cloud** documented as a request-origin peer: cloud-hosted agent sessions whose LLM requests enter the pipeline at LiteLLM alongside Buzz and Paperclip

**2026-12-16**: Verified treg is deployed and running on OCI; corrected its pipeline-integration status
- treg is implemented by the `ai-treg` Ansible role and `deploy-treg.yml` playbook on the OCI cloud server (`cno`), not on `dtop202311`
- Verified live state on 2026-12-16: `localnet-ai-treg` and `treg-postgres` are running and healthy with zero restarts; `/meta` returns HTTP 200 both on the OCI host and through `https://treg.cno.<base-domain>/meta`
- The verified instance reports treg version `0.25.0` and public URL `https://treg.cno.<base-domain>`
- Current deployment attaches treg to `traefik-network` only and egresses upstream tool requests directly; it is not yet attached to `proxy-chain-network` or gated by Iron-Proxy
- Therefore treg is running as an OCI service, but the full CB4A/Iron-Proxy credential-brokering integration described below remains the unfinished Phase 6 work

**2026-12-16**: Added context-mode as agent-side context reduction
- context-mode (https://github.com/mksglu/context-mode) is installed into the development-environment coding agents: the pi image installs the pi package, the OpenCode runner installs the OpenCode plugin, and base-dev can configure other compatible CLIs when present
- It is not a remote pipeline stage and does not run on the OCI server: Pi/OpenCode/OMP load it as an in-process plugin, while hook-based agents use local hooks plus a local MCP server over stdio. Indexes are local SQLite databases under `~/.context-mode`
- The plugin is local-first, works offline after install, and has zero telemetry. The hosted Context Mode Gateway is a separate product and is not part of this deployment
- The LLM request path is unchanged: context-mode reduces bulky tool output before it enters the agent's prompt, while Headroom remains the server-side compression stage

**2026-12-15**: Added optional xAI Grok and Cursor API provider wiring
- OmniRoute managed config now supports its built-in `xai` and `cursor-api` providers, gated by non-empty `vault_xai_api_key` / `vault_cursor_api_key` entries in the client vault
- Both providers are conditional members of `kckinaicombo`, so LiteLLM's `auto` entry can route to them after LiteLLM auth/PII handling and Headroom compression; dedicated `grok` and `cursor` OmniRoute combos provide direct provider selection
- LiteLLM conditionally exposes `grok` and `cursor` model entries. "Direct" means direct downstream provider selection at OmniRoute — requests still traverse LiteLLM → Headroom → OmniRoute → Iron-Proxy
- Pi's `models.json` template carries `auto` (the pipeline fallback combo), `grok`, and `cursor`; the RPC bridge renders the LiteLLM base URL at startup and includes `grok`/`cursor` only when Ansible enables them from the corresponding vault keys. Pi defaults to the custom `pipeline` provider with model `auto` and uses Pi's supported `apiKey` env-reference field
- These keys are NOT required in FreeLLMAPI: OmniRoute connects to xAI/Cursor directly. Duplicating the xAI key into FreeLLMAPI is optional but not the default because it broadens secret distribution and can consume the same quota through an opaque fallback pool; Cursor API usage is plan-billed and is not a free-tier leaf

**2026-11-18**: Added kckinai abliterated endpoint to OmniRoute managed config
- `model-abliterated.sh` in levonk-ai-playground now defaults the NVIDIA endpoint to `huihui-ai/Huihui-Qwen3.8-27B-abliterated` (bf16, ~54 GB) on SGLang, port 8008 — co-run headroom vs the previous ~84 GB Flash-Next GGUF/Strata default
- OmniRoute managed config gains a `kckinai-abliterated` provider node + connection (`http://<inference-host>:8008/v1`) and a dedicated `kckinai-abliterated` combo, gated by `ai_omniroute_kckinai_abliterated_enabled` — kept out of `kckinaicombo` so uncensored weights stay opt-in
- Endpoint is only up while the model script runs on kckinai (manual launch, not yet a service)

**2026-11-17**: Added FreeLLMAPI as OmniRoute's free-tier leaf provider
- FreeLLMAPI (https://github.com/tashfeenahmed/freellmapi) is a free-tier LLM aggregator — 34+ providers behind a single OpenAI-compatible `/v1` endpoint with automatic fallover, per-key rate tracking, and a self-updating model catalog (~7.4B tokens/month of free inference)
- Deployed as `ai-freellmapi` Ansible role on the OCI cloud server; container `localnet-ai-freellmapi` (image `ghcr.io/tashfeenahmed/freellmapi:sha-f581c5f` — v0.16.43 + OIDC login merge, pending a tagged release)
- Domain: https://freellmapi.<base-domain> (Traefik + GeoBlock + CrowdSec + Authelia); host port 3003 → container 3001
- Wired into OmniRoute via managed config: `freellmapi` provider node + connection, `freellmapi/auto` model in the `kckinaicombo` combo
- **Egress exception**: FreeLLMAPI egresses directly to its 34+ providers (`PROXY_URL` unset) — it does NOT traverse Iron-Proxy. Routing it through iron-proxy is deferred (default-deny would require allowlisting the dynamic provider catalog)
- PRD: `internal-docs/feature/todo/freellmapi/prd.md`; role README: `shared/active/02-config/ansible/roles/ai-freellmapi/README.md`

**2026-09-03**: Expanded pipeline to include development environment, agent memory, and tool call path
- Added **herdr** (https://github.com/herdrdev/herdr) as the terminal runtime in the dev container — always-running server for coding agents, survives laptop close/lid drop
- Added **acryl** (https://github.com/acryldev/acryl) as the persistent development environment and project context layer in the dev container
- Added **paxm** (https://github.com/pax-beehive/paxm) as local agent memory (SQLite) in the dev container — carries decisions and context across agent sessions
- Added **treg** (https://github.com/superdesigndev/treg) as the tool registry + credential relay on the remote server — "OpenRouter for tools", manages non-LLM tool API keys, injects credentials server-side
- Documented **agentmemory** (already deployed at `shared/active/03-container/services/agentmemory/`) as the server-side persistent memory layer (MCP, iii-engine, SQLite)
- Added **tool call path**: Pi → treg (credential relay) → Iron-Proxy → Internet, parallel to the LLM request path
- Added **agent memory path**: paxm (local, in dev container) + agentmemory (remote, on OCI) with sync between them
- Documented the **web proxy chain relationship** as undecided (two options documented)
- Added **Phase 6 (Future) — treg Tool Registry** to the pipeline evolution roadmap
- Architecture diagram updated to show dev environment → remote server topology
- Pipeline doc moved from `shared/docs/PIPELINE-AI.md` to `shared/docs/pipelines/ai/PIPELINE-AI.md` as part of pipeline doc consolidation

**2026-07-25**: Added Buzz as a request-origin peer to Paperclip and Omnigent+Pi
- Buzz (https://github.com/block/buzz) is a self-hostable Nostr relay workspace for human + AI agent collaboration
- Deployed as `ai-buzz` Ansible role + `deploy-buzz.yml` playbook on the OCI cloud server
- Domain: https://buzz.<base-domain> (Traefik + GeoBlock + CrowdSec + Authelia)
- Stack: buzz-relay + Postgres 17 + Redis 7 + MinIO; relay URL `wss://buzz.<base-domain>`
- Serves as a request-origin peer alongside Paperclip (agent orchestration) and Omnigent+Pi (agent execution)

**2026-07-23**: Simplified pipeline to MVP, deferred Forge/NordVPN/AI Dashboard/Privacy Orchestrator
- Active MVP pipeline: `Omnigent → Pi → LiteLLM (aigate) → Headroom → OmniRoute (airoute) → Iron-Proxy → Internet`
- LiteLLM's Presidio PII guardrail is the privacy layer (standalone Privacy Orchestrator deferred to Phase 5)
- LiteLLM → Langfuse is the observability source (AI Dashboard Proxy 1/2 + DB deferred to Phase 4)
- Forge (tool-call repair) deferred to Phase 2 — no Ansible role exists yet
- NordVPN (privacy egress) deferred to Phase 3 — Iron-Proxy egresses directly to Internet for now
- See "Pipeline Evolution Roadmap" section for the full phase plan

**2026-07-03**: Documented iron-proxy MITM TLS inspection and CA trust requirement
- Iron-proxy uses man-in-the-middle TLS to inspect HTTPS traffic for allowlist enforcement and per-request auditing
- Clients routing through iron-proxy MUST trust iron-proxy's CA certificate (mounted + `NODE_EXTRA_CA_CERTS` for Node.js)
- Added tunnel listener (port 8870) for CONNECT-based HTTPS proxying (Node.js fetch, curl --proxy)
- iron-proxy chains egress through NordVPN's HTTP proxy for privacy
- Verified end-to-end: Pi → iron-proxy (MITM + audit) → NordVPN → Cognition Cloud (Windsurf)
- See "Iron-Proxy (Egress Firewall — MITM TLS Inspection)" stage for details

**2026-06-29**: Added LiteLLM as the AI gateway entry point (aigate.<base-domain>)
- LiteLLM (https://github.com/BerriAI/litellm) is an OSS AI Gateway with auth, virtual keys, spend tracking, PII guardrail (Presidio), and native Langfuse logging
- Replaces AI Dashboard Proxy 1/2 (analytics collectors) and Privacy Orchestrator (PII detection) as the pipeline entry point
- LiteLLM sits BEFORE Headroom: PII guardrail runs on raw text (more reliable), spend tracking on original request size, auth/keys reject bad requests early
- Domain: aigate.<base-domain> (Traefik + GeoBlock + CrowdSec + Authelia)
- Ansible role: `roles/ai-litellm/`, deploy playbook: `playbooks/deploy-ai-gateway-pipeline.yml`
- **Status**: DEFINED - Ansible role created, vault secrets added, DNS configured

**2026-06-29**: Renamed OmniRoute domain from ai-gateway.<base-domain> to airoute.<base-domain>
- LiteLLM (aigate) is now the gateway entry point; OmniRoute (airoute) is the routing layer
- OmniRoute's unique strengths preserved: 4-tier subscription-draining fallback, 9-factor auto-combo scoring, free-tier maximization, 14 routing strategies
- See PIPELINE-LITELLM-JANUS-NOTES.md for the full LiteLLM vs OmniRoute comparison

**2026-06-28**: Added Langfuse as parallel LLM observability backend
- Langfuse (https://github.com/langfuse/langfuse) is an LLM tracing & observability platform
- Deployed as a parallel analytics sink receiving traces from AI Dashboard Proxy 1 (entry collector)
- NOT a serial forwarding stage — receives trace data alongside the pipeline's own analytics DB
- Stack: langfuse-web (UI + ingestion API) + langfuse-worker (async ingestion) + postgres + clickhouse + redis + minio
- Web UI at https://langfuse.<base-domain> (Traefik + GeoBlock + CrowdSec + Authelia)
- **Status**: DEFINED - shared stack at `services/ai-dashboard/langfuse/`, deploy playbook at `playbooks/deploy-langfuse.yml`
- See "Langfuse Observability Backend" section for details

**2026-06-28**: Added Omnigent + Pi as the agent stack that originates pipeline requests
- Omnigent (https://omnigent.ai/docs/deploy/overview) is the AI agent framework & meta-harness that orchestrates Claude Code, Codex, Cursor, Pi, and custom agents
- Pi (https://github.com/earendil-works/pi) is the minimal terminal coding harness — the agent that actually does the coding work (read, write, edit, bash tools)
- Omnigent's runner drives pi via RPC mode (JSONL over stdin/stdout); pi's LLM requests flow through the analytics pipeline
- Together they form the **request origin**: Omnigent orchestrates, pi executes, pipeline observes/optimizes/secures
- Deployed as omnigent server + Postgres + pi (RPC mode) containers; runners register against the server via `omni host`
- **Status**: DEFINED - shared stacks at `services/ai-codeassist/omnigent/` and `services/ai-codeassist/pi/`, levonk deployment at `levonk/active/03-container/services/omnigent/DEPLOYMENT.md`
- See "Omnigent + Pi Agent Stack" section for details

**2026-06-24**: Repositioned Forge tool calling reliability layer in pipeline architecture
- Moved from between Privacy Orchestrator and Headroom to after OmniRoute
- Better positioning: Forge now operates on LLM responses after routing
- Prevents compression from interfering with tool call fixes
- **Status**: IMPLEMENTED - forge service deployed
- *(Note: As of 2026-07-23, Forge is DEFERRED to Phase 2 — see Pipeline Evolution Roadmap)*
- See "Forge Implementation" section for details

**2026-06-24**: Implemented Privacy Orchestrator stage in pipeline architecture
- New stage between AI Dashboard Proxy 1 and Forge
- Implements PII detection and transformation using Rust-based Privacy Orchestrator
- **Status**: IMPLEMENTED - ai-privacy-proxy service deployed
- *(Note: As of 2026-07-23, standalone Privacy Orchestrator is DEFERRED to Phase 5, superseded by LiteLLM Presidio for the MVP — see Pipeline Evolution Roadmap)*
- See "Privacy Orchestrator Implementation" section for details

## Overview

This configuration implements a multi-stage AI analytics pipeline with comprehensive data collection at key stages. The pipeline provides deep visibility into AI usage patterns, optimization effectiveness, and security analytics.

## Pipeline Evolution Roadmap

The pipeline is being delivered in phases. The current MVP is Phase 1; later phases add deferred capabilities without disrupting the active flow.

### Phase 1 (Current MVP)

```text
Omnigent → Pi → LiteLLM (aigate) → Headroom → OmniRoute (airoute) → Iron-Proxy → Internet
```

- **Privacy**: LiteLLM's Presidio PII guardrail masks PII on raw text before compression
- **Observability**: LiteLLM forwards traces to Langfuse (parallel sink)
- **Egress**: Iron-Proxy egresses directly to the Internet (no VPN chaining)
- **Free-tier leaf**: OmniRoute's managed `freellmapi` provider serves `freellmapi/*` models via FreeLLMAPI (free-tier aggregator, 34+ providers) — a provider leaf, not a serial stage; its own egress to providers bypasses Iron-Proxy

### Phase 2 (Future) — Forge

Add **Forge** (tool-call repair) between OmniRoute and Iron-Proxy. No Ansible role exists yet; this phase begins when tool-call reliability becomes a blocker with non-conforming backends.

### Phase 3 (Future) — NordVPN

Add **NordVPN** after Iron-Proxy for privacy/geo-obfuscation egress. Iron-Proxy will chain egress through NordVPN's HTTP proxy via `HTTP_PROXY`/`HTTPS_PROXY` env vars.

### Phase 4 (Future) — AI Dashboard Proxy 1/2 + DB

Revisit the **AI Dashboard Proxy 1/2 collectors + shared DB** for deeper per-stage analytics. LiteLLM + Langfuse cover observability for the MVP; the dashboard collectors are deferred until richer comparative analytics are needed.

### Phase 5 (Future) — Standalone Privacy Orchestrator

Revisit the standalone **Privacy Orchestrator** (ai-privacy-proxy) if LiteLLM's Presidio PII masking proves insufficient. The standalone service offers Candle ML-based detection across 22+ PII categories with multiple transformation modes.

### Phase 6 (Partially Implemented) — treg Tool Registry

**treg** (https://github.com/superdesigndev/treg) is deployed and running on the OCI cloud server (`cno`) for non-LLM tool call key management. treg is "OpenRouter for tools" — a tool registry and credential relay that manages tool API keys (Stripe, GitHub, SEO/enrichment APIs), team key-sharing, CLI credential injection, and skill/bundle registration. LLM provider keys continue to flow through LiteLLM + OmniRoute.

The implemented portion is the standalone service: `ai-treg` role, `deploy-treg.yml` playbook, PostgreSQL container, Traefik routing, Authelia-protected web UI, and token-authenticated API/proxy paths. The unfinished portion is the Iron-Proxy enforcement layer: treg is currently attached only to `traefik-network` and egresses upstream requests directly, rather than being attached to `proxy-chain-network` and gated by Iron-Proxy.

**Target architecture**: Iron-Proxy sits in front of treg. Iron-Proxy holds treg's `X-Treg-Token` (agent never sees it). treg holds all tool API keys and injects them server-side. Iron-Proxy's default-deny ensures the agent can only reach treg, not upstreams directly. This is CB4A Model A — two layers of credential brokering, each protecting the next.

**treg interfaces**: HTTP relay proxy (`/call/{upstream_url}`), MCP server (`/mcp/`), REST API (`/docs`), CLI (`treg call`, `treg run`, `treg shell`). The HTTP relay is the interface Iron-Proxy is intended to gate. The CLI/shell features (`treg run`, `treg shell`) run locally and cannot be gated by Iron-Proxy — agents must use only the HTTP relay interface for tool calls that go through the pipeline.

## Pipeline Architecture

The pipeline has three request paths from the development environment to the Internet. LLM requests converge on Iron-Proxy as the egress firewall. treg is live on OCI, but its current tool-call path egresses directly until the Iron-Proxy integration is completed:

```
LLM requests:          Pi → LiteLLM (aigate) → Headroom → OmniRoute (airoute) → Iron-Proxy → Internet
Tool calls (current):  Pi → treg (credential relay) → Internet
Tool calls (target):   Pi → treg (credential relay) → Iron-Proxy → Internet
Agent memory:          Pi → paxm (local SQLite) ← sync → agentmemory (remote MCP, iii-engine)
```

### LLM Request Path (Phase 1 MVP)

```
Omnigent → Pi → LiteLLM (aigate) → Headroom → OmniRoute (airoute) → Iron-Proxy → Internet
(server)   (harness)  (Entry)        (Compress)  (Routing)          (Security)   (Direct)
                      (auth, keys,
                       PII, spend,
                       Langfuse)
                      │
                      ↓ (forwards traces)
                Langfuse (LLM Observability — parallel analytics sink)
                langfuse-web → postgres + clickhouse + redis + minio
```

**Note**: LiteLLM is the entry point for the LLM pipeline. It handles auth, virtual keys, spend tracking, PII guardrail (Presidio masking), and forwards traces to Langfuse. LiteLLM routes to Headroom for context compression, then to OmniRoute for provider fanout (tier-based fallback, 9-factor auto-combo scoring, free-tier draining). Iron-Proxy enforces egress firewall policy and egresses directly to the Internet (NordVPN VPN chaining is deferred to Phase 3). Forge (tool-call repair) is deferred to Phase 2. OmniRoute's managed providers include `kckinai-vllm` and FreeLLMAPI (`freellmapi/*` models) — see "FreeLLMAPI (Free-Tier Provider Leaf)" for the one egress exception (FreeLLMAPI → providers bypasses Iron-Proxy).

**Previous architecture** (pre-2026-06-29): AI Dashboard Proxy 1 → Privacy Orchestrator → Headroom → OmniRoute → Forge → AI Dashboard Proxy 2 → Iron-Proxy. The Proxy 1/2 collectors and Privacy Orchestrator are now absorbed into LiteLLM. See PIPELINE-LITELLM-JANUS-NOTES.md for the full analysis.

### Development Environment Architecture

The development environment is where coding agents run. It can be a local dev container on the developer's machine or a container on a homelab server. The key property is that agents are always running and survive laptop close/lid drop — this is the exe.dev "work continues when laptop closes" property, achieved locally via herdr.

```
CLIENT DEVICES
  ├─ Orca app (iPhone) ─┐
  ├─ Orca app (Android) ─┼─ paired sync ──→ Orca server (local Mac)
  └─ Orca app (Mac laptop)─┘         │
                                     ├─ agent harnesses (peers, each talks
                                     │   to LiteLLM directly): pi, claude code,
                                     │   codex, cursor-cli, grok, hermes, devin-cli
                                     │        devin-cli ──→ Devin Cloud (Internet,
                                     │        no pipeline; memory+treg planned)
                                     └─ voice round-trip ──→ STT/TTS on DGX Spark node

LOCAL MACHINE
  └─ VS Code (local editor)
       └─ remote-SSH into →
            DEV CONTAINER (local machine or homelab)
              ├─ VS Code Server (remote development)
              ├─ herdr (terminal runtime — agents always running)
              │    └─ acryl (persistent dev environment + project context)
              │         ├─ pi (coding harness — makes LLM + tool requests)
              │         │    └─ context-mode (local context saver — plugin + SQLite)
              │         └─ paxm (local agent memory — SQLite)
              │
              ├─ Omnigent runner (orchestrates goals/work, drives pi via RPC)
              │
              └─ → all requests route to REMOTE SERVER (OCI cloud)

PRIVATE LLM TERMINAL NODE — kckinai (NVIDIA DGX Spark, GB10)
  ├─ STT: whisper-server (deployed — whisper.cpp CUDA, :8178; mic input from Orca clients)
  ├─ TTS (planned — spoken responses back to Orca clients)
  ├─ Decision model (planned — general-purpose decisioning support for agents;
  │   Dory2.0 4B is the evaluate candidate)
  ├─ Embeddings: jina-embeddings-v5-text-small (selected — vLLM pooling, ~2 GB VRAM)
  └─ Private LLM: kckinai-vllm :8002 (+ opt-in abliterated :8008) — OmniRoute provider leaf, no egress
```

**Components:**

- **Orca** — the client-facing agent multiplexer. The Orca app runs on iPhone, Android, and Mac laptop; all clients pair with the Orca server on the local Mac and stay in sync with each other through it. The server fans work out to the locally installed agent harnesses as peers — pi, claude code, codex, cursor-cli, grok, hermes (NousResearch/hermes-agent), and devin-cli. Each harness makes its own LLM requests into the pipeline at LiteLLM, so mobile-originated work is observed by the same LiteLLM → Langfuse path as everything else. devin-cli is the exception: it is a client of Devin Cloud, which lives on the Internet and does not use the pipeline (memory + treg integration is planned). Voice is a round-trip through the DGX Spark node: client mic audio is transcribed by STT, and spoken responses come back via TTS.

- **herdr** (https://github.com/herdrdev/herdr) — "the runtime your coding agents live on". A background server (one Rust binary, no Electron) that manages terminal panes for coding agents. Always running: close the lid, drop the network, or restart the machine; agents keep working and sessions come back. Reattach from any terminal or SSH. Agent-native: agents drive herdr through the CLI and socket API to spawn panes, prompt each other, and wait until another agent is genuinely blocked. Runs Claude Code, Codex, Cursor, OpenCode, Pi, and others — herdr doesn't wrap or replace them; it owns their terminals. 35.3k stars, Apache-2.0.

- **acryl** (https://github.com/acryldev/acryl) — "Agent Context Relay Yielding Lifecycles". One persistent development environment, one persistent project context, any coding agent. Agents may come and go; the work continues. Has desktop GUI, terminal CLI, TUI, and web surfaces. Includes acryl-control, acryl-desktop, acryl-development-canvas, acryl-harness-runtime. MIT license, early development (237 stars).

- **pi** (https://github.com/earendil-works/pi) — the minimal terminal coding harness. The agent that actually does the coding work (read, write, edit, bash tools). Runs in RPC mode (JSONL over stdin/stdout). Pi's LLM requests route to LiteLLM on the remote server; pi's tool calls route to treg on the remote server.

- **context-mode** (https://github.com/mksglu/context-mode) — agent-side context window reduction for pi, OpenCode, and other compatible coding agents. It keeps bulky tool output out of the prompt, stores full output in local per-project SQLite indexes under `~/.context-mode`, and returns only the slices the agent requests. For Pi/OpenCode/OMP it runs as an in-process plugin; for hook-based agents it uses local hooks plus a local MCP server over stdio. It is not a remote server component, sends no telemetry, and works offline after install. The hosted Context Mode Gateway is separate and not deployed here.

- **paxm** (https://github.com/pax-beehive/paxm) — local agent memory. Carries decisions, conventions, and working context into later agent sessions. Works with Codex, Claude Code, OpenCode, Pi, Cursor, Cline, and MCP clients. Starts with local SQLite — no API key, embeddings, or extra memory-layer model calls needed. Memory providers can be swapped later (Zep, Mem0, MemOS, OpenViking, JSON-RPC) without rewiring every agent. Go binary, Apache-2.0, 421 stars.

- **Omnigent** (https://omnigent.ai/docs/deploy/overview) — the AI agent framework & meta-harness that orchestrates coding agents from a central server. Coexists with herdr: herdr manages terminals, Omnigent orchestrates goals and tracks work. Omnigent's runner drives pi via RPC mode.

### Agent Memory Architecture

Agent memory is split into two layers — local (in the dev container) and remote (on the OCI server) — that sync with each other:

```
DEV CONTAINER                          REMOTE SERVER (OCI)
  paxm (local)                         agentmemory (remote)
  ├── SQLite storage                   ├── iii-engine (WebSocket daemon)
  ├── Per-session context carry        ├── HTTP API + MCP server (port 3111)
  ├── Decisions, conventions           ├── SQLite storage (/data/state_store.db)
  └── Works offline                    ├── 53 MCP tools, 126 REST endpoints
                                       └── HMAC bearer token auth
         ↓ memory sync ↓                    ↑ memory sync ↑
         └─────────── Tailscale ────────────┘
```

**paxm** (local, in dev container):
- Carries context into agent sessions before they start (active memory)
- Passively captures completed turns (passive memory via hooks)
- SQLite storage, no external dependencies
- Works with Codex, Claude Code, OpenCode, Pi, Cursor, Cline, MCP clients
- Provider-swappable: Zep, Mem0, MemOS, OpenViking, JSON-RPC

**agentmemory** (remote, on OCI — already deployed):
- Persistent memory server shared across all agents and sessions
- Built on iii-engine (WebSocket daemon, port 49134 internal)
- HTTP API + MCP server on port 3111 (53 MCP tools, 126 REST endpoints)
- SQLite storage at `/data/state_store.db`
- HMAC bearer token auth (`AGENTMEMORY_SECRET`)
- Web viewer at `agentmemory.<base-domain>` (Traefik + Authelia)
- MCP API via Tailscale direct access
- Ansible role: `shared/active/02-config/ansible/roles/agentmemory/`
- Service: `shared/active/03-container/services/agentmemory/`

**Sync between paxm and agentmemory**: paxm captures context locally in the dev container; agentmemory stores it persistently on the remote server. The sync path runs over Tailscale. This gives agents local-fast memory access with remote-persistent backup and cross-session/cross-agent sharing.

### Tool Call Path (treg — deployed on OCI, Iron-Proxy integration pending)

When agents need to call non-LLM APIs (Stripe, GitHub, SEO tools, enrichment APIs), those requests can go through treg, not through the LLM pipeline. treg is "OpenRouter for tools" — a tool registry and credential relay that manages tool API keys and injects them server-side so the agent never holds the upstream provider key. In the current deployment the agent still needs a treg token; in the target deployment Iron-Proxy holds that token instead.

**Current deployment:**
- **Machine**: `oci-cloud-server` (`cno`, OCI cloud) — not `dtop202311`
- **Containers**: `localnet-ai-treg` plus `treg-postgres`
- **Domain**: `https://treg.cno.<base-domain>` through Traefik; web UI behind Authelia, API/proxy paths authenticated by `X-Treg-Token`
- **Network**: `traefik-network` only; not yet attached to `proxy-chain-network`
- **Deployment assets**: `shared/active/02-config/ansible/roles/ai-treg/` and `shared/active/02-config/ansible/playbooks/deploy-treg.yml`

**Current deployed path:**

```
Pi → treg /call/{upstream_url} → Internet (real upstream API)
     (agent sends X-Treg-Token)   (treg injects the tool API key;
                                   upstream egress is direct)
```

**Target architecture (layered credential brokering — not yet wired):**
- Iron-Proxy sits in front of treg. Iron-Proxy's allowlist permits only treg as the egress destination for tool calls.
- Iron-Proxy holds treg's `X-Treg-Token` (the agent never sees it).
- treg holds all tool API keys and injects them server-side at the relay point.
- Iron-Proxy's default-deny ensures the agent cannot bypass treg and call upstreams directly.
- This is CB4A Model A — two layers of credential brokering, each protecting the next.

**treg interfaces:**
- **HTTP relay proxy** (`/call/{upstream_url}`) — the primary interface. Agent builds the real upstream request and prefixes it with treg's base URL. treg resolves the tool by host, injects the credential, and streams the response back faithfully (no body buffering). This is the interface Iron-Proxy is intended to gate.
- **MCP server** (`/mcp/`) — exposes catalog endpoints, team-owned tools, and imported skills as MCP tools. Curated `/mcp/v2/` surface for Claude Connectors Directory.
- **REST API** (`/docs`) — everything the CLI does is plain HTTP. OpenAPI docs at `/docs`.
- **CLI** (`treg call`, `treg run`, `treg shell`) — runs locally on the agent's machine. `treg run` executes vendor CLIs with credentials injected. `treg shell` opens a subshell where every registered CLI auto-injects. These cannot be gated by Iron-Proxy — agents must use only the HTTP relay interface for tool calls that go through the pipeline.

**What treg manages that LiteLLM/OmniRoute do not:**
- 2,896 catalogued tool endpoints across 60 providers (SEO, backlinks, social, people enrichment, ads, scraping) — priced per call
- Team key-sharing with org RBAC (owner/admin/member/viewer)
- CLI credential injection (`treg run stripe -- get /v1/balance`)
- Skill/bundle registration (`SKILL.md` + secrets + tools registered together)
- OAuth connect flows with auto-refresh

**What treg does NOT do (Iron-Proxy's role):**
- Default-deny egress (treg is opt-in, not a firewall)
- DNS-rebinding / SSRF protection
- MITM TLS inspection
- Prevent agent bypass (treg cannot stop an agent from calling upstreams directly — Iron-Proxy does that)

**treg vs iron-proxy**: iron-proxy is the egress firewall (security). treg is the tool registry (productivity). They are complementary: iron-proxy as the egress firewall ensures nothing bypasses the proxy layer; treg as the tool registry manages which tools are available and injects their credentials. See the 2ndbrain note "Local Self-Hosted exe.dev From Devbox and Justfile.md" for the full feature matrix comparing treg, iron-proxy, Conduct, agentgateway, Infisical agent-vault, and keys-on-the-wire.

**Status**: **IMPLEMENTED AS A STANDALONE OCI SERVICE; PIPELINE INTEGRATION PENDING**. The `ai-treg` role and `deploy-treg.yml` playbook exist, and the service was verified running on `oci-cloud-server` (`cno`) on 2026-12-16: `localnet-ai-treg` and `treg-postgres` were healthy with zero restarts, and `/meta` returned HTTP 200 through both the host-local endpoint and `https://treg.cno.<base-domain>/meta`. It is not deployed on `dtop202311`. The remaining Phase 6 work is wiring treg into the Iron-Proxy enforcement path; until then, treg upstream egress is direct and agents must authenticate to treg with an `X-Treg-Token`.

### Request Origin

The pipeline originates from one of several **request-origin services** that orchestrate or collaborate with agents before sending LLM requests to the pipeline entry point.

- **herdr + acryl + Pi** is the primary agent execution stack in the development environment. herdr (https://github.com/herdrdev/herdr) is the always-running terminal runtime. acryl (https://github.com/acryldev/acryl) provides persistent development environment and project context. Pi (https://github.com/earendil-works/pi) is the minimal terminal coding harness — the agent that actually does the coding work (read, write, edit, bash tools). Omnigent (https://omnigent.ai/docs/deploy/overview) coexists as the orchestrator that assigns goals and tracks work, driving pi via RPC.
- **Buzz** is a self-hostable Nostr relay workspace where humans and AI agents share rooms. It is a peer to Paperclip and Omnigent+Pi: events and requests originating from Buzz can be forwarded to the AI pipeline.
- **Paperclip** is an agent orchestration platform (assign goals, track work/costs, agent employee management). It is a peer to Buzz and Omnigent+Pi in the request-origin layer.
- **Orca clients** (iPhone, Android, Mac laptop apps) pair with the Orca server on the local Mac, which multiplexes work across the local agent harnesses as peers — pi, claude code, codex, cursor-cli, grok, hermes, devin-cli. Each harness sends its own LLM requests to LiteLLM, so the pipeline — including the Langfuse observability leg — sees them individually. Voice is a round-trip through the DGX Spark terminal node: STT transcribes client mic audio, TTS speaks responses back. hermes is NousResearch/hermes-agent, deployed user-level on macOS by the `ai-nous-hermes` role and already pointed at the LiteLLM gateway.
- **Devin Cloud** is the cloud-hosted Devin agent service that devin-cli talks to. It is on the Internet directly and does NOT use the LLM pipeline — no LiteLLM auth/PII, no OmniRoute routing, no Langfuse traces. The planned integration is narrower: Devin Cloud sessions may use server-side agent memory (agentmemory) and the treg tool-call relay, so cloud sessions share memory and credential-brokered tools with local agents without rerouting Cognition's own inference path.

Omnigent's runner drives pi via **RPC mode** (JSONL over stdin/stdout). Pi's LLM requests are routed to the pipeline entry at **LiteLLM (aigate)** via a custom "pipeline" provider in pi's `models.json` config. The pipeline entry speaks OpenAI-compatible API, so pi treats it as an OpenAI provider with a custom base URL (`http://litellm:4000/v1`). LiteLLM then handles auth, PII masking, spend tracking, and Langfuse logging before forwarding to Headroom for compression and OmniRoute for provider fanout.

Pi's tool calls (non-LLM API calls) can route to **treg** via the HTTP relay interface (`/call/{upstream_url}`). In the current OCI deployment, treg injects the tool API key server-side and egresses directly to the Internet. Routing that branch through Iron-Proxy is the pending Phase 6 integration work.

Omnigent + Pi are NOT mid-pipeline transformation stages like Headroom or Forge — they are the **source of AI work** that the pipeline observes, optimizes, and secures. The pipeline stages below describe what happens to a request after pi emits it.

### Compression Strategy

**Headroom-Primary Compression:**
- context-mode is complementary agent-side reduction: it keeps bulky tool output and file contents out of the agent prompt before an LLM request is emitted. It does not replace Headroom and does not add a server hop.
- Headroom handles all server-side compression (60-95% token savings)
- OmniRoute compression disabled to avoid redundancy
- OmniRoute focuses on intelligent provider routing
- Caveman compression available as fallback in OmniRoute if needed
- This eliminates compression redundancy and optimizes routing decisions

### Pipeline Stages

1. **LiteLLM (AI Gateway — Entry Stage)**
   - Auth, virtual keys, spend tracking per key/user/team/org
   - PII guardrail (Presidio masking) — runs on raw text before compression
   - Native Langfuse logging integration (parallel observability sink)
   - Admin dashboard UI for spend, keys, teams, models
   - Routes all requests to Headroom as upstream
   - **Implementation**: LiteLLM (https://github.com/BerriAI/litellm)
   - **Domain**: aigate.<base-domain>
   - **Port**: 4000
   - **Chain IP**: 172.29.0.18
   - **Traefik IP**: 172.31.0.18
   - **Upstream to**: Headroom
   - **Status**: **DEFINED** - Ansible role at `roles/ai-litellm/`

2. **Headroom (Context Compression)**
   - Compresses LLM context to reduce token usage
   - Applies RTK+Caveman stacked compression (15-95% token savings)
   - **Port**: 8787
   - **Upstream from**: LiteLLM
   - **Downstream to**: OmniRoute

3. **OmniRoute (AI Gateway — Provider Fanout)**
   - **Lineage**: OmniRoute (https://github.com/cheaper-inference/OmniRoute) began as a fork of 9router and a TypeScript port of the Go project **CLIProxyAPI** (https://github.com/router-for-me/CLIProxyAPI), which remains actively developed upstream — see the "CLIProxyAPI (Evaluation Candidate)" section
   - Smart routing across 177+ AI providers (50+ free)
   - 4-tier auto-fallback: Subscription → API → Cheap → Free
   - 9-factor auto-combo scoring (health, quota, cost, latency, success rate, freshness)
   - 14 routing strategies (priority, cost-optimized, context-relay, lkgp, reset-aware, etc.)
   - **Compression completely disabled** (Headroom handles compression)
   - **RTK disabled** (avoids redundancy with Headroom)
   - **Caveman disabled** (avoids redundancy with Headroom)
   - **Domain**: airoute.<base-domain>
   - **Port**: 20128
   - **Upstream from**: Headroom
   - **Downstream to**: Provider leaf nodes → Iron-Proxy (Forge chaining deferred to Phase 2)
   - **Managed providers** (pushed via `managed-config.json.j2`):
     - `kckinai-vllm` — local vLLM on the kckinai inference host (Tailscale, `:8002/v1`)
     - `kckinai-abliterated` — local SGLang abliterated endpoint (`:8008/v1`), only up while `model-abliterated.sh` runs
     - `freellmapi` — FreeLLMAPI free-tier aggregator on proxy-chain-network (`172.29.0.20:3001/v1`); serves `freellmapi/auto`
     - `xai` — official xAI Grok API catalog, pushed only when the vault carries a non-empty `vault_xai_api_key`; direct combo default `xai/grok-4.6` (configurable via `ai_omniroute_managed_xai_model`)
     - `cursor-api` — Cursor user API key provider (`crsr_...` from cursor.com/dashboard/api), pushed only when the vault carries a non-empty `vault_cursor_api_key`; direct combo default `cursor-api/auto`
     - `openrouter` — paid OpenRouter catalog (`https://openrouter.ai/api/v1`), pushed only when the vault carries a non-empty `vault_openrouter_api_key`
     - `gemini` — Google Gemini API catalog, pushed only when the vault carries a non-empty `vault_gemini_api_key`; direct combo default `gemini/auto`
   - **Managed combos**: `kckinaicombo` (broad weighted fallback incl. UI-managed cloud plus conditional xAI/Cursor — NOT strictly free), `kckinai-abliterated` (opt-in uncensored), `free` (strict free+local: kckinai + freellmapi only), `kckinai` (local inference host: vllm primary, abliterated fallback), `grok` (direct xAI, conditional), `cursor` (direct Cursor API, conditional), `openrouter` (`openrouter/auto`, conditional), `gemini` (direct Gemini, conditional)
   - **LiteLLM model entries**: `auto` → kckinaicombo, `free` → free, `kckinai` → kckinai, `kckinai-abliterated` → kckinai-abliterated, `freellmapi` → freellmapi/auto, `grok` → grok (conditional), `cursor` → cursor (conditional), `openrouter` → openrouter (conditional), `gemini` → gemini (conditional)

4. **Forge (Tool Calling Reliability Layer)** — **DEFERRED — Future Evolution (Phase 2)**
   - Fixes tool calling issues in AI requests
   - Python-based service with guardrails for LLM tool calling
   - Response validation, rescue parsing, retry loop with error tracking
   - Synthetic `respond` tool injection for better model behavior
   - **Implementation**: forge service (https://github.com/antoinezambelli/forge)
   - **Port**: 8081
   - **Upstream from**: OmniRoute
   - **Downstream to**: Iron-Proxy
   - **Status**: **DEFERRED** — No Ansible role exists yet. Planned for Phase 2 between OmniRoute and Iron-Proxy. See "Pipeline Evolution Roadmap" and "Forge Implementation" section for details.

5. **Iron-Proxy (Egress Firewall — MITM TLS Inspection)**
   - Default-deny egress filtering with domain allowlist
   - **MITM TLS termination**: iron-proxy intercepts HTTPS by generating
     on-the-fly leaf certificates signed by its own CA. This is required
     because allowlist enforcement and per-request auditing happen at the
     HTTP layer (host, path, method) — without MITM, HTTPS traffic is
     opaque and iron-proxy can only filter by SNI (which is forgeable and
     insufficient for path-level rules).
   - **Client CA trust requirement**: every client routing through
     iron-proxy MUST trust iron-proxy's CA certificate. Without this, the
     client rejects the MITM'd leaf cert and the connection fails with a
     TLS error. For Node.js clients (pi, pi-windsurf plugin), this means:
       - Mount `ca.crt` into the container (e.g. `/etc/ssl/certs/iron-proxy-ca.crt`)
       - Set `NODE_EXTRA_CA_CERTS=/etc/ssl/certs/iron-proxy-ca.crt`
       - Set `HTTP_PROXY`/`HTTPS_PROXY` to iron-proxy's listener
       - Set `NODE_OPTIONS=--use-env-proxy` so `fetch()` honors the proxy env vars
   - **Tunnel listener** (port 8870): accepts `CONNECT` requests for
     HTTPS proxying (used by clients that send CONNECT, e.g. Node.js
     `fetch()` with `HTTPS_PROXY`, `curl --proxy`). The tunnel listener
     performs MITM on the tunneled traffic.
   - **Upstream proxy chaining**: NordVPN chaining is DEFERRED to Phase 3.
     For the MVP, iron-proxy egresses directly to the Internet.
   - Secret injection at boundary
   - Per-request audit trail (host, SNI, method, path, status, duration)
   - **Ports**: 8080 (HTTP listener), 8870 (tunnel/CONNECT listener)
   - **Chain IP**: 172.29.0.17
   - **Upstream from**: OmniRoute (pipeline) or Pi (direct, bypassing pipeline)
   - **Downstream to**: Internet (direct; NordVPN chaining deferred to Phase 3)

6. **NordVPN (Privacy Layer)** — **DEFERRED — Future Evolution (Phase 3)**
   - VPN tunnel for privacy and geo-obfuscation
   - Routes all egress traffic through VPN
   - **Port**: 1080
   - **Upstream from**: Iron-Proxy
   - **Downstream to**: Internet
   - **Status**: **DEFERRED** — Iron-Proxy egresses directly to the Internet for the MVP. NordVPN chaining is planned for Phase 3. See "Pipeline Evolution Roadmap" for details.

### Provider Key Vault Entries

The xAI and Cursor provider integrations are opt-in by key presence. Add these entries to the client vault (`levonk/active/02-config/ansible/inventories/group_vars/infrahub-levonk-all.vault.yml`) with real values:

```yaml
vault_xai_api_key: "<xai-api-key>"
vault_cursor_api_key: "<cursor-user-api-key>"
vault_gemini_api_key: "<google-gemini-api-key>"
```

Use the standard interactive vault edit flow from the infrahub repo root:

```bash
scripts/edit-vault.sh
```

Then redeploy the AI gateway pipeline and the Omnigent/Pi stack. Empty or absent keys omit the corresponding OmniRoute connection, direct combo, LiteLLM model entry, `kckinaicombo` member, and rendered Pi direct model entry. Because OmniRoute import is partial upsert rather than destructive reconciliation, removing a key after it was previously deployed does not automatically delete the old OmniRoute entities; remove them in the OmniRoute UI or add a future explicit reconciliation task. Do not commit real key values outside the encrypted vault. OmniRoute egress traverses Iron-Proxy; if Iron-Proxy enforcement mode is enabled, allowlist `api.x.ai` for xAI and `api2.cursor.sh` for Cursor.

**FreeLLMAPI placement**: these keys do not need to be added to FreeLLMAPI for this wiring. OmniRoute uses its built-in `xai` and `cursor-api` providers directly. FreeLLMAPI remains the free-tier aggregator leaf (`freellmapi/auto`). If xAI free-tier experimentation in FreeLLMAPI is desired later, it can be added deliberately through `vault_ai_freellmapi_config`, but that duplicates the secret and shares the same upstream quota through a less explicit fallback pool. Cursor API is plan-billed and should stay in OmniRoute, not in the strict free-tier leaf.

### FreeLLMAPI (Free-Tier Provider Leaf)

FreeLLMAPI (https://github.com/tashfeenahmed/freellmapi) is not a serial pipeline stage — it is a **provider leaf** that OmniRoute routes to for `freellmapi/*` models. It aggregates free tiers from 34+ LLM providers behind a single OpenAI-compatible `/v1` endpoint with automatic fallover, per-key rate tracking, and a self-updating model catalog (~7.4B tokens/month of free inference capacity).

- **Implementation**: `ghcr.io/tashfeenahmed/freellmapi:sha-f581c5f` (pinned — v0.16.43 + OIDC dashboard login #2082; declarative `admin`/`license` provisioning requires >= v0.12.0)
- **Ansible role**: `roles/ai-freellmapi/`; deployed by `playbooks/deploy-ai-gateway-pipeline.yml` (tags `deploy`/`verify`/`freellmapi`), staged BEFORE the omniroute role so managed config can reference it
- **Container**: `localnet-ai-freellmapi`; **Domain**: freellmapi.<base-domain> (Traefik + GeoBlock + CrowdSec + Authelia); **Ports**: 3003 → 3001
- **Networks**: `traefik-network` (ingress) + `proxy-chain-network` at `172.29.0.20` (OmniRoute reaches it here as `http://172.29.0.20:3001/v1`)
- **State**: SQLite at `/app/server/data` in `localnet-ai-freellmapi-data-volume` — provider keys AES-256-GCM encrypted via `vault_ai_freellmapi_encryption_key`; not regenerable from Ansible (file-based backup required)
- **OmniRoute wiring**: managed config pushes a `freellmapi` provider node + connection and a `freellmapi/auto` entry in the `kckinaicombo` combo
- **Provider-key boundary**: xAI/Cursor keys are not required here; they are wired as separate OmniRoute provider connections so FreeLLMAPI remains focused on free-tier aggregation
- **Egress exception**: FreeLLMAPI's provider calls egress DIRECTLY to the Internet (`PROXY_URL` unset) — they do NOT traverse Iron-Proxy. This is the one LLM-path exception to the "everything egresses via Iron-Proxy" rule: iron-proxy default-deny would require allowlisting the self-updating provider catalog, so chaining is deferred. OmniRoute → FreeLLMAPI traffic itself stays inside proxy-chain-network.
- **Health**: `GET /api/ping`; monitoring metadata `pipeline=ai, service=freellmapi, stage=gateway` (no native Prometheus metrics endpoint)
- **PRD**: `internal-docs/feature/todo/freellmapi/prd.md`

### NeuralSplice (Evaluation Candidate — kckinai leaf)

NeuralSplice (https://github.com/joshuaswarren/neuralsplice, Apache-2.0) is an inference compositor and control plane that sits in front of unmodified local inference engines behind a single OpenAI-compatible port (`:18092`). It is NOT a serial pipeline stage — if adopted, it lives only at the kckinai leaf, and OmniRoute's `kckinai-vllm`/`kckinai-abliterated` connections would repoint from `:8002`/`:8008` to `:18092`. Cloud and free-tier providers bypass it entirely.

**How it works (ELI5):**

1. **Neural Reflex** — adaptive speculative decoding: a tiny CPU-side controller guesses upcoming tokens and the big model verifies them in parallel; guessing is nearly free, so accepted guesses yield 1.2–2.2x decode speedups (best on structured output like code/JSON), and the controller snaps back to plain decode the instant acceptance drops. Zero extra VRAM, no draft model weights.
2. **xkv-bridge** — KV-cache reuse and cross-engine splicing: the internal "already-read" state of long contexts is cached and reused (their independent-retest highlight: a 240K-token follow-up in ~1.1s vs ~94s cold), and live KV can be handed off between different engines/hosts without re-prefill (claimed 7.16x at 64K).
3. **Neural Conductor** — Apple Neural Engine acceleration tier. Apple-silicon-only; irrelevant on the GB10.

**Potential advantages for this pipeline:**

- Faster decode on the local leaf, and coding-agent workloads are decode-heavy
- Long repetitive agent contexts are the ideal case for prefix/KV reuse — potentially the largest real-world win
- One unified port fronting both kckinai engines (vLLM + abliterated SGLang) simplifies OmniRoute leaf management
- Zero engine modifications; speaks plain OpenAI-compatible HTTP, so LiteLLM/Headroom/OmniRoute/Langfuse are untouched

**Disadvantages and skepticism:**

- **Blast radius is small**: only the local leaf benefits; cloud/free-tier traffic (most of `kckinaicombo`) is unaffected
- **Credibility flags**: single-author project with aggressive marketing; claims benchmarks on an "Apple M6" (hardware that does not publicly exist); the Lean 4/TLA+ artifacts prove the rollback protocol, not the speedups; most numbers are self-reported (one independent RTX 3090 retest did reproduce the prefix-reuse win)
- **GB10 is unverified hardware**: their verified matrix is x86 NVIDIA + Apple silicon; kckinai (ARM64+CUDA Blackwell) would be a test pilot
- **Duplicates free built-ins**: vLLM and SGLang already have native speculative decoding and automatic prefix caching — the marginal gain over simply enabling those may be small
- **Pipeline friction**: LiteLLM PII masking and Headroom compression mutate prompts before the leaf, reducing exact-prefix cache hits — the mechanism the biggest numbers depend on
- Operational cost: no Ansible role, no container image; deployment would be net-new work

**Evaluation path (in order):**

1. Enable vLLM/SGLang native prefix caching + speculative decoding on kckinai and measure with real agent workloads — free, no new moving parts
2. Only if local-leaf latency is still the bottleneck: trial NeuralSplice on kckinai (`splice up`, point a test harness at `:18092`) and benchmark against the native endpoints
3. Adopt only on measured improvement: repoint OmniRoute's kckinai leaf connections to `:18092` and write an `ai-neuralsplice` Ansible role

**Status**: EVALUATE — not deployed, no role, no OmniRoute wiring. Do not add to managed config until step 3 is justified by measurements.

### Embedding Model (kckinai)

**Selected: `jinaai/jina-embeddings-v5-text-small`** (released 2026-02-18) — the best quality-per-VRAM embedder available for this node:

- **677M params, ~2 GB VRAM** (bf16, vLLM) — fits on kckinai's GB10 alongside the LLM endpoints without meaningful contention
- **Highest MTEB of any sub-1B multilingual embedder**: 71.7 English v2, 67.7 MMTEB, 119+ languages including code
- **32K-token context** — matches agent-scale chunks (large file fragments, conversation history)
- **1024-dim Matryoshka embeddings** — truncatable to 32–1024 dims and robust under binary quantization, so memory-store size/speed can be tuned per use case
- **Native vLLM support** (`JinaEmbeddingsV5Model`, `--runner pooling`); also runs in SGLang/llama.cpp/Ollama. Task-specific pre-merged variants: `-retrieval` (the default for memory/RAG), `-text-matching`, `-classification`, `-clustering`

**Consumers**: agentmemory + paxm semantic memory search (currently neither uses embeddings — this is the upgrade path), RAG over project/ops docs, decision-support retrieval for agents on the DGX Spark node.

**Deployment notes** (when implemented): vLLM pooling endpoint on kckinai over Tailscale, OpenAI-compatible `/v1/embeddings`; no Internet egress needed at runtime after weight pull. **Fallback**: Qwen3-Embedding-0.6B (Apache-2.0, 0.64 GB at Q8_0, five runtimes) if jina v5 underperforms on real memory-search workloads. No Ansible role exists yet — creating one (`ai-embeddings` or folded into the kckinai inference host playbook) is the implementation task.

### Dory2.0 (Evaluation Candidate — decision model / private LLM weights)

NVIDIA Nemotron-Labs **Dory2.0 4B** (https://research.nvidia.com/labs/nemotron/dory2.0/, published 2026-12-22) is a looped language model: one checkpoint serves multiple compute budgets because accuracy scales with a per-request **loop count** (the shared 24-layer recurrent block runs 1–4 times per token — compute without parameters).

**Why it fits this node:**

- **Elastic compute per request**: loop count is a request-time dial — cheap/fast decisions at 1 loop (same serving cost as a standard 4B), hard problems at 4 loops (AIME25 74.8→94.6, SWE-bench Verified 47.1→65.5, 13-benchmark average 43.3→58.6). At 4 loops it competes with models several times its size — exactly the tradeoff a local decision-support model needs
- **Token-efficient reasoning**: 44% fewer output tokens at 4 loops with *higher* accuracy; cost per solved task is lower at 2 loops than 1 on 10 of 13 benchmarks
- **Memory-friendly on GB10**: 4B params; weights ship in **NVFP4** (native Blackwell precision), BF16, and GGUF. Hybrid Gated DeltaProduct layers have fixed-size state — memory does NOT grow with context length; last-loop KV caching keeps attention KV at one-loop size regardless of loop count. **256K context**
- **Self-speculative decoding**: drafts at 1 loop, verifies at 4 — up to 1.78x faster decode without a separate draft model (relevant to the NeuralSplice evaluation; native capability may reduce the need for an external compositor)

**Candidate roles on kckinai**: (a) the **decision model** — general-purpose decisioning support for agents, where elastic loops let trivial decisions stay cheap; (b) a strong small **private LLM** option alongside the larger vLLM endpoints for privacy-sensitive-but-latency-sensitive requests.

**Skepticism/caveats**: vendor benchmarks are NVIDIA's own harness; looped inference needs serving-stack support for the loop-count dial (verify vLLM/SGLang/llama.cpp integration before committing — GGUF exists as a fallback); brand-new release (3 days old), expect rough edges.

**Status**: EVALUATE — no deployment, no role. First step: pull the NVFP4 or GGUF weights onto kckinai and smoke-test decisioning prompts against the current endpoints.

### HorizonKV (Evaluation Candidate — KV cache tiering at the kckinai leaf)

HorizonKV (https://github.com/ashhart/HKV, MIT, v0.9.0) is a tiered KV-cache offload and compression library that attaches to frozen pretrained models with zero weight retraining. It keeps the active GPU KV working set roughly flat (`O(1)` in its bounded-residency design) as context grows: hot KV stays on GPU, cold KV spills through host RAM to compressed NVMe blocks (mean-centered Walsh-Hadamard 2/3/4-bit quantization, fused moment-residual FlashDecode kernels), with async prefetch hiding NVMe refresh stalls and optional per-session AES-256-GCM encryption of cold storage. It is NOT a serial pipeline stage — if adopted, it lives only inside the kckinai leaf's inference engine; cloud and free-tier providers never see it.

**Why it fits this node:**

- **KV memory is the binding constraint on the private leaf**: the GB10's unified memory is shared between model weights, KV cache, the embedding model, and everything else on the host. Long agent contexts (multi-file coding sessions, 100K+ token conversation state) are exactly what inflates KV — HorizonKV claims e.g. ~52 MiB active GPU KV at 1M tokens on a 35B-A3B MoE vs ~25 GiB stock, with standardized RULER/LongBench-v2 accuracy within ~1 point of full-KV stock
- **Live vLLM v1 connector** (`horizonkv/vllm_connector.py`): tracks multi-step chunked prefill, persists cold KV to NVMe, and was verified on a real vLLM 0.36 server (NVIDIA A40) with cold-reload in ~900 ms after a full server restart at 100% output parity. Our leaf IS vLLM — adoption is a connector attach, not an engine swap
- **Session persistence matches agent workloads**: coding-agent sessions pause and resume; NVMe-backed KV that survives engine restarts could eliminate re-prefill of huge contexts entirely — a different (and possibly larger) win than decode speed
- **Complementary to the deferred P/D disaggregation**: the Mac Studio decode-node plan exists partly because of memory/bandwidth pressure; effective KV tiering on a single host may reduce the pressure that motivates a second inference host, or make the eventual split cheaper

**Disadvantages and skepticism:**

- **Young single-author project** (v0.9.x): headline numbers are largely self-reported, MLX/Apple-silicon and small-model CUDA results — nothing verified on Blackwell/GB10 or at vLLM production scale. The verified external benchmarks (RULER 32K/64K, LongBench-v2) are a good sign but short-context relative to agent workloads
- **Duplicates/improves-on moving targets**: vLLM itself is actively landing KV offloading features (CPU offload, hybrid KV cache managers, KV connector ecosystem — LMCache etc.). The marginal gain over native vLLM mechanisms must be measured, not assumed
- **Overlap with NeuralSplice's xkv-bridge**: both claim cross-restart/cross-engine KV reuse. If both evaluations proceed, treat them as competing solutions to the same problem and benchmark head-to-head, not as a stack
- **4-bit cold quantization is lossy**: honest degradation on verbatim-recall tasks (e.g. 47.5% vs 63.5% on exact-digit retrieval in their own RULER results for the `wht4` residual config) — agent workloads that need exact recall of cold context (file contents, error output) may hit this
- **Pipeline friction**: LiteLLM PII masking and Headroom compression mutate prompts before the leaf, which churns KV content and reduces cross-session reuse value
- Operational cost: no Ansible role, Python-package + Zig/CUDA native build, ARM64 Blackwell untested — net-new deployment work

**Evaluation path (in order):**

1. Measure the baseline: enable and measure vLLM native prefix caching / KV offload options on kckinai with real long-context agent workloads — free, no new moving parts (shared with the NeuralSplice evaluation step 1)
2. If KV memory pressure or re-prefill latency is the measured bottleneck: trial the HorizonKV vLLM connector on the abliterated SGLang/vLLM test endpoint (`:8008` or a throwaway instance) — never the primary `:8002` first — and benchmark long-context re-prefill elimination and decode throughput vs native
3. Adopt only on measured improvement: wire the connector into the kckinai vLLM deployment and write an `ai-horizonkv` Ansible role (or fold into the inference-host playbook)

**Status**: EVALUATE — not deployed, no role, no wiring. Do not add to managed config until step 3 is justified by measurements.

### vLLM Router (Deferred — keyed to a second inference host)

vLLM Router (https://github.com/vllm-project/router) is a high-performance request-forwarding layer for large-scale vLLM deployments: cache-aware/consistent-hash load balancing across worker replicas, prefill/decode (P/D) disaggregation, admission control for agent workloads, and Kubernetes-native service discovery.

**Placement if ever adopted**: leaf-local, **under OmniRoute** (OmniRoute → vLLM Router → leaf workers) — never a serial pipeline stage. Cloud and free-tier providers never see it. It must not be confused with OmniRoute's role: OmniRoute chooses *which provider*; vLLM Router would choose *which local worker* inside the private leaf.

**Why not today**: single inference host with one worker per engine makes load balancing a no-op; P/D disaggregation on a single unified-memory chip buys nothing and pays KV-transfer overhead; two overlapping routers (OmniRoute + vLLM Router) would distort each other's health/latency signals; kv-aware routing affinity is weakened anyway because LiteLLM PII masking and Headroom compression mutate prompts upstream; discovery is Kubernetes-native while this fleet is Ansible/Docker.

**Revisit triggers** (any one suffices):

1. **The eventual Mac Studio inference machine** (DEFER — not yet purchased) — the strongest trigger. P/D disaggregation becomes architecturally natural across the two nodes: prefill is compute-bound and belongs on kckinai (GB10 Blackwell tensor cores, NVFP4), decode is memory-bandwidth-bound and belongs on the Mac Studio (high unified-memory bandwidth, large KV capacity). The router's `--vllm-pd-disaggregation` mode with consistent-hash prefill/decode policies is designed for exactly this split. **Networking prerequisite**: KV transfer rides NIXL/Mooncake-class connectors over the LAN — both nodes should share a wired 10GbE+ segment; Wi-Fi or gigabit weakens the disaggregation story
2. A second DGX Spark or any additional vLLM worker host joins the tailnet — even without disaggregation, cache-aware balancing across 2+ replicas improves prefix-cache hit rates
3. Multi-replica data parallelism on a larger node (`--intra-node-data-parallel-size` DP-aware routing)

**Status**: DEFER — on the radar, no evaluation work scheduled. Do not deploy before a second inference host exists.

### agentgateway (Evaluation Candidate — MCP aggregation/governance layer)

agentgateway (https://github.com/agentgateway/agentgateway, Linux Foundation project, Apache-2.0) is a Rust-based agentic proxy covering agent-to-LLM, agent-to-tool (MCP), and agent-to-agent (A2A) connectivity. It is NOT a candidate for the serial LLM pipeline — if ever adopted, it would sit between agents and the MCP servers only.

**Where it overlaps this pipeline (no advantage):**

- **LLM gateway** (unified OpenAI-compatible API, budgets, failover, LB) — already covered, and better, by LiteLLM (auth, virtual keys, spend, Presidio PII, Langfuse traces) + OmniRoute (4-tier fallback, 9-factor scoring, free-tier draining, 177+ providers). agentgateway has no free-tier aggregation and no compression stage — Headroom's 60–95% token savings has no equivalent
- **Guardrails** (regex, OpenAI moderation, Bedrock, Model Armor) — shallower than the Presidio PII masking already deployed at LiteLLM for this pipeline's actual threat model (PII egress)
- **Inference routing** (GPU util, KV cache) — Kubernetes Inference Gateway-oriented; this fleet is Ansible/Docker, and the deferred vLLM Router already covers the P/D-disaggregation case if a second inference host ever arrives
- **Observability** (OpenTelemetry) — Langfuse already covers LLM tracing

**Where it fills a genuine gap — MCP federation/governance:**

- The pipeline is accumulating MCP surface area: agentmemory (`:3111`, 53 MCP tools), treg's `/mcp/` server, local context-mode MCP, paxm's swappable providers — with **no aggregation layer**. Each agent must know each MCP endpoint individually; there is no per-tool RBAC and nothing sits between an agent and an MCP server
- agentgateway multiplexes many MCP backends (stdio/HTTP/SSE/streamable HTTP, plus OpenAPI) behind a single endpoint, with JWT/OAuth authn, fine-grained per-tool authorization via a CEL policy engine, rate limiting, and tool-level guardrails
- **Complementary to treg, not competitive**: treg brokers *credentials* (injects tool API keys server-side); agentgateway would govern *which agent may call which MCP tool*. Different layers of the CB4A problem — see the 2ndbrain feature matrix comparing treg, iron-proxy, Conduct, agentgateway, Infisical, and keys-on-the-wire
- **A2A gateway** — currently irrelevant (agents are Orca peers, not A2A speakers), but the only serious open implementation if Omnigent/Paperclip orchestration matures toward agent-to-agent task delegation

**Disadvantages and skepticism:**

- **Premature**: with 2–3 MCP servers and all agents trusted, the governance layer solves a problem the pipeline does not yet have — operational cost (another Rust control plane to deploy and upgrade) exceeds benefit
- Kubernetes-first project; standalone mode (flat YAML, single binary) exists but is the secondary audience
- Does not replace treg's credential injection, Iron-Proxy's egress enforcement, or paxm/agentmemory sync — pure addition, not consolidation
- Single-vendor-origin project (Solo.io lineage) now at the Linux Foundation; governance improving but roadmap is young and fast-moving

**Revisit triggers** (any one suffices):

1. MCP server count reaches 3+ remote servers, or agents start attaching arbitrary third-party MCP servers
2. Untrusted or semi-trusted agents (client workloads, third-party orchestrators) need MCP access — per-tool authorization becomes a requirement, not a nicety
3. A2A adoption in the orchestration layer (Omnigent/Paperclip) makes the A2A gateway valuable on its own

**Status**: EVALUATE — not deployed, no role, no wiring. Do not insert into the LiteLLM → Headroom → OmniRoute serial path under any circumstances; its only candidate placement is in front of the MCP servers.

### CLIProxyAPI + Management Center (Evaluation Candidate — OAuth-subscription provider leaf)

CLIProxyAPI (https://github.com/router-for-me/CLIProxyAPI, MIT, Go) is the upstream project OmniRoute was originally ported from (OmniRoute began as a fork of 9router + a TypeScript port of CLIProxyAPI). It is a proxy that exposes **CLI subscription accounts** — Gemini CLI, Antigravity, Codex OAuth, Claude, Kimi, xAI/Grok, Meta Muse, even Devin accounts — as OpenAI/Gemini/Claude-compatible API endpoints, with multi-account pooling and per-account quota tracking. Its official admin UI is the CLI Proxy API Management Center (https://github.com/router-for-me/Cli-Proxy-API-Management-Center) — a single-file web UI (`/management.html`) over the v8 management API for providers, credentials, quotas, and logs. It is NOT a serial pipeline stage — if adopted, it is a **provider leaf** behind OmniRoute, like FreeLLMAPI.

**Why it might fit this pipeline:**

- **The "Subscription" tier of OmniRoute's 4-tier fallback (Subscription → API → Cheap → Free) currently has no strong leaf**: the managed providers are API-key based (xai, cursor-api, gemini, openrouter) or free-tier (freellmapi). CLIProxyAPI is purpose-built to turn *already-paid consumer subscriptions* (Gemini/Claude/Codex plans) into API capacity — potentially the highest-quality-per-dollar leaf available, since subscription inference is already sunk cost
- **Actively developed upstream of OmniRoute's core logic**: the Go original moves fast on provider support (new OAuth channels, quota handling); OmniRoute's TypeScript port can lag. OmniRoute itself defines a router-backend contract for "native, Bifrost, CLIProxy and other backends" — an integration path the upstream project implicitly blesses
- **Management Center solves ops UX**: visual credential/OAuth management, quota inspection per provider/account, request logs — none of which require touching OmniRoute's own UI
- **Multi-account pooling**: round-robins several CLI accounts per provider with quota-aware selection, useful if the household holds more than one subscription

**Disadvantages and skepticism:**

- **ToS gray zone**: proxying consumer CLI subscriptions into general API usage is against the spirit (and often the letter) of provider terms; account suspension risk is real. This is a personal/homelab-scale consideration, but it caps how much the pipeline should depend on it — never a primary tier
- **Overlap with OmniRoute itself**: OmniRoute is a port of this exact logic and already implements subscription/OAuth providers natively — the marginal gain may be small unless specific upstream providers (newest OAuth channels) are missing or broken in the port
- **Credential sensitivity**: OAuth refresh tokens for consumer accounts are high-value secrets; they would need vault discipline and the same egress scrutiny as API keys, plus they tie pipeline capacity to personal accounts
- **Another moving part**: a Go binary + management UI to deploy, pin, and upgrade — justified only if it unlocks subscription capacity OmniRoute cannot reach on its own
- Sponsor-heavy project with commercial relay-service advertising throughout; verify no unexpected telemetry before deployment (egress via Iron-Proxy would catch this)

**Evaluation path (in order):**

1. Inventory what OmniRoute's native port already covers: which subscription/OAuth providers work today through OmniRoute alone, and where the gaps/breakages are
2. Only if real gaps exist: trial CLIProxyAPI as a standalone container on the OCI host, wire it as a single OmniRoute provider leaf (OpenAI-compatible upstream), and manage it via its bundled Management Center (`/management.html`)
3. Adopt only on measured benefit: a dedicated `cliproxyapi` combo for subscription-tier fallback, an `ai-cliproxyapi` Ansible role, OAuth tokens in the vault, egress forced through Iron-Proxy like every other provider leaf except the freellmapi exception

**Status**: EVALUATE — not deployed, no role, no OmniRoute wiring. Documented primarily to record the OmniRoute lineage and the correct layering (provider leaf, never a serial stage) if a trial is ever justified.

## Analytics Dimensions

**Note**: The analytics dimensions below describe the full planned pipeline. For the Phase 1 MVP, analytics come from LiteLLM (entry stage) and Langfuse (observability sink). The AI Dashboard Proxy 1/2 collectors (Phase 4) will add deeper per-stage analytics when deployed.

The AI Dashboard collects multi-dimensional analytics across:

- **Company Clients**: Multi-tenant client identification and isolation
- **AI Clients**: Claude Code, Codex, Pi, Devin, Cursor, Cline, etc.
- **Teams**: Team/sub-organization hierarchy within clients
- **Pipeline Stages**: Entry, compression, routing, pre-egress analytics
- **AI Model Suppliers**: Anthropic, OpenAI, Google, Microsoft, AWS, OpenRouter, etc.
- **Models**: GPT-4, Claude 3.5 Opus, Gemini Pro, etc.
- **Input Types**: Text/chat, image, audio, video, code, etc.

## Key Metrics Tracked

### Entry Stage (Proxy 1)

*Phase 1 MVP: These metrics are collected by LiteLLM. The AI Dashboard Proxy 1 collector is deferred to Phase 4.*

- Original request size and token count
- Client identification and authentication
- Request timing and latency
- Input type classification

### Forge Analytics

*Deferred to Phase 2 (Forge).*

- Tool calling validation rates and categories
- Rescue parsing effectiveness (JSON code fences, Mistral `[TOOL_CALLS]`, Qwen XML)
- Retry loop statistics and success rates
- Processing latency (sub-millisecond expected)
- Synthetic `respond` tool usage patterns
- Backend compatibility metrics (llama-server, Ollama, vLLM, Anthropic)

### Privacy Orchestrator Analytics

*Deferred to Phase 5. For the MVP, PII metrics come from LiteLLM's Presidio guardrail.*

- PII detection rates and categories
- Transformation effectiveness metrics (redaction, masking, tokenization)
- Processing latency (sub-millisecond expected)
- False positive/negative rates
- Multi-language coverage statistics
- Transformation mode usage patterns

### Compression Analytics (Headroom comparison)
- Token savings percentage (Headroom: 60-95%)
- Compression ratio (measured by Headroom)
- Processing time overhead
- Context preservation metrics
- **Note**: OmniRoute compression disabled to avoid redundancy

### Routing Analytics (OmniRoute comparison)
- Provider selection patterns
- Fallback events
- Format translation overhead
- Provider performance metrics

### Pre-Egress Stage (Proxy 2)

*Deferred to Phase 4 (AI Dashboard Proxy 2). For the MVP, pre-egress metrics come from Iron-Proxy audit logs.*

- Optimized request size and token count
- Final provider selection
- Cost calculation
- Security classification

### Security Analytics (Iron-Proxy)
- Domain allowlist hits/blocks
- Secret injection events
- Anomaly detection
- Audit trail completeness

## Configuration Files

### docker-compose.ai-dashboard-pipeline.yml
Main Docker Compose configuration for the pipeline. Defines:
- Dual AI Dashboard proxy collectors
- Shared PostgreSQL database
- Network configuration
- Health checks and dependencies

### .env.pipeline
Environment variables for pipeline configuration:
- Database connection settings
- Collector IP addresses and ports
- Stage identification
- Upstream service URLs

## Usage

### Start the Pipeline

```bash
cd ~/p/gh/levonk/infrahub
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-ai-gateway-pipeline.yml \
  --vault-password-file ~/.ansible/vault_password
```

### Start with Environment File

```bash
cd ~/p/gh/levonk/infrahub
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-ai-gateway-pipeline.yml \
  --vault-password-file ~/.ansible/vault_password
```

### View Logs

```bash
# LiteLLM (entry stage — Phase 1 MVP)
docker logs litellm --tail=50 -f

# Langfuse (observability sink — Phase 1 MVP)
docker logs langfuse-web --tail=50 -f

# Entry stage collector (Phase 4 — deferred)
docker logs ai-dashboard-proxy-1 --tail=50 -f

# Privacy Orchestrator (Phase 5 — deferred)
docker logs privacy-orchestrator --tail=50 -f

# Forge (Phase 2 — deferred)
docker logs forge --tail=50 -f

# Pre-egress stage collector (Phase 4 — deferred)
docker logs ai-dashboard-proxy-2 --tail=50 -f

# Database (Phase 4 — deferred)
docker logs ai-dashboard-db --tail=50 -f
```

### Check Health

```bash
# Entry stage health
curl http://localhost:8081/health

# Privacy Orchestrator health
curl http://localhost:9090/health

# Forge health
curl http://localhost:8083/health

# Pre-egress stage health
curl http://localhost:8082/health

# Database health
docker exec ai-dashboard-db pg_isready -U postgres
```

### Access Analytics

- **AI Dashboard Web Interface**: https://ai-dashboard.<base-domain> (single interface for both proxy collectors)
- **Entry Stage API**: http://localhost:9081
- **Privacy Orchestrator API**: http://localhost:9090
- **Forge API**: http://localhost:8083
- **Pre-Egress Stage API**: http://localhost:9082
- **Database**: postgresql://postgres:postgres@localhost:5432/analytics

## Omnigent + Pi Agent Stack

### Overview
The Omnigent + Pi stack is the **request origin** of the analytics pipeline — the source of AI work that the pipeline observes, optimizes, and secures. It is NOT a mid-pipeline transformation stage like Headroom or Forge.

- **Omnigent** (https://omnigent.ai/docs/deploy/overview) — the AI agent framework & meta-harness that orchestrates coding agents from a central server.
- **Pi** (https://github.com/earendil-works/pi) — the minimal terminal coding harness that actually does the coding work (read, write, edit, bash tools). This is the harness Omnigent's runner drives.

### Architecture
Omnigent has three components:
- **Server** (deployed in this stack) — central coordinator managing session history, artifacts, catalog, MCP proxy & policies, skills, and auth & accounts. FastAPI/WebSocket server backed by Postgres.
- **Runner** (host-registered, NOT in the pipeline stack) — per-session process that manages the harness. Registers against the server via `omni host <server-url>`.
- **UI** — web, terminal, and mobile UIs talk to the server, never the runner directly.

Pi runs in **RPC mode** (`pi --mode rpc`) — a JSONL protocol over stdin/stdout. Omnigent's runner drives pi via this protocol. For local-runner deploys (laptop), the runner spawns pi as a local subprocess. For cloud sandbox hosts, the runner connects to a containerized pi via an HTTP-to-stdin RPC bridge (`rpc-bridge.py`, port 8090).

### Pipeline Integration
Pi's LLM requests (chat completions, messages) are routed to the pipeline entry at **LiteLLM (aigate)** via a custom "pipeline" provider in pi's `models.json` config. The pipeline entry speaks OpenAI-compatible API, so pi treats it as an OpenAI provider with a custom base URL (`http://litellm:4000/v1`). The pipeline then handles auth, PII masking (Presidio), spend tracking, Langfuse logging, compresses context (Headroom), routes across providers (OmniRoute), enforces egress firewall policy (Iron-Proxy), and egresses to the Internet — all transparent to the pi agent.

### Configuration
**Omnigent:**
- **Server image**: `ghcr.io/omnigent-ai/omnigent-server:latest` (pin `OMNIGENT_IMAGE_TAG` for reproducible deploys)
- **Server port**: 8000 (container), 8000 (host) — `infra_port_ai_omnigent_host`
- **Postgres port**: 5432 (container), 5433 (host, avoids clashing with ai-dashboard postgres) — `infra_port_ai_omnigent_postgres_host`
- **Domain**: `aiif.<base-domain>` (public alias "AI InterFace") — `infra_domain_ai_omnigent`
- **Auth**: multi-user with built-in accounts by default (`OMNIGENT_AUTH_ENABLED=1`); OIDC supported via `OMNIGENT_OIDC_*` vars
- **Secrets**: `OMNIGENT_DB_PASSWORD`, `OMNIGENT_ACCOUNTS_COOKIE_SECRET`, `OMNIGENT_ACCOUNTS_INIT_ADMIN_PASSWORD` sourced from the client Ansible vault

**Pi:**
- **Image**: `localnet-pi:latest` (built from `Dockerfile`, installs `@earendil-works/pi-coding-agent` from npm)
- **RPC bridge port**: 8090 (container), 8090 (host) — `infra_port_ai_pi_host`
- **LLM endpoint**: `http://litellm:4000/v1` (pipeline entry, via custom "pipeline" provider in `models.json`)
- **Default model**: `auto` (LiteLLM `auto` → Headroom → OmniRoute `kckinaicombo` fallback); `grok` and `cursor` are also exposed as direct provider selections when their vault keys are present
- **Session storage**: `/data/sessions` (named volume `localnet-pi-sessions-volume`)
- **Workspace**: `/workspace` (code repos mounted by client overlay)
- **Secrets**: `PI_API_KEY` sourced from the client Ansible vault (passed through to pipeline; pipeline handles real provider auth via Iron-Proxy)

### Container Configuration
The Omnigent + Pi stack is deployed as Docker containers with security hardening:
- **Omnigent**: Pre-built slim Python container from GHCR (FastAPI/WebSocket coordinator) + PostgreSQL 16 Alpine
- **Pi**: Node.js 22 slim container with `@earendil-works/pi-coding-agent` installed, running `rpc-bridge.py` (HTTP-to-stdin bridge for pi RPC mode)
- **Networks**: `omnigent-network` (172.36.0.0/16) for Omnigent↔Pi↔Postgres; `proxy-chain-network` (172.29.0.0/16) for Pi→LiteLLM; `ai-dashboard-network` (172.35.0.0/16) for legacy dashboard adjacency; `traefik-network` (external) for public routing
- **Volumes**: `omnigent-postgres-data`, `omnigent-artifact-data`, `pi-data`, `pi-sessions`
- **Traefik**: Public access via `aiif.<base-domain>` with GeoBlock → CrowdSec Bouncer → Authelia security middleware chain
- **Profile**: `omnigent` (both Omnigent and Pi start under this profile)

### Deployment
Deployment is handled by Ansible — never run `docker compose up` directly for deployment.

Shared stacks (topology definitions, copied to the server by the playbook):
- `shared/active/03-container/services/ai-codeassist/omnigent/docker-compose.yml`
- `shared/active/03-container/services/ai-codeassist/pi/docker-compose.yml`

Ansible playbook (copies files, builds images, generates env from vault + infra vars, creates networks, starts containers):
- `shared/active/02-config/ansible/playbooks/deploy-omnigent.yml`

Env template (Jinja2, templated by Ansible with vault secrets + infrastructure vars):
- `shared/active/03-container/services/ai-codeassist/omnigent/.env.omnigent.j2`

Levonk client overlay: `levonk/active/03-container/services/omnigent/DEPLOYMENT.md`

```bash
# Deploy to OCI (levonk)
cd ~/p/gh/levonk/infrahub
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-omnigent.yml \
  --vault-password-file ~/.ansible/vault_password

# Dry run
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-omnigent.yml \
  --check --diff --vault-password-file ~/.ansible/vault_password

# Register a runner (host) so the server can dispatch agent work
omni login https://aiif.<base-domain>
omni host https://aiif.<base-domain>
```

### Verification
```bash
# Check omnigent + pi containers
docker ps | grep -E "omnigent|pi"

# Omnigent server health
curl https://aiif.<base-domain>/api/health
# or locally:
curl http://localhost:8000/api/health

# Pi RPC bridge health
curl http://localhost:8090/health

# View logs
docker logs omnigent --tail=50 -f
docker logs omnigent-postgres --tail=50 -f
docker logs pi --tail=50 -f
```

### References
- **Omnigent project**: https://github.com/omnigent-ai/omnigent
- **Omnigent deploy docs**: https://omnigent.ai/docs/deploy/overview
- **Omnigent auth & SSO**: https://omnigent.ai/docs/deploy/auth
- **Omnigent cloud sandbox host**: https://omnigent.ai/docs/deploy/sandbox
- **Pi project**: https://github.com/earendil-works/pi
- **Pi RPC docs**: https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/rpc.md
- **Pi SDK docs**: https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/sdk.md
- **Deployment playbook**: `shared/active/02-config/ansible/playbooks/deploy-omnigent.yml`
- **Env template**: `shared/active/03-container/services/ai-codeassist/omnigent/.env.omnigent.j2`
- **Omnigent shared stack**: `shared/active/03-container/services/ai-codeassist/omnigent/`
- **Pi shared stack**: `shared/active/03-container/services/ai-codeassist/pi/`
- **Levonk deployment**: `levonk/active/03-container/services/omnigent/DEPLOYMENT.md`

## Forge Implementation

**Status**: DEFERRED — No Ansible role exists yet. Planned for Phase 2 between OmniRoute and Iron-Proxy. The implementation details below are preserved for planning.

### Overview
Forge is a reliability layer for self-hosted LLM tool-calling that sits between OmniRoute and Iron-Proxy in the AI analytics pipeline. It applies guardrails to LLM tool calls to improve reliability and correctness.

### Key Features
- **Response Validation**: Each tool call is checked against the tools array in the request
- **Rescue Parsing**: Extracts tool calls from wrong formats (JSON in code fences, Mistral `[TOOL_CALLS]`, Qwen XML)
- **Retry Loop**: Retries inference with corrective messages on validation failure (up to 3 retries)
- **Synthetic `respond` Tool**: Injects a synthetic tool the model calls instead of producing bare text

### Configuration
- **Backend URL**: Points to OmniRoute service (`http://omniroute:20128`)
- **Max Retries**: 3 (configurable via `FORGE_MAX_RETRIES`)
- **Reasoning Replay**: `none` (most token-efficient policy)
- **Host Port**: 8083
- **Container Port**: 8081
- **Container IP**: 172.35.0.16
- **Chain IP**: 172.29.0.16

### Container Configuration
The forge service is built from a Python 3.12 base image with the following structure:
- **Dockerfile**: Multi-stage build with security hardening
- **Requirements**: `forge-guardrails[anthropic]>=0.7.0`
- **User**: Non-root execution (UID/GID 1000)
- **Security**: Read-only filesystem, capability dropping, no-new-privileges

### Deployment
Forge is deployed via the AI dashboard pipeline playbook:
```bash
cd ~/p/gh/levonk/infrahub
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-ai-dashboard-pipeline.yml \
  --vault-password-file ~/.ansible/vault_password
```

### Verification
```bash
# Check forge container status
docker ps | grep forge

# View forge logs
docker logs forge --tail=50 -f

# Health check
curl http://localhost:8081/health
```

### References
- Project: https://github.com/antoinezambelli/forge
- Documentation: https://github.com/antoinezambelli/forge#proxy-server
- PyPI: https://pypi.org/project/forge-guardrails/

## Langfuse Observability Backend

### Overview
Langfuse is an open-source LLM engineering platform that provides tracing, analytics, prompt management, and evaluation for LLM applications. It is deployed as a **parallel analytics sink** that receives traces from LiteLLM (the entry stage for the Phase 1 MVP), giving deep visibility into LLM request/response lifecycle, token usage, costs, and quality — without adding latency to the pipeline's request path.

**Note**: For the Phase 1 MVP, LiteLLM forwards traces to Langfuse via its native Langfuse integration. AI Dashboard Proxy 1 as a trace forwarder is deferred to Phase 4 (future).

- **Project**: https://github.com/langfuse/langfuse
- **Self-hosting docs**: https://langfuse.com/self-hosting/docker-compose

### Architecture
Langfuse is NOT a serial forwarding stage. It runs alongside the pipeline as an observability backend:

```
LiteLLM ──┬──→ (pipeline continues: Headroom → OmniRoute → Iron-Proxy → Internet)
          └──→ (forwards traces) → langfuse-web ingestion API
```

The ingestion API (`/api/public/ingestion`) accepts OpenTelemetry-style trace data. LiteLLM forwards trace events (request, response, generation, span) to Langfuse asynchronously via its native Langfuse integration. Langfuse stores metadata in PostgreSQL, event data in ClickHouse, blobs (media) in MinIO, and uses Redis (BullMQ) for async ingestion processing via the worker.

*(Phase 4 future: AI Dashboard Proxy 1 will forward trace events to Langfuse when deployed.)*

### Stack Components
- **langfuse-web** — Next.js web UI + ingestion API (port 3000 container, 3001 host). Exposed via Traefik at `langfuse.<base-domain>` with GeoBlock → CrowdSec → Authelia security chain.
- **langfuse-worker** — Async ingestion processor consuming from Redis queue, writing to ClickHouse + MinIO (port 3030 container).
- **langfuse-postgres** — Metadata store (orgs, projects, users, prompts, evaluations). PostgreSQL 17 Alpine (port 5432 container, 5434 host).
- **langfuse-clickhouse** — Columnar store for high-volume trace/event data (HTTP 8123, TCP 9000 container).
- **langfuse-redis** — BullMQ queue for async ingestion (port 6379 container, internal only).
- **langfuse-minio** — S3-compatible blob storage for media uploads and batch exports (API 9000 container, 9190 host; console 9001 container).

### Configuration
- **Network**: `langfuse-network` (172.37.0.0/16) for internal service communication
- **Cross-network**: langfuse-web also joins `ai-dashboard-network` (172.35.0.0/16) so LiteLLM can reach the ingestion API at `http://langfuse-web:3000`, and `traefik-network` (172.31.0.0/16) for public routing
- **Domain**: `langfuse.<base-domain>` — `infra_domain_ai_langfuse`
- **Secrets**: All sensitive values (postgres password, salt, encryption key, nextauth secret, redis auth, clickhouse password, minio credentials) sourced from the client Ansible vault (`vault_langfuse_*` variables)
- **Telemetry**: Disabled (`TELEMETRY_ENABLED=false`) — no data leaves the deployment
- **Headless init**: Optional — set `vault_langfuse_init_*` vars to bootstrap org/project/user on first start

### Container Configuration
- **Images**: Official Langfuse v3 images from Docker Hub (`langfuse/langfuse:3`, `langfuse/langfuse-worker:3`)
- **Volumes**: Named Docker volumes for persistence (`localnet-langfuse-*-volume`)
- **Security**: Non-root execution where possible (ClickHouse runs as UID 101), json-file logging with rotation
- **Profile**: `langfuse` (langfuse-web and langfuse-worker start under this profile; infra services start unconditionally)

### Deployment
Deployment is handled by Ansible — never run `docker compose up` directly for deployment.

Shared stack (topology definition, copied to the server by the playbook):
- `shared/active/03-container/services/ai-dashboard/langfuse/docker-compose.langfuse.yml`

Ansible playbook (configures Cloudflare DNS, copies files, generates env from vault + infra vars, creates networks, starts containers):
- `shared/active/02-config/ansible/playbooks/deploy-langfuse.yml`
  - Play 1: Configures `langfuse.<base-domain>` A record in Cloudflare via the `cloudflare-dns` role
  - Play 2: Deploys Langfuse containers to the OCI cloud server

Env template (Jinja2, templated by Ansible with vault secrets + infrastructure vars):
- `shared/active/03-container/services/ai-dashboard/langfuse/.env.langfuse.j2`

```bash
# Deploy to OCI (levonk)
cd ~/p/gh/levonk/infrahub
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-langfuse.yml \
  --vault-password-file ~/.ansible/vault_password

# Dry run
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-langfuse.yml \
  --check --diff --vault-password-file ~/.ansible/vault_password
```

### Verification
```bash
# Check langfuse containers
docker ps | grep langfuse

# Langfuse web health
curl https://langfuse.<base-domain>/api/public/health
# or locally:
curl http://localhost:3001/api/public/health

# View logs
docker logs langfuse-web --tail=50 -f
docker logs langfuse-worker --tail=50 -f
docker logs langfuse-postgres --tail=50 -f
docker logs langfuse-clickhouse --tail=50 -f
```

### Pipeline Integration
LiteLLM forwards trace data to Langfuse's ingestion API via its native Langfuse integration. LiteLLM sends trace events (requests, responses, generations) to `http://langfuse-web:3000/api/public/ingestion` using the Langfuse public API key for the target project. This is asynchronous and does not block the pipeline request path.

To wire a project: create an organization and project in the Langfuse UI, then configure LiteLLM with the project's public API key (stored in vault or pipeline env).

*(Phase 4 future: AI Dashboard Proxy 1 will forward trace data to Langfuse when deployed.)*

### References
- Project: https://github.com/langfuse/langfuse
- Self-hosting docs: https://langfuse.com/self-hosting/docker-compose
- Configuration guide: https://langfuse.com/self-hosting/configuration
- Ingestion API: https://langfuse.com/docs/tracing-data
- Deployment playbook: `shared/active/02-config/ansible/playbooks/deploy-langfuse.yml`
- Env template: `shared/active/03-container/services/ai-dashboard/langfuse/.env.langfuse.j2`
- Shared stack: `shared/active/03-container/services/ai-dashboard/langfuse/docker-compose.langfuse.yml`

## Domain Configuration and Traefik Routing

### Web Interface Access

The AI Dashboard web interface is accessible via Traefik with proper domain names and SSL certificates:

- **AI Dashboard**: https://ai-dashboard.<base-domain> *(Phase 4 — deferred)*
  - Single web interface for both proxy collectors (entry and pre-egress)
  - Displays comparative analytics between pipeline stages
  - Authenticated via Authelia with security middleware chain
  - SSL certificates managed by Let's Encrypt via Traefik

- **OmniRoute Dashboard**: https://ai-gateway.<base-domain> *(deprecated — renamed to airoute.<base-domain>)*
  - Provider management and configuration interface
  - Auto-fallback chain configuration
  - Usage analytics and provider performance metrics
  - Authenticated via Authelia with security middleware chain
  - SSL certificates managed by Let's Encrypt via Traefik

- **LiteLLM Admin (aigate)**: https://aigate.<base-domain> *(active — Phase 1 MVP)*
  - LiteLLM admin dashboard for spend, keys, teams, models
  - Authenticated via Authelia with security middleware chain
  - SSL certificates managed by Let's Encrypt via Traefik

- **OmniRoute (airoute)**: https://airoute.<base-domain> *(active — Phase 1 MVP)*
  - OmniRoute provider management and configuration interface
  - Authenticated via Authelia with security middleware chain
  - SSL certificates managed by Let's Encrypt via Traefik

- **FreeLLMAPI**: https://freellmapi.<base-domain> *(active)*
  - Free-tier LLM aggregator dashboard + OpenAI-compatible API at `/v1`
  - OmniRoute's free-tier leaf provider (`freellmapi/*` models)
  - Authenticated via Authelia with security middleware chain
  - SSL certificates managed by Let's Encrypt via Traefik

- **Langfuse Observability**: https://langfuse.<base-domain> *(active — Phase 1 MVP)*
  - LLM tracing, analytics, and prompt management
  - Trace visualization and evaluation
  - Cost and token usage analytics
  - Authenticated via Authelia with security middleware chain
  - SSL certificates managed by Let's Encrypt via Traefik

### Security Middleware Chain

Both web interfaces are protected by the same security middleware chain:
1. **GeoBlock** - Restricts access to specific countries (US only)
2. **CrowdSec Bouncer** - IP reputation filtering and threat protection
3. **Authelia** - Single sign-on authentication with 2FA

### DNS Configuration

DNS records are managed via Cloudflare:
- A records point to OCI cloud server IP (100.90.22.85)
- DNS-only mode (not full proxy) for better performance
- TTL: 300 seconds for quick propagation
- Managed via Ansible playbook: `configure-cloudflare-dns.yml`

## Deployment

### Local Development

For local development, ensure all dependent services are running:
- Privacy Orchestrator service (ai-privacy-proxy)
- Headroom service
- OmniRoute service
- Iron-Proxy service
- NordVPN service

### Cloud Deployment (OCI)

The primary deployment playbook for the Phase 1 MVP is `deploy-ai-gateway-pipeline.yml`:

```bash
cd ~/p/gh/levonk/infrahub
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-ai-gateway-pipeline.yml \
  --vault-password-file ~/.ansible/vault_password
```

The legacy `deploy-ai-dashboard-pipeline.yml` playbook is deprecated and retained only for Iron-Proxy deployment:

```bash
cd ~/p/gh/levonk/infrahub
devbox run -- rtk ansible-playbook -i levonk/active/02-config/ansible/inventories/oci.yml \
  shared/active/02-config/ansible/playbooks/deploy-ai-dashboard-pipeline.yml \
  --vault-password-file ~/.ansible/vault_password
```

## Network Configuration

### AI Dashboard Network
- **Name**: ai-dashboard-network
- **Type**: bridge
- **Subnet**: 172.28.0.0/16
- **Purpose**: Internal communication between collectors and database

### Proxy Chain Network
- **Name**: proxy-chain-network
- **Type**: bridge
- **Subnet**: 172.29.0.0/16
- **Gateway**: 172.29.0.1
- **Subnet**: 172.29.0.0/16
- **Purpose**: Communication with pipeline services (Headroom, OmniRoute, Iron-Proxy, NordVPN)

## Security Considerations

1. **PII Protection**: LiteLLM's Presidio PII guardrail masks PII on raw text before compression (standalone Privacy Orchestrator deferred to Phase 5)
2. **Default-Deny**: Iron-Proxy enforces default-deny egress policy
3. **Secret Injection**: Credentials injected at boundary, not in workloads
4. **Audit Trail**: Complete request logging at multiple stages
5. **VPN Privacy**: NordVPN egress routing *(deferred to Phase 3 — Iron-Proxy egresses directly to the Internet for the MVP)*
6. **Data Isolation**: Multi-tenant client isolation in database schema

## Compression Strategy

**Headroom-Primary Approach:**
- **Headroom** handles all compression (60-95% token savings)
- **OmniRoute** compression completely disabled to avoid redundancy
- **OmniRoute** focuses on intelligent provider routing
- **No fallback compression** in OmniRoute (Caveman also disabled)
- **Environment Variables**:
  - `COMPRESSION_STRATEGY=headroom-primary`
  - `OMNIROUTE_COMPRESSION_ENABLED=false`
  - `OMNIROUTE_RTK_ENABLED=false`
  - `OMNIROUTE_CAVEMAN_ENABLED=false`

**Benefits:**
- Eliminates all compression redundancy between Headroom and OmniRoute
- Optimizes OmniRoute's routing decisions (works with compressed content)
- Headroom's superior compression algorithms (60-95% vs 15-95%)
- Single compression point simplifies debugging and analytics
- Cleaner separation of concerns (compression vs routing)

## Privacy Orchestrator Implementation

### Current Status
**DEFERRED** — Future Evolution (Phase 5). Superseded by LiteLLM's Presidio PII guardrail for the MVP. The implementation details below are preserved for planning.

### Implementation Details

The Privacy Orchestrator is a Rust-based service that provides PII detection and transformation capabilities:

**Core Functionality:**
- HTTP server/proxy that intercepts AI requests
- PII detection using Candle ML framework
- Multiple transformation modes (redaction, masking, tokenization)
- Support for 22+ PII categories across multiple languages
- CLI and HTTP proxy interfaces
- Real-time analytics and monitoring

**Technical Stack:**
- Rust with Candle ML framework
- HTTP proxy interface (port 9090)
- Docker containerization
- Health check endpoints
- Configurable PII detection thresholds
- Comprehensive logging and metrics

**Repository:**
- Project: https://github.com/levonk/ai-privacy-proxy
- Documentation: See project README and internal docs

**Architecture:**
- Rust-based service (consistent with other pipeline services)
- Candle ML framework for PII detection
- HTTP proxy interface with request/response interception
- Configurable transformation modes and thresholds
- Analytics integration with AI Dashboard
- TUI interface for monitoring and management

### Benefits of Privacy Orchestrator Service

**Architectural:**
- Separation of concerns (privacy transformation vs analytics collection)
- Reusable across different pipelines/projects
- Independent testing and validation
- Follows microservices best practices

**Operational:**
- Can scale independently based on PII processing load
- Privacy transformation updates don't affect analytics collection
- Easier to monitor and debug PII detection issues
- Can be deployed/updated independently
- TUI interface for real-time monitoring

**Performance:**
- Leverages Candle ML framework for efficient inference
- Sub-millisecond PII detection latency
- Efficient memory usage
- CPU and GPU inference options

## Troubleshooting

**Note**: Troubleshooting for AI Dashboard Proxy 1/2 and Privacy Orchestrator is deferred to their respective phases (Phase 4, Phase 5). For the MVP, troubleshoot LiteLLM, Headroom, OmniRoute, and Iron-Proxy.

### Pipeline Not Starting

1. Check if all dependent services are running:
   ```bash
   docker ps | grep -E "privacy-orchestrator|headroom|omniroute|iron-proxy|nordvpn"
   ```

2. Verify network connectivity:
   ```bash
   docker network inspect proxy-chain-network
   docker network inspect ai-dashboard-network
   ```

3. Check collector logs for errors:
   ```bash
   docker logs ai-dashboard-proxy-1
   docker logs ai-dashboard-proxy-2
   docker logs privacy-orchestrator
   ```

   *(Phase 4/Phase 5 — deferred: proxy-1/proxy-2 and privacy-orchestrator logs are not available in the MVP.)*

### Privacy Orchestrator Issues

*DEFERRED (Phase 5) — The standalone Privacy Orchestrator is not deployed in the MVP. For PII issues, troubleshoot LiteLLM's Presidio guardrail.*

#### Privacy Orchestrator Not Starting

1. Check container status:
   ```bash
   docker ps | grep privacy-orchestrator
   docker logs privacy-orchestrator --tail=50
   ```

2. Verify configuration file:
   ```bash
   docker exec privacy-orchestrator cat /config/config.toml
   ```

3. Check database connectivity:
   ```bash
   docker exec privacy-orchestrator env | grep DATABASE_URL
   docker exec ai-dashboard-db pg_isready -U postgres
   ```

4. Verify network configuration:
   ```bash
   docker inspect privacy-orchestrator | grep IPAddress
   docker network inspect proxy-chain-network
   ```

#### PII Detection Not Working

1. Check detection configuration:
   ```bash
   docker exec privacy-orchestrator cat /config/config.toml | grep -A 10 "\[detection\]"
   ```

2. Test detection endpoint:
   ```bash
   curl -X POST http://localhost:9090/detect \
     -H "Content-Type: application/json" \
     -d '{"text": "My email is test@example.com"}'
   ```

3. Check model availability:
   ```bash
   docker exec privacy-orchestrator ls -la /models/
   ```

4. Verify GPU/CPU configuration:
   ```bash
   docker exec privacy-orchestrator env | grep use_gpu
   docker exec privacy-orchestrator nvidia-smi  # if GPU enabled
   ```

#### Transformation Not Applied

1. Check transformation mode:
   ```bash
   docker exec privacy-orchestrator cat /config/config.toml | grep -A 5 "\[transformation\]"
   ```

2. Test transformation endpoint:
   ```bash
   curl -X POST http://localhost:9090/transform \
     -H "Content-Type: application/json" \
     -d '{"text": "My email is test@example.com", "mode": "redaction"}'
   ```

3. Verify upstream connection:
   ```bash
   docker exec privacy-orchestrator curl -f http://headroom:8787/health
   ```

#### High Latency Issues

1. Check resource usage:
   ```bash
   docker stats privacy-orchestrator --no-stream
   docker top privacy-orchestrator
   ```

2. Review performance metrics:
   ```bash
   curl http://localhost:9090/analytics
   ```

3. Check for bottlenecks:
   ```bash
   docker logs privacy-orchestrator | grep "latency"
   ```

4. Optimize configuration:
   - Reduce detection categories if not all needed
   - Enable GPU if available
   - Increase worker threads
   - Enable caching

### Database Connection Issues

1. Verify database is running:
   ```bash
   docker ps | grep ai-dashboard-db
   ```

2. Check database logs:
   ```bash
   docker logs ai-dashboard-db
   ```

3. Test database connection:
   ```bash
   docker exec ai-dashboard-db psql -U postgres -d analytics -c "SELECT 1"
   ```

### Analytics Not Being Collected

*(Phase 4 — deferred: proxy-1/proxy-2 collectors are not deployed in the MVP. For the MVP, analytics come from LiteLLM and Langfuse.)*

1. Verify collectors are in analytics mode:
   ```bash
   docker exec ai-dashboard-proxy-1 env | grep AI_ANALYTICS_PROXY_MODE
   docker exec ai-dashboard-proxy-2 env | grep AI_ANALYTICS_PROXY_MODE
   ```

2. Check upstream connectivity:
   ```bash
   docker exec ai-dashboard-proxy-1 curl -f http://headroom:8787/health
   docker exec ai-dashboard-proxy-2 curl -f http://omniroute:20128/health
   ```

3. Verify database connectivity:
   ```bash
   docker exec ai-dashboard-proxy-1 env | grep DATABASE_URL
   docker exec ai-dashboard-proxy-2 env | grep DATABASE_URL
   ```

## Performance Optimization

### Database Indexing
Ensure proper indexes on:
- client_id, ai_client, team_id
- pipeline_stage, timestamp
- model_supplier, model_name
- request_fingerprint (for correlation)

### Collector Performance
- Adjust log levels (INFO vs DEBUG)
- Configure batch size for database writes
- Tune connection pooling parameters

### Network Optimization
- Use dedicated networks for different traffic types
- Configure proper MTU for VPN traffic
- Monitor network latency between stages

## Monitoring

### Health Checks
All services include Docker health checks:
- Collectors: HTTP endpoint `/health`
- Database: `pg_isready` command
- Interval: 30s
- Timeout: 10s
- Retries: 3

### Metrics
Key metrics to monitor:
- Request throughput per stage
- Token compression ratios
- Provider selection distribution
- Error rates by stage
- End-to-end latency

### Alerts
Configure alerts for:
- Collector downtime
- Database connection failures
- High error rates
- Anomalous traffic patterns
- Cost overruns

## References

### Development Environment Components
- **herdr (terminal runtime)**: https://github.com/herdrdev/herdr
- **herdr docs**: https://herdr.dev/docs
- **acryl (persistent dev environment)**: https://github.com/acryldev/acryl
- **acryl docs**: https://acryl.dev
- **paxm (local agent memory)**: https://github.com/pax-beehive/paxm
- **paxm docs**: https://github.com/pax-beehive/paxm#docs

### Agent Memory
- **agentmemory (server-side memory — already deployed)**: https://github.com/rohitg00/agentmemory
- **agentmemory service**: `shared/active/03-container/services/agentmemory/`
- **agentmemory Ansible role**: `shared/active/02-config/ansible/roles/agentmemory/`
- **agentmemory SQLite vs Postgres decision**: `shared/active/03-container/services/agentmemory/docs/why-sqlite-not-postgres.md`

### Tool Call Path
- **treg (tool registry + credential relay — deployed on OCI; Iron-Proxy integration pending)**: https://github.com/superdesigndev/treg
- **treg docs**: https://treg.to
- **treg llms.txt** (agent onboarding): https://treg.to/llms.txt
- **CB4A feature matrix** (treg vs iron-proxy vs Conduct vs agentgateway vs Infisical vs keys-on-the-wire): `~/p/gh/lrepo52/2ndbrain/2ndbrain/Default/Processes/Technology/Artificial Intelligence/Agents/Local Self-Hosted exe.dev From Devbox and Justfile.md`

### Request Origins
- **Omnigent (orchestrator / request origin)**: https://github.com/omnigent-ai/omnigent
- **Omnigent deploy docs**: https://omnigent.ai/docs/deploy/overview
- **Omnigent shared stack**: `shared/active/03-container/services/ai-codeassist/omnigent/`
- **Pi (coding harness / request origin)**: https://github.com/earendil-works/pi
- **Pi RPC docs**: https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/rpc.md
- **Pi shared stack**: `shared/active/03-container/services/ai-codeassist/pi/`
- **Deployment playbook**: `shared/active/02-config/ansible/playbooks/deploy-omnigent.yml`
- **Env template**: `shared/active/03-container/services/ai-codeassist/omnigent/.env.omnigent.j2`
- **Omnigent + Pi levonk deployment**: `levonk/active/03-container/services/omnigent/DEPLOYMENT.md`
- **Buzz (Nostr relay workspace)**: https://github.com/block/buzz
- **Paperclip (agent orchestration)**: (see existing deployment docs)

### LLM Pipeline Stages
- **LiteLLM (AI Gateway — entry stage, Phase 1 MVP)**: https://github.com/BerriAI/litellm
- **Langfuse (LLM observability — Phase 1 MVP)**: https://github.com/langfuse/langfuse
- **AI Dashboard Project** *(deferred — Phase 4)*: https://github.com/levonk/ai-dashboard
- **AI Dashboard PRD** *(deferred — Phase 4)*: `~/p/gh/levonk/ai-dashboard/docs/feature/prd-multi-tenant-ai-analytics.md`
- **Headroom**: Context compression service
- **OmniRoute**: AI gateway with 177+ providers
- **Iron-Proxy**: Egress firewall and secret injection
- **NordVPN** *(deferred — Phase 3)*: Privacy and geo-obfuscation
- **Forge** *(deferred — Phase 2)*: Tool-call repair reliability layer
- **Privacy Orchestrator** *(deferred — Phase 5)*: Standalone PII detection/transformation service

### Related Pipeline Docs
- **Web proxy chain**: `shared/docs/pipelines/web/complete-web-proxy-chain.md`
- **DNS chain**: `shared/docs/pipelines/dns/complete-dns-chain.md`
- **NTP chain**: `shared/docs/pipelines/ntp/ntp-chain.md`
- **Overall architecture**: `shared/docs/pipelines/overall-architecture.md`
- **Pipeline docs index**: `shared/docs/pipelines/README.md`