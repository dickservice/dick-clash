# CF domain candidate screening — 2026-12-09

315 unique domain candidates were screened from published community lists. 247 passed; 26 failed DNS, 30 resolved outside the official Cloudflare IPv4 ranges, 11 failed certificate validation, and one failed the alternate-SNI edge route check.

Sources:
- https://github.com/beiye935/YouXuanIPAndYuming/blob/main/Cloudflare优选域名.txt
- https://github.com/beiye935/YouXuanIPAndYuming/blob/main/README.md
- https://github.com/cmliu/CFcdnVmess2sub/blob/main/_worker.src.js
- Official address ranges: https://api.cloudflare.com/client/v4/ips

For each accepted hostname, all returned IPv4 addresses belonged to official CF ranges. The first address accepted TLS with a trusted certificate matching the candidate hostname. The same address also accepted verified TLS for speed.cloudflare.com and returned HTTP 200 with a colo field for /cdn-cgi/trace. Checks ran from the development host; performance and reachability on a user's network can differ.

These are CF edge entry candidates, not verified VLESS endpoints. No authorized reference VLESS UUID, SNI, WS Host or WS path was available, so WS upgrade and end-to-end VLESS proxy traffic remain unverified. Candidate hostnames are connection-address choices; the actual node still supplies its own SNI, WS Host and path.

The candidate list prepopulates the editable domain field. The existing domain scan and download measurement run on the device when requested. The UI explicitly states that these checks do not prove VLESS + WS + TLS compatibility.

## Reference-node sample test

Using the locally saved Hong Kong video node 1 subscription, eight random candidates were tested by changing only the connection server. TLS verification stayed enabled and the node UUID, SNI, WS Host and path were preserved. All eight failed end-to-end proxy requests to HTTP/HTTPS Google generate_204 and HTTPS Cloudflare trace. The original cf.dickservice.top control also failed. Client logs report unexpected HTTP 200/404 during WebSocket upgrade. Cross-checking the control using sing-box 1.11.0 in addition to 1.14.4 did not recover service. Connecting directly to the configured node hostname also failed.

Sample: cf.130519.xyz, drand.cloudflare.com, blog.qmsdh.com, toby.ns.cloudflare.com, www.securitybank.com, www.coleman.com, rpki.cloudflare.com, store.epicgames.com.

Refreshing the saved subscription URL returned HTTP 200 text/html rather than a usable subscription. Therefore the saved node parameters may be stale; this run cannot establish that these candidate domains are incompatible. No candidate has been promoted to verified VLESS availability. A current working reference-node subscription is required for a valid comparison.

## Current XBoard admin verification

Read the live XBoard admin account (ID 1, not banned, no expiry) and exact enabled/visible VLESS node ID 157. Tested the original ingress plus the same eight candidates using the current admin UUID with unchanged TLS SNI, WS Host and path; none completed any of three HTTP/HTTPS proxy requests (27 requests total). Credentials were held in private local files and not printed. The current authoritative transport matches the saved transport.

Independent TLS/WebSocket probes sometimes received a valid 101 upgrade for the direct node hostname and cf.130519.xyz, but repeated authenticated VLESS traffic still failed. Responses otherwise included HTTP 200/404 (403 for the sampled nameserver hostname). Therefore WebSocket upgrade alone is insufficient, and no sampled entry is verified usable with this reference from this test source. The old-subscription explanation is superseded: live admin credentials did not recover the reference control. No panel or node configuration was changed.
