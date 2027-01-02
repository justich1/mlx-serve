import { t } from "../i18n/i18n";
import { pageServer } from "./console";

export const MAX_NATIVE_ATTACHMENTS = 8;
export const MAX_NATIVE_ATTACHMENT_BYTES = 8 * 1024 * 1024;

export type BridgeCapabilities = { version: number; capabilities: string[] };
export type MacChat = { id: string; title: string; updatedAt: string; agentId?: string; mode?: string };
export type MacToolCall = { id: string; name: string; arguments: string; argumentsTruncated?: boolean; result?: string; resultTruncated?: boolean; running: boolean };
export type MacTruncationNotice = { cause: "repetitionLoop" | "maxTokens"; maxTokens: number };
export type MacErrorNotice = { kind: "contextOverflow" | "generic"; message: string; neededTokens?: number; contextLength?: number };
export type MacMessage = { id: string; role: string; content: string; timestamp: string; streaming: boolean; imageNames?: string[]; downloads?: { reference: string; file: MacFile }[]; toolCalls?: MacToolCall[]; truncationNotice?: MacTruncationNotice; errorNotice?: MacErrorNotice };
export type MacAgent = { id: string; name: string; modelLocked?: boolean; pinnedModelId?: string };
export type MacModel = { id: string; name: string; detail: string; loaded: boolean };
export type MacModels = { models: MacModel[]; selected?: string; loading: boolean; active: boolean; loadedName?: string };
export type MacApproval = { id: string; sessionId: string; tool: string; arguments: string; canApprove: boolean };
export type MacTurnState = { active: boolean; approvalPending: boolean; approvals: MacApproval[] };
export type MacProcess = { handle: string; pid: number; command: string; sessionId: string; sessionTitle: string; startedAt: string; sandboxed: boolean };
export type MacFile = { id: string; name: string; kind: string; size: number; modifiedAt: string; downloadable: boolean; folderPath?: string[]; trashVersion?: string };

/** No credentials travel through plain HTTP outside the local machine. */
export function bridgeURL(value: string) {
  const url = new URL(value.trim());
  const local = ["127.0.0.1", "localhost"].includes(url.hostname);
  if ((url.protocol !== "https:" && !(local && url.protocol === "http:")) || url.username || url.password || url.search || url.hash)
    throw Error("Invalid App Bridge URL");
  return url.href.replace(/\/+$/, "");
}

/** Use the same server and mount prefix over HTTPS or local HTTP. */
export function defaultBridgeURL(location: Pick<Location, "origin" | "pathname">) {
  const page = new URL(location.origin);
  if (page.protocol === "https:") return pageServer(location);
  if (page.protocol === "http:" && ["localhost", "127.0.0.1"].includes(page.hostname)) return pageServer(location);
  return "";
}

export class BridgeUnauthorized extends Error {}

export class BridgeClient {
  private passwordSession = false;
  static async login(base: string, password: string, fetcher: typeof fetch = (input, init) => globalThis.fetch(input, init)) {
    const url = bridgeURL(base);
    const response = await fetcher(url + "/app/v1/auth/login", {
      method: "POST", headers: {"Content-Type":"application/json"}, body: JSON.stringify({password}),
      credentials: new URL(url).origin === location.origin ? "same-origin" : "omit",
      redirect: "error", cache: "no-store", referrerPolicy: "no-referrer", signal: AbortSignal.timeout(60000),
    });
    if (response.status === 401) throw Error(t("Incorrect password or password login is not enabled on the Mac."));
    if (response.status === 429) throw Error(t("Too many login attempts. Wait and try again."));
    if (!response.ok) throw Error("App Bridge HTTP " + response.status);
    const {token} = await response.json();
    const client = new BridgeClient(url, token, fetcher);
    client.passwordSession = true;
    return client;
  }
  async logout() {
    if (this.passwordSession) await this.request("/auth/logout", {});
  }

  readonly base: string;
  constructor(base: string, private readonly key: string, private readonly fetcher: typeof fetch = (input, init) => globalThis.fetch(input, init)) {
    this.base = bridgeURL(base);
    if (!/^[0-9a-f]{64}$/.test(key)) throw Error("Invalid App Bridge key");
  }

