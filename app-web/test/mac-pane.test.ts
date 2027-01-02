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
    const chats = [{id:"native",title:"Mac conversation",updatedAt:"2027-01-02"}];
    const key = "a".repeat(64);
    api.fetch = async (input, init = {}) => {
      const url = new URL(String(input));
      if (!url.pathname.startsWith("/app/v1/")) return baseFetch(input, init);
      native.push({path:url.pathname, method:init.method ?? "GET", body:init.body, auth:new Headers(init.headers).get("X-App-Bridge-Key")});
      const json = (body:unknown) => new Response(JSON.stringify(body));
      if (url.pathname.endsWith("/capabilities")) return json({version:1, capabilities:["chats.list","chats.read","chats.state","chats.send","chats.create","chats.stop","tools.approve","agents.list","library.list"]});
      if (url.pathname.endsWith("/agents")) return json({agents:[{id:"agent",name:"Native agent"}]});
      if (url.pathname.endsWith("/chats")) {
        if (init.method === "POST") {
          chats.push({id:"created",title:"New native conversation",updatedAt:"2027-01-02"});
          return json({id:"created"});
        }
        return json({chats});
      }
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
    expect(ui!.q("#session-list .native-session")?.textContent).toContain("Mac conversation");
    expect(ui!.q(".live-chat #transcript .message.assistant")?.textContent).toContain("Saved on the Mac");
    expect(ui!.app.router.view).toBe("native-chat");
    const local = ui!.q("#session-list .session-entry:not(.native-session) .nav-row")!;
    await ui!.click(local);
    expect(ui!.app.router.view).toBe("chat");
    await ui!.click("#session-list .native-session .nav-row");
    await vi.waitFor(() => expect(ui!.q("#transcript")?.textContent).toContain("Saved on the Mac"));
    expect(ui!.app.chat.c.sessions.some(s => s.id === "native")).toBe(false);
    expect(native.filter(r => r.path.endsWith("/capabilities"))).toHaveLength(1);
    expect(native.every(r => r.auth === key)).toBe(true);
    await ui.type("#chat-input","Continue native chat");
    await ui.click("#chat-send");
    await vi.waitFor(() => expect(native.some(r => r.path === "/app/v1/chats/native/turns" && r.method === "POST")).toBe(true));
    await vi.waitFor(() => expect(ui!.q<HTMLTextAreaElement>("#chat-input")?.value).toBe(""));
    await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));
    await ui.click(".sessions-heading button[aria-label='New Chat']");
    expect(ui.app.router.view).toBe("native-chat");
    expect(ui.app.mac.selected).toBe("");
    const select = ui.q<HTMLSelectElement>("select[aria-label='Agent']")!;
    select.value = "agent";
    select.dispatchEvent(new Event("change", { bubbles: true }));
    await ui.type("#chat-input", "New chat with native agent");
    await ui.click("#chat-send");
    await vi.waitFor(() => expect(native.some(r => r.path === "/app/v1/chats/created/turns")).toBe(true));
    expect(JSON.parse(String(native.find(r => r.path === "/app/v1/chats" && r.method === "POST")?.body))).toEqual({ agentId: "agent" });
    await vi.waitFor(() => expect(ui!.q("#session-list")?.textContent).toContain("New native conversation"));
    await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));
    await ui.click(ui.qa("button").find(b => b.textContent?.trim() === "Mac workspace")!);
    const files = ui.qa("button").find(b => b.textContent?.trim() === "Mac files")!;
    await ui.click(files);
    await vi.waitFor(() => expect(ui!.root.textContent).toContain("native.png"));
  });
});
