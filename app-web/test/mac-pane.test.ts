import { afterEach, describe, expect, it, vi } from "vitest";
import { mockApi } from "./support/mock-api";
import { mountApp } from "./support/mount";

let ui: Awaited<ReturnType<typeof mountApp>> | undefined;
afterEach(() => ui?.unmount());

describe("Mac workspace", () => {
  it("uses the bridge key only for native routes, loads a native transcript and sends through the native engine", async () => {
    const api = mockApi();
    const baseFetch = api.fetch;
    const native: {path:string; method:string; body:unknown; auth:string|null}[] = [];
    const key = "a".repeat(64);
    api.fetch = async (input, init = {}) => {
      const url = new URL(String(input));
      if (!url.pathname.startsWith("/app/v1/")) return baseFetch(input, init);
      native.push({path:url.pathname, method:init.method ?? "GET", body:init.body, auth:new Headers(init.headers).get("Authorization")});
      const json = (body:unknown) => new Response(JSON.stringify(body));
      if (url.pathname.endsWith("/capabilities")) return json({version:1, capabilities:["chats.list","chats.read","chats.state","chats.send","agents.list","library.list"]});
      if (url.pathname.endsWith("/agents")) return json({agents:[{id:"agent",name:"Native agent"}]});
      if (url.pathname.endsWith("/chats")) return json({chats:[{id:"native",title:"Mac conversation",updatedAt:"2027-01-02"}]});
      if (url.pathname.endsWith("/state")) return json({active:false, approvalPending:false, approvals:[]});
      if (url.pathname.endsWith("/turns")) return json({ok:true});
      if (url.pathname.endsWith("/library")) return json({files:[{id:"file",name:"native.png",kind:"images",size:5,downloadable:true}]});
      return json({chat:{id:"native",title:"Mac conversation"},messages:[{id:"m1",role:"assistant",content:"Saved on the Mac",streaming:false}]});
    };
    ui = await mountApp({hash:"#mac",api});
    expect(native).toEqual([]);
    await ui.type(".mac-bridge input[type=password]",key);
    ui.q(".mac-bridge form")!.dispatchEvent(new Event("submit",{bubbles:true,cancelable:true}));
    await vi.waitFor(() => expect(ui!.root.textContent).toContain("Saved on the Mac"));
    expect(native.every(r => r.auth === "Bearer "+key)).toBe(true);
    await ui.type(".mac-bridge textarea","Continue native chat");
    ui.q(".mac-bridge textarea")!.closest("form")!.dispatchEvent(new Event("submit",{bubbles:true,cancelable:true}));
    await vi.waitFor(() => expect(native.some(r => r.path === "/app/v1/chats/native/turns" && r.method === "POST")).toBe(true));
    await vi.waitFor(() => expect(ui!.q<HTMLTextAreaElement>(".mac-bridge textarea")?.value).toBe(""));
    const files = ui.qa("button").find(b => b.textContent?.trim() === "Mac files")!;
    await ui.click(files);
    await vi.waitFor(() => expect(ui!.root.textContent).toContain("native.png"));
  });
});
