import { BridgeClient, BridgeUnauthorized, defaultBridgeURL, MAX_NATIVE_ATTACHMENTS, MAX_NATIVE_ATTACHMENT_BYTES, type MacChat, type MacMessage, type MacAgent, type MacTurnState, type MacFile, type MacModels, type MacProcess } from "../core/app-bridge";
import { t } from "../i18n/i18n";

const idle = (): MacTurnState => ({ active: false, approvalPending: false, approvals: [] });

/** Native history and credentials belong to the running page, never browser storage. */
export class MacWorkspace {
  url = $state(defaultBridgeURL(location));
  client = $state.raw<BridgeClient>();
  caps = $state<string[]>([]);
  chats = $state<MacChat[]>([]);
  agents = $state<MacAgent[]>([]);
  processes = $state<MacProcess[]>([]);
  files = $state<MacFile[]>([]);
  filesLimited = $state(false);
  projectFoldersEnabled = $state(false);
  models = $state<MacModels>({models:[], loading:false, active:false});
  selected = $state("");
  agent = $state("");
  messages = $state<MacMessage[]>([]);
  turn = $state<MacTurnState>(idle());
  draft = $state("");
  attachments = $state.raw<File[]>([]);
  tools = $state(false);
  error = $state("");
  busy = $state(false);
  loading = $state(false);
  writable = $derived(this.caps.includes("chats.send"));
  canCreate = $derived(this.caps.includes("chats.create"));
  canAttach = $derived(this.writable && this.caps.includes("chats.attachments") && (this.selected || this.canCreate) && !this.busy && !this.loading && !this.turn.active);
  currentAgent = $derived(this.agents.find(agent => agent.id === (this.selected ? this.chats.find(row => row.id === this.selected)?.agentId : this.agent)));
  chosenModel = $derived(this.currentAgent?.modelLocked ? this.currentAgent.pinnedModelId ?? "" : this.models.selected ?? "");
  title = $derived(this.chats.find(row => row.id === this.selected)?.title);
  private polling = false;
  private generation = 0;
  private selection = 0;
  private revision = 0;

  async work(action: () => Promise<void>) {
    if (this.busy) return;
    const generation = this.generation;
    this.revision++;
    this.busy = true;
    this.error = "";
    try { await action(); }
    catch (e) { if (generation === this.generation) this.report(e); }
    finally { if (generation === this.generation) this.busy = false; }
  }

  private report(e: unknown) {
    if (e instanceof BridgeUnauthorized && this.client) this.disconnect();
    this.error = e instanceof Error ? e.message : t("App Bridge request failed");
  }

  async connect(key: string) {
    const generation = this.generation;
    const next = /^[0-9a-f]{64}$/.test(key) ? new BridgeClient(this.url, key) : await BridgeClient.login(this.url, key);
    const c = await next.capabilities();
    if (c.version !== 1 || !c.capabilities.includes("chats.list")) throw Error(t("Unsupported App Bridge"));
    const all = await next.chats();
    const agents = c.capabilities.includes("agents.list") ? await next.agents() : { agents: [] };
    const models = c.capabilities.includes("models.list") ? await next.models() : {models:[], loading:false, active:false};
    if (generation !== this.generation) { void next.logout().catch(() => {}); return false; }
    this.client = next;
    this.caps = c.capabilities;
    this.chats = all.chats;
    this.agents = agents.agents;
    this.models = models;
    return true;
  }

  disconnect() {
    void this.client?.logout().catch(() => {});
    this.generation++;
    this.selection++;
    this.revision++;
    this.client = undefined;
    this.caps = []; this.chats = []; this.agents = []; this.files = []; this.processes = []; this.filesLimited = false; this.projectFoldersEnabled = false; this.models = {models:[],loading:false,active:false};
    this.selected = ""; this.agent = ""; this.messages = []; this.draft = ""; this.attachments = []; this.error = "";
    this.turn = idle(); this.tools = false; this.busy = false; this.loading = false;
  }

  async select(id: string) {
    this.revision++;
    const selection = ++this.selection;
    this.selected = id;
    this.messages = []; this.draft = ""; this.attachments = []; this.error = ""; this.turn = idle();
    this.tools = this.chats.find(row => row.id === id)?.mode === "agent";
    this.loading = !!id;
    try { await this.refreshChat(); }
    catch (e) { if (selection === this.selection) this.report(e); }
    finally { if (selection === this.selection) this.loading = false; }
  }

