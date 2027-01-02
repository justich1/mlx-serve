<script lang="ts">
  import { onMount } from "svelte";
  import { BridgeClient, defaultBridgeURL, type MacChat, type MacMessage, type MacAgent, type MacTurnState, type MacFile } from "../lib/core/app-bridge";
  import { download } from "../lib/download";
  import Markdown from "../components/Markdown.svelte";
  import { t } from "../lib/i18n/i18n";

  let url = $state(defaultBridgeURL(location));
  let key = $state("");
  let client = $state<BridgeClient>();
  let caps = $state<string[]>([]);
  let chats = $state<MacChat[]>([]);
  let agents = $state<MacAgent[]>([]);
  let files = $state<MacFile[]>([]);
  let selected = $state("");
  let agent = $state("");
  let messages = $state<MacMessage[]>([]);
  let turnState = $state<MacTurnState>({active: false, approvalPending: false, approvals: []});
  let draft = $state("");
  let tools = $state(false);
  let tab = $state<"chats" | "files">("chats");
  let error = $state("");
  let busy = $state(false);
  let polling = false;
  let live = true;
  const writable = $derived(caps.includes("chats.send"));

  async function work(action: () => Promise<void>) {
    if (busy) return;
    busy = true;
    error = "";
    try { await action(); }
    catch (e) { if (live) error = e instanceof Error ? e.message : t("App Bridge request failed"); }
    finally { if (live) busy = false; }
  }

  async function connect() {
    await work(async () => {
      const next = new BridgeClient(url, key);
      const c = await next.capabilities();
      if (c.version !== 1 || !c.capabilities.includes("chats.list")) throw Error(t("Unsupported App Bridge"));
      const all = await next.chats();
      const nativeAgents = c.capabilities.includes("agents.list") ? await next.agents() : { agents: [] };
      if (!live) return;
      client = next;
      caps = c.capabilities;
      chats = all.chats;
      agents = nativeAgents.agents;
      key = "";
      await select(chats[0]?.id ?? "");
    });
  }

  function disconnect() {
    client = undefined; key = ""; caps = []; chats = []; agents = []; files = [];
    selected = ""; messages = []; draft = ""; error = "";
    turnState = {active: false, approvalPending: false, approvals: []};
  }

  async function select(id: string) {
    selected = id; messages = [];
    tools = chats.find(row => row.id === id)?.mode === "agent";
    turnState = {active: false, approvalPending: false, approvals: []};
    await refreshChat();
  }

  async function refreshChat() {
    const c = client, id = selected;
    if (!c || !id) return;
    const chat = await c.chat(id);
    const turn = caps.includes("chats.state") ? await c.state(id) : {active: false, approvalPending: false, approvals: []};
    if (live && c === client && id === selected) { messages = chat.messages; turnState = turn; }
  }

  async function refresh() {
    const c = client;
    if (!c) return;
    if (tab === "files") {
      const found = await c.files();
      if (live && c === client) files = found.files;
    } else {
      const found = await c.chats();
      if (!live || c !== client) return;
      chats = found.chats;
      if (!chats.some(row => row.id === selected)) await select(chats[0]?.id ?? "");
      else await refreshChat();
    }
  }

  onMount(() => {
    const timer = setInterval(async () => {
      if (!live || !client || busy || polling || document.hidden || tab !== "chats") return;
      polling = true;
      try { await refresh(); }
      catch (e) { if (live) error = e instanceof Error ? e.message : t("App Bridge request failed"); }
      finally { polling = false; }
    }, 2500);
    return () => { live = false; clearInterval(timer); client = undefined; key = ""; };
  });

  async function create() {
    const c = client;
    if (!c) return;
    const result = await c.create(agent || undefined);
    await refresh();
    await select(result.id);
  }

  async function send() {
    const c = client, id = selected, text = draft.trim();
    if (!c || !id || !text || turnState.active) return;
    await c.send(id, text, tools);
    if (live && c === client && id === selected) { draft = ""; await refreshChat(); }
  }
</script>

