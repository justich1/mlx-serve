import { describe, expect, it, vi } from "vitest";
import { BridgeClient, bridgeURL } from "../src/lib/core/app-bridge";

const token = "a".repeat(64);
describe("App Bridge", () => {
  it("only sends the separate key to an explicit loopback or HTTPS endpoint", async () => {
    expect(bridgeURL("http://127.0.0.1:11235")).toBe("http://127.0.0.1:11235");
    expect(bridgeURL("https://mac.example.test/bridge/")).toBe("https://mac.example.test/bridge");
    expect(() => bridgeURL("http://192.168.1.3:11235")).toThrow();
    expect(() => bridgeURL("https://user:pass@mac.example.test")).toThrow();
    const fetcher = vi.fn(async () => new Response(JSON.stringify({version: 1, capabilities: ["chats.list"]})));
    const bridge = new BridgeClient("http://127.0.0.1:11235", token, fetcher);
    await bridge.capabilities();
    expect(fetcher).toHaveBeenCalledWith("http://127.0.0.1:11235/app/v1/capabilities", expect.objectContaining({
      headers: expect.objectContaining({Authorization: "Bearer " + token}), credentials: "omit", redirect: "error", cache: "no-store"
    }));
  });
  it("uses the native turn path, not /v1/chat/completions, and encodes identifiers", async () => {
    const fetcher = vi.fn(async () => new Response(JSON.stringify({ok: true})));
    const bridge = new BridgeClient("http://localhost:11235", token, fetcher);
    await bridge.send("test/id", "hello", true);
    expect(fetcher).toHaveBeenCalledWith("http://localhost:11235/app/v1/chats/test%2Fid/turns", expect.objectContaining({
      method: "POST", body: JSON.stringify({text: "hello", tools: true})
    }));
  });
});
