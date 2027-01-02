import { describe, expect, it, vi } from "vitest";
import { BridgeClient, bridgeURL, defaultBridgeURL } from "../src/lib/core/app-bridge";

const token = "a".repeat(64);
describe("App Bridge", () => {
  it("calls the native global fetch with its required receiver", async () => {
    const receiver = globalThis;
    const nativeFetch = vi.fn(function (this: unknown) {
      if (this !== receiver) throw new TypeError("Illegal invocation");
      return Promise.resolve(new Response(JSON.stringify({version: 1, capabilities: ["chats.list"]})));
    });
    vi.stubGlobal("fetch", nativeFetch);
    try {
      const bridge = new BridgeClient(location.origin, token);
      expect(await bridge.capabilities()).toEqual({version: 1, capabilities: ["chats.list"]});
      expect(nativeFetch).toHaveBeenCalledOnce();
    } finally { vi.unstubAllGlobals(); }
  });
  it("only sends the separate key to an explicit loopback or HTTPS endpoint", async () => {
    expect(bridgeURL("http://127.0.0.1:11235")).toBe("http://127.0.0.1:11235");
    expect(bridgeURL("https://mac.example.test/bridge/")).toBe("https://mac.example.test/bridge");
    expect(() => bridgeURL("http://192.168.1.3:11235")).toThrow();
    expect(() => bridgeURL("https://user:pass@mac.example.test")).toThrow();
    const fetcher = vi.fn(async () => new Response(JSON.stringify({version: 1, capabilities: ["chats.list"]})));
    const bridge = new BridgeClient("http://127.0.0.1:11235", token, fetcher);
    await bridge.capabilities();
    expect(fetcher).toHaveBeenCalledWith("http://127.0.0.1:11235/app/v1/capabilities", expect.objectContaining({
      headers: expect.objectContaining({"X-App-Bridge-Key": token}), credentials: "omit", redirect: "error", cache: "no-store"
    }));
  });
  it("defaults to the same HTTPS proxy including the mount prefix, never plain remote HTTP", () => {
    expect(defaultBridgeURL({origin:"https://studio.example.test",pathname:"/"})).toBe("https://studio.example.test");
    expect(defaultBridgeURL({origin:"https://studio.example.test",pathname:"/mlx/index.html"})).toBe("https://studio.example.test/mlx");
    expect(defaultBridgeURL({origin:"http://localhost:11234",pathname:"/"})).toBe("http://localhost:11234");
    expect(defaultBridgeURL({origin:"http://192.168.1.5:11234",pathname:"/"})).toBe("");
  });
  it("keeps the proxy session cookie on the same origin without replacing its Authorization header", async () => {
    const fetcher = vi.fn(async () => new Response(JSON.stringify({version:1,capabilities:[]})));
    const previous = location.href;
    history.replaceState(null,"","/mlx/");
    try {
      const bridge = new BridgeClient(location.origin + "/mlx", token, fetcher);
      await bridge.capabilities();
      expect(fetcher).toHaveBeenCalledWith(location.origin + "/mlx/app/v1/capabilities", expect.objectContaining({
        credentials:"same-origin", headers:{"X-App-Bridge-Key":token}, redirect:"error"
      }));
    } finally { history.replaceState(null,"",previous); }
  });
  it("exchanges a password once for a revocable session key, never sending it as an API key", async () => {
    const fetcher = vi.fn(async (_input: RequestInfo | URL, _init?: RequestInit) => new Response(JSON.stringify({token})));
    const bridge = await BridgeClient.login("https://studio.example.test", "memorable passphrase", fetcher);
    expect(fetcher).toHaveBeenNthCalledWith(1, "https://studio.example.test/app/v1/auth/login", expect.objectContaining({
      method: "POST", headers: {"Content-Type":"application/json"}, body: JSON.stringify({password:"memorable passphrase"}),
      credentials: "omit", redirect: "error", cache: "no-store"
    }));
    await bridge.capabilities();
    expect(fetcher).toHaveBeenNthCalledWith(2, "https://studio.example.test/app/v1/capabilities", expect.objectContaining({
      headers: {"X-App-Bridge-Key":token}
    }));
    await bridge.logout();
    expect(fetcher).toHaveBeenNthCalledWith(3, "https://studio.example.test/app/v1/auth/logout", expect.objectContaining({
      method:"POST", headers: {"X-App-Bridge-Key":token,"Content-Type":"application/json"}
    }));
    await expect(BridgeClient.login("http://192.168.1.4", "password", fetcher)).rejects.toThrow();
    expect(fetcher).toHaveBeenCalledTimes(3);
  });
  it("rejects failed password login without falling back to sending a password as a key", async () => {
    const fetcher = vi.fn(async () => new Response("", {status:401}));
    await expect(BridgeClient.login("https://studio.example.test", "bad password", fetcher)).rejects.toThrow();
    expect(fetcher).toHaveBeenCalledOnce();
  });
  it("uses the native turn path, not /v1/chat/completions, and encodes identifiers", async () => {
    const fetcher = vi.fn(async () => new Response(JSON.stringify({ok: true})));
    const bridge = new BridgeClient("http://localhost:11235", token, fetcher);
    await bridge.send("test/id", "hello", true);
    expect(fetcher).toHaveBeenCalledWith("http://localhost:11235/app/v1/chats/test%2Fid/turns", expect.objectContaining({
      method: "POST", body: JSON.stringify({text: "hello", tools: true})
    }));
  });
  it("sends selected binary files with the native turn, preserving the filename and exact bytes", async () => {
    const fetcher = vi.fn(async () => new Response(JSON.stringify({ok:true})));
    const bridge = new BridgeClient("http://localhost:11235", token, fetcher);
    await bridge.send("test", "", true, [new File([new Uint8Array([0, 255, 65])], "příloha.png")]);
    expect(fetcher).toHaveBeenCalledWith("http://localhost:11235/app/v1/chats/test/turns", expect.objectContaining({
      body: JSON.stringify({text:"", tools:true, attachments:[{name:"příloha.png", data:"AP9B"}]})
    }));
  });
});