  async refreshChat() {
    const c = this.client, id = this.selected, selection = this.selection, revision = this.revision;
    if (!c || !id) return;
    const chat = await c.chat(id);
    const turn = this.caps.includes("chats.state") ? await c.state(id) : idle();
    if (c === this.client && selection === this.selection && revision === this.revision) {
      this.messages = chat.messages;
      this.turn = turn;
    }
  }

  async refresh(includeChat = true) {
    const c = this.client, revision = this.revision;
    if (!c) return;
    const found = await c.chats();
    const [agents, models] = await Promise.all([
      this.caps.includes("agents.list") ? c.agents() : Promise.resolve({agents:this.agents}),
      this.caps.includes("models.list") ? c.models() : Promise.resolve(this.models),
    ]);
    if (c !== this.client || revision !== this.revision) return;
    this.agents = agents.agents;
    this.models = models;
    this.chats = found.chats;
    if (this.selected && !this.chats.some(row => row.id === this.selected)) await this.select("");
    else if (includeChat) await this.refreshChat();
  }

  async poll(includeChat: boolean, includeProcesses = false) {
    if (!this.client || this.busy || this.loading || this.polling || document.hidden) return;
    this.polling = true;
    const c = this.client;
    try { await this.refresh(includeChat); if (includeProcesses && this.caps.includes("processes.list")) await this.refreshProcesses(); }
    catch (e) { if (c === this.client) this.report(e); }
    finally { this.polling = false; }
  }

  async chooseModel(id: string) {
    const c = this.client;
    if (!c || this.currentAgent?.modelLocked || this.models.loading || this.models.active || !this.caps.includes("models.select")) return;
    await c.selectModel(id, this.selected || undefined, this.selected ? undefined : this.agent || undefined);
    await this.refresh(false);
  }

  async renameChat(id: string, title: string) {
    if (!this.client || !this.caps.includes("chats.rename")) return;
    await this.client.renameChat(id, title.trim());
    await this.refresh(false);
  }

  async deleteChat(id: string) {
    if (!this.client || !this.caps.includes("chats.delete")) return;
    await this.client.deleteChat(id);
    await this.refresh(false);
  }

  async refreshProcesses() {
    const c = this.client;
    if (!c || !this.caps.includes("processes.list")) return;
    const found = await c.processes();
    if (c === this.client) this.processes = found.processes;
  }

  async refreshFiles() {
    const c = this.client;
    if (!c) return;
    const found = await c.files();
    if (c === this.client) {
      this.files = found.files;
      this.filesLimited = !!found.limited;
      this.projectFoldersEnabled = !!found.projectFoldersEnabled;
    }
  }

  addAttachments(files: readonly File[]) {
    if (!this.canAttach) return;
    const all = [...this.attachments, ...files];
    if (all.length > MAX_NATIVE_ATTACHMENTS || all.reduce((n, file) => n + file.size, 0) > MAX_NATIVE_ATTACHMENT_BYTES) {
      this.error = t("Attach up to 8 files, 8 MiB total.");
      return;
    }
    if (files.some(file => !file.size)) { this.error = t("Empty files cannot be attached."); return; }
    this.attachments = all;
    this.error = "";
  }

  removeAttachment(index: number) {
    if (this.canAttach) this.attachments = this.attachments.filter((_, i) => i !== index);
  }

  async send() {
    const c = this.client, text = this.draft.trim(), tools = this.tools, attachments = this.attachments;
    if (!c || (!text && !attachments.length) || !this.writable || this.turn.active || this.loading || this.models.loading) return;
    let id = this.selected;
    let selection = this.selection;
    if (!id) {
      if (!this.canCreate) return;
      const result = await c.create(this.agent || undefined);
      if (c !== this.client || selection !== this.selection) return;
      id = result.id;
      this.selected = id;
      selection = ++this.selection;
      // Preserve the draft and tool choice until the native engine accepts the turn.
      this.chats = [...this.chats, { id, title: "New Chat", updatedAt: new Date().toISOString(), agentId: this.agent || undefined }];
    }
    await c.send(id, text, tools, attachments);
    if (c === this.client && selection === this.selection) {
      this.draft = "";
      this.attachments = [];
      await this.refreshChat();
    }
    await this.refresh(false);
  }

  async stop() {
    const c = this.client, id = this.selected;
    if (!c || !id) return;
    await c.stop(id);
    await this.refreshChat();
  }

  async approve(id: string, allow: boolean) {
    await this.client?.approve(id, allow);
    await this.refreshChat();
  }
}