  private async request(path: string, body?: object) {
    const headers: Record<string, string> = { "X-App-Bridge-Key": this.key };
    if (body !== undefined) headers["Content-Type"] = "application/json";
    const response = await this.fetcher(this.base + "/app/v1" + path, {
      method: body === undefined ? "GET" : "POST", headers,
      ...(body === undefined ? {} : { body: JSON.stringify(body) }),
      credentials: new URL(this.base).origin === location.origin ? "same-origin" : "omit", redirect: "error", cache: "no-store", referrerPolicy: "no-referrer", signal: AbortSignal.timeout(60000),
    });
    if (!response.ok) {
      if (response.status === 401) throw new BridgeUnauthorized(t("Mac login expired or was rejected. Sign in again."));
      const failure = await response.json().catch(() => null);
      if (failure?.error === "attachment_invalid") throw Error(t("Cannot read attachment. Select an image, a text file or a PDF with extractable text."));
      if (failure?.error === "attachment_limit" || (response.status === 413 && body !== undefined)) throw Error(t("Attachment exceeds the upload or text size limit."));
      if (failure?.error === "attachment_storage_failed") throw Error(t("Could not save attachment on the Mac."));
      if (path.startsWith("/library/") && response.status === 404) throw Error(t("File is no longer available on the Mac."));
      if (path.endsWith("/trash") && response.status === 409) throw Error(t("File changed. Refresh and try again."));
      if (path.endsWith("/trash") && response.status === 500) throw Error(t("Could not move file to Trash. The file was not permanently deleted."));
      if (path.startsWith("/library/") && response.status === 413) throw Error(t("File exceeds bridge download limit"));
      if (failure?.error === "model_busy") throw Error(t("A model is loading or a chat is running. Please wait."));
      if (failure?.error === "model_locked") throw Error(t("The agent has a fixed model."));
      if (failure?.error === "model_unavailable") throw Error(t("The agent's model is not available on the Mac."));
      if (failure?.error === "invalid_model") throw Error(t("The selected model is no longer available."));
      if (failure?.error === "invalid_title") throw Error(t("Enter a valid chat title."));
      throw Error("App Bridge HTTP " + response.status);
    }
    return response;
  }

  private async json<T>(path: string, body?: object): Promise<T> {
    return await (await this.request(path, body)).json() as T;
  }
  capabilities() { return this.json<BridgeCapabilities>("/capabilities"); }
  models() { return this.json<MacModels>("/models"); }
  selectModel(id: string, sessionId?: string, agentId?: string) {
    return this.json<{ok: boolean}>("/models/select", { id, sessionId: sessionId || null, agentId: agentId || null });
  }
  renameChat(id: string, title: string) { return this.json<{ok: boolean}>("/chats/" + encodeURIComponent(id) + "/rename", {title}); }
  deleteChat(id: string) { return this.json<{ok: boolean}>("/chats/" + encodeURIComponent(id) + "/delete", {confirm:true}); }
  chats() { return this.json<{ chats: MacChat[] }>("/chats"); }
  agents() { return this.json<{ agents: MacAgent[] }>("/agents"); }
  chat(id: string) { return this.json<{ chat: MacChat; messages: MacMessage[] }>("/chats/" + encodeURIComponent(id)); }
  state(id: string) { return this.json<MacTurnState>("/chats/" + encodeURIComponent(id) + "/state"); }
  create(agentId?: string) { return this.json<{ id: string }>("/chats", { agentId: agentId || null }); }
  async send(id: string, text: string, tools: boolean, files: readonly File[] = []) {
    if (files.length > MAX_NATIVE_ATTACHMENTS || files.reduce((n, file) => n + file.size, 0) > MAX_NATIVE_ATTACHMENT_BYTES)
      throw Error("Attachment limit exceeded");
    const attachments = [];
    for (const file of files) {
      // Bounded chunks avoid overflowing the JS argument stack for larger images.
      const bytes = new Uint8Array(await file.arrayBuffer());
      let raw = "";
      for (let i = 0; i < bytes.length; i += 8192) raw += String.fromCharCode(...bytes.subarray(i, i + 8192));
      attachments.push({ name: file.name, data: btoa(raw) });
    }
    return this.json<{ ok: boolean }>("/chats/" + encodeURIComponent(id) + "/turns", { text, tools, ...(attachments.length ? { attachments } : {}) });
  }
  stop(id: string) { return this.json<{ ok: boolean }>("/chats/" + encodeURIComponent(id) + "/stop", {}); }
  approve(id: string, allow: boolean) { return this.json<{ ok: boolean }>("/approvals/" + encodeURIComponent(id), { allow }); }
  processes() { return this.json<{ processes: MacProcess[] }>("/processes"); }
  files() { return this.json<{ files: MacFile[]; limited?: boolean; projectFoldersEnabled?: boolean }>("/library"); }
  trashFile(id: string, version: string) { return this.json<{ok: boolean}>("/library/" + encodeURIComponent(id) + "/trash", {confirm:true, version}); }
  async file(id: string) { return (await this.request("/library/" + encodeURIComponent(id))).blob(); }
}