<section class="api-screen mac-bridge">
  <h1>{t("Mac workspace")}</h1>
  {#if !client}
    <p>{t("Connect to the native app using its separate App Bridge key. The key stays in this page only.")}</p>
    <p>{t("Use the existing Studio address. No separate reverse proxy route is required.")}</p>
    <form novalidate onsubmit={(e) => { e.preventDefault(); void connect(); }}>
      <label>{t("App Bridge URL")} <input aria-label={t("App Bridge URL")} bind:value={url} type="url" autocomplete="off" /></label>
      <label>{t("App Bridge key")} <input aria-label={t("App Bridge key")} bind:value={key} type="password" autocomplete="off" /></label>
      <button type="submit" disabled={busy || !key || !url.trim()}>{t("Connect")}</button>
    </form>
  {:else}
    <div class="mac-bridge-toolbar">
      <button onclick={() => { tab = "chats"; void work(refresh); }} aria-pressed={tab === "chats"}>{t("Mac conversations")}</button>
      {#if caps.includes("library.list")}<button onclick={() => { tab = "files"; void work(refresh); }} aria-pressed={tab === "files"}>{t("Mac files")}</button>{/if}
      <button disabled={busy} onclick={() => void work(refresh)}>{t("Refresh")}</button>
      <button onclick={disconnect}>{t("Disconnect")}</button>
    </div>
    {#if tab === "chats"}
      {#if writable}
        <form novalidate onsubmit={(e) => { e.preventDefault(); void work(create); }}>
          <label>{t("Agent")} <select bind:value={agent}><option value="">{t("No agent")}</option>{#each agents as a}<option value={a.id}>{a.name}</option>{/each}</select></label>
          <button type="submit" disabled={busy}>{t("New Chat")}</button>
        </form>
      {/if}
      <label>{t("Mac conversations")} <select value={selected} disabled={busy || !chats.length} onchange={(e) => void work(() => select(e.currentTarget.value))}>
        {#if !chats.length}<option value="">{t("No conversations yet")}</option>{/if}
        {#each chats as row}<option value={row.id}>{row.title}</option>{/each}
      </select></label>
      {#if chats.find(row => row.id === selected)?.agentId}<p>{t("Agent")}: {agents.find(a => a.id === chats.find(row => row.id === selected)?.agentId)?.name ?? t("No agent")}</p>{/if}
      <div class="mac-transcript" aria-live="polite">
        {#each messages as message (message.id)}
          <article><strong>{message.role === "user" ? t("You") : t("Assistant")}</strong><Markdown source={message.content} /></article>
        {/each}
      </div>
      {#if turnState.approvalPending && !turnState.approvals.length}<p>{t("A tool is waiting for approval on the Mac.")}</p>{/if}
      {#each turnState.approvals as pending (pending.id)}
        <section class="mac-approval">
          <h2>{t("Approve native tool")}: {pending.tool}</h2>
          <pre>{pending.arguments}</pre>
          {#if !pending.canApprove}<p>{t("Arguments are too long. Review and approve on the Mac.")}</p>{/if}
          <button disabled={busy || !pending.canApprove} onclick={() => void work(async () => { await client?.approve(pending.id, true); await refreshChat(); })}>{t("Approve")}</button>
          <button disabled={busy} onclick={() => void work(async () => { await client?.approve(pending.id, false); await refreshChat(); })}>{t("Deny")}</button>
        </section>
      {/each}
      {#if writable && selected}
        <form novalidate onsubmit={(e) => { e.preventDefault(); void work(send); }}>
          <label><input type="checkbox" bind:checked={tools} /> {t("Enable native tools for this turn")}</label>
          <p>{t("Agent settings and disabled tools still apply. Tool calls need approval.")}</p>
          <label>{t("Message")} <textarea bind:value={draft} rows="4" disabled={turnState.active}></textarea></label>
          <button disabled={busy || turnState.active || !draft.trim()} type="submit">{t("Send")}</button>
          {#if turnState.active}<button disabled={busy} type="button" onclick={() => void work(async () => { await client?.stop(selected); await refreshChat(); })}>{t("Stop")}</button>{/if}
        </form>
      {:else if !writable}<p>{t("Read-only connection")}</p>{/if}
    {:else}
      <p>{t("Generated media and saved chat attachments from the Mac. Browser files stay in the original Library.")}</p>
      {#if !files.length}<p>{t("No files found")}</p>{/if}
      {#each files as file (file.id)}
        <div class="mac-file">
          <span>{file.name} · {(file.size / 1024 / 1024).toFixed(2)} MB</span>
          <button disabled={busy || !file.downloadable} onclick={() => void work(async () => {
            const blob = await client?.file(file.id);
            if (blob) download(blob, file.name);
          })}>{t("Download")}</button>
          {#if !file.downloadable}<span>{t("File exceeds bridge download limit")}</span>{/if}
        </div>
      {/each}
    {/if}
  {/if}
  {#if error}<p role="alert">{error}</p>{/if}
</section>

<style>
  .mac-bridge form, .mac-bridge-toolbar { display: flex; flex-wrap: wrap; gap: .75rem; align-items: end; margin: 1rem 0; }
  .mac-bridge form label { display: flex; flex-direction: column; gap: .25rem; }
  .mac-bridge input[type="url"], .mac-bridge input[type="password"], .mac-bridge select, .mac-bridge textarea { max-width: 100%; }
  .mac-bridge textarea { width: min(36rem, 75vw); }
  .mac-transcript { display: grid; gap: 1rem; margin: 1rem 0; }
  .mac-transcript article, .mac-approval, .mac-file { padding: .75rem; border: 0.0625rem solid var(--separator); border-radius: .5rem; overflow-wrap: anywhere; }
  .mac-file { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: .5rem; margin: .5rem 0; }
  .mac-approval pre { white-space: pre-wrap; overflow-wrap: anywhere; }
</style>
