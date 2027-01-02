import { afterEach, describe, expect, it, vi } from "vitest";
import { setLanguage } from "../src/lib/i18n/i18n";
import { mockApi } from "./support/mock-api";
import { mountApp } from "./support/mount";

let ui: Awaited<ReturnType<typeof mountApp>> | undefined;
afterEach(() => { setLanguage("en"); ui?.unmount(); });

describe("Mac workspace", () => {
  it("signs in with a password, uses a session key and returns to login after expiry", async () => {
    const api = mockApi(), baseFetch = api.fetch;
    const token = "b".repeat(64), password = "remember this password";
    const native: {path:string; key:string|null; body:unknown}[] = [];
    let expired = false;
    api.fetch = async (input, init = {}) => {
      const path = new URL(String(input)).pathname;
      if (!path.startsWith("/app/v1/")) return baseFetch(input, init);
      const key = new Headers(init.headers).get("X-App-Bridge-Key");
      native.push({path, key, body:init.body});
      if (path.endsWith("/auth/login")) return Response.json({token});
      if (key !== token || expired) return new Response("", {status:401});
      if (path.endsWith("/capabilities")) return Response.json({version:1,capabilities:["chats.list"]});
      if (path.endsWith("/chats")) return Response.json({chats:[]});
      return Response.json({});
    };
    ui = await mountApp({hash:"#mac",api});
    await ui.type(".mac-bridge input[type=password]", password);
    ui.q(".mac-bridge form")!.dispatchEvent(new Event("submit",{bubbles:true,cancelable:true}));
    await vi.waitFor(() => expect(ui!.app.mac.client).toBeDefined());
    expect(native[0]).toEqual({path:"/app/v1/auth/login",key:null,body:JSON.stringify({password})});
    expect(native.slice(1).every(row => row.key === token)).toBe(true);
    await vi.waitFor(() => expect(ui!.app.router.view).toBe("native-chat"));
    expired = true;
    await ui.app.mac.poll(true);
    await vi.waitFor(() => expect(ui!.app.router.view).toBe("mac"));
    expect(ui.app.mac.client).toBeUndefined();
    expect(ui.root.textContent).toContain("Sign in again");
  });
  it("uses the bridge key only for native routes, loads a native transcript and sends through the native engine", async () => {
    const api = mockApi();
    const baseFetch = api.fetch;
    const native: {path:string; method:string; body:unknown; auth:string|null}[] = [];
    const chats: {id:string;title:string;updatedAt:string;agentId?:string}[] = [{id:"native",title:"Mac conversation",updatedAt:"2027-01-02"},{id:"pinned",title:"Pinned conversation",updatedAt:"2027-01-02",agentId:"agent"}];
    let selectedModel = "model1";
    const key = "a".repeat(64);
    let active = false;
    let trashed = false;
    const messages = [
      {id:"m1",role:"assistant",content:"Saved on the Mac [ShoppingListWeb.zip](sandbox:/Users/test/project/ShoppingListWeb.zip) [missing](sandbox:/missing.zip)",streaming:false,downloads:[{reference:"[ShoppingListWeb.zip](sandbox:/Users/test/project/ShoppingListWeb.zip)",file:{id:"a".repeat(64),name:"ShoppingListWeb.zip",kind:"output",size:5,downloadable:true}}]},
      {id:"empty",role:"assistant",content:"",streaming:false},
      {id:"stop",role:"assistant",content:"",streaming:false,truncationNotice:{cause:"repetitionLoop",maxTokens:4096}},
      {id:"cap",role:"assistant",content:"",streaming:false,truncationNotice:{cause:"maxTokens",maxTokens:4096}},
      {id:"error",role:"assistant",content:"",streaming:false,errorNotice:{kind:"contextOverflow",message:"raw server error",neededTokens:9000,contextLength:8192}},
      {id:"call",role:"assistant",content:"",streaming:false,toolCalls:[
        {id:"tc1",name:"run_command",arguments:"{\"command\":\"gradle --version\"}",result:"Gradle 8.7",running:false},
        {id:"tc2",name:"list_files",arguments:"{}",running:true},
      ]},
    ];
    api.fetch = async (input, init = {}) => {
      const url = new URL(String(input));
      if (!url.pathname.startsWith("/app/v1/")) return baseFetch(input, init);
      native.push({path:url.pathname, method:init.method ?? "GET", body:init.body, auth:new Headers(init.headers).get("X-App-Bridge-Key")});
      const json = (body:unknown) => new Response(JSON.stringify(body));
      if (url.pathname.endsWith("/capabilities")) return json({version:1, capabilities:["chats.list","chats.read","chats.state","chats.send","chats.downloads","chats.attachments","chats.create","chats.rename","chats.delete","models.list","models.select","chats.stop","tools.approve","agents.list","library.list","library.trash","processes.list"]});
      if (url.pathname.endsWith("/processes")) return json({processes:[{handle:"bg1",pid:1234,command:"python3 app.py",sessionId:"native",sessionTitle:"Renamed native",startedAt:"2027-01-02T13:00:00Z",sandboxed:false}]});
      if (url.pathname.endsWith("/agents")) return json({agents:[{id:"agent",name:"Native agent",modelLocked:true,pinnedModelId:"model1"}]});
      if (url.pathname.endsWith("/models")) return json({models:[{id:"model1",name:"Gemma",detail:"4bit",loaded:true},{id:"model2",name:"Qwen",detail:"4bit",loaded:false}],selected:selectedModel,loading:false,active});
      if (url.pathname.endsWith("/models/select")) { selectedModel = JSON.parse(String(init.body)).id; return json({ok:true}); }
      if (url.pathname.endsWith("/rename")) { const id = url.pathname.split("/")[4]; const chat = chats.find(row => row.id === id); if (chat) chat.title = JSON.parse(String(init.body)).title; return json({ok:true}); }
      if (url.pathname.endsWith("/delete")) { const id = url.pathname.split("/")[4]; const index = chats.findIndex(row => row.id === id); if (index >= 0) chats.splice(index,1); return json({ok:true}); }
      if (url.pathname.endsWith("/chats")) {
        if (init.method === "POST") {
          chats.push({id:"created",title:"New native conversation",updatedAt:"2027-01-02"});
          return json({id:"created"});
        }
        return json({chats});
      }
      if (url.pathname.endsWith("/state")) return json({active, approvalPending:false, approvals:[]});
      if (url.pathname.endsWith("/turns")) return json({ok:true});
      if (url.pathname.endsWith("/library/" + "a".repeat(64) + "/trash")) { trashed = true; return json({ok:true}); }
      if (url.pathname.endsWith("/library/" + "file") || url.pathname.endsWith("/library/audio") || url.pathname.endsWith("/library/video")) return new Response(new Uint8Array([1,2,3,4,5]));
      if (url.pathname.endsWith("/library/" + "a".repeat(64))) return new Response(new Uint8Array([1,2,3,4,5]));
      if (url.pathname.endsWith("/library")) return json({files:[
        {id:"file",name:"native.png",kind:"images",size:5,downloadable:true,folderPath:["~/.mlx-serve","generations","images","2027-01-02"]},
        {id:"audio",name:"song.wav",kind:"music",size:5,downloadable:true,folderPath:["~/.mlx-serve","generations","images","2027-01-02"]},
        {id:"video",name:"clip.mp4",kind:"videos",size:5,downloadable:true,folderPath:["~/.mlx-serve","generations","images","2027-01-02"]},
        ...(!trashed ? [{id:"a".repeat(64),name:"ServisniDenik_Project.zip",kind:"output",size:5,downloadable:true,trashVersion:"v1",folderPath:["~/AI","Projekty"]}] : [])
      ]});
      return json({chat:{id:"native",title:"Mac conversation"},messages});
    };
    ui = await mountApp({hash:"#mac",api});
    expect(native).toEqual([]);
    await ui.type(".mac-bridge input[type=password]",key);
    ui.q(".mac-bridge form")!.dispatchEvent(new Event("submit",{bubbles:true,cancelable:true}));
    await vi.waitFor(() => expect(ui!.root.textContent).toContain("Saved on the Mac"));
    expect(ui!.q("#session-list .native-session")?.textContent).toContain("Mac conversation");
    expect(ui!.q(".live-chat #transcript .message.assistant")?.textContent).toContain("Saved on the Mac");
    expect(ui!.app.router.view).toBe("native-chat");
    expect(ui!.q("#native-model-select")).not.toBeNull();
    const model = ui!.q<HTMLSelectElement>("#native-model-select")!;
    model.value = "model2";
    model.dispatchEvent(new Event("change",{bubbles:true}));
    await vi.waitFor(() => expect(selectedModel).toBe("model2"));
    await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));
    await ui!.click(ui!.qa(".native-session .nav-row").find(b => b.textContent?.includes("Pinned conversation"))!);
    await vi.waitFor(() => expect(ui!.q<HTMLSelectElement>("#native-model-select")?.disabled).toBe(true));
    expect(ui!.q<HTMLSelectElement>("#native-model-select")?.value).toBe("model1");
    await ui!.click(ui!.qa(".native-session .nav-row").find(b => b.textContent?.includes("Mac conversation"))!);
    await vi.waitFor(() => expect(ui!.app.mac.loading).toBe(false));
    await ui!.click(ui!.qa(".native-session .session-actions").find(b => b.getAttribute("aria-label")?.includes("Mac conversation"))!);
    await ui!.type("dialog input[name=title]", "Renamed native");
    ui!.q("dialog form")!.dispatchEvent(new Event("submit",{bubbles:true,cancelable:true}));
    await vi.waitFor(() => expect(ui!.q("#session-list")?.textContent).toContain("Renamed native"));
    await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));
    await ui!.click(ui!.qa(".native-session .session-actions").find(b => b.getAttribute("aria-label")?.includes("Pinned conversation"))!);
    await ui!.click("#native-delete-chat");
    expect(chats.some(row=>row.id === "pinned")).toBe(true);
    await ui!.click("#native-confirm-delete");
    await vi.waitFor(() => expect(chats.some(row=>row.id === "pinned")).toBe(false));
    await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));

    const artifact = ui!.q<HTMLButtonElement>(".native-downloads button")!;
    expect(artifact?.textContent).toContain("ShoppingListWeb.zip");
    expect(ui!.q("#transcript")?.textContent).not.toContain("sandbox:/Users/test");
    expect(ui!.q("#transcript")?.textContent).toContain("File not found or outside a shared project folder.");
    const downloaded = vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => {});
    try {
      await ui!.click(artifact);
      await vi.waitFor(() => expect(native.some(r => r.path === "/app/v1/library/" + "a".repeat(64) && r.auth === key)).toBe(true));
      await vi.waitFor(() => expect(downloaded).toHaveBeenCalledOnce());
      await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));
    } finally { downloaded.mockRestore(); }

    expect(ui!.qa("#transcript .message")).toHaveLength(5);
    expect(ui!.q("#transcript .native-tool summary")?.textContent).toContain("run_command");
    expect(ui!.q("#transcript .native-tool summary")?.textContent).toContain("gradle --version");
    expect(ui!.qa("#transcript .native-notice")).toHaveLength(3);
    expect(ui!.q("#transcript .native-notice")?.textContent).toContain("model started repeating");
    expect(ui!.qa("#transcript .native-notice")[1]?.textContent).toContain("4096");
    expect(ui!.qa("#transcript .native-notice")[2]?.textContent).toContain("9000");
    setLanguage("cs");
    await vi.waitFor(() => expect(ui!.q("#transcript .native-notice")?.textContent).toContain("model se začal opakovat"));
    setLanguage("en");
    expect(ui!.q("#transcript .native-tool")?.textContent).toContain("gradle --version");
    expect(ui!.q("#transcript .native-tool")?.textContent).toContain("Gradle 8.7");
    expect(ui!.qa("#transcript .native-tool")).toHaveLength(2);
    active = true;
    await ui!.app.mac.poll(true);
    await vi.waitFor(() => expect(ui!.q("#transcript .native-tool.running summary")?.textContent).toContain("list_files"));
    const pending = messages.find(m => m.id === "call")!.toolCalls![1]!;
    pending.result = "<img src=x onerror=alert(1)> files listed";
    pending.running = false;
    active = false;
    await ui!.app.mac.poll(true);
    await vi.waitFor(() => expect(ui!.qa("#transcript .native-tool")[1]?.textContent).toContain("files listed"));
    expect(ui!.q("#transcript .native-tool img")).toBeNull();
    expect(ui!.qa("#transcript .message")).toHaveLength(5);
    const local = ui!.q("#session-list .session-entry:not(.native-session) .nav-row")!;
    await ui!.click(local);
    expect(ui!.app.router.view).toBe("chat");
    await ui!.click("#session-list .native-session .nav-row");
    await vi.waitFor(() => expect(ui!.q("#transcript")?.textContent).toContain("Saved on the Mac"));
    expect(ui!.app.chat.c.sessions.some(s => s.id === "native")).toBe(false);
    expect(native.filter(r => r.path.endsWith("/capabilities"))).toHaveLength(1);
    expect(native.every(r => r.auth === key)).toBe(true);
    const input = ui!.q<HTMLInputElement>("#native-attachments")!;
    expect(input).not.toBeNull();
    const file = new File(["hello"], "notes.txt", {type:"text/plain"});
    Object.defineProperty(input, "files", { configurable:true, value:[file] });
    input.dispatchEvent(new Event("change", { bubbles:true }));
    await vi.waitFor(() => expect(ui!.q(".native-attachments")?.textContent).toContain("notes.txt"));
    const dropped = new File(["drop"], "dropped.txt", {type:"text/plain"});
    const drop = new Event("drop", {bubbles:true, cancelable:true});
    Object.defineProperty(drop, "dataTransfer", {value:{files:[dropped]}});
    ui!.q(".live-chat")!.dispatchEvent(drop);
    await vi.waitFor(() => expect(ui!.q(".native-attachments")?.textContent).toContain("dropped.txt"));
    await ui.click(ui!.qa(".native-attachments button")[1]!);
    await vi.waitFor(() => expect(ui!.q(".native-attachments")?.textContent).not.toContain("dropped.txt"));
    await ui.click("#chat-send");
    await vi.waitFor(() => expect(native.some(r => r.path.endsWith("/turns") && JSON.parse(String(r.body)).attachments?.[0]?.data === "aGVsbG8=")).toBe(true));
    await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));
    expect(ui!.q(".native-attachments")).toBeNull();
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
    await ui.click(ui.qa("#sidebar button").find(b => b.textContent?.trim() === "Mac files")!);
    await vi.waitFor(() => expect(ui!.root.textContent).toContain("~/AI"));
    expect(ui.app.router.view).toBe("mac-files");
    expect(ui.root.textContent).not.toContain("native.png");
    await ui.click(ui.qa(".mac-folder").find(b => b.textContent?.includes("~/AI"))!);
    await ui.click(ui.qa(".mac-folder").find(b => b.textContent?.includes("Projekty"))!);
    expect(ui.root.textContent).toContain("ServisniDenik_Project.zip");
    expect(ui.root.textContent).not.toContain("native.png");
    await ui.click(".mac-file .mac-download");
    await vi.waitFor(() => expect(native.filter(r => r.path === "/app/v1/library/" + "a".repeat(64)).length).toBe(2));
    await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));
    await ui.click(".mac-trash");
    expect(trashed).toBe(false);
    await ui.click("dialog #mac-confirm-trash");
    await vi.waitFor(() => expect(trashed).toBe(true));
    await vi.waitFor(() => expect(ui!.root.textContent).not.toContain("ServisniDenik_Project.zip"));
    expect(JSON.parse(String(native.find(r => r.path.endsWith("/trash"))?.body))).toEqual({confirm:true, version:"v1"});
    await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));
    await ui.click("#mac-folder-root");
    await ui.click(ui.qa(".mac-folder").find(b => b.textContent?.includes("~/.mlx-serve"))!);
    for (const name of ["generations","images","2027-01-02"]) {
      await ui.click(ui.qa(".mac-folder").find(b => b.textContent?.includes(name))!);
    }
    expect(ui.root.textContent).toContain("native.png");
    for (const [name, tag] of [["native.png","img"],["song.wav","audio"],["clip.mp4","video"]]) {
      const row = ui.qa(".mac-file").find(el => el.textContent?.includes(name))!;
      await ui.click(row.querySelector(".mac-preview")!);
      await vi.waitFor(() => expect(ui!.q("dialog " + tag)).not.toBeNull());
      await ui.click("dialog button[aria-label='Close']");
      await vi.waitFor(() => expect(ui!.q("dialog")).toBeNull());
      await vi.waitFor(() => expect(ui!.app.mac.busy).toBe(false));
    }
    await ui.click(ui.qa("#sidebar button").find(b => b.textContent?.trim() === "Agent processes")!);
    await vi.waitFor(() => expect(ui!.root.textContent).toContain("python3 app.py"));
    expect(ui.root.textContent).toContain("1234");
    expect(ui.root.textContent).toContain("Renamed native");
    expect(ui.app.router.view).toBe("mac-processes");
  });
});
